#!/bin/bash
set -euo pipefail
# Keep tool output in English without forcing CocoaPods to use ASCII.
export LC_ALL=en_US.UTF-8

fail() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

[[ -n ${2:-} && ( $# -eq 2 || ( $# -eq 3 && $3 == --overwrite ) ) ]] ||
  fail "Usage: bash macos/package.sh <Developer-ID-Application-SHA1> <notary-keychain-profile> [--overwrite]"
[[ $1 =~ ^[[:xdigit:]]{40}$ ]] || fail "Provide the 40-character signing identity SHA-1."
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] ||
  fail "Run on an Apple Silicon Mac from a native shell."

cd "$(dirname "${BASH_SOURCE[0]}")/.."
signing_sha=$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')
notary_profile=$2
overwrite=${3:-}
identity=$(security find-identity -v -p codesigning |
  awk -v sha="$signing_sha" '$2 == sha && /"Developer ID Application: /')
[[ $identity =~ \(([A-Z0-9]{10})\)\"$ ]] ||
  fail "No valid Developer ID Application identity with that SHA-1. Import its certificate and private key."
team_id=${BASH_REMATCH[1]}
xcodebuild -version
xcrun notarytool history --keychain-profile "$notary_profile" >/dev/null ||
  fail "Cannot access the Apple notary service with the specified Keychain profile."

flutter=(flutter)
if command -v fvm >/dev/null; then
  flutter=(fvm flutter)
elif ! command -v flutter >/dev/null; then
  fail "Install FVM or put the pinned Flutter SDK on PATH."
fi
pinned_flutter=$(plutil -extract flutter raw .fvmrc)
if ! version_output=$("${flutter[@]}" --version --machine); then
  printf '%s\n' "$version_output" >&2
  fail "Cannot run the Flutter SDK. If using FVM, run fvm install first."
fi
# FVM can print setup messages before Flutter's machine-readable output.
actual_flutter=$(printf '%s\n' "$version_output" |
  sed -n '/^[[:space:]]*{/,$p' |
  plutil -extract frameworkVersion raw -) ||
  fail "Flutter did not report a valid SDK version."
[[ $actual_flutter == "$pinned_flutter" ]] ||
  fail "Expected Flutter $pinned_flutter, found $actual_flutter."

pubspec_version=$(sed -n 's/^version:[[:blank:]]*//p' pubspec.yaml)
[[ $pubspec_version =~ ^((0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*))\+([0-9]+)$ ]] ||
  fail "Expected a three-part release version and build number in pubspec.yaml (e.g. 1.1.0+1)."
version=${BASH_REMATCH[1]}
build_number=${BASH_REMATCH[5]}
filename="FirmwareTool-$version-macos-arm64.dmg"
output_dir="$PWD/build/macos/installer"
output="$output_dir/$filename"
mkdir -p "$output_dir"
if [[ -e $output || -L $output ]]; then
  [[ $overwrite == --overwrite ]] ||
    fail "The installer already exists: $output. Pass --overwrite to replace it."
  [[ -f $output && ! -L $output ]] || fail "Cannot replace a non-regular installer: $output"
fi
work=$(mktemp -d "$output_dir/.package.XXXXXX")
trap 'rm -r -- "$work"' EXIT

"${flutter[@]}" pub get
"${flutter[@]}" build macos --release --config-only --no-pub
xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$work/DerivedData" \
  -archivePath "$work/FirmwareTool.xcarchive" ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  FLUTTER_BUILD_MODE=release ENABLE_HARDENED_RUNTIME=YES CODE_SIGN_STYLE=Manual \
  "CODE_SIGN_IDENTITY=$signing_sha" "DEVELOPMENT_TEAM=$team_id" archive -quiet

cat > "$work/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>$signing_sha</string>
  <key>teamID</key><string>$team_id</string>
</dict>
</plist>
EOF
xcodebuild -exportArchive -archivePath "$work/FirmwareTool.xcarchive" \
  -exportPath "$work/export" -exportOptionsPlist "$work/ExportOptions.plist"

app="$work/export/firmware_tool.app"
info="$app/Contents/Info.plist"
[[ $(plutil -extract CFBundleIdentifier raw "$info") == com.cyc.firmwareTool ]] ||
  fail "Unexpected bundle identifier in the exported app."
[[ $(plutil -extract CFBundleShortVersionString raw "$info") == "$version" &&
   $(plutil -extract CFBundleVersion raw "$info") == "$build_number" ]] ||
  fail "Exported app version does not match pubspec.yaml."
[[ $(plutil -extract LSMinimumSystemVersion raw "$info") == 14.0 ]] ||
  fail "Expected minimum system version macOS 14.0."
executable=$(plutil -extract CFBundleExecutable raw "$info")
for binary in "MacOS/$executable" Frameworks/App.framework/App Frameworks/FlutterMacOS.framework/FlutterMacOS; do
  [[ $(xcrun lipo -archs "$app/Contents/$binary") == arm64 ]] ||
    fail "Expected only arm64 in $binary."
done
codesign --verify --deep --strict "$app"
signature=$(codesign -d --verbose=4 "$app" 2>&1)
grep -q '^Authority=Developer ID Application: ' <<< "$signature" &&
  grep -Fxq "TeamIdentifier=$team_id" <<< "$signature" &&
  grep -Eq '^CodeDirectory .*flags=.*\([^)]*runtime' <<< "$signature" &&
  grep -q '^Timestamp=.' <<< "$signature" ||
  fail "App signing verification failed: expected Developer ID, the selected team, Hardened Runtime and a secure timestamp."

mkdir "$work/disk"
ditto "$app" "$work/disk/firmware_tool.app"
ln -s /Applications "$work/disk/Applications"
dmg="$work/$filename"
hdiutil create -volname "CYC Firmware Tool" -format UDZO -srcfolder "$work/disk" "$dmg"
codesign --sign "$signing_sha" --timestamp --identifier com.cyc.firmwareTool.dmg "$dmg"

result="$work/notary.plist"
if ! xcrun notarytool submit "$dmg" --keychain-profile "$notary_profile" \
  --wait --output-format plist > "$result"; then
  cat "$result" >&2
  fail "Notarization did not complete. Check the notarytool output."
fi
[[ $(plutil -extract status raw "$result") == Accepted ]] || {
  cat "$result" >&2
  fail "Apple did not accept the installer. Use the submission ID above with notarytool log."
}
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
codesign --verify --strict "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"

# Publish only the verified image; the temporary file is on the same filesystem.
if [[ $overwrite == --overwrite ]]; then
  mv -f "$dmg" "$output_dir/"
else
  ln "$dmg" "$output_dir/"
fi
printf 'Installer: %s\n' "$output"
