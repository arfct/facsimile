#!/bin/sh
# Captures the raw App Store screenshot scenes from the iOS Simulator.
#
#   capture.sh <simulator-udid> <scratch-out-dir>
#
# Needs: the app built for testing from ios/ into $DD (see ios/README.md), the
# Shots project here built for testing into $DD_SHOTS, and a local server from
# server/ on $SERVER (`npx wrangler dev --port 8793`; with phone verification
# in the server, set VERIFY_DEV_CODE in .dev.vars and pass the code below).
# Writes every frame to the out dir; a person picks the frames and copies them
# into .artifact/app-store/<size>/ with finish.py. The simulator must be booted.
set -eu
U=$1; S=$2
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../../.." && pwd)
DD=${DD:-$HOME/.hermes/cache/scratch/facsimile-dd-assets}
DD_SHOTS=${DD_SHOTS:-$HOME/.hermes/cache/scratch/facsimile-dd-shots}
SERVER=${SERVER:-http://localhost:8793}
APP=$DD/Build/Products/Debug-iphonesimulator/Facsimile.app
ME=${ME:-+14155550142}   # this machine: NICHOLAS. One number per simulator: a claimed number is refused.
HER=+15105550188     # the sender: MARGOT
mkdir -p "$S"
shot() { xcrun simctl io "$U" screenshot "$S/$1.png" >/dev/null 2>&1; }

xcrun simctl status_bar "$U" override --time "9:41" --batteryState charged --batteryLevel 100 \
  --cellularBars 4 --wifiBars 3 --dataNetwork wifi --cellularMode active
xcrun simctl ui "$U" appearance light

# The sender's machine. A second run finds the number claimed and reuses the token.
if [ ! -s "$S/../margot.tok" ]; then
  curl -s -X POST "$SERVER/api/v1/machines" -H 'content-type: application/json' \
    -d "{\"name\":\"Margot\",\"number\":\"$HER\",\"kind\":\"bridge\",\"width\":384}" \
    | python3 -c "import sys,json;print(json.load(sys.stdin)['token'],end='')" > "$S/../margot.tok"
fi
T=$(cat "$S/../margot.tok")

# 1. The roll: the four bundled fixture sheets.
xcrun simctl install "$U" "$APP"
SIMCTL_CHILD_FACSIMILE_RESET=1 SIMCTL_CHILD_FACSIMILE_FIXTURES=1 SIMCTL_CHILD_FACSIMILE_SERVER=$SERVER \
SIMCTL_CHILD_FACSIMILE_MACHINE_NAME=Nicholas SIMCTL_CHILD_FACSIMILE_MACHINE_NUMBER=$ME \
  xcrun simctl launch --terminate-running-process "$U" com.artifact.facsimile
sleep 6
shot roll

# 2 and 3. A photo fax arrives: frames while it prints, then the finished print.
PID=$(uuidgen | tr A-Z a-z); FID=$(uuidgen | tr A-Z a-z)
curl -s -o /dev/null -X PUT "$SERVER/api/v1/photos/$PID" -H "authorization: Bearer $T" \
  -H 'content-type: image/jpeg' --data-binary "@$HERE/photo.jpg"
curl -s -o /dev/null -X POST "$SERVER/api/v1/faxes" -H "authorization: Bearer $T" -H 'content-type: application/json' \
  -d "{\"id\":\"$FID\",\"to\":[\"$ME\"],\"html\":\"<article><h1>The table is set</h1><p>Everything is out but the oil. That part is yours.</p><img src=\\\"photo:0\\\"></article>\",\"photos\":[\"$PID\"]}"
for i in 1 2 3 4 5 6 7 8; do shot "print-$i"; done
sleep 5
shot photo

# 4. The FAX sheet, filled in by the UI test. The recipient is the newest recent.
G=$(xcrun simctl get_app_container "$U" com.artifact.facsimile group.com.artifact.facsimile)
printf '[{"name":"Margot","number":"%s","label":"mobile"}]' "$HER" > "$G/recents.json"
xcrun simctl terminate "$U" com.artifact.facsimile || true
( cd "$HERE" && TEST_RUNNER_SHOTS_HOLD=20 xcodebuild -project Shots.xcodeproj -scheme Shots \
    -destination "platform=iOS Simulator,id=$U" -derivedDataPath "$DD_SHOTS" \
    test-without-building -only-testing:UITests/ComposeShot/testCompose > "$S/compose-test.log" 2>&1 ) &
for i in 1 2 3 4 5 6 7 8; do sleep 6; shot "compose-$i"; done
wait
xcrun simctl uninstall "$U" com.artifact.facsimile.shots.uitests.xctrunner || true
xcrun simctl uninstall "$U" com.artifact.facsimile.shots.host || true

# 5. The widget on the Home Screen, placed by the app's own UI test.
for try in 1 2 3; do
  if ( cd "$ROOT/ios" && TEST_RUNNER_FACSIMILE_PLACE_WIDGET=${WIDGET:-large} xcodebuild -project Facsimile.xcodeproj \
      -scheme Facsimile -destination "platform=iOS Simulator,id=$U" -derivedDataPath "$DD" \
      CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
      test-without-building -only-testing:FacsimileUITests/WidgetPlacementUITests/testPlaceWidget > "$S/place-$try.log" 2>&1 ); then break; fi
done
sleep 4
shot widget
