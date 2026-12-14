#!/bin/sh
# Build phase of every target that ships in the app (Facsimile, the widget and
# the share extension): writes the build number (CFBundleVersion) and the
# commit (FacsimileCommit) into the built Info.plist, from git
# (scripts/build-number.sh). Every target reads the same HEAD, so the app and
# its extensions carry the same number, which App Store Connect requires.
#
# scripts/release.sh passes CURRENT_PROJECT_VERSION and FACSIMILE_COMMIT on
# the xcodebuild command line; then the Info.plist already holds them and
# this leaves them alone. An Xcode build (Debug, or an archive made in Xcode)
# gets the number of the commit it was built from. A dirty tree's build
# carries HEAD's number and commit too; only the release script refuses one.
set -eu

plist="$TARGET_BUILD_DIR/$INFOPLIST_PATH"
[ -z "${FACSIMILE_COMMIT:-}" ] || exit 0

if ! build=$("$SRCROOT/../scripts/build-number.sh" 2>/dev/null) \
    || ! commit=$(git -C "$SRCROOT" rev-parse HEAD 2>/dev/null); then
  # Outside a git checkout. A Release build must not go out unnumbered.
  if [ "$CONFIGURATION" = "Release" ]; then
    echo "error: no git checkout to number the build from; pass CURRENT_PROJECT_VERSION and FACSIMILE_COMMIT" >&2
    exit 1
  fi
  echo "warning: no git checkout; build number left at $CURRENT_PROJECT_VERSION"
  exit 0
fi

/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build" "$plist"
/usr/libexec/PlistBuddy -c "Delete :FacsimileCommit" "$plist" >/dev/null 2>&1 || true
/usr/libexec/PlistBuddy -c "Add :FacsimileCommit string $commit" "$plist"
