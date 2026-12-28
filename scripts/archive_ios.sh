#!/bin/zsh
# Archive the TensorFold iPhone app for TestFlight and export an App Store Connect .ipa.
# Uploads nothing and installs nothing: the .ipa stays in OUT_DIR until you upload it yourself.
#   QWEN_REPO  a TensorFold checkout in which `zig build qwen4-app-lib` has produced zig-out/ios/libtfqwen4.a
#   BUNDLE_ID  the bundle identifier of your App Store Connect app record
#   SLACK_CLIENT_ID, GMAIL_OAUTH_CLIENT_ID  the public client IDs, as in build_ios.sh; without them the store app would
#              sell a Premium whose Slack and Google cannot connect, so only UNSIGNED=1 goes on without
#   TEAM_ID    your Apple Developer team id (Xcode must be signed in to an account on that team)
#   BUILD      build number, must be higher than the last upload (default: UTC date and time, yymmddHHMM)
#   CARAMEL=1  with the Caramel voice (project-caramel.yml; needs vendor/mlx-swift and vendor/mlx.metallib)
#   UNSIGNED=1 stop after an unsigned archive, to check the project without any Apple account
# usage: scripts/archive_ios.sh OUT_DIR
set -eu
repo=${0:A:h:h}
out=${1:?OUT_DIR}
qwen_repo=${QWEN_REPO:?set QWEN_REPO to a TensorFold checkout that has zig-out/ios/libtfqwen4.a}
build=${BUILD:-$(date -u +%y%m%d%H%M)}
if [ "${UNSIGNED:-0}" != 1 ]; then
  : ${SLACK_CLIENT_ID:?a store archive needs SLACK_CLIENT_ID, the public Slack client ID (docs/slack/README.md)}
  : ${GMAIL_OAUTH_CLIENT_ID:?a store archive needs GMAIL_OAUTH_CLIENT_ID, the public Google iOS client ID for the store bundle ID}
fi
mkdir -p "$out" "$repo/vendor/ios"

# The engine must be the pinned one (ENGINE_PINS.json), as in build_ios_sensors.sh.
want=$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["qwen4"]["sha256"])' "$repo/ENGINE_PINS.json")
have=$(shasum -a 256 "$qwen_repo/zig-out/ios/libtfqwen4.a" | cut -d' ' -f1)
[ "$want" = "$have" ] || [ -n "${ALLOW_UNPINNED_ENGINE:-}" ] || { echo "engine $have is not the pinned $want (ENGINE_PINS.json); ALLOW_UNPINNED_ENGINE=1 builds anyway" >&2; exit 1; }
for f in libtfqwen4.a tfqwen4.h; do
  [ -f "$qwen_repo/zig-out/ios/$f" ] || { echo "missing $qwen_repo/zig-out/ios/$f (build qwen4-app-lib first)" >&2; exit 1; }
  cp "$qwen_repo/zig-out/ios/$f" "$repo/vendor/ios/$f"
done
(cd "$repo" && xcodegen generate --quiet ${CARAMEL:+--spec} ${CARAMEL:+project-caramel.yml})

archive=$out/TensorFold.xcarchive
rm -rf "$archive"
common=(-quiet -project "$repo/TensorFold.xcodeproj" -scheme TensorFold -configuration Release
  -destination 'generic/platform=iOS' -derivedDataPath "$out/dd" -archivePath "$archive"
  CURRENT_PROJECT_VERSION="$build" SLACK_CLIENT_ID="${SLACK_CLIENT_ID:-}" GMAIL_OAUTH_CLIENT_ID="${GMAIL_OAUTH_CLIENT_ID:-}")

if [ "${UNSIGNED:-0}" = 1 ]; then
  nice xcodebuild "${common[@]}" CODE_SIGNING_ALLOWED=NO archive
  echo "unsigned archive (not uploadable): $archive"
  exit 0
fi

bundle_id=${BUNDLE_ID:?set BUNDLE_ID to the bundle identifier of your App Store Connect app record}
team=${TEAM_ID:?set TEAM_ID to your Apple Developer team id}
nice xcodebuild "${common[@]}" PRODUCT_BUNDLE_IDENTIFIER="$bundle_id" DEVELOPMENT_TEAM="$team" \
  CODE_SIGN_STYLE=Automatic -allowProvisioningUpdates archive

opts=$out/ExportOptions.plist
rm -f "$opts"
/usr/libexec/PlistBuddy -x -c 'Add :method string app-store-connect' -c 'Add :destination string export' \
  -c "Add :teamID string $team" -c 'Add :signingStyle string automatic' \
  -c 'Add :uploadSymbols bool true' -c 'Add :manageAppVersionAndBuildNumber bool false' "$opts" >/dev/null
nice xcodebuild -quiet -exportArchive -archivePath "$archive" -exportPath "$out/export" \
  -exportOptionsPlist "$opts" -allowProvisioningUpdates
ls -l "$out/export"/*.ipa
echo "exported build $build for $bundle_id. Nothing was uploaded."
