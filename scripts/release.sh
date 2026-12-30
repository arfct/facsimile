#!/bin/sh
# Builds a release of Facsimile numbered from git, by the Primer's "Version and
# build numbers" (arfct/ops primer/deployment.md), the way arfct/visor's
# scripts/release.sh does. Nothing is committed for a release.
#
#   scripts/release.sh ios     [--build N] [--dry-run]
#   scripts/release.sh android [--build N] [--play-latest N] [--dry-run]
#
# Both fetch the private stickers first (scripts/fetch-stickers.sh).
# Both refuse uncommitted changes and stop when the build number isn't above
# the newest one the store already has. The version is MARKETING_VERSION in
# ios/project.yml, for both apps.
#
# ios: the number is scripts/build-number.sh (main's commit count, or 22.3 for
#   a branch three commits past main's 22; branch builds go to TestFlight
#   testers only). Checks App Store Connect's highest build of any version
#   (scripts/asc-latest-build.py), archives Release with CURRENT_PROJECT_VERSION
#   and FACSIMILE_COMMIT on the command line, checks that the app and every
#   extension carry that number and commit, then exports and uploads to App
#   Store Connect. --dry-run stops before the upload and prints its command.
#   Needs the App Store Connect API key in ~/.appstoreconnect (fastlane's
#   fastlane_api_key.json and private_keys/AuthKey_<id>.p8).
#
# android: the number is HEAD's commit count, and HEAD must be on origin/main
#   (versionCode is one integer, so a branch build isn't uploaded). Builds the
#   signed bundle (needs android/keystore, git-ignored) into dist/. There are
#   no Play API credentials on this machine, so the check against Play is by
#   hand: pass --play-latest with the highest version code Play Console shows
#   (Test and release > App bundle explorer), and upload dist/'s .aab in Play
#   Console. --dry-run allows a branch and a missing --play-latest, with a
#   warning, and builds the bundle all the same.
set -eu

usage() { echo "usage: release.sh ios|android [--build N] [--play-latest N] [--dry-run]" >&2; exit 2; }
[ $# -ge 1 ] || usage
platform=$1; shift
case "$platform" in ios|android) ;; *) usage ;; esac
build=
play_latest=
dry=
while [ $# -gt 0 ]; do
  case "$1" in
    --build) [ $# -ge 2 ] || usage; build=$2; shift 2 ;;
    --play-latest) [ $# -ge 2 ] || usage; play_latest=$2; shift 2 ;;
    --dry-run) dry=1; shift ;;
    *) usage ;;
  esac
done

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  echo "error: uncommitted changes; a release must be a commit" >&2; exit 1
fi
git fetch -q origin main
head=$(git rev-parse HEAD)
version=$(sed -nE 's/^ *MARKETING_VERSION: *"?([0-9.]+)"?.*$/\1/p' ios/project.yml | head -1)
[ -n "$version" ] || { echo "error: no MARKETING_VERSION in ios/project.yml" >&2; exit 1; }

# The stickers' art is private, so it isn't in this repo.
scripts/fetch-stickers.sh

# 0 when build number $1 is higher than $2, comparing each part as a number.
higher() {
  awk -v a="$1" -v b="$2" 'BEGIN { n = split(a, x, "."); m = split(b, y, "."); if (m > n) n = m
    for (i = 1; i <= n; i++) { if (x[i] + 0 > y[i] + 0) exit 0; if (x[i] + 0 < y[i] + 0) exit 1 }
    exit 1 }'
}
warn() { echo "warning: $*" >&2; }

if [ "$platform" = ios ]; then
  [ -n "$build" ] || build=$(scripts/build-number.sh)
  echo "$build" | grep -Eq '^[0-9]+(\.[0-9]+){0,2}$' || { echo "error: --build must be up to three numbers joined by periods" >&2; exit 2; }
  latest=$(python3 scripts/asc-latest-build.py com.artifact.facsimile)
  echo "iOS $version build $build from ${head%"${head#???????}"}; App Store Connect's highest build: $latest"
  higher "$build" "$latest" || { echo "error: build $build isn't higher than App Store Connect's $latest" >&2; exit 1; }

  key_json=$HOME/.appstoreconnect/fastlane_api_key.json
  key_id=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["key_id"])' "$key_json")
  issuer=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["issuer_id"])' "$key_json")
  key_path=$HOME/.appstoreconnect/private_keys/AuthKey_$key_id.p8
  [ -f "$key_path" ] || { echo "error: no $key_path" >&2; exit 1; }
  auth="-authenticationKeyPath $key_path -authenticationKeyID $key_id -authenticationKeyIssuerID $issuer"

  out=$root/dist/ios-$version-$build
  rm -rf "$out"
  mkdir -p "$out"
  archive=$out/Facsimile.xcarchive
  (cd ios && xcodegen generate --quiet)
  # shellcheck disable=SC2086
  xcodebuild -quiet -project ios/Facsimile.xcodeproj -scheme Facsimile -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$archive" \
    CURRENT_PROJECT_VERSION="$build" FACSIMILE_COMMIT="$head" \
    -allowProvisioningUpdates $auth archive

  # App Store Connect refuses an extension whose number differs from the app's.
  app=$archive/Products/Applications/Facsimile.app
  for bundle in "$app" "$app"/PlugIns/*.appex; do
    got=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$bundle/Info.plist")
    commit=$(/usr/libexec/PlistBuddy -c 'Print :FacsimileCommit' "$bundle/Info.plist")
    echo "  $(basename "$bundle"): CFBundleVersion $got, FacsimileCommit $commit"
    [ "$got" = "$build" ] && [ "$commit" = "$head" ] || { echo "error: $(basename "$bundle") isn't numbered $build from $head" >&2; exit 1; }
  done

  cat > "$out/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>TVA9Z8LD95</string>
</dict>
</plist>
PLIST
  # The export signs with Xcode's signed-in account, not the API key: the
  # key has no access to the cloud-managed distribution certificate.
  upload="xcodebuild -exportArchive -archivePath $archive -exportOptionsPlist $out/export.plist -exportPath $out/upload -allowProvisioningUpdates"
  if [ -n "$dry" ]; then
    echo "dry run: archived $archive; not uploaded. The upload would be:"
    echo "  $upload"
    exit 0
  fi
  # shellcheck disable=SC2086
  $upload
  echo "uploaded $version ($build) to App Store Connect"
  exit 0
fi

# Android
if [ -z "$build" ]; then
  if ! git merge-base --is-ancestor "$head" origin/main; then
    [ -n "$dry" ] || { echo "error: HEAD isn't on origin/main; versionCode is one integer, so a branch build isn't uploaded" >&2; exit 1; }
    warn "HEAD isn't on origin/main; this build's number may be reused by main"
  fi
  build=$(git rev-list --count HEAD)
fi
echo "$build" | grep -Eq '^[0-9]+$' || { echo "error: --build must be a whole number for Android" >&2; exit 2; }
echo "Android $version versionCode $build from ${head%"${head#???????}"}"
if [ -n "$play_latest" ]; then
  [ "$build" -gt "$play_latest" ] || { echo "error: versionCode $build isn't higher than Play's $play_latest" >&2; exit 1; }
elif [ -n "$dry" ]; then
  warn "not checked against Play (no Play API credentials here); pass --play-latest N from Play Console"
else
  echo "error: pass --play-latest N, the highest version code in Play Console's App bundle explorer (no Play API credentials here to read it)" >&2; exit 1
fi
[ -f android/keystore/keystore.properties ] || { echo "error: no android/keystore/keystore.properties; the bundle would be unsigned" >&2; exit 1; }
(cd android && ./gradlew -q :app:bundleRelease -PversionCode="$build")
mkdir -p dist
aab=dist/facsimile-$version-$build.aab
cp android/app/build/outputs/bundle/release/app-release.aab "$aab"
echo "$root/$aab"
echo "Upload it in Play Console (internal testing); this script doesn't upload."
