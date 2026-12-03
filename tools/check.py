from pathlib import Path
import subprocess,plistlib,hashlib,sys,json,os,ast
P=Path(__file__).resolve().parents[1]
for f in P.glob('prefs/*.plist'):plistlib.loads(f.read_bytes())
assert not list(P.rglob('*.dylib')),'Original precompiled dylibs must not be build inputs'
assert hashlib.sha256((P/'resources/FTClockOriginal-SFAdaptiveSoftNumeric.ttf').read_bytes()).hexdigest()=='337e5736f88aa5360fcb8f509f38349f3b6483e12e7ba3e9f18436c085a026ef'
metal=(P/'backboard/FTClockGlassOriginal.metal').read_bytes();assert hashlib.sha256(metal).hexdigest()=='e0350dd53be11abf5541cba93b048094ee422240e13c8a401b96c3b8eaf41f99'
# Embedded shader must equal the human-readable Metal source.
raw=(P/'backboard/FTClockGlassSource.inc').read_text()
assert raw.startswith('R"FTMETAL(') and raw.rstrip().endswith(')FTMETAL"')
text=raw[len('R"FTMETAL('):raw.rindex(')FTMETAL"')]
assert text.encode()==metal
for f in P.glob('tools/*.py'):ast.parse(f.read_text())
for f in list(P.glob('src/*'))+list(P.glob('backboard/*.mm')):
 assert 'com.ning.feature' not in f.read_text(),f
specs=plistlib.loads((P/'prefs/Clock.plist').read_bytes())['items']
assert all(x.get('cellClass','') in ['','SBXClockSliderCell','FTClockGradientCell','FTClockSolidColorCell'] for x in specs)
sdk=os.environ.get('SDKROOT')
if not sdk:
 sdk=subprocess.check_output(['xcrun','--sdk','iphoneos','--show-sdk-path'],text=True).strip() if sys.platform=='darwin' else '/opt/theos/sdks/iPhoneOS16.5.sdk'
files=sorted(P.glob('src/*.mm'))+sorted(P.glob('backboard/*.mm'))+[P/'prefs/SBXClockPrefs.mm']
for arch in ['arm64','arm64e']:
 for f in files:
  cmd=(['xcrun','--sdk','iphoneos'] if sys.platform=='darwin' else [])+['clang++','-target',arch+'-apple-ios15.0','-isysroot',sdk,'-std=c++17','-fobjc-arc','-fblocks','-fsyntax-only','-Werror','-Wno-deprecated-declarations',str(f)]
  r=subprocess.run(cmd,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)
  print(arch,f.relative_to(P),r.returncode,flush=True)
  if r.stdout:print(r.stdout,flush=True)
  if r.returncode:sys.exit(r.returncode)
print('PASS: source-only, font and Metal hashes, namespace, settings classes, both architecture syntax')
