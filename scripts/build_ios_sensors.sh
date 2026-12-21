#!/bin/zsh
# Build and sign the TensorFold iPhone app (Qwen4-35B-A3B).
# Never installs anything. Stages the engine library from a TensorFold checkout (see ENGINE_PINS.json):
#   QWEN_REPO  a TensorFold checkout in which `zig build qwen4-app-lib` has produced zig-out/ios/libtfqwen4.a
#   BUNDLE_ID  your own bundle identifier
# usage: scripts/build_ios.sh OUT_DIR [PROFILE.mobileprovision]
set -eu
repo=${0:A:h:h}
out=${1:?OUT_DIR}; profile=${2:-}
bundle_id=${BUNDLE_ID:-com.thinkoff.tfqwen4test}
qwen_repo=${QWEN_REPO:?set QWEN_REPO to a TensorFold checkout that has zig-out/ios/libtfqwen4.a}
mkdir -p "$out" "$repo/vendor/ios"

# The engine must be the pinned one: on 16 Dec 2026 a stale copy without chained drafting went to the Duo unnoticed.
want=$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["qwen4"]["sha256"])' "$repo/ENGINE_PINS.json")
have=$(shasum -a 256 "$qwen_repo/zig-out/ios/libtfqwen4.a" | cut -d' ' -f1)
[ "$want" = "$have" ] || [ -n "${ALLOW_UNPINNED_ENGINE:-}" ] || { echo "engine $have is not the pinned $want (ENGINE_PINS.json); ALLOW_UNPINNED_ENGINE=1 builds anyway" >&2; exit 1; }
for f in libtfqwen4.a tfqwen4.h; do
  [ -f "$qwen_repo/zig-out/ios/$f" ] || { echo "missing $qwen_repo/zig-out/ios/$f (build qwen4-app-lib first)" >&2; exit 1; }
  cp "$qwen_repo/zig-out/ios/$f" "$repo/vendor/ios/$f"
done

(cd "$repo" && xcodegen generate --quiet ${CARAMEL:+--spec} ${CARAMEL:+project-caramel.yml})
nice xcodebuild -quiet -project "$repo/TensorFold.xcodeproj" -scheme TensorFold -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$out/dd" \
  PRODUCT_BUNDLE_IDENTIFIER="$bundle_id" SENSORS_ENABLED=YES CODE_SIGNING_ALLOWED=NO build

app=$out/TensorFold.app
rm -rf "$app"
ditto "$out/dd/Build/Products/Release-iphoneos/TensorFold.app" "$app"
# Location permission text, only in this sensors build (project.yml keeps it out of store builds).
pl=$app/Info.plist
/usr/libexec/PlistBuddy -c 'Delete :NSLocationWhenInUseUsageDescription' "$pl" 2>/dev/null || true
/usr/libexec/PlistBuddy -c 'Delete :NSLocationAlwaysAndWhenInUseUsageDescription' "$pl" 2>/dev/null || true
/usr/libexec/PlistBuddy -c 'Add :NSLocationWhenInUseUsageDescription string LocalFrontier uses your location on this iPhone to save places, tell you how far they are and answer questions about where it is. Only with Web search on does it ask Apple for the name of the city.' "$pl"
/usr/libexec/PlistBuddy -c 'Add :NSLocationAlwaysAndWhenInUseUsageDescription string With Always, LocalFrontier can show a place reminder when you arrive, even with the app closed. Your location stays on this iPhone.' "$pl"
# The barometer (air pressure for "how is your environment") asks for Motion & Fitness.
/usr/libexec/PlistBuddy -c 'Delete :NSMotionUsageDescription' "$pl" 2>/dev/null || true
/usr/libexec/PlistBuddy -c 'Add :NSMotionUsageDescription string LocalFrontier reads the air pressure when you ask about its surroundings. It stays on this iPhone.' "$pl"
# The camera also reads the other phone's pairing code in Group mode.
/usr/libexec/PlistBuddy -c 'Set :NSCameraUsageDescription LocalFrontier uses the camera so you can point at signs, posters, receipts, or objects and ask about them completely offline, and to read the pairing code of the other phone in Group mode.' "$pl"
# Face to face's Wi-Fi link (FaceLink): the other phone is found with Bonjour.
/usr/libexec/PlistBuddy -c 'Delete :NSBonjourServices' "$pl" 2>/dev/null || true
/usr/libexec/PlistBuddy -c 'Add :NSBonjourServices array' -c 'Add :NSBonjourServices:0 string _lf-f2f._tcp' "$pl"
/usr/libexec/PlistBuddy -c 'Set :NSLocalNetworkUsageDescription Group mode sends the words this iPhone says to the other phone at the table over your Wi-Fi. With Connect on, other devices on your Wi-Fi can send questions to the model on this iPhone. Nothing goes to the internet.' "$pl"
# Room talk to a self-hosted GroupMind over plain http, only in this build and only for the tailnet (*.ts.net)
# and local addresses (NSAllowsLocalNetworking: IP literals, .local and unqualified names). Everything else keeps
# App Transport Security's https rule; store builds get no exception at all.
/usr/libexec/PlistBuddy -c 'Print :NSAppTransportSecurity' "$pl" >/dev/null 2>&1 \
  || /usr/libexec/PlistBuddy -c 'Add :NSAppTransportSecurity dict' "$pl"
/usr/libexec/PlistBuddy -c 'Delete :NSAppTransportSecurity:NSAllowsLocalNetworking' "$pl" 2>/dev/null || true
/usr/libexec/PlistBuddy -c 'Delete :NSAppTransportSecurity:NSExceptionDomains:ts.net' "$pl" 2>/dev/null || true
/usr/libexec/PlistBuddy -c 'Print :NSAppTransportSecurity:NSExceptionDomains' "$pl" >/dev/null 2>&1 \
  || /usr/libexec/PlistBuddy -c 'Add :NSAppTransportSecurity:NSExceptionDomains dict' "$pl"
/usr/libexec/PlistBuddy -c 'Add :NSAppTransportSecurity:NSAllowsLocalNetworking bool true' \
  -c 'Add :NSAppTransportSecurity:NSExceptionDomains:ts.net dict' \
  -c 'Add :NSAppTransportSecurity:NSExceptionDomains:ts.net:NSIncludesSubdomains bool true' \
  -c 'Add :NSAppTransportSecurity:NSExceptionDomains:ts.net:NSExceptionAllowsInsecureHTTPLoads bool true' "$pl"

if [ -z "$profile" ]; then
  for p in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"/*.mobileprovision "$HOME/Library/MobileDevice/Provisioning Profiles"/*.mobileprovision(N); do
    security cms -D -i "$p" > "$out/profile.plist" 2>/dev/null || continue
    id=$(/usr/libexec/PlistBuddy -c 'Print Entitlements:application-identifier' "$out/profile.plist" || true)
    plat=$(/usr/libexec/PlistBuddy -c 'Print Platform:0' "$out/profile.plist" 2>/dev/null || true)
    dev=$(/usr/libexec/PlistBuddy -c 'Print Entitlements:get-task-allow' "$out/profile.plist" 2>/dev/null || echo false)
    case "$id" in *.$bundle_id) profile=$p; break;; esac
    [ "$plat" = iOS ] && [ "$dev" = true ] && case "$id" in *.\*) profile=${profile:-$p};; esac
  done
fi
[ -n "$profile" ] || { echo "no iOS development profile found" >&2; exit 1; }
security cms -D -i "$profile" > "$out/profile.plist"
team=$(/usr/libexec/PlistBuddy -c 'Print TeamIdentifier:0' "$out/profile.plist")
cp "$profile" "$app/embedded.mobileprovision"
ent=$out/entitlements.plist
rm -f "$ent.tmp"
/usr/libexec/PlistBuddy -x -c "Add :application-identifier string $team.$bundle_id" \
  -c "Add :com.apple.developer.team-identifier string $team" -c "Add :get-task-allow bool true" "$ent.tmp" >/dev/null
if /usr/libexec/PlistBuddy -c 'Print Entitlements:com.apple.developer.kernel.increased-memory-limit' "$out/profile.plist" >/dev/null 2>&1; then
  /usr/libexec/PlistBuddy -c 'Add :com.apple.developer.kernel.increased-memory-limit bool true' "$ent.tmp"
  echo "signing with com.apple.developer.kernel.increased-memory-limit"
else
  echo "WARNING: profile does not grant com.apple.developer.kernel.increased-memory-limit; signing without it" >&2
fi
mv "$ent.tmp" "$ent"
identity=$(security find-identity -v -p codesigning | awk -v t="$team" '/Apple Development/ {print $2; exit}')
codesign --force --sign "$identity" --entitlements "$ent" --generate-entitlement-der "$app"
codesign --verify --strict "$app"
codesign -d --entitlements - "$app"
echo "signed: $app"
