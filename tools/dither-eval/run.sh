#!/usr/bin/env bash
# Regenerates the corpus, face corpus and extreme-tone set (if missing), baseline outputs, metrics, report.md,
# results.json and contact/ sheets.
#
#   tools/dither-eval/run.sh                       # baselines only
#   tools/dither-eval/run.sh --new "uv run --with torch --with numpy --with pillow python tools/gpu-dither/dither.py"
#   tools/dither-eval/run.sh --new path/to/outputs # <dir>/<width>/<name>.png
#   tools/dither-eval/run.sh --method other=CMD_OR_DIR --publish
#   tools/dither-eval/run.sh --split dev --quick --new CMD   # fast loop on the dev half (splits.json)
#   tools/dither-eval/run.sh --split test --new CMD --publish # final judgement on the held-out half
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
cd "$here/../.."
publish=0
quick=0
split=""
args=()
prev=""
for a in "$@"; do
  if [ "$a" = "--publish" ]; then publish=1; else args+=("$a"); fi
  [ "$a" = "--quick" ] && quick=1
  [ "$prev" = "--split" ] && split="-$a"
  prev="$a"
done
UV="uv run --with numpy --with pillow --with scipy --with scikit-image --with markdown --with mediapipe"
[ -f "$here/corpus/meta.json" ] || $UV python "$here/fetch_corpus.py"
[ -f "$here/corpus/faces/meta.json" ] || $UV python "$here/fetch_faces.py"
[ -f "$here/corpus/extremes/meta.json" ] || $UV python "$here/make_extremes.py"
if [ "$quick" = 1 ]; then
  # quiet: only the verdicts and the compact table; everything else goes to the log
  log="$here/out/quick$split.log"
  mkdir -p "$here/out"
  if ! $UV python "$here/evaluate.py" ${args[@]+"${args[@]}"} > "$log" 2>&1; then tail -40 "$log"; echo "failed; full log: $log"; exit 1; fi
  cat "$here/out/quick$split.txt"
else
  $UV python "$here/evaluate.py" ${args[@]+"${args[@]}"}
fi
# --quick never publishes; split runs publish their own sheets (contact-dev/, contact-test/)
if [ "$publish" = 1 ] && [ "$quick" = 0 ]; then previewer "$here/contact$split" "dither-eval$split"; fi
