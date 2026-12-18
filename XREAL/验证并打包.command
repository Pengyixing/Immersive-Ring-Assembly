#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/local/bin:/Library/Frameworks/Python.framework/Versions/3.11/bin:$PATH"
export JAVA_HOME="/Applications/Unity/Hub/Editor/6000.0.85f2/PlaybackEngines/AndroidPlayer/OpenJDK"
tools="$(dirname "$JAVA_HOME")/SDK/build-tools/36.0.0"
apk="UnityProject/Builds/BeamSharedView-0.3.3.apk"
echo "拼装同看 0.3.3  ·  只在本机测试和打包，不安装到设备"
mkdir -p 交付 验证
python3 tools/prepare_sdk.py
python3 tools/build_native.py
python3 tools/unity_task.py test
python3 tools/unity_task.py build
"$tools/apksigner" verify --verbose "$apk"
"$tools/aapt" dump badging "$apk" > artifacts/beam-apk-info.txt
grep -F "package: name='com.tsjy.beamshared'" artifacts/beam-apk-info.txt
grep -F "native-code: 'arm64-v8a'" artifacts/beam-apk-info.txt
unzip -tq "$apk"
python3 tools/verify_apk.py "$apk"
cp "$apk" 交付/
cp artifacts/editmode-results.xml 验证/Unity-EditMode.xml
mkdir -p 验证/Unity画面
cp artifacts/views/{left,turn,align,right,ring}.png 验证/Unity画面/
cp artifacts/views/{field-native,field-wide,field-overview}.png 验证/Unity画面/
shasum -a 256 "交付/$(basename "$apk")" | tee 验证/Beam-APK.sha256
echo "已生成   $PWD/交付/$(basename "$apk")"
