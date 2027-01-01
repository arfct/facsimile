#!/bin/sh
# Copies the Magic Cap sticker pack from the private arfct/magiccap into
# stickers/magiccap, which is git-ignored: the art stays out of
# this public repo. It is the pack that goes in Messages, as it is. A build
# with that folder shows it in place of stickers/facsimile. Run it
# before a build; scripts/release.sh does.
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
pack="$work/magiccap/stickers/MagicCap.xcstickers/Sticker Pack.stickerpack"
[ -f "$pack/Contents.json" ] || { echo "error: no sticker pack in arfct/magiccap at $ref" >&2; exit 1; }
# Without the .stickerpack: App Store Connect takes a folder named so for a
# bundle, and refuses the app for its missing Info.plist. This put it there before.
rm -rf "$root/stickers/magiccap" "$root/stickers/magiccap.stickerpack"
cp -R "$pack" "$root/stickers/magiccap"
echo "$(ls -d "$root"/stickers/magiccap/*.sticker | wc -l | tr -d ' ') stickers from arfct/magiccap $(git -C "$work/magiccap" rev-parse --short HEAD)"
