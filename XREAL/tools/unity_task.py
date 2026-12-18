#!/usr/bin/env python3
"""Run real Unity builds/tests; never reports success without the expected artifact."""
import argparse
import json
import os
import hashlib
import shutil
from pathlib import Path
import subprocess
import sys
from restore_samples import restore

ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / "UnityProject"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("task", choices=["scene", "test", "build"])
    version = json.loads((ROOT / "editor-target.json").read_text())["version"]
    default_editor = f"/Applications/Unity/Hub/Editor/{version}/Unity.app/Contents/MacOS/Unity"
    parser.add_argument("--unity", type=Path, default=Path(os.environ.get("BEAM_UNITY_EDITOR", default_editor)))
    args = parser.parse_args()
    if not args.unity.is_file():
        print("未找到 Unity Editor。请先安装编辑器及 Android Build Support，再用 --unity 指定实际路径。", file=sys.stderr)
        return 2
    if args.task == "build":
        native = subprocess.run([sys.executable, str(ROOT / "tools/build_native.py")], cwd=ROOT)
        if native.returncode:
            return native.returncode
    artifacts = ROOT / "artifacts"
    artifacts.mkdir(exist_ok=True)
    restore(PROJECT, args.unity, artifacts / 'packages.log')
    working_project = PROJECT
    if args.task in ("test", "build") and not str(PROJECT).isascii():
        # Android/IL2CPP explicitly rejects non-ASCII project paths. Keep the user's source in place.
        identity = hashlib.sha256(str(ROOT).encode()).hexdigest()[:12]
        staging = Path("/private/tmp") / ("tsjy-beam-build-" + identity)
        marker = staging / ".source-project"
        staging.mkdir(exist_ok=True)
        if marker.exists() and marker.read_text() != str(PROJECT):
            raise SystemExit("临时构建目录归属不匹配，未覆盖。")
        marker.write_text(str(PROJECT))
        working_project = staging / "UnityProject"
        working_project.mkdir(exist_ok=True)
        for folder in ["Assets", "Packages", "ProjectSettings"]:
            target = working_project / folder
            target.mkdir(exist_ok=True)
            subprocess.run(["/usr/bin/rsync", "-a", "--delete", str(PROJECT / folder) + "/", str(target) + "/"], check=True)
        sdk = PROJECT / "com.xreal.xr.tar.gz"
        copied = working_project / sdk.name
        if not copied.exists() or copied.stat().st_size != sdk.stat().st_size:
            shutil.copy2(sdk, copied)
        print("使用独立英文路径构建，原工程路径保留。", flush=True)
    command = [str(args.unity), "-batchmode", "-accept-apiupdate", "-projectPath", str(working_project), "-logFile", str(artifacts / (args.task + ".log"))]
    if args.task == "test":
        output = artifacts / "editmode-results.xml"
        output.unlink(missing_ok=True)
        command += ["-buildTarget", "Android", "-runTests", "-testPlatform", "EditMode", "-assemblyNames", "BeamViewer.EditorTests", "-testResults", str(output)]
    else:
        command += ["-quit", "-buildTarget", "Android", "-executeMethod", "ViewerBuild.CreateScene" if args.task == "scene" else "ViewerBuild.BuildAndroid"]
        output = working_project / ("Assets/BeamViewer/Scenes/BeamPanorama.unity" if args.task == "scene" else "Builds/BeamSharedView-0.3.3.apk")
        if args.task == "build":
            output.unlink(missing_ok=True)
    env = os.environ.copy()
    if args.task == "test":
        env["BEAM_TEST_CAPTURES"] = str(artifacts / "views")
    result = subprocess.run(command, cwd=working_project, env=env)
    if result.returncode or not output.is_file():
        log = artifacts / (args.task + ".log")
        if log.is_file() and "No valid Unity Editor license" in log.read_text(errors="replace"):
            print("Unity 未找到有效许可证。请打开 Unity Hub，在 Licenses 中确认授权后，再运行「验证并打包」。",file=sys.stderr)
        else:
            print(f"Unity 未完成任务，请查看 {log}",file=sys.stderr)
        return result.returncode or 3
    if args.task == "test":
        import xml.etree.ElementTree as ET
        report = ET.parse(output).getroot()
        if report.get("result") != "Passed" or int(report.get("total", "0")) <= 0:
            print("测试没有全部通过。", file=sys.stderr)
            return 4
    if args.task == "build" and working_project != PROJECT:
        published = PROJECT / "Builds" / output.name
        published.parent.mkdir(exist_ok=True)
        shutil.copy2(output, published)
        output = published
    print("已完成：", output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
