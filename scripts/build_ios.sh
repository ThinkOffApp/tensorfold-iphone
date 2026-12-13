#!/bin/zsh
# Build and sign the TensorFold iPhone app (Qwen4-35B-A3B).
# Never installs anything. Stages the engine library from a TensorFold checkout (see ENGINE_PINS.json):
#   QWEN_REPO  a TensorFold checkout in which `zig build qwen4-app-lib` has produced zig-out/ios/libtfqwen4.a.
#              It has to be at the commit ENGINE_PINS.json names, with no changed files;
#              ALLOW_UNPINNED_ENGINE=1 builds with another engine anyway (engine development).
#   BUNDLE_ID  your own bundle identifier
# usage: scripts/build_ios.sh OUT_DIR [PROFILE.mobileprovision]
set -eu
repo=${0:A:h:h}
out=${1:?OUT_DIR}; profile=${2:-}
bundle_id=${BUNDLE_ID:-org.example.tensorfold}
qwen_repo=${QWEN_REPO:?set QWEN_REPO to a TensorFold checkout that has zig-out/ios/libtfqwen4.a}
pin=$(plutil -extract qwen4.commit raw -o - "$repo/ENGINE_PINS.json")
engine=$(git -C "$qwen_repo" rev-parse HEAD 2>/dev/null || true)
if [ -n "${ALLOW_UNPINNED_ENGINE:-}" ]; then
  echo "WARNING: building with engine ${engine:-(not a git checkout)}; ENGINE_PINS.json pins $pin" >&2
else
  [ "$engine" = "$pin" ] || { echo "QWEN_REPO is at ${engine:-(not a git checkout)}, ENGINE_PINS.json pins $pin: check that commit out and build the library again, or set ALLOW_UNPINNED_ENGINE=1" >&2; exit 1; }
  [ -z "$(git -C "$qwen_repo" status --porcelain --untracked-files=no)" ] || { echo "QWEN_REPO has changed files: commit or stash them, or set ALLOW_UNPINNED_ENGINE=1" >&2; exit 1; }
fi
mkdir -p "$out" "$repo/vendor/ios"

for f in libtfqwen4.a tfqwen4.h; do
  [ -f "$qwen_repo/zig-out/ios/$f" ] || { echo "missing $qwen_repo/zig-out/ios/$f (build qwen4-app-lib first)" >&2; exit 1; }
  cp "$qwen_repo/zig-out/ios/$f" "$repo/vendor/ios/$f"
done

(cd "$repo" && xcodegen generate --quiet)
nice xcodebuild -quiet -project "$repo/TensorFold.xcodeproj" -scheme TensorFold -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$out/dd" \
  PRODUCT_BUNDLE_IDENTIFIER="$bundle_id" CODE_SIGNING_ALLOWED=NO build

app=$out/TensorFold.app
rm -rf "$app"
ditto "$out/dd/Build/Products/Release-iphoneos/TensorFold.app" "$app"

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
