#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
python3 scripts/preflight.py
xcodegen generate
xcodebuild -project NasdaqDCA.xcodeproj -scheme NasdaqDCA \
  -configuration Release -sdk iphoneos \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
APP=$(find build -name "NasdaqDCA.app" -path "*Release-iphoneos*" | head -1)
test -n "$APP"
# 打包前核 bundle：可执行文件 / Info.plist / Assets.car / limits.json
for f in NasdaqDCA Info.plist Assets.car limits.json; do
  test -e "$APP/$f" || { echo "缺 $f"; exit 1; }
done
rm -rf Payload NasdaqDCA-unsigned.ipa
mkdir Payload && cp -R "$APP" Payload/
codesign --force --sign - Payload/NasdaqDCA.app || true
zip -qry NasdaqDCA-unsigned.ipa Payload
rm -rf Payload
echo "OK NasdaqDCA-unsigned.ipa"
