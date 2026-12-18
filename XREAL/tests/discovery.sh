#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
src="${1:?pass the directory containing BeamDiscovery.swift}"
work=$(mktemp -d)
trap 'rm -f "$work/browser"; rmdir "$work"' EXIT
xcrun swiftc "$src/BeamTransport.swift" "$src/BeamDiscovery.swift" "$root/tests/DiscoveryTest.swift" -o "$work/browser"
"$work/browser"
