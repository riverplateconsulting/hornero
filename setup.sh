#!/bin/zsh
# Hornero setup. Checks this Mac, downloads whisper.cpp and the Whisper speech model from their
# official sources, checks both against known SHA-256 sums, builds Hornero.app and puts it in
# ~/Applications. No sudo, no Homebrew, nothing installed outside this folder and ~/Applications.
#
#   ./setup.sh                 everything
#   ./setup.sh --no-install    build only; Hornero.app stays in dist/
#
# Already have the model file? HORNERO_MODEL=/path/to/ggml-large-v3-turbo-q5_0.bin ./setup.sh
# copies it instead of downloading (it is checked the same way).
set -euo pipefail
cd "${0:A:h}"

WHISPER_URL="https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-b5907-xcframework.zip"
WHISPER_SHA="2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c"
MODEL_URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin"
MODEL_SHA="394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
MODEL="models/ggml-large-v3-turbo-q5_0.bin"
INSTALL=1
[[ "${1:-}" == "--no-install" ]] && INSTALL=0

step() { print -P "%B• $1%b"; }
stop() { print -P "%B✗ $1%b"; exit 1; }
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }

step "Checking this Mac"
[[ "$(uname -m)" == "arm64" ]] || stop "Hornero needs a Mac with Apple silicon (M1 or later)."
major="$(sw_vers -productVersion | cut -d. -f1)"
(( major >= 26 )) || stop "Hornero needs macOS 26 or later. This Mac has macOS $(sw_vers -productVersion)."
if ! xcode-select -p >/dev/null 2>&1 || ! xcrun --find swift >/dev/null 2>&1; then
  xcode-select --install 2>/dev/null || true
  stop "Apple's Command Line Tools are needed to build Hornero. A window should have opened: click Install, wait for it to finish, then run ./setup.sh again."
fi
free_gb=$(( $(df -k . | awk 'NR==2 {print $4}') / 1024 / 1024 ))
(( free_gb >= 3 )) || stop "Hornero needs about 3 GB of free disk space to build (this disk has ${free_gb} GB)."
echo "  Apple silicon, macOS $(sw_vers -productVersion), $(xcrun swift --version 2>/dev/null | head -1 | sed 's/^.*Swift version/Swift/' | cut -d' ' -f1-2)"

step "whisper.cpp (speech engine)"
if [[ -d vendor/whisper.xcframework/macos-arm64_x86_64/whisper.framework ]]; then
  echo "  already here"
else
  mkdir -p vendor
  tmp="$(mktemp -d)"
  curl -fL --retry 3 --progress-bar -o "$tmp/whisper.zip" "$WHISPER_URL" || stop "Couldn't download whisper.cpp. Check the internet connection and try again."
  [[ "$(sha "$tmp/whisper.zip")" == "$WHISPER_SHA" ]] || stop "The whisper.cpp download doesn't match its checksum. Nothing was installed; try again later."
  unzip -q "$tmp/whisper.zip" -d "$tmp/x"
  mkdir -p vendor/whisper.xcframework
  ditto "$tmp/x/build-apple/whisper.xcframework/macos-arm64_x86_64" vendor/whisper.xcframework/macos-arm64_x86_64
  # only the macOS part is kept, so the framework's index lists only that
  cat > vendor/whisper.xcframework/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>AvailableLibraries</key>
	<array>
		<dict>
			<key>BinaryPath</key>
			<string>whisper.framework/Versions/A/whisper</string>
			<key>DebugSymbolsPath</key>
			<string>dSYMs</string>
			<key>LibraryIdentifier</key>
			<string>macos-arm64_x86_64</string>
			<key>LibraryPath</key>
			<string>whisper.framework</string>
			<key>SupportedArchitectures</key>
			<array>
				<string>arm64</string>
				<string>x86_64</string>
			</array>
			<key>SupportedPlatform</key>
			<string>macos</string>
		</dict>
	</array>
	<key>CFBundlePackageType</key>
	<string>XFWK</string>
	<key>XCFrameworkFormatVersion</key>
	<string>1.0</string>
</dict>
</plist>
PLIST
  rm -rf "$tmp"
  echo "  downloaded and checked"
fi

step "Whisper speech model (547 MB)"
mkdir -p models
if [[ -f "$MODEL" && "$(sha "$MODEL")" == "$MODEL_SHA" ]]; then
  echo "  already here"
else
  if [[ -n "${HORNERO_MODEL:-}" ]]; then
    cp "$HORNERO_MODEL" "$MODEL.part"
  else
    curl -fL --retry 3 -C - --progress-bar -o "$MODEL.part" "$MODEL_URL" || stop "Couldn't download the model. Run ./setup.sh again: it carries on where it stopped."
  fi
  if [[ "$(sha "$MODEL.part")" != "$MODEL_SHA" ]]; then
    rm -f "$MODEL.part"
    stop "The model doesn't match its checksum, so it was thrown away. Run ./setup.sh again."
  fi
  mv "$MODEL.part" "$MODEL"
  echo "  checked"
fi

step "Building Hornero (a few minutes the first time)"
./build.sh

if (( INSTALL )); then
  step "Putting Hornero in your Applications folder"
  mkdir -p "$HOME/Applications"
  if pgrep -xq Hornero; then osascript -e 'quit app "Hornero"' >/dev/null 2>&1 || true; sleep 1; fi
  rm -rf "$HOME/Applications/Hornero.app"
  ditto dist/Hornero.app "$HOME/Applications/Hornero.app"
  echo
  echo "Done. Hornero is in $HOME/Applications. Open it from there (or run: open ~/Applications/Hornero.app)"
  echo "and give it the two permissions it asks for. The README explains the rest."
else
  echo
  echo "Done. Hornero.app is in $PWD/dist. Move it wherever you like and open it."
fi
