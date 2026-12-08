#!/bin/sh
# tree_watch.sh : has upstream PoB gained a passive tree version we don't have? Read-only: fetches, never merges.
# Exit 0 = a newer tree is on origin/dev (pull it), 1 = nothing new, 2 = fetch failed.
R=$(cd "$(dirname "$0")/../../../.." && pwd); cd "$R" || exit 2
git fetch -q origin dev || exit 2
trees() { git show "$1:src/GameVersions.lua" | sed -n 's/^treeVersionList = { \(.*\) }/\1/p' | tr -d '" ' | tr ',' '\n'; }
mine=$(trees HEAD | tail -1); theirs=$(trees origin/dev | tail -1)
rel=$(gh release list -R PathOfBuildingCommunity/PathOfBuilding-PoE2 --limit 1 --json tagName,publishedAt -q '.[0] | "\(.tagName) \(.publishedAt[0:10])"' 2>/dev/null)
echo "local tree $mine, origin/dev tree $theirs, latest release ${rel:-unknown}, origin/dev is $(git rev-list --count HEAD..origin/dev) commits ahead"
if [ "$mine" != "$theirs" ]; then
	echo "NEW TREE $theirs on origin/dev. Recent tree commits:"
	git log --oneline -5 HEAD..origin/dev -- src/TreeData src/GameVersions.lua
	exit 0
fi
exit 1
