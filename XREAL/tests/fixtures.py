"""Build a LAN test from a real visionOS simulator pose and an encoded test image."""
from pathlib import Path
import re,base64,struct,json,subprocess,sys

out=Path(sys.argv[1])
out.mkdir(parents=True,exist_ok=True)
sample=(Path(__file__).resolve().parents[1]/"UnityProject/Assets/BeamViewer/Tests/Editor/Fixtures/beam-target.json").read_bytes()
assert json.loads(sample)["mode"]=="model"
(out/"sample1").write_bytes(sample)
video=subprocess.check_output(["ffmpeg","-v","error","-f","lavfi","-i","testsrc2=size=1280x640:rate=20",
 "-frames:v","1","-c:v","libx264","-pix_fmt","yuv420p","-f","h264","pipe:1"])
units=[u for u in re.split(b"\x00\x00(?:\x00)?\x01",video) if u]
params=[u for u in units if (u[0]&31) in (7,8)]
assert len(params)==2 and any((u[0]&31)==5 for u in units)
config=dict(codec="h264",width=1280,height=640,nalUnitHeaderLength=4,bitrate=8000000,targetFPS=20,
            parameterSets=[base64.b64encode(u).decode() for u in params],streamName="Beam")
(out/"sample2").write_text(json.dumps(config))
header=dict(type="videoFrame",codec="h264",sequence=18,timestamp=12.5,width=1280,height=640,isKeyframe=True)
avcc=b"".join(struct.pack(">I",len(u))+u for u in units if u not in params)
(out/"sample3").write_bytes(json.dumps(header).encode()+b"\n"+avcc)
(out/"headers").write_bytes(b"".join(b"\x00\x00\x00\x01"+u for u in params))
(out/"original.h264").write_bytes(video)
print("visionOS model snapshot + 1280x640 H.264 IDR, with SPS/PPS and AVCC payload")
