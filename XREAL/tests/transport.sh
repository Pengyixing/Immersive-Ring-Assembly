#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
j="/Applications/Unity/Hub/Editor/6000.0.85f2/PlaybackEngines/AndroidPlayer/OpenJDK/bin"
src="$root/UnityProject/Assets/Plugins/Android/BeamDecoder.androidlib/src/main/java/com/tsjy/beamviewer"
work=$(mktemp -d)
cd "$work"
trap 'rm -f "$work/temp.p12"' EXIT
echo "Test workspace $work"
"$j/javac" --release 8 -d . "$src/SharedSocket.java" "$root/tests/PeerTest.java"
xcrun swiftc "$1" "$root/tests/SendTest.swift" -o sender
secret=$(openssl rand -hex 16)
"$j/keytool" -genkeypair -alias beam -keyalg EC -groupname secp256r1 -sigalg SHA256withECDSA -dname 'CN=Loopback' -validity 1 -keystore temp.p12 -storepass "$secret" -storetype PKCS12
python3 "$root/tests/fixtures.py" .
"$j/java" -cp . com.tsjy.beamviewer.PeerTest temp.p12 "$secret" &
server=$!
trap 'kill "$server" 2>/dev/null || true; rm -f "$work/temp.p12"' EXIT
for i in {1..100}; do [[ -f pair ]] && break; sleep .1; done
./sender
wait "$server"
trap 'rm -f "$work/temp.p12"' EXIT
u="/Applications/Unity/Hub/Editor/6000.0.85f2/Unity.app/Contents"
managed="$u/Managed/UnityEngine"
"$u/MonoBleedingEdge/bin/mcs" -out:DecodeTest.exe -r:"$managed/UnityEngine.CoreModule.dll" \
    -r:"$u/MonoBleedingEdge/lib/mono/4.5/Facades/netstandard.dll" \
    -r:"$managed/UnityEngine.JSONSerializeModule.dll" \
    "$root/UnityProject/Assets/BeamViewer/Runtime/TsjyVideoProtocol.cs" "$root/tests/DecodeTest.cs"
MONO_PATH="$managed" "$u/MonoBleedingEdge/bin/mono" DecodeTest.exe
ffmpeg -v error -i original.h264 -f hash -hash sha256 original.hash
ffmpeg -v error -i received.h264 -f hash -hash sha256 received.hash
cmp original.hash received.hash
echo 'Decoded 1280x640 test frame matches original'
cat received.hash
