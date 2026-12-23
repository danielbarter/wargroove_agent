#!/usr/bin/env bash
set -euo pipefail
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
output=${1:-"$repo/simulation-results/schnitty-simulator.tar.gz"}
if [[ ! -f "$repo/.sim-data/manifest.json" || ! -f "$repo/.sim-data/rules.lua" || ! -d "$repo/.sim-data/lua" ]]; then
    printf 'Export the local rule bundle into .sim-data first.\n' >&2
    exit 1
fi
mkdir -p -- "$(dirname -- "$output")"
archive=$(mktemp -- "$output.XXXXXX")
trap 'rm -f -- "$archive"' EXIT
tar -czf "$archive" -C "$repo" simulator agents tools/simulate.sh .sim-data README.md
mv -- "$archive" "$output"
printf 'Simulator archive: %s\n' "$output"
