#!/bin/sh
# run.sh <abs path script.lua> [args...] : headless PoB script. lockf makes concurrent calls queue, guard.py caps memory and time.
R=$(cd "$(dirname "$0")/../../../.." && pwd); G=$(cd "$(dirname "$0")" && pwd)/guard.py
LJ="${LUAJIT:-$HOME/Documents/PathOfBuilding-SimpleGraphic/build/vcpkg_installed/arm64-osx-dynamic/tools/luajit/luajit}"
cd "$R/src" && LUA_PATH="$R/runtime/lua/?.lua;$R/runtime/lua/?/init.lua;;" LUA_CPATH="$R/runtime-macos/?.so;;" \
	exec lockf -k "$HOME/Library/Caches/pob-headless.lock" python3 -I "$G" "$LJ" "$@"
