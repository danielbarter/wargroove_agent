#!/usr/bin/env bash
set -euo pipefail

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
steam_root=${STEAM_ROOT:-"$HOME/.local/share/Steam"}
game_root=${WARGROOVE_ROOT:-"$steam_root/steamapps/common/Wargroove 2"}
proton=${WARGROOVE_PROTON:-"$steam_root/steamapps/common/Proton - Experimental/proton"}
cache=${XDG_CACHE_HOME:-"$HOME/.cache"}/wargroove-agent
prefix="$cache/packer-compatdata"
mkdir -p "$cache"
staging=$(mktemp -d "$cache/stage.XXXXXX")
output="$prefix/pfx/drive_c/users/steamuser/AppData/Roaming/Chucklefish/Wargroove2/mods/strong_ai"
log="$prefix/pfx/drive_c/users/steamuser/AppData/Roaming/Chucklefish/Wargroove2/mod_packer_mod.txt"
install_dir=${WARGROOVE_MODS_DIR:-"$steam_root/steamapps/compatdata/1346020/pfx/drive_c/users/steamuser/AppData/Roaming/Chucklefish/Wargroove2/mods"}

cp -a "$repo/strong_ai" "$staging/strong_ai"
cp "$game_root/modpacker_bin/template_mod/asset_manifest.yaml" "$staging/strong_ai/asset_manifest.yaml"

# PyYAML is already present in the Nix store on this machine. A normal
# Python environment with PyYAML installed works equally well.
if ! python3 -c 'import yaml' >/dev/null 2>&1; then
    for candidate in /nix/store/*-python3.*-pyyaml-*/lib/python*/site-packages; do
        if [[ -d "$candidate/yaml" ]]; then
            export PYTHONPATH="$candidate${PYTHONPATH:+:$PYTHONPATH}"
            break
        fi
    done
fi
python3 "$repo/tools/generate_game_rules.py" "$game_root/modpacker_bin/original_assets/config/gameplay" \
    "$staging/strong_ai/assets_src/lua/strong_ai/game_rules.lua"

mkdir -p "$prefix"
cat > "$staging/run_packer.sh" <<'RUNNER'
#!/usr/bin/env bash
set -euo pipefail
export STEAM_COMPAT_DATA_PATH="$1"
export STEAM_COMPAT_CLIENT_INSTALL_PATH="$2"
export WINEDEBUG=-all
export WINEDLLOVERRIDES='mscoree,mshtml='
cd "$3/modpacker_bin"
exec "$4" run "$PWD/wargroove-mod-packer.exe" "Z:$5/strong_ai"
RUNNER
chmod +x "$staging/run_packer.sh"

# The packer is a GUI program that may stay open after copying its output.
# Wait for this invocation's fresh output to match the staged archive.
touch "$staging/started"
steam-run "$staging/run_packer.sh" "$prefix" "$steam_root" "$game_root" "$proton" "$staging" > "$staging/packer.log" 2>&1 &
packer_pid=$!
trap 'kill "$packer_pid" 2>/dev/null || true' EXIT
packed=false
for ((attempt=0; attempt<120; attempt++)); do
    if [[ -s "$output/mod.dat" && -s "$output/modAssets.dat" && "$output/modAssets.dat" -nt "$staging/started" ]] \
        && cmp -s "$staging/strong_ai/assets/mod.dat" "$output/mod.dat" \
        && cmp -s "$staging/strong_ai/assets/modAssets.dat" "$output/modAssets.dat"; then
        packed=true
        break
    fi
    if ! kill -0 "$packer_pid" 2>/dev/null; then
        break
    fi
    sleep 1
done
if [[ "$packed" != true ]]; then
    cat "$staging/packer.log" >&2
    if [[ -f "$log" ]]; then tail -40 "$log" >&2; fi
    exit 1
fi
mkdir -p "$install_dir"
new_dir=$(mktemp -d "$install_dir/.strong_ai.XXXXXX")
cp "$output/mod.dat" "$output/modAssets.dat" "$new_dir/"
mkdir -p "$install_dir/strong_ai"
mv "$new_dir/mod.dat" "$new_dir/modAssets.dat" "$install_dir/strong_ai/"
rmdir "$new_dir"
# Keep the build log in the staging directory for diagnosis.
printf 'Installed Strong AI in %s/strong_ai\n' "$install_dir"
