#!/bin/zsh
# Builds dist/Hornero.app from the command line (Swift 6 Command Line Tools, no Xcode).
#
#   ./build.sh            build (incremental) and package
#   ./build.sh --clean    wipe .build and dist first
#   ./build.sh --test     also run the unit tests
#
# Needs vendor/whisper.xcframework and the model in models/ (./setup.sh fetches both).
# Signed ad hoc with a fixed identifier (local.hornero.dictation, or the one in personal/bundle-id),
# so a rebuilt app keeps its permissions. Nothing is installed: the app stays in dist/ until you move it.
#
# Optional, never in the repository: a personal/ folder with bundle-id, seed-vocabulary.txt (the first
# word list) and name-context.txt (the name checker's sentence), and names/helper.py (the name checker).
set -euo pipefail
cd "${0:A:h}"

ID="$(cat personal/bundle-id 2>/dev/null || echo local.hornero.dictation)"
APP="dist/Hornero.app"
MODEL="models/ggml-large-v3-turbo-q5_0.bin"
MODEL_SHA="394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
DEV="/Library/Developer/CommandLineTools/Library/Developer"

if [[ "${1:-}" == "--clean" || "${2:-}" == "--clean" ]]; then
  echo "• clean"
  rm -rf .build dist/Hornero.app dist/Hornero.iconset
fi

[[ -f "$MODEL" ]] || { echo "missing $MODEL (run ./setup.sh)"; exit 1; }
[[ -d vendor/whisper.xcframework ]] || { echo "missing vendor/whisper.xcframework (run ./setup.sh)"; exit 1; }
if [[ "$(shasum -a 256 "$MODEL" | cut -d' ' -f1)" != "$MODEL_SHA" ]]; then
  echo "model checksum mismatch: $MODEL"; exit 1
fi

echo "• compile (release)"
swift build -c release --arch arm64 2>&1 | grep -E "error|warning: |Compiling|Build complete" | grep -v "^warning: unhandled" || true
BIN=".build/arm64-apple-macosx/release/Hornero"
[[ -x "$BIN" ]] || { echo "build failed"; exit 1; }
# the everyday-word list comes from Whisper's own vocabulary (see README)
if [[ ! -s Resources/everyday-words.txt ]]; then "$BIN" --everyday Resources/everyday-words.txt >/dev/null; fi

if [[ "${1:-}" == "--test" || "${2:-}" == "--test" ]]; then
  echo "• unit tests"
  swift test -Xswiftc -F$DEV/Frameworks -Xlinker -F$DEV/Frameworks \
    -Xlinker -rpath -Xlinker $DEV/Frameworks -Xlinker -rpath -Xlinker $DEV/usr/lib 2>&1 | grep -E "✘|Test run|error" || true
fi

echo "• bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/fonts" "$APP/Contents/Resources/models" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/Hornero"
cp packaging/Info.plist "$APP/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$ID" "$APP/Contents/Info.plist"
cp Resources/fonts/*.ttf "$APP/Contents/Resources/fonts/"
cp Resources/everyday-words.txt "$APP/Contents/Resources/"
if [[ -f names/helper.py ]]; then cp names/helper.py "$APP/Contents/Resources/names_helper.py"; fi
for f in seed-vocabulary.txt name-context.txt; do
  if [[ -f personal/$f ]]; then cp personal/$f "$APP/Contents/Resources/"; fi
done
cp "$MODEL" "$APP/Contents/Resources/models/"
cp LICENSES.md "$APP/Contents/Resources/" 2>/dev/null || true
ditto vendor/whisper.xcframework/macos-arm64_x86_64/whisper.framework "$APP/Contents/Frameworks/whisper.framework"
# keep only arm64 in the framework (this Mac is Apple silicon)
lipo -thin arm64 "$APP/Contents/Frameworks/whisper.framework/Versions/A/whisper" -output dist/.whisper-arm64 \
  && mv dist/.whisper-arm64 "$APP/Contents/Frameworks/whisper.framework/Versions/A/whisper"

echo "• icon"
rm -rf dist/Hornero.iconset
"$APP/Contents/MacOS/Hornero" --icon dist/Hornero.iconset >/dev/null
iconutil -c icns dist/Hornero.iconset -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf dist/Hornero.iconset

echo "• sign (ad hoc, identifier $ID)"
codesign --force --sign - --timestamp=none "$APP/Contents/Frameworks/whisper.framework"
# The designated requirement names only the identifier, so a rebuilt app keeps
# its Microphone and Accessibility permissions instead of asking again.
codesign --force --sign - --timestamp=none --options runtime \
  --identifier "$ID" \
  --entitlements packaging/Hornero.entitlements \
  -r="designated => identifier \"$ID\"" \
  "$APP"
codesign --verify --deep --strict "$APP" && echo "  signature ok"
plutil -lint "$APP/Contents/Info.plist" >/dev/null && echo "  Info.plist ok"
du -sh "$APP" | sed 's/^/  size /'
echo "• done: $PWD/$APP"
