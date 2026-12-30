#!/bin/sh
# Copies the Magic Cap stickers from the private arfct/magiccap into
# stickers/magiccap, which is git-ignored: the art stays out of this public
# repo. A build with that folder shows those stickers in place of the ones in
# stickers/. Run it before a build; scripts/release.sh does.
#
#   scripts/fetch-stickers.sh [ref]     default main
#
# Needs gh signed in to an account that can read arfct/magiccap.
set -eu
ref=${1:-main}
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
gh repo clone arfct/magiccap "$work/magiccap" -- -q --depth 1 --branch "$ref"
[ -f "$work/magiccap/fax/stickers.json" ] || { echo "error: no fax/stickers.json in arfct/magiccap at $ref" >&2; exit 1; }
rm -rf "$root/stickers/magiccap"
mkdir -p "$root/stickers/magiccap"
cp "$work"/magiccap/fax/*.png "$work/magiccap/fax/stickers.json" "$root/stickers/magiccap/"
echo "$(ls "$root"/stickers/magiccap/*.png | wc -l | tr -d ' ') stickers from arfct/magiccap $(git -C "$work/magiccap" rev-parse --short HEAD)"
