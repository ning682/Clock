#!/usr/bin/env python3
"""Native Xcode build, Apple signing and reproducible deb packaging; no vendor dylibs."""
from pathlib import Path
import argparse,subprocess,sys,shutil,struct,plistlib,hashlib,json,gzip,tarfile,io
P=Path(__file__).resolve().parents[1]
def run(args):
 print('+',' '.join(map(str,args)),flush=True)
 subprocess.run(list(map(str,args)),check=True,cwd=P)
def sdkpath():
 return subprocess.check_output(['xcrun','--sdk','iphoneos','--show-sdk-path'],text=True).strip()
def verify_macho(f,arch):
 data=f.read_bytes();assert struct.unpack_from('<I',data)[0]==0xfeedfacf,(str(f),'not thin Mach-O')
 cpu,sub=struct.unpack_from('<II',data,4)
 assert cpu==0x100000c and sub==(0x80000002 if arch=='arm64e' else 0),(str(f),hex(cpu),hex(sub))
 run(['codesign','--verify','--strict',f])
def packed_tar(entries):
 # dpkg creates files through .dpkg-new; every ancestor must be an explicit
 # directory member, before its children. File-only tars break fresh installs.
 entries=list(entries);directories={'.'}
 for name,_,_ in entries:
  path=Path(name)
  assert not path.is_absolute() and '..' not in path.parts,name
  directories.update(str(x) for x in path.parents)
 b=io.BytesIO()
 with tarfile.open(fileobj=b,mode='w',format=tarfile.USTAR_FORMAT) as t:
  for name in sorted(directories,key=lambda x:(len(Path(x).parts),x)):
   x=tarfile.TarInfo('./' if name=='.' else './'+name+'/')
   x.type=tarfile.DIRTYPE;x.uid=x.gid=0;x.mtime=0;x.uname=x.gname='root';x.mode=0o755
   t.addfile(x)
  for name,data,mode in entries:
   x=tarfile.TarInfo('./'+name);x.uid=x.gid=0;x.mtime=0;x.uname=x.gname='root';x.mode=mode;x.size=len(data);t.addfile(x,io.BytesIO(data))
 return gzip.compress(b.getvalue(),mtime=0)
def make_deb(stage,out,arch):
 files=sorted(x for x in stage.rglob('*') if x.is_file())
 ctl=(P/'control').read_text().replace('Architecture: iphoneos-arm64e','Architecture: iphoneos-'+arch)
 ctl+='Installed-Size: '+str((sum(x.stat().st_size for x in files)+1023)//1024)+'\n'
 parts=[('debian-binary',b'2.0\n'),('control.tar.gz',packed_tar([('control',ctl.encode(),0o644)])),('data.tar.gz',packed_tar([(str(f.relative_to(stage)),f.read_bytes(),0o755 if f.suffix=='.dylib' or f.name=='ClockPrefs' else 0o644) for f in files]))]
 b=bytearray(b'!<arch>\n')
 for name,data in parts:
  b+=f'{name+"/":<16}{0:<12}{0:<6}{0:<6}{"100644":<8}{len(data):<10}`\n'.encode()+data
  if len(data)%2:b+=b'\n'
 out.write_bytes(b)
 # Read back the actual serialized archive, not just the stage tree.
 from verify import verify_deb
 verify_deb(out,arch)
def build(arch,sdk):
 out=P/'build'/arch;out.mkdir(parents=True,exist_ok=True)
 common=['xcrun','--sdk','iphoneos','clang++','-target',arch+'-apple-ios15.0','-isysroot',sdk,'-std=c++17','-fobjc-arc','-fblocks','-fvisibility=hidden','-O2','-Werror','-Wno-deprecated-declarations']
 targets=[('FTClockFrontend',sorted(P.glob('src/*.mm')),['Foundation','UIKit','CoreFoundation','CoreGraphics','QuartzCore','CoreText','CoreMotion'],'-dynamiclib'),('FTClockBackboard',sorted(P.glob('backboard/*.mm')),['Foundation','CoreFoundation','QuartzCore','Metal'],'-dynamiclib'),('ClockPrefs',[P/'prefs/ClockPrefs.mm'],['Foundation','UIKit','CoreFoundation','CoreGraphics','QuartzCore'],'-bundle')]
 products={}
 for name,sources,frameworks,kind in targets:
  f=out/(name+('.dylib' if kind=='-dynamiclib' else ''))
  cmd=common+[kind,*sources]
  for fw in frameworks:cmd+=['-framework',fw]
  if kind=='-dynamiclib':cmd+=['-Wl,-install_name,@rpath/'+f.name]
  else:cmd+=['-Wl,-undefined,dynamic_lookup'] # Apple Preferences classes resolve in Preferences.app.
  run(cmd+['-o',f]);run(['codesign','--force','--sign','-','--timestamp=none',f]);verify_macho(f,arch);products[name]=f
 stage=out/'stage'
 if stage.exists():shutil.rmtree(stage)
 root=stage/('var/jb' if arch=='arm64' else '')
 libs=root/'Library/MobileSubstrate/DynamicLibraries';prefs=root/'Library/PreferenceBundles/ClockPrefs.bundle';entry=root/'Library/PreferenceLoader/Preferences'
 for d in [libs,prefs,entry]:d.mkdir(parents=True,exist_ok=True)
 for name in ['FTClockFrontend','FTClockBackboard']:
  shutil.copyfile(products[name],libs/(name+'.dylib'));shutil.copyfile(P/(name+'.plist'),libs/(name+'.plist'))
 shutil.copyfile(P/'resources/Clock-SFAdaptiveSoftNumeric.ttf',libs/'Clock-SFAdaptiveSoftNumeric.ttf')
 shutil.copyfile(products['ClockPrefs'],prefs/'ClockPrefs')
 for f in (P/'prefs').glob('*.plist'):shutil.copyfile(f,prefs/f.name)
 for f in (P/'prefs').glob('*.png'):shutil.copyfile(f,prefs/f.name)
 shutil.copyfile(P/'resources/ClockPrefs.plist',entry/'ClockPrefs.plist')
 docs=root/'usr/share/doc/com.ning.clock';docs.mkdir(parents=True,exist_ok=True)
 for name in ['Clock-Rim-LICENSE','Clock-Rim-NOTICE']:shutil.copyfile(P/'resources'/name,docs/name)
 dist=P/'dist';dist.mkdir(exist_ok=True)
 version=next(line.split(': ',1)[1] for line in (P/'control').read_text().splitlines() if line.startswith('Version: '))
 deb=dist/('com.ning.clock_'+version+'_iphoneos-'+arch+'.deb');make_deb(stage,deb,arch)
 return {'file':deb.name,'size':deb.stat().st_size,'sha256':hashlib.sha256(deb.read_bytes()).hexdigest(),'arch':arch}
if __name__=='__main__':
 a=argparse.ArgumentParser();a.add_argument('--arch',choices=['both','arm64','arm64e'],default='both');args=a.parse_args()
 if sys.platform!='darwin':raise SystemExit('Requires macOS + Xcode; no Linux arm64e substitution.')
 result=[build(arch,sdkpath()) for arch in (['arm64','arm64e'] if args.arch=='both' else [args.arch])]
 (P/'dist/build-receipt.json').write_text(json.dumps(result,indent=2)+'\n')
 (P/'dist/SHA256SUMS').write_text(''.join(x['sha256']+'  '+x['file']+'\n' for x in result))
 print(json.dumps(result,indent=2))
