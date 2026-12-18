#!/usr/bin/env python3
"""Build the actual Android ARM64 decoder and independently compile the Java bridge."""
import argparse
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--android-player", type=Path)
    args = p.parse_args()
    version = json.loads((ROOT / "editor-target.json").read_text())["version"]
    version_dir = Path("/Applications/Unity/Hub/Editor") / version
    candidates = [version_dir / "PlaybackEngines/AndroidPlayer", version_dir / "Unity.app/Contents/PlaybackEngines/AndroidPlayer"]
    player = args.android_player or next((x for x in candidates if (x / "NDK").is_dir()), None)
    if not player: raise SystemExit("Android 构建组件尚未安装。")
    llvm = player / "NDK/toolchains/llvm/prebuilt/darwin-x86_64"
    output = ROOT / "UnityProject/Assets/Plugins/Android/arm64-v8a/libbeamdecoder.so"
    output.parent.mkdir(parents=True, exist_ok=True)
    command = [str(llvm / "bin/clang++"), "--target=aarch64-linux-android29", "--sysroot=" + str(llvm / "sysroot"),
        "-shared", "-fPIC", "-std=c++17", "-static-libstdc++", "-fvisibility=hidden", "-O2",
        "-Wall", "-Wextra", "-Werror", "-Wl,-z,max-page-size=16384", "-Wl,-z,common-page-size=16384",
        str(ROOT / "native/beamdecoder.cpp"), "-lGLESv3", "-llog", "-o", str(output)]
    subprocess.run(command, check=True)
    artifact = ROOT / "artifacts/java-classes"
    artifact.mkdir(parents=True, exist_ok=True)
    source = ROOT / "UnityProject/Assets/Plugins/Android/BeamDecoder.androidlib/src/main/java/com/tsjy/beamviewer/DecoderBridge.java"
    subprocess.run([str(player / "OpenJDK/bin/javac"), "--release", "8",
        "-classpath", str(player / "SDK/platforms/android-34/android.jar"), "-d", str(artifact),
        *map(str, sorted(source.parent.glob("*.java")))], check=True)
    subprocess.run([str(llvm / "bin/llvm-readelf"), "-d", str(output)], check=True, stdout=(ROOT / "artifacts/native-dependencies.txt").open("w"))
    print("已编译 Android ARM64 动态库和 Java 桥接代码；运行与图形效果仍需真机验证。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
