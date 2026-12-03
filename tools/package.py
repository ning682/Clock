import pathlib,hashlib,json,tarfile,io,gzip,plistlib,struct
P=pathlib.Path(__file__).resolve().parents[1]
for f,h in json.loads((P/'original-sha256.json').read_text()).items():
 assert hashlib.sha256((P/'payload/Library'/f).read_bytes()).hexdigest()==h,f
assert not list((P/'payload').rglob('SystemBox.dylib'))
assert not list((P/'payload').rglob('*Dock*'))
for f in (P/'payload').rglob('*.plist'): plistlib.loads(f.read_bytes()) if f.read_bytes().startswith(b'<?xml') else None
for f in [*P.glob('payload/**/*.dylib'),P/'payload/Library/PreferenceBundles/SystemBoxPrefs.bundle/SystemBoxPrefs']:
 d=f.read_bytes(); magic=struct.unpack_from('>I',d)[0]; assert magic==0xcafebabe
 n=struct.unpack_from('>I',d,4)[0]; subs=[]
 for i in range(n):
  cpu,sub,off,size,align=struct.unpack_from('>IIIII',d,8+i*20); subs.append(sub)
 assert 0x80000002 in subs,(f,subs)
def tar(entries):
 b=io.BytesIO()
 with tarfile.open(fileobj=b,mode='w',format=tarfile.USTAR_FORMAT) as t:
  for name,data,mode in entries:
   x=tarfile.TarInfo(name);x.size=len(data);x.mode=mode;x.uid=x.gid=0;x.mtime=0;t.addfile(x,io.BytesIO(data))
 return gzip.compress(b.getvalue(),mtime=0)
payload=sorted(x for x in (P/'payload').rglob('*') if x.is_file())
size=sum(x.stat().st_size for x in payload)
control=(P/'control').read_text()+f'Installed-Size: {(size+1023)//1024}\n'
parts=[('debian-binary',b'2.0\n'),('control.tar.gz',tar([('./control',control.encode(),0o644)])),('data.tar.gz',tar([('./'+str(f.relative_to(P/'payload')),f.read_bytes(),0o755 if f.suffix=='.dylib' or f.name=='SystemBoxPrefs' else 0o644) for f in payload]))]
out=bytearray(b'!<arch>\n')
for name,data in parts:
 out+=f'{name+"/":<16}{0:<12}{0:<6}{0:<6}{"100644":<8}{len(data):<10}`\n'.encode()+data
 if len(data)%2:out+=b'\n'
d=P/'dist';d.mkdir(exist_ok=True);f=d/'com.ning.sbxclockstandalone_1.0.0_iphoneos-arm64e.deb';f.write_bytes(out)
(d/'SHA256SUMS').write_text(hashlib.sha256(out).hexdigest()+'  '+f.name+'\n')
print(f, len(out));print((d/'SHA256SUMS').read_text())
