#!/bin/zsh
# 試作: 線画の人たちが歩く版（3:2・文字なし・10秒ループ）。  ./render_walk.sh [--stills]
set -e
cd "$(dirname "$0")"
ASSETS=../../Kodo/Assets.xcassets
BIN=$(mktemp -d)/kodo_walk
swiftc -O kodo_walk.swift -o "$BIN"
mkdir -p output/walk
if [[ "$1" == "--stills" ]]; then "$BIN" "$ASSETS" x 1920 1280 --stills output/walk/stills; exit; fi
"$BIN" "$ASSETS" output/walk/walk_3840x2560.mp4 3840 2560   # HEVC
"$BIN" "$ASSETS" output/walk/walk_1920x1280.mp4 1920 1280   # H.264
