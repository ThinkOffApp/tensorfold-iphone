#!/bin/zsh
# Build and sign the TensorFold iPhone app (Qwen4-35B-A3B and Inkling 2 Mini EXL3).
# Never installs anything. Stages the engine libraries from TensorFold checkouts (see ENGINE_PINS.json):
#   QWEN_REPO     a TensorFold checkout in which `zig build qwen4-app-lib` has produced zig-out/ios/libtfqwen4.a
#   INKLING_REPO  optional: a checkout in which `zig build inkling2-app-lib` has produced zig-out/ios/libtfinkling2.a
#                 (unset: the copy already in vendor/ios is used)
#   Each checkout passed must be at the commit ENGINE_PINS.json names, with no changed files;
#   ALLOW_UNPINNED_ENGINE=1 builds with another engine anyway (engine development).
#   BUNDLE_ID  your own bundle identifier
#   APP_NAME   the name under the icon, so a test copy can be told from the released app
# usage: scripts/build_ios.sh OUT_DIR [PROFILE.mobileprovision]
set -eu
repo=${0:A:h:h}
out=${1:?OUT_DIR}; profile=${2:-}
bundle_id=${BUNDLE_ID:-com.thinkoff.tfqwen4test}
# GMAIL_OAUTH_CLIENT_ID: the public Google iOS OAuth Client ID for this bundle ID; without it the Google sheets ask for one.
# SLACK_CLIENT_ID: the public Slack Client ID (docs/slack/README.md); without it Slack reports setup pending.
# TEST_PREMIUM=1: Premium counts as active in this test build (never with the store bundle id).
default_test_premium=$([ "$bundle_id" = app.localfrontier.ios ] && echo 0 || echo 1)
test_premium_flag=
if [ "${TEST_PREMIUM:-$default_test_premium}" = 1 ]; then
  [ "$bundle_id" = app.localfrontier.ios ] && { echo "TEST_PREMIUM is for test bundle ids, not the store app" >&2; exit 1; }
  echo "TEST_PREMIUM=1 (test bundles only)"
  test_premium_flag=OTHER_SWIFT_FLAGS=-DTEST_PREMIUM
fi
# SENSORS=1: Group mode, Room talk and places, as in build_ios_sensors.sh (test bundles only).
sensors_flag=
if [ "${SENSORS:-0}" = 1 ]; then
  [ "$bundle_id" = app.localfrontier.ios ] && { echo "SENSORS is for test bundle ids, not the store app" >&2; exit 1; }
  sensors_flag=SENSORS_ENABLED=YES
fi
qwen_repo=${QWEN_REPO:?set QWEN_REPO to a TensorFold checkout that has zig-out/ios/libtfqwen4.a}

check_engine_pin() {
  local name=$1 key=$2 dir=$3
  local pin engine
  pin=$(plutil -extract "${key}.commit" raw -o - "$repo/ENGINE_PINS.json")
  engine=$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)
  if [ -n "${ALLOW_UNPINNED_ENGINE:-}" ]; then
    echo "WARNING: building $name with engine ${engine:-(not a git checkout)}; ENGINE_PINS.json pins $pin" >&2
  else
    [ "$engine" = "$pin" ] || { echo "$name is at ${engine:-(not a git checkout)}, ENGINE_PINS.json pins $pin: check that commit out and build the library again, or set ALLOW_UNPINNED_ENGINE=1" >&2; exit 1; }
    [ -z "$(git -C "$dir" status --porcelain --untracked-files=no)" ] || { echo "$name has changed files: commit or stash them, or set ALLOW_UNPINNED_ENGINE=1" >&2; exit 1; }
  fi
}

check_engine_pin QWEN_REPO qwen4 "$qwen_repo"
if [ -n "${INKLING_REPO:-}" ]; then
  check_engine_pin INKLING_REPO inkling2Exl3 "$INKLING_REPO"
fi
mkdir -p "$out" "$repo/vendor/ios"

for f in libtfqwen4.a tfqwen4.h; do
  [ -f "$qwen_repo/zig-out/ios/$f" ] || { echo "missing $qwen_repo/zig-out/ios/$f (build qwen4-app-lib first)" >&2; exit 1; }
  cp "$qwen_repo/zig-out/ios/$f" "$repo/vendor/ios/$f"
done
if [ -n "${INKLING_REPO:-}" ]; then
  for f in libtfinkling2.a tfinkling2.h; do
    [ -f "$INKLING_REPO/zig-out/ios/$f" ] || { echo "missing $INKLING_REPO/zig-out/ios/$f (build inkling2-app-lib first)" >&2; exit 1; }
    cp "$INKLING_REPO/zig-out/ios/$f" "$repo/vendor/ios/$f"
  done
fi
for f in libtfinkling2.a tfinkling2.h; do
  [ -f "$repo/vendor/ios/$f" ] || { echo "missing vendor/ios/$f: set INKLING_REPO" >&2; exit 1; }
done

# CARAMEL=1: with the Caramel voice (project-caramel.yml; needs vendor/mlx-swift and vendor/mlx.metallib).
(cd "$repo" && xcodegen generate --quiet ${CARAMEL:+--spec} ${CARAMEL:+project-caramel.yml})
nice xcodebuild -quiet -project "$repo/TensorFold.xcodeproj" -scheme TensorFold -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$out/dd" \
  PRODUCT_BUNDLE_IDENTIFIER="$bundle_id" SLACK_CLIENT_ID="${SLACK_CLIENT_ID:-}" GMAIL_OAUTH_CLIENT_ID="${GMAIL_OAUTH_CLIENT_ID:-}" CODE_SIGNING_ALLOWED=NO $test_premium_flag $sensors_flag build

app=$out/TensorFold.app
rm -rf "$app"
ditto "$out/dd/Build/Products/Release-iphoneos/TensorFold.app" "$app"
if [ -n "${APP_NAME:-}" ]; then /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $APP_NAME" "$app/Info.plist"; fi
if [ -n "$sensors_flag" ]; then
  zsh "$repo/scripts/sensors_plist.sh" "$app/Info.plist"
fi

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
