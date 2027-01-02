#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -O App/ListeningCore.swift Checks/Listening/main.swift -o "$work/check"
"$work/check"
swiftc -swift-version 5 -O App/Rewind.swift Checks/Rewind/Check.swift -o "$work/rewind"
"$work/rewind"
swiftc -swift-version 5 -O App/SongLength.swift App/ListeningExtras.swift Checks/Lengths/main.swift -o "$work/lengths"
"$work/lengths"
swiftc -swift-version 5 -O App/ListeningExtras.swift Checks/Extras/main.swift -o "$work/extras"
"$work/extras"
