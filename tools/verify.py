from pathlib import Path
import io,tarfile,struct,plistlib,hashlib
FONT_SHA='337e5736f88aa5360fcb8f509f38349f3b6483e12e7ba3e9f18436c085a026ef'
def verify_deb(path,arch):
 b=Path(path).read_bytes();assert b[:8]==b'!<arch>\n';at=8;parts={}
 while at<len(b):
  h=b[at:at+60];assert len(h)==60 and h[58:]==b'`\n';n=int(h[48:58]);name=h[:16].decode().strip().rstrip('/');parts[name]=b[at+60:at+60+n];at+=60+n+n%2
 assert set(parts)=={'debian-binary','control.tar.gz','data.tar.gz'};assert parts['debian-binary']==b'2.0\n'
 def untar(data):
  with tarfile.open(fileobj=io.BytesIO(data),mode='r:gz') as t:
   return {x.name.removeprefix('./'):t.extractfile(x).read() for x in t if x.isfile()}
 c=untar(parts['control.tar.gz'])['control'].decode();assert 'Architecture: iphoneos-'+arch+'\n' in c;assert 'Author: Ning&wkk\n' in c
 files=untar(parts['data.tar.gz']);prefix='var/jb/' if arch=='arm64' else '';lib=prefix+'Library/MobileSubstrate/DynamicLibraries/';pref=prefix+'Library/PreferenceBundles/SBXClockPrefs.bundle/'
 for name in ['FTClockFrontend','FTClockBackboard']:
  p=plistlib.loads(files[lib+name+'.plist']);assert 'Filter' in p
 for name in [lib+'FTClockFrontend.dylib',lib+'FTClockBackboard.dylib',pref+'SBXClockPrefs']:
  data=files[name];magic,cpu,sub=struct.unpack_from('<III',data);assert magic==0xfeedfacf and cpu==0x100000c;assert sub==(0x80000002 if arch=='arm64e' else 0)
  # Require a nonempty LC_CODE_SIGNATURE command; Apple strict verification is done on source products.
  ncmds=struct.unpack_from('<I',data,16)[0];off=32;signature=False
  for _ in range(ncmds):
   cmd,size=struct.unpack_from('<II',data,off);assert size>=8
   if cmd==0x1d:
    pos,length=struct.unpack_from('<II',data,off+8);signature=length>0 and pos+length<=len(data)
   off+=size
  assert signature,name
 assert hashlib.sha256(files[lib+'FTClockOriginal-SFAdaptiveSoftNumeric.ttf']).hexdigest()==FONT_SHA
 entry=plistlib.loads(files[prefix+'Library/PreferenceLoader/Preferences/SBXClockPrefs.plist'])['entry'];assert entry['isController'] and entry['detail']=='SBXClockListController'
 assert not any('SystemBox.dylib' in x or 'SystemBoxPrefs' in x for x in files)
 print('PASS serialized package:',Path(path).name,len(files),'files')
