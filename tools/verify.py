from pathlib import Path, PurePosixPath
import io,tarfile,struct,plistlib,hashlib
FONT_SHA='337e5736f88aa5360fcb8f509f38349f3b6483e12e7ba3e9f18436c085a026ef'
def unpack_tar(data):
 # Validate the serialized ordering, not tarfile's permissive auto-mkdir logic.
 files={};directories=set();seen=set()
 with tarfile.open(fileobj=io.BytesIO(data),mode='r:gz') as t:
  for item in t:
   name=item.name.removeprefix('./').rstrip('/') or '.'
   path=PurePosixPath(name)
   assert not path.is_absolute() and '..' not in path.parts,('unsafe tar path',name)
   assert name not in seen,('duplicate tar path',name)
   seen.add(name)
   assert item.uid==item.gid==0,('non-root owner',name)
   for parent in path.parents:
    assert str(parent) in directories,('missing preceding directory',name,str(parent))
   if item.isdir():
    assert item.mode & 0o777==0o755,('directory permissions',name)
    directories.add(name)
   else:
    assert item.isfile(),('unexpected tar type',name)
    assert item.mode & 0o777 in (0o644,0o755),('file permissions',name)
    files[name]=t.extractfile(item).read()
 return files,directories
def verify_deb(path,arch):
 b=Path(path).read_bytes();assert b[:8]==b'!<arch>\n';at=8;parts={}
 while at<len(b):
  h=b[at:at+60];assert len(h)==60 and h[58:]==b'`\n';n=int(h[48:58]);name=h[:16].decode().strip().rstrip('/');parts[name]=b[at+60:at+60+n];at+=60+n+n%2
 assert set(parts)=={'debian-binary','control.tar.gz','data.tar.gz'};assert parts['debian-binary']==b'2.0\n'
 control_files,_=unpack_tar(parts['control.tar.gz']);c=control_files['control'].decode()
 fields=dict(line.split(': ',1) for line in c.splitlines() if ': ' in line)
 assert fields['Package']=='com.ning.clock' and fields['Name']=='Clock'
 assert fields['Architecture']=='iphoneos-'+arch and fields['Author']==fields['Maintainer']=='Ning'
 assert not fields.get('Conflicts') and not fields.get('Replaces') and not fields.get('Breaks')
 files,directories=unpack_tar(parts['data.tar.gz']);prefix='var/jb/' if arch=='arm64' else '';lib=prefix+'Library/MobileSubstrate/DynamicLibraries/';pref=prefix+'Library/PreferenceBundles/ClockPrefs.bundle/'
 for name in ['FTClockFrontend','FTClockBackboard']:
  p=plistlib.loads(files[lib+name+'.plist']);assert 'Filter' in p
 for name in [lib+'FTClockFrontend.dylib',lib+'FTClockBackboard.dylib',pref+'ClockPrefs']:
  data=files[name];magic,cpu,sub=struct.unpack_from('<III',data);assert magic==0xfeedfacf and cpu==0x100000c;assert sub==(0x80000002 if arch=='arm64e' else 0)
  # Require a nonempty LC_CODE_SIGNATURE command; Apple strict verification is done on source products.
  ncmds=struct.unpack_from('<I',data,16)[0];off=32;signature=False
  for _ in range(ncmds):
   cmd,size=struct.unpack_from('<II',data,off);assert size>=8
   if cmd==0x1d:
    pos,length=struct.unpack_from('<II',data,off+8);signature=length>0 and pos+length<=len(data)
   off+=size
  assert signature,name
 assert hashlib.sha256(files[lib+'Clock-SFAdaptiveSoftNumeric.ttf']).hexdigest()==FONT_SHA
 entry=plistlib.loads(files[prefix+'Library/PreferenceLoader/Preferences/ClockPrefs.plist'])['entry']
 assert entry['isController'] and entry['detail']=='ClockListController' and entry['bundle']=='ClockPrefs' and entry['label']=='Clock'
 info=plistlib.loads(files[pref+'Info.plist'])
 assert info['CFBundleIdentifier']=='com.ning.clock.preferences' and info['CFBundleExecutable']=='ClockPrefs'
 assert info['NSPrincipalClass']=='ClockListController' and info['CFBundleShortVersionString']==info['CFBundleVersion']==fields['Version']
 for spec in plistlib.loads(files[pref+'Clock.plist'])['items']:
  if 'defaults' in spec:assert spec['defaults']=='com.ning.clock'
 expected={lib+name+suffix for name in ['FTClockFrontend','FTClockBackboard'] for suffix in ['.dylib','.plist']}
 expected.add(lib+'Clock-SFAdaptiveSoftNumeric.ttf')
 expected.update(pref+name for name in ['ClockPrefs','Clock.plist','Defaults.plist','Info.plist','icon.png','icon@2x.png','icon@3x.png'])
 expected.add(prefix+'Library/PreferenceLoader/Preferences/ClockPrefs.plist')
 for name in ['Clock-Rim-LICENSE','Clock-Rim-NOTICE']:
  doc_path=prefix+'usr/share/doc/com.ning.clock/'+name
  expected.add(doc_path)
  assert files[doc_path]==(Path(__file__).resolve().parents[1]/'resources'/name).read_bytes()
 assert set(files)==expected,('unexpected payload',set(files)^expected)
 print('PASS serialized package:',Path(path).name,len(files),'files',len(directories),'directories')
