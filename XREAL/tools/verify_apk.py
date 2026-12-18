#!/usr/bin/env python3
"""Validate the final Android package against this project's live inputs. Does not install it."""
from pathlib import Path
import hashlib, json, os, re, subprocess, sys, zipfile

ROOT = Path(__file__).resolve().parents[1]
project = ROOT / 'UnityProject'
version = json.loads((ROOT/'editor-target.json').read_text())['version']
player = Path('/Applications/Unity/Hub/Editor')/version/'PlaybackEngines/AndroidPlayer'
os.environ['JAVA_HOME'] = str(player/'OpenJDK')
tools = player/'SDK/build-tools/36.0.0'
apk = Path(sys.argv[1]).resolve() if len(sys.argv)>1 else ROOT/'交付/BeamSharedView-0.3.3.apk'
def run(name,*args):
    return subprocess.check_output([str(tools/name), *args],text=True)
def require(test,reason):
    if not test:
        raise SystemExit('FAILED   '+reason)
summary=[]
def check(label):
    summary.append(label)
    print(label)
require(apk.is_file(),'APK not found')
signature=run('apksigner','verify','--verbose',apk)
require('Verified using v2 scheme (APK Signature Scheme v2): true' in signature or
        'Verified using v3 scheme (APK Signature Scheme v3): true' in signature,'APK signature')
run('zipalign','-c','4',apk)
check('APK signature and ZIP entry alignment verified')
summary.extend(line for line in signature.splitlines() if line.startswith('Verified using') and line.endswith('true'))
badging=run('aapt','dump','badging',apk)
manifest=run('aapt','dump','xmltree',apk,'AndroidManifest.xml')
identity='com.tsjy.beamshared'
for part in ("package: name='com.tsjy.beamshared' versionCode='9' versionName='0.3.3'",
             "sdkVersion:'29'", "native-code: 'arm64-v8a'",
             "launchable-activity: name='ai.nreal.activitylife.NRXRActivity'",
             "uses-permission: name='android.permission.ACCESS_NETWORK_STATE'",
             "uses-permission: name='android.permission.INTERNET'"):
    require(part in badging,part)
require('application-debuggable' not in badging,'debuggable')
providers=re.findall(r'android:authorities\([^)]*\)="([^"]+)"',manifest)
require(providers and all(p.startswith(identity+'.') for p in providers),'Android provider namespace')
check('Independent package and provider IDs, XREAL launcher, Wi-Fi permissions and ARM64 target verified')
summary.extend(line for line in badging.splitlines() if line.startswith(
 ('package:', 'sdkVersion:', 'targetSdkVersion:', 'application-label:', 'native-code:', 'launchable-activity:')))
summary.extend(providers)
with zipfile.ZipFile(apk) as z:
    require(z.testzip() is None,'ZIP entry checksum')
    names=z.namelist()
    require(len(names)==len(set(names)),'duplicate ZIP entry')
    dex=[z.read(name) for name in names if re.fullmatch(r'classes\d*\.dex',name)]
    for cls in ['BeamIdentity','BeamAnnouncement','SharedSocket','DecoderBridge','DecoderPacketQueue']:
        code=('Lcom/tsjy/beamviewer/'+cls+';').encode()
        require(any(code in data for data in dex),cls)
    for item in (b'_tsjy-beam._tcp', b'tsjy-beam-discovery-v1:', b'android/net/nsd/NsdManager'):
        require(any(item in data for data in dex),item)
    check('All APK entries readable, five receiver, discovery and decoder classes present')
    for lib in ['unity','il2cpp','XREALXRPlugin','nr_loader','beamdecoder']:
        item='lib/arm64-v8a/lib'+lib+'.so'
        with z.open(item) as f: header=f.read(20)
        require(header[:5]==b'\x7fELF\x02' and header[18:]==b'\xb7\x00',item)
    bridge=z.read('lib/arm64-v8a/libbeamdecoder.so')
    for api in ['GetBeamRenderEventFunc','GetBeamTextureId','GetBeamDecoderError',
                'Java_com_tsjy_beamviewer_DecoderBridge_nativeRegister']:
        require(api.encode()+b'\0' in bridge,api)
    check('64-bit ARM Unity, IL2CPP, XREAL loader, XR plugin, video decoder and JNI symbols present')
    metadata=z.read('assets/bin/Data/Managed/Metadata/global-metadata.dat')
    for key in ('BeamPhoneControls','BeamField','ToggleBoundary','SetViewWidth','SharedPose','SitePart','SharedSite','PanoramaViewer','AndroidPanoramaDecoder',
                'com.tsjy.beamviewer.BeamIdentity','advertised','deviceId','needsRestart','nextPacket'):
        require(key.encode() in metadata,key+' stripped')
    check('IL2CPP metadata contains viewer, controls, pose, mesh loader and decoder references')
    scene=z.read('assets/bin/Data/level0')
    require(b'XREAL viewing rig' in scene and b'Beam panorama viewer' in scene,'startup scene')
    require(b'BeamViewer/MonoPanorama' in z.read('assets/bin/Data/globalgamemanagers'),'skybox')
    check('Startup scene contains XREAL rig and viewer, panorama shader is included')
    resources=project/'Assets/Resources/BeamShared'
    for asset in [resources/'SiteMesh.bytes',resources/'Target.shader',resources/'Site.shader',resources/'Boundary.shader',*sorted(resources.glob('*.jpg'))]:
        guid=re.search(r'guid: (\w+)',Path(str(asset)+'.meta').read_text())[1]
        member='assets/bin/Data/'+guid
        require(member in names,'missing '+asset.name)
        if asset.name=='SiteMesh.bytes':
            raw=asset.read_bytes()
            require(raw in z.read(member),'mesh does not match the source cache')
            summary.append('SiteMesh.bytes SHA-256 '+hashlib.sha256(raw).hexdigest())
    check('Exact site cache, %d textures and site, target, boundary shaders present'%len(list(resources.glob('*.jpg'))))
check('APK size %d bytes'%apk.stat().st_size)
with apk.open('rb') as f:
    h=hashlib.sha256()
    for block in iter(lambda:f.read(1024*1024),b''):h.update(block)
check('APK SHA-256 '+h.hexdigest())
(ROOT/'验证').mkdir(exist_ok=True)
(ROOT/'验证/Android-APK.txt').write_text('\n'.join(summary)+'\n')
