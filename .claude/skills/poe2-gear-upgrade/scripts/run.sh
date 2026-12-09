#!/bin/sh
# run.sh <abs path script.lua> [args...] : headless PoB script. A file lock makes concurrent calls queue, guard.py caps memory and time.
# LUAJIT overrides the interpreter (default: Mac SimpleGraphic build, or ~/.local/opt/luajit-pob on Linux).
R=$(cd "$(dirname "$0")/../../../.." && pwd); G=$(cd "$(dirname "$0")" && pwd)/guard.py
if [ "$(uname)" = Darwin ]; then
	LJ="${LUAJIT:-$HOME/Documents/PathOfBuilding-SimpleGraphic/build/vcpkg_installed/arm64-osx-dynamic/tools/luajit/luajit}"
	CP="$R/runtime-macos/?.so;;"; LOCK="lockf -k $HOME/Library/Caches/pob-headless.lock"
else
	# PoB needs LuaJIT at the commit SimpleGraphic pins (2460b3ff): '+=' and '#@' first lines. Distro/mise builds fail. See SKILL.md.
	LJ="${LUAJIT:-$HOME/.local/opt/luajit-pob/bin/luajit}"; CP=";;"; LOCK="flock ${XDG_CACHE_HOME:-$HOME/.cache}/pob-headless.lock"
fi
cd "$R/src" && LUA_PATH="$R/runtime/lua/?.lua;$R/runtime/lua/?/init.lua;;" LUA_CPATH="$CP" \
	exec $LOCK python3 -I "$G" "$LJ" "$@"
