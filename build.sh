#!/bin/zsh
# Glass Guard build. No flag: build, sign (Apple Development identity if there is one, else locally), install
# ~/Applications/Glass Guard.app and open it.
#   --test  unit tests only     --no-open  install without starting it
# Needs the Xcode command line tools (xcode-select --install). Logs to build-logs/.
set -e
DIR="${0:A:h}"; OS=14.0; mkdir -p "$DIR/build-logs"; LOG="$DIR/build-logs/$(date +%Y%m%d-%H%M%S).log"
exec > >(tee "$LOG") 2>&1
echo "glass guard build $(date)  args: $*"
if [[ " $* " == *" --test "* ]]; then
  T="$(mktemp -d)"; xcrun swiftc -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos$OS" "$DIR/Tests.swift" "$DIR/Core.swift" -o "$T/tests" && "$T/tests"; exit $?
fi
T="$(mktemp -d "${TMPDIR:-/tmp}/glassguard.XXXX")"; APP="$T/Glass Guard.app"; mkdir -p "$APP/Contents/MacOS"
xcrun swiftc -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos$OS" "$DIR/App.swift" "$DIR/Core.swift" -o "$APP/Contents/MacOS/Glass Guard"
xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos$OS" "$DIR/Helper.swift" -o "$APP/Contents/MacOS/glassguard-helper"
cat > "$APP/Contents/Info.plist" << PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Glass Guard</string>
  <key>CFBundleIdentifier</key><string>com.sanbeddas.glassguard</string>
  <key>CFBundleExecutable</key><string>Glass Guard</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
  <key>LSMinimumSystemVersion</key><string>$OS</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PL
# an Apple Development identity keeps macOS permissions across rebuilds; without one the app is signed locally ("-") and
# Input Monitoring has to be allowed again after each rebuild
ID="$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $2; exit}')"
[[ -n "$ID" ]] || { ID="-"; echo "no Apple Development identity: signing locally"; }
codesign --force -s "$ID" "$APP/Contents/MacOS/glassguard-helper"; codesign --force -s "$ID" "$APP"; echo "signed with $ID"
INST="$HOME/Applications/Glass Guard.app"
# stop the installed copy by exact PID (SIGTERM: it ends a live session and locks first)
for p in $(pgrep -x "Glass Guard"); do [[ "$(ps -o comm= -p $p)" == "$INST/"* ]] && kill $p; done
sleep 1
mkdir -p "$HOME/Applications"; rm -rf "$INST"; ditto "$APP" "$INST"; rm -rf "$T"
[[ " $* " == *" --no-open "* ]] || open "$INST"
echo "installed $INST"
