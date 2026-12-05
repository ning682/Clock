from pathlib import Path
import subprocess,plistlib,hashlib,sys,json,os,ast,argparse,tempfile
parser=argparse.ArgumentParser(description='Clock source, resource and packaging checks')
parser.add_argument('--static-only',action='store_true',help='Run source/resource/packaging checks without invoking the compiler; not a syntax pass')
args=parser.parse_args()
P=Path(__file__).resolve().parents[1]
for f in P.glob('prefs/*.plist'):plistlib.loads(f.read_bytes())
assert not list(P.rglob('*.dylib')),'Precompiled dylibs must not be build inputs'
assert hashlib.sha256((P/'resources/Clock-SFAdaptiveSoftNumeric.ttf').read_bytes()).hexdigest()=='337e5736f88aa5360fcb8f509f38349f3b6483e12e7ba3e9f18436c085a026ef'
metal=(P/'backboard/FTClockShader.metal').read_bytes();assert hashlib.sha256(metal).hexdigest()=='e0350dd53be11abf5541cba93b048094ee422240e13c8a401b96c3b8eaf41f99'
# Embedded shader must equal the human-readable Metal source.
raw=(P/'backboard/FTClockShader.inc').read_text()
assert raw.startswith('R"FTMETAL(') and raw.rstrip().endswith(')FTMETAL"')
text=raw[len('R"FTMETAL('):raw.rindex(')FTMETAL"')]
assert text.encode()==metal
for f in P.glob('tools/*.py'):ast.parse(f.read_text())
# Guard the agreed public name and every live preference / notification channel.
control=dict(line.split(': ',1) for line in (P/'control').read_text().splitlines() if ': ' in line)
assert control['Package']=='com.ning.clock' and control['Name']=='Clock'
assert control['Author']==control['Maintainer']=='Ning'
assert not any(control.get(x) for x in ['Conflicts','Replaces','Breaks'])
# Keep build inputs confined to the Clock project directories.
for folder in ['src','backboard','prefs','resources']:
 assert (P/folder).is_dir(),folder
 assert not any(f.is_symlink() for f in (P/folder).iterdir()),folder
entry=plistlib.loads((P/'resources/ClockPrefs.plist').read_bytes())['entry']
assert entry['label']=='Clock' and entry['bundle']=='ClockPrefs' and entry['detail']=='ClockListController' and entry['isController']
info=plistlib.loads((P/'prefs/Info.plist').read_bytes())
assert info['CFBundleExecutable']=='ClockPrefs' and info['CFBundleIdentifier']=='com.ning.clock.preferences'
assert info['NSPrincipalClass']=='ClockListController' and info['CFBundleVersion']==info['CFBundleShortVersionString']==control['Version']
specs=plistlib.loads((P/'prefs/Clock.plist').read_bytes())['items']
assert all(x.get('defaults','com.ning.clock')=='com.ning.clock' for x in specs)
assert all(x.get('cellClass','') in ['','ClockSliderCell','FTClockGradientCell','FTClockSolidColorCell'] for x in specs)
for file in ['src/FTRuntime.mm','backboard/FTClockRegister.mm','backboard/FTClockRender.h','prefs/FTClockColorPreferences.inc']:
 assert 'com.ning.clock/ReloadPrefs' in (P/file).read_text(),file
state=(P/'src/FTClockState.mm').read_text()
integration=(P/'src/FTClockIntegration.mm').read_text()
assert 'lgInvalidateFilterContents' not in state and 'removeAllAnimations' not in state
assert 'CGPathEqualToPath' in state and 'FTClockPublishMask' in state
assert 'CGPathGetPathBoundingBox(transformed)' in state
assert '@finally' in state and '- (void)restoreSource' in state
bind=state.split('if (label!=self.sourceLabel) {',1)[1].split('if (!label) return;',1)[0]
assert '[self restoreSource]' in bind and '[self restore]' not in bind
motion=state.split('- (void)updatePullBlur {',1)[1].split('- (void)applyReason:',1)[0]
assert 'self.pullBlurView.hidden=YES' in motion and 'maskView=nil' not in motion
for selector in ['collapseButton','clearButton','_layoutCollapseButton','_layoutClearButton','_handleCollapseActionTriggered:']:
 assert selector in integration,selector
assert 'visibleCells' in integration and 'DiscoverNotificationViews' in integration
assert 'FTClockObstacleIsControl(view)' in state
core=(P/'src/FTClockCoreGlyph.mm').read_text()
effects=(P/'src/FTClockGlyphEffects.mm').read_text()
assert 'FTClockFit::place' in core and 'FTClockCoreGlyphPlacement' in core
render_font=core.split('UIFont *FTClockCoreRenderFont',1)[1].split('CGPathRef FTClockCoreCreateGlyphPath',1)[0]
assert 'fontAtPointSize:pointSize heightAxis:height' in render_font
assert 'if (available < natural)' in render_font
assert 'fontAtPointSize:pointSize heightAxis:minimum' in render_font
assert 'height = fma(height - minimum, ratio, minimum)' in render_font
assert 'nearest,&fittedHeight,NULL,&naturalHeight,NULL' in state
assert 'referenceHeight:naturalHeight-FTClockFit::verticalInsets' in state
identity=state.split('NSString *identity=font ?',1)[1].split(' : nil;',1)[0]
assert 'contentIdentity stringByAppendingFormat:@"|%.17g",fittedHeight' in identity
assert 'self.glyphContentIdentity=contentIdentity' in state
assert control['Version']=='1.0.16'
assert 'FTInstallClockEditor();' in (P/'src/FTClock.mm').read_text()
assert 'FTClockEditorStateForHost' in integration and 'FTClockEditorContainsView' in integration
assert 'FTClockWithEditorPreferences' in state and 'renderedGlyphBounds' in state
assert (P/'src/FTClockEditor.h').is_file() and (P/'src/FTClockEditor.mm').is_file()
assert (P/'src/FTClockEditorMath.h').is_file() and (P/'src/FTClockEditorPreferences.mm').is_file()
assert (P/'src/FTClockPrefSync.h').is_file() and (P/'tools/test_pref_sync.cpp').is_file()
runtime_src=(P/'src/FTRuntime.mm').read_text()
assert 'com.ning.clock.state.flags' in runtime_src and 'com.ning.clock/MirrorUpdated' in runtime_src
assert 'com.ning.clock.editor.commit' in runtime_src and 'com.ning.clock/EditorCommit' in runtime_src
editor_prefs_src=(P/'src/FTClockEditorPreferences.mm').read_text()
assert 'com.ning.clock.editor.commit' in editor_prefs_src and 'com.ning.clock/EditorCommit' in editor_prefs_src
editor_src=(P/'src/FTClockEditor.mm').read_text()
assert 'C18ResizeHandle' in editor_src and 'ControlCenter18.dylib' in editor_src
assert 'FTClockCC18ResizeHandle' in editor_src and 'FTEProcessEligible' in editor_src
assert 'FTStoredGeometryPreferences' in editor_src and 'FTEnsurePreferenceMirrorObserver' in editor_src
assert 'folderLight' in editor_src and 'SBIconCloseBox' in editor_src
assert 'queue:NSOperationQueue.mainQueue' not in editor_src
assert '@@:@@Qd@?' in editor_src and '@@:@@Qdd' not in editor_src
assert 'FTEHandleCornerRadius' in editor_src and 'FTClockBackdropFilterDidAttachNotification' in editor_src
assert 'FTClockSaveEditorDimensions' in editor_src and 'FTClockEditorMath' in editor_src
assert 'prepareGlyphPath:' in effects and 'commitGlyphPath:' in effects
assert 'CAShapeLayer' not in effects and 'strokeColor' not in effects
assert 'CGContextFillPath(ctx)' in effects
assert 'FTClockRasterizeGlyph(live,_scale,_dark,120000)' in effects
assert 'CGPathEqualToPath(live,_activePath)' in effects
assert 'identity:self.glyphContentIdentity' in state
assert '[self.glyphEffects commitGlyphPath:path transform:placement containerBounds:frame referenceHeight:referenceHeight]' in state
assert 'revision!=strong->_revision' in effects and 'generation!=strong->_generation' in effects
assert 'effectsIdentity' in state and 'nearest' not in identity
font_call=state.split('UIFont *font=FTClockCoreRenderFont(',1)[1].split(');',1)[0]
assert 'nearest,&fittedHeight' in font_call and 'DBL_MAX' not in font_call
assert 'setGlyphPath:' not in effects
assert 'FTClockCoreGlyphPlacement' in (P/'src/FTClockCore.h').read_text()
assert 'FTClockFit::place' in (P/'tools/test_glyph_raster.cpp').read_text()
assert 'strong->_readyRevision=revision' in effects
worker=effects.split('dispatch_async(dispatch_get_main_queue()',1)[1].split('- (void)reset',1)[0]
assert 'strong->_readyImages=result' in worker and 'layer.contents' not in worker
assert 'maskPlacement.tx-=frame.origin.x' in state and 'maskPlacement.ty-=frame.origin.y' in state
subprocess.run([sys.executable,str(P/'tools/test_packaging.py')],check=True)
subprocess.run([sys.executable,str(P/'tools/test_font_height.py')],check=True)
subprocess.run([sys.executable,str(P/'tools/test_glyph_motion.py')],check=True)
if args.static_only:
 print('PASS: static source, font/Metal hashes, namespace, settings and native packaging regression; compiler NOT run',flush=True)
 sys.exit(0)
# Exercise the production rasterizer and editor math as temporary native C++ test programs.
with tempfile.TemporaryDirectory(prefix='clock-glyph-test-') as td:
 exe=Path(td)/'glyph-test'
 subprocess.run(['clang++','-std=c++17','-O2','-Wall','-Wextra','-Werror',str(P/'tools/test_glyph_raster.cpp'),'-o',str(exe)],check=True)
 subprocess.run([str(exe)],check=True)
 editor_exe=Path(td)/'editor-math-test'
 subprocess.run(['clang++','-std=c++17','-O2','-Wall','-Wextra','-Werror',str(P/'tools/test_editor_math.cpp'),'-o',str(editor_exe)],check=True)
 subprocess.run([str(editor_exe)],check=True)
 sync_exe=Path(td)/'pref-sync-test'
 subprocess.run(['clang++','-std=c++17','-O2','-Wall','-Wextra','-Werror',str(P/'tools/test_pref_sync.cpp'),'-o',str(sync_exe)],check=True)
 subprocess.run([str(sync_exe)],check=True)
sdk=os.environ.get('SDKROOT')
if not sdk:
 sdk=subprocess.check_output(['xcrun','--sdk','iphoneos','--show-sdk-path'],text=True).strip() if sys.platform=='darwin' else '/opt/theos/sdks/iPhoneOS16.5.sdk'
files=sorted(P.glob('src/*.mm'))+sorted(P.glob('backboard/*.mm'))+[P/'prefs/ClockPrefs.mm']
for arch in ['arm64','arm64e']:
 for f in files:
  cmd=(['xcrun','--sdk','iphoneos'] if sys.platform=='darwin' else [])+['clang++','-target',arch+'-apple-ios15.0','-isysroot',sdk,'-std=c++17','-fobjc-arc','-fblocks','-fsyntax-only','-Werror','-Wno-deprecated-declarations',str(f)]
  # Stream diagnostics to the caller's log; unbounded PIPE reads can exhaust
  # the iSH guest even when the compiler itself completed successfully.
  r=subprocess.run(cmd,stderr=subprocess.STDOUT)
  print(arch,f.relative_to(P),r.returncode,flush=True)
  if r.returncode:sys.exit(r.returncode)
print('PASS: source-only, font and Metal hashes, namespace, settings classes, both architecture syntax')
