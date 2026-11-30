#!/bin/zsh
# 検索結果用の動画（3:2・文字なし・10秒ループ）を書き出す。  ./render.sh [--stills]
set -e
cd "$(dirname "$0")"
ASSETS=../../Kodo/Assets.xcassets
BIN=$(mktemp -d)/kodo_video
swiftc -O kodo_video.swift -o "$BIN"
if [[ "$1" == "--stills" ]]; then "$BIN" "$ASSETS" x 1920 1280 --stills output/stills; exit; fi
"$BIN" "$ASSETS" output/search_3840x2560.mp4 3840 2560   # HEVC
"$BIN" "$ASSETS" output/search_1920x1280.mp4 1920 1280   # H.264
