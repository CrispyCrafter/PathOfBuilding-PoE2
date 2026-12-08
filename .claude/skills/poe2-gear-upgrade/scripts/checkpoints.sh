#!/bin/sh
# checkpoints.sh <build.xml> <outdir> <level:points>... : levelling tree checkpoints that build on each other.
# The first starts from an empty tree (SCRATCH=1); each later one starts from the previous result and may refund at most
# MAXREFUND (default 2) nodes, so the trees form a path you can follow while levelling. Writes <outdir>/L<level>.xml.
# Points = passive points at that level (level - 1 + quest points). Env passed through: SKILL, LAMBDA (default 0.7, clear speed),
# SEC (default 150 per checkpoint), SEED, MINSTR, W. Runs one optimiser at a time through run.sh.
K=$(cd "$(dirname "$0")" && pwd); IN=$1; OUT=$2; shift 2
[ -f "$IN" ] && [ -n "$OUT" ] && [ $# -gt 0 ] || { sed -n 2,5p "$0"; exit 1; }
mkdir -p "$OUT"; prev=""
for cp in "$@"; do
	L=${cp%%:*}; P=${cp##*:}; src=${prev:-$IN}
	python3 -I -c 'import re,sys; s=open(sys.argv[1]).read(); s,n=re.subn(r"(<Build [^>]*?\blevel=\")\d+", r"\g<1>"+sys.argv[2], s, count=1); assert n==1, "no Build level"; open(sys.argv[3],"w").write(s)' "$src" "$L" "$OUT/in$L.xml" || exit 1
	echo "== level $L, $P points (from ${prev:-scratch})"
	if [ -z "$prev" ]; then
		FULL=1 SCRATCH=1 POINTS=$P LAMBDA=${LAMBDA:-0.7} SEC=${SEC:-150} "$K/run.sh" "$K/optimise_tree.lua" "$OUT/in$L.xml" "$OUT/L$L.xml" 2>&1 | tail -4
	else
		FULL=1 POINTS=$P MAXREFUND=${MAXREFUND:-2} LAMBDA=${LAMBDA:-0.7} SEC=${SEC:-150} "$K/run.sh" "$K/optimise_tree.lua" "$OUT/in$L.xml" "$OUT/L$L.xml" 2>&1 | tail -4
	fi
	[ -f "$OUT/L$L.xml" ] || { echo "level $L failed"; exit 1; }
	rm -f "$OUT/in$L.xml"; prev="$OUT/L$L.xml"
done
"$K/run.sh" "$K/report.lua" "$OUT"/L*.xml 2>&1 | grep -v guard
