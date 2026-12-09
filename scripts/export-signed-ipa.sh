#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 || ! -f "$1" ]]; then
  echo "Usage: bash scripts/export-signed-ipa.sh /path/to/ExportOptions.plist" >&2
  exit 64
fi
export UNIVOICE_EXPORT_OPTIONS
UNIVOICE_EXPORT_OPTIONS="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
cd "$(dirname "$0")/.."

xcodegen generate
pod install

ruby -rxcodeproj <<'RUBY'
options = Xcodeproj::Plist.read_from_path(ENV.fetch("UNIVOICE_EXPORT_OPTIONS"))
unless %w[app-store-connect release-testing].include?(options.fetch("method"))
  abort "Use app-store-connect for TestFlight or release-testing for registered devices."
end
abort "Use manual signing with a provisioning profile for each bundle." unless options.fetch("signingStyle") == "manual"
team = options.fetch("teamID")
profiles = options.fetch("provisioningProfiles")
project = Xcodeproj::Project.open("WatchInterpreter.xcodeproj")
targets = {
  "Interpreter" => "com.prototype.zhvi",
  "InterpreterWatch" => "com.prototype.zhvi.watchkitapp",
  "InterpreterWatchShortcut" => "com.prototype.zhvi.watchkitapp.shortcut"
}
targets.each do |name, bundle|
  target = project.targets.find { |item| item.name == name } or abort "Missing target #{name}"
  release = target.build_configurations.find { |item| item.name == "Release" } or abort "Missing Release for #{name}"
  release.build_settings["DEVELOPMENT_TEAM"] = team
  release.build_settings["CODE_SIGN_STYLE"] = "Manual"
  release.build_settings["CODE_SIGN_IDENTITY"] = options.fetch("signingCertificate", "Apple Distribution")
  release.build_settings["PROVISIONING_PROFILE_SPECIFIER"] = profiles.fetch(bundle)
end
project.save
RUBY

release_dir="$(mktemp -d "${TMPDIR:-/tmp}/univoice-signed.XXXXXXXX")"
trap 'rm -rf "$release_dir"' EXIT
archive="$release_dir/UniVoice.xcarchive"
export_path="$release_dir/export"
xcodebuild -workspace WatchInterpreter.xcworkspace -scheme Interpreter \
  -configuration Release -destination 'generic/platform=iOS' -archivePath "$archive" archive
xcodebuild -exportArchive -archivePath "$archive" \
  -exportOptionsPlist "$UNIVOICE_EXPORT_OPTIONS" -exportPath "$export_path"

shopt -s nullglob
ipas=("$export_path"/*.ipa)
test "${#ipas[@]}" -eq 1
ditto -x -k "${ipas[0]}" "$release_dir/inspected"
phone="$release_dir/inspected/Payload/Interpreter.app"
watch="$phone/Watch/InterpreterWatch.app"
shortcut="$watch/PlugIns/InterpreterWatchShortcut.appex"
for bundle in "$phone" "$watch" "$shortcut"; do
  test -s "$bundle/_CodeSignature/CodeResources"
  test -s "$bundle/embedded.mobileprovision"
  codesign --verify --strict "$bundle"
  test "$(plutil -extract CFBundleVersion raw "$bundle/Info.plist")" = 31
done

mkdir -p build
cp "${ipas[0]}" build/UniVoice-1.0.0-31-signed.ipa
echo "Verified signed IPA: build/UniVoice-1.0.0-31-signed.ipa"
