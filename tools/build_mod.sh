#!/usr/bin/env bash
set -euo pipefail

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
steam_root=${STEAM_ROOT:-"$HOME/.local/share/Steam"}
game_root=${WARGROOVE_ROOT:-"$steam_root/steamapps/common/Wargroove 2"}
proton=${WARGROOVE_PROTON:-"$steam_root/steamapps/common/Proton - Experimental/proton"}
cache=${XDG_CACHE_HOME:-"$HOME/.cache"}/wargroove-agent
prefix="$cache/packer-compatdata"
mkdir -p "$cache"
if [[ "${1:-}" == --help ]]; then
    printf 'Usage: %s [agent-name ...]\nSelect the named saved agents to include, or omit names to include all.\n' "$0"
    exit 0
fi
if [[ "${1:-}" == --all ]]; then shift; fi
# The shared packer prefix should have one active build at a time.
exec 9> "$cache/packer.lock"
flock 9
staging=$(mktemp -d "$cache/stage.XXXXXX")
output="$prefix/pfx/drive_c/users/steamuser/AppData/Roaming/Chucklefish/Wargroove2/mods/schnitty_ai"
log="$prefix/pfx/drive_c/users/steamuser/AppData/Roaming/Chucklefish/Wargroove2/mod_packer_mod.txt"

python3 "$repo/tools/agents.py" stage "$staging/schnitty_ai" "$@"

mkdir -p "$prefix"
cat > "$staging/run_packer.sh" <<'RUNNER'
#!/usr/bin/env bash
set -euo pipefail
export STEAM_COMPAT_DATA_PATH="$1"
export STEAM_COMPAT_CLIENT_INSTALL_PATH="$2"
export WINEDEBUG=-all
export WINEDLLOVERRIDES='mscoree,mshtml='
cd "$3/modpacker_bin"
"$4" run "$PWD/wargroove-mod-packer.exe" "Z:$5/schnitty_ai" &
proton_pid=$!
while kill -0 "$proton_pid" 2>/dev/null; do
    if [[ -f "$5/stop-packer" ]]; then
        # Stop the dedicated packer wineserver from the same Steam runtime
        # namespace in which it was started.
        wineserver="$(dirname "$4")/files/bin/wineserver"
        if [[ -x "$wineserver" ]]; then
            WINEPREFIX="$1/pfx" "$wineserver" -k 2>/dev/null || true
        fi
        kill "$proton_pid" 2>/dev/null || true
        wait "$proton_pid" 2>/dev/null || true
        exit 0
    fi
    sleep 0.25
done
wait "$proton_pid"
RUNNER
chmod +x "$staging/run_packer.sh"

# The GUI packer may stay open after copying its output. Wait until its
# installed files match the fresh staged files, then publish that exact build.
steam-run "$staging/run_packer.sh" "$prefix" "$steam_root" "$game_root" "$proton" "$staging" 9>&- > "$staging/packer.log" 2>&1 &
packer_pid=$!
cleanup_packer() {
    touch "$staging/stop-packer"
    for ((attempt=0; attempt<20; attempt++)); do
        if ! kill -0 "$packer_pid" 2>/dev/null; then
            wait "$packer_pid" 2>/dev/null || true
            return
        fi
        sleep 0.25
    done
    kill "$packer_pid" 2>/dev/null || true
}
trap cleanup_packer EXIT
packed=false
for ((attempt=0; attempt<120; attempt++)); do
    if [[ -s "$staging/schnitty_ai/assets/mod.dat" && -s "$staging/schnitty_ai/assets/modAssets.dat" ]] \
        && cmp -s "$staging/schnitty_ai/assets/mod.dat" "$output/mod.dat" \
        && cmp -s "$staging/schnitty_ai/assets/modAssets.dat" "$output/modAssets.dat"; then
        packed=true
        break
    fi
    if ! kill -0 "$packer_pid" 2>/dev/null; then break; fi
    sleep 1
done
if [[ "$packed" != true ]]; then
    cat "$staging/packer.log" >&2
    if [[ -f "$log" ]]; then tail -40 "$log" >&2; fi
    exit 1
fi
python3 "$repo/tools/agents.py" publish "$staging" "$staging/schnitty_ai/assets"
bash "${WARGROOVE_RELEASES_DIR:-$repo/releases}/latest.sh"
