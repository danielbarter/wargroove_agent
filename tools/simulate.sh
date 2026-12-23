#!/usr/bin/env bash
set -euo pipefail
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
lua_bin=${LUA_BIN:-}
if [[ -z "$lua_bin" ]]; then
    for candidate in lua5.3 lua5.4 lua; do
        if command -v "$candidate" >/dev/null 2>&1; then lua_bin=$(command -v "$candidate"); break; fi
    done
fi
if [[ -z "$lua_bin" ]]; then
    for candidate in /nix/store/*-lua-5.4.7/bin/lua; do
        if [[ -x "$candidate" ]]; then lua_bin=$candidate; break; fi
    done
fi
if [[ -z "$lua_bin" ]]; then printf 'Install Lua 5.3 or 5.4, or set LUA_BIN.\n' >&2; exit 1; fi
cd "$repo"
exec "$lua_bin" simulator/cli.lua "$@"
