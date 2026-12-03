#!/usr/bin/env python3
"""Packaging-only regression: synthetic headers, no compilation or deployable output.

All fixtures and isolated dpkg databases live in TemporaryDirectory and are deleted.
The tiny Mach-O fixture exercises structural checks, NOT Apple signature validity.
"""
from pathlib import Path
import io
import os
import plistlib
import shutil
import struct
import subprocess
import tarfile
import tempfile
import unittest
from build import P, packed_tar, make_deb
from verify import unpack_tar


def fixture_header(arch):
    return (struct.pack('<8I', 0xfeedfacf, 0x100000c,
                        0x80000002 if arch == 'arm64e' else 0,
                        6, 1, 16, 0, 0)
            + struct.pack('<4I', 0x1d, 16, 48, 8) + b'FIXTURE!')


def run(args):
    result = subprocess.run(list(map(str, args)), stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True)
    if result.returncode:
        raise AssertionError(' '.join(map(str, args)) + '\n' + result.stdout)
    return result.stdout


def stage_fixture(stage, arch):
    root = stage / ('var/jb' if arch == 'arm64' else '')
    libs = root / 'Library/MobileSubstrate/DynamicLibraries'
    prefs = root / 'Library/PreferenceBundles/ClockPrefs.bundle'
    entry = root / 'Library/PreferenceLoader/Preferences'
    for folder in (libs, prefs, entry):
        folder.mkdir(parents=True, exist_ok=True)
    for name in ('FTClockFrontend', 'FTClockBackboard'):
        (libs / (name + '.dylib')).write_bytes(fixture_header(arch))
        shutil.copyfile(P / (name + '.plist'), libs / (name + '.plist'))
    shutil.copyfile(P / 'resources/Clock-SFAdaptiveSoftNumeric.ttf',
                    libs / 'Clock-SFAdaptiveSoftNumeric.ttf')
    (prefs / 'ClockPrefs').write_bytes(fixture_header(arch))
    for source in (P / 'prefs').iterdir():
        if source.suffix in ('.plist', '.png'):
            shutil.copyfile(source, prefs / source.name)
    shutil.copyfile(P / 'resources/ClockPrefs.plist', entry / 'ClockPrefs.plist')
    docs = root / 'usr/share/doc/com.ning.clock'
    docs.mkdir(parents=True)
    for name in ('Clock-Rim-LICENSE', 'Clock-Rim-NOTICE'):
        shutil.copyfile(P / 'resources' / name, docs / name)


class PackagingRegression(unittest.TestCase):
    def test_file_only_archive_is_rejected(self):
        buffer = io.BytesIO()
        with tarfile.open(fileobj=buffer, mode='w:gz') as archive:
            item = tarfile.TarInfo('./Library/PreferenceBundles/ClockPrefs.bundle/Clock.plist')
            item.size = 1
            archive.addfile(item, io.BytesIO(b'x'))
        with self.assertRaisesRegex(AssertionError, 'missing preceding directory'):
            unpack_tar(buffer.getvalue())

    def test_directory_order_and_permissions(self):
        blob = packed_tar([('Library/PreferenceBundles/ClockPrefs.bundle/Clock.plist', b'x', 0o644)])
        files, directories = unpack_tar(blob)
        self.assertEqual(files['Library/PreferenceBundles/ClockPrefs.bundle/Clock.plist'], b'x')
        self.assertIn('Library/PreferenceBundles/ClockPrefs.bundle', directories)
        self.assertIn('.', directories)
        with self.assertRaises(AssertionError):
            packed_tar([('../escape', b'x', 0o644)])

    def test_real_dpkg_extract_and_isolated_unpack(self):
        self.assertIsNotNone(shutil.which('dpkg-deb'), 'Install dpkg for real extraction regression')
        for arch in ('arm64', 'arm64e'):
            with self.subTest(arch=arch), tempfile.TemporaryDirectory(prefix='clock-packaging-test-') as td:
                temp = Path(td)
                stage = temp / 'stage'
                stage_fixture(stage, arch)
                deb = temp / ('fixture-structural-only-' + arch + '.deb')
                make_deb(stage, deb, arch)
                # Check native Debian tools, not merely Python's implicit mkdir extraction.
                control = run(['dpkg-deb', '--field', deb])
                self.assertIn('Package: com.ning.clock\n', control)
                self.assertNotIn('Conflicts:', control)
                extracted = temp / 'extracted'
                run(['dpkg-deb', '--extract', deb, extracted])
                wanted = {str(f.relative_to(stage)): f.read_bytes()
                          for f in stage.rglob('*') if f.is_file()}
                actual = {str(f.relative_to(extracted)): f.read_bytes()
                          for f in extracted.rglob('*') if f.is_file()}
                self.assertEqual(actual, wanted)
                # This Alpine guest's GNU tar leaves ancestor modes at 0700;
                # archive modes were checked by unpack_tar, and actual dpkg
                # unpack below must apply every declared directory mode.
                if shutil.which('dpkg') and os.geteuid() == 0:
                    # --instdir and --admindir confine every write to the guest temp root.
                    installed = temp / 'isolated-root'
                    admin = installed / 'var/lib/dpkg'
                    admin.mkdir(parents=True)
                    (admin / 'status').write_text('')
                    output = run(['dpkg', '--force-architecture', '--instdir=' + str(installed),
                                  '--admindir=' + str(admin), '--unpack', deb])
                    self.assertIn('Unpacking', output)
                    for name, data in wanted.items():
                        self.assertEqual((installed / name).read_bytes(), data)
                    for source_dir in stage.rglob('*'):
                        if source_dir.is_dir():
                            dest=installed/source_dir.relative_to(stage)
                            self.assertEqual(dest.stat().st_mode & 0o777, 0o755)
                    self.assertIn('Status: install ok unpacked', (admin / 'status').read_text())
                    print('PASS isolated native dpkg --unpack:', arch)
                else:
                    print('NOTE isolated dpkg unpack unavailable; dpkg-deb extraction passed:', arch)


if __name__ == '__main__':
    unittest.main(verbosity=2)
