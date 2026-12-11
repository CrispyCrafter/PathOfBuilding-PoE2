---
name: poe2-gear-upgrade
description: Find the best Path of Exile 2 gear upgrades for a budget by testing live trade listings in this repo's Path of Building, headless, and optimise single- or dual-weapon-set passive trees and support gems. Use when the user asks what to buy, whether to upgrade gear, how to spend currency, how to respec or place passives (including Weapon Set 1/2 trees), which support gems to run, or to re-pull their PoE2 character.
---

# PoE2 gear upgrades

Pull the character, fetch trade listings, score them all in PoB in one process, and find the best kit within budget.

## Safety: read first

- Run Lua **only** through `scripts/run.sh`. It queues concurrent calls (one PoB at a time) and `guard.py` kills a run over 2.5 GB (`MAXMB`) or 900 s (`MAXSEC`). On 2026-11-23 unguarded runs reached 23-30 GB each, four at once, and the 16 GB Mac panicked.
- Never call `H.load` per item. Each load costs hundreds of MB. Use `H.parseItem` with `H.try` (one item) or `H.tryAll` (several). `pobh.lua` refuses more than 6 loads.
- A normal run peaks around 300-550 MB. Anything near 1 GB is a leak: stop and find it.
- Do not background or parallelise these runs.

## Linux setup (once per machine)

`run.sh` and the Python scripts work on macOS and Linux. On Linux, PoB needs LuaJIT at the commit SimpleGraphic pins (`2460b3ff`); Arch and mise LuaJIT builds fail (`+=` syntax, or the `#@` first line). Build it into `~/.local/opt/luajit-pob` (plain `make`, about 30 s), then compile `lua-utf8.so` from starwing/luautf8 0.1.6 into `~/.local/opt/luajit-pob/lib/lua/5.1/`: `gcc -O2 -shared -fPIC -I$P/include/luajit-2.1 lutf8lib.c -o ...`. The native GUI (`runtime-linux/PathOfBuilding src/Launch.lua`, built from SimpleGraphic branch `linux-port`) runs in dev mode, so builds and the login live in `src/Builds/` and `src/Settings.xml`; the scripts look there first (override with `POB_SETTINGS`).

## Steps

Set `K` to this skill's `scripts` folder (absolute) and `W` to a working folder in the session scratchpad with `import/` and `q/` inside. Pass absolute paths: `run.sh` changes into `src/`. Read the user's goals from memory first (main skill, exclusions, whether ES matters).

1. **Pull** (read-only, uses PoB's saved login; on 401 ask the user to log in from PoB's Import tab):
   `python3 -I $K/pull.py <character> $W/import/char.json`
2. **Import** onto a copy, never over the user's build (`new` instead of a build file for a fresh character with no PoB build):
   `$K/run.sh $K/import.lua "<their build>.xml" $W/import/char.json $W/import/now.xml`
3. **Base with the cheap fixes**, so a purchase has to beat them (20% quality, `RUNE` in empty sockets, default Greater Desert Rune; in 1.0 Storm runes on staves give 12-18% extra lightning, so try `RUNE="Greater Storm Rune"`; `Slot!` also replaces existing runes):
   `$K/run.sh $K/mkbase.lua $W/import/now.xml $W/import/base.xml 'Helmet!' Boots`
4. **Queries**: `SKILL=Spark EHPW=1 NOMIN=1 $K/run.sh $K/genq.lua $W/import/base.xml $W/q <maxEx> <charLevel> 1 Helmet "Body Armour" Gloves Belt Amulet "Ring 1" "Weapon 1"`, then Boots separately with `MSMIN=25` (minimum movement speed). "Ring 1" listings are tried in both ring slots.
5. **Listings**, several price caps so cheap pieces compete (about 4 minutes, rate limited):
   `python3 -I $K/trade_search.py $W/q "<league>" 20 30,120,295,590`
6. **Score and combine** (`RATES` from price.py's `poe.ninja:` line or the user; `RESCAP=1` keeps fire/cold/lightning at min(current, 75); `JEWELS=<node ids>` adds jewel sockets, using a `Jewel <id>` query made with genq):
   `RESCAP=1 SKILL=Spark MINSTR=45 RATES="divine=400,chaos=21.75" SAVE=$W/import/kit.xml $K/run.sh $K/upgrade.lua $W/import/base.xml $W/q <budgetEx>`
   Run it at the full budget and at about half and two thirds: the cheaper kit is often nearly as good.
7. **Links, and check they are still listed**: `python3 $K/links.py $W/q "<league>" <listing id prefix>...`
8. **Price the outgoing kit, every time gear is recommended** (the user asked for this on 2026-11-24): `python3 $K/price.py "<league>" $W/import/char.json Belt Amulet ...` for each piece a purchase replaces. Report each price and the net cost (new pieces minus outgoing). `tab:Store` as the source prices their shop tab.
   It shows asking prices, so sanity-check: if only 10-20 listings match, also search one or two mods looser. A price landing on exactly 1 chaos is the listing floor, so quote it in chaos.
9. Keep only two builds in PoB's folder: the user's base (`Sorcerer.xml`, never overwrite it) and one `Sorcerer - Experiment.xml`, overwritten each time. Put other variants in the scratchpad and report them in a table.

## upgrade.lua settings (environment)

- `RATES`: the user's own currency rates in exalts. Trade's price filter uses different rates, so the script re-filters.
- `W`: weights for sustained DPS, ES, EHP, recharge rate (`rc / es`, %/s), item rarity (default `1,0.3,1,0.4,0`, log-scaled; low-ES builds `< 100` add a 150 ES offset). Sustained DPS = DPS x min(1, mana recovery / cost).
- `DPSFLOOR` (default 1): kits may not drop below this share of current sustained DPS.
- `MINSTR`: Strength needed by things PoB's requirement check ignores, such as a weapon-swap talisman.
- `START="Gloves=<id>,Boots=<id>"`: also climb from a known kit; always pass one when there is one (without it the search settled at 50 when the old kit scored 89). `PAIRS=1` also tries changing two slots at once (about 150 s).
- Item rarity: fifth `W` weight (0.6 worked). Add a `count` stat group with explicit and implicit `stat_3917489142` to the queries, and cut the weights to 14 or the trade site rejects them as too complex. Put the kit's own listings into the same results files. Check which runes fix overcapped or short resistances afterwards.
- `TOP` rows per slot, `SEEDS` beam seeds to recalculate, `RAW=1` to skip the quality and rune assumption.

Method: keep Pareto-front listings per slot plus top value, DPS, raw pool (ignoring single-slot resist dips), resist, mana, and attribute pieces so multi-slot rebalancing survives; beam search on single-item scores for seeds; then hill climb from up to 5 distinct top seeds (differing by 2+ slots) + empty kit using full recalculations, ranking feasible kits strictly above infeasible ones. Climbing from one start got stuck (239 against 272).

## Support gems: gems.lua

`SKILL=Spark MINSTR=45 LAMBDA=0.3 SEC=240 SEED=1 $K/run.sh $K/gems.lua <build.xml> <out.xml>` (about 550 MB; screening takes ~50 s on a full 10-group build, so use `SEC >= 120`, default `240`).

- Searches support gems across all enabled skill groups simultaneously using the same objective (`W` default `1,0.3,1,0.4,0.4`, relative ES recharge rate `rc / es`) and constraints (attributes, `MINSTR`, `DPSFLOOR`) plus Spirit, one support per family per group, and the lineage limit.
- Preserves each starting gem's level/quality when restored and tests swapped candidates at the slot's existing quality.
- Screening keeps top `TOPK` (12) supports per position by penalised score plus top unpenalised, raw DPS, mana-headroom, and Spirit-saving supports so 2-gem synergies (e.g., freeing Spirit in one group to spend in another) survive into `sweep` and `kicks`. Feasible setups strictly beat infeasible ones throughout, including during `MINGAIN` (0.1) reversion.
- Env: `GROUPS` (comma-separated active skill names to restrict search), `STUNW` (weight on sustained Heavy Stun Buildup/s blended into offence, default `0`), `NOLINEAGE=1`, `CFG="Var=val,..."`, `EXCLUDE`, `INIT`, `TOPK`, `MINGAIN`.

## Passive tree: optimise_tree.lua

`SKILL=Spark MINSTR=45 LAMBDA=0.3 SEC=170 MAXREFUND=5 SEED=1 $K/run.sh $K/optimise_tree.lua <build.xml> <out.xml>` (about 560 MB, about 1.3 ms per tree, 180,000 trees in 240 s)

- Optimise gear first, then the tree on the chosen kit (and `gems.lua` for supports).
- `LAMBDA` is the DPS weight against defence (0.3 survival, 0.5 balanced, 0.9 DPS). `W` defaults to `1,0.3,1,0.4,0.4` (sustained DPS, ES, EHP, relative ES recharge `rc / es`, recharge start; low-ES builds `< 100` add a 150 ES offset). `STUNW` (default `0`) blends sustained Heavy Stun Buildup/s (`HeavyStunBuildupAvg * Speed * sustain`) into the offensive objective. `MAXREFUND` limits refunds; attribute switches are not counted.
- Run 2-3 `SEED`s, then once more with `INIT=<earlier results>` (comma-separated). One seed is not enough: results vary a lot.
- **Full respec: `SCRATCH=1`** starts with no nodes, grows only from the class start's own nodes, has no refund cost, allows keystones and lets the jewel move to another socket. `SEC=240`, 3 or more seeds, then one run with `INIT=` those results. Measured: 36.6, 36.4, 14.5 by seed, 37.9 after breeding; it found almost the same tree as the best anchored search (5 of 83 nodes differ). Run one search at a time and report after each; the user asked for feedback between runs.
- Speed (2026-11-24, 3.3 to about 1.3 ms): PoB's calculator is called with `{skills=true}` so the gem setup is reused, and the GC pause is 200. Checked identical on 1,000 random trees and all 4,009 single nodes except Necromantic Talisman (banned); the final tree is re-checked with the full calculation. Tried and dropped: switching off other skill groups (20% faster, 12 of 700 wrong).
- Level ahead: set the Build `level` in a copy and pass `POINTS`. At level 80 (98 points) three seeds scored 19.61, 19.68, 19.52, and 19.75 after breeding.
- `MODE=greedy` is the old method, as a baseline. `WIDE=1` maps the whole frontier but is weaker per point.
- **Weapon-set co-optimisation: `MODE=ws`** (or setting `SKILL2`, dispatched to `optimise_ws.lua`): jointly optimises three disjoint node sets (`s0` shared trunk, `s1` WS1-only, `s2` WS2-only) respecting PoE2's rules (Keystones/Jewel Sockets in `s0` only, `s0`, `s0 U s1`, and `s0 U s2` all connected, `|s0| + max(|s1|, |s2|) <= POINTS`, `max(|s1|, |s2|) <= WS_POINTS`). Uses two calculators and separate caches (`cache1`/`cache2`) so branch-only moves cost 1x eval, scores offence as `w1*d1 + w2*d2` and defence as `min(f1, f2)`, and verifies both weapon sets on apply, save, and reload.
  - Usage: `MODE=ws FULL=1 SKILL="Permafrost Bolts" SKILL2="Fragmentation Rounds" WS1_ONLY="Herald of Ash" WS2_ONLY="Shard Scavenger" WSW="0.35,0.65" FREEZEW1=0.6 W="1,0,1,0,0" LAMBDA=0.5 SEC=180 SEED=1 $K/run.sh $K/optimise_tree.lua <build.xml> <out.xml>`
  - Env: `SKILL` (WS1), `SKILL2` (WS2), `WS1_ONLY` / `WS2_ONLY` (comma-separated aura/skill names active only on that weapon set), `WSW` (offence weights, default `0.35,0.65`), `WS_POINTS` (max WS points, default current or `24`), `FREEZEW1`, `PINW1`, `SPEEDW1`, `STUNW1`, `FREEZEW2`, `STUNW2`, `DPSFLOOR1` / `DPSFLOOR2`.
- Always read the node list. PoB counts some conditional nodes as always on; add patterns to the list in the script when one slips through.

Measured on 2026-11-23, same kit, about 150-170 s per seed, higher is better (score: sustained DPS + 0.6 ES + EHP + 0.4 recharge + 0.4 start): greedy 20.1; first annealer 32.4, 33.6; tuned annealer 25.8, 34.4; evolve (population of 8) 34.7, 38.8, 23.9; 20 niches (WIDE) 25.4, 25.6, 25.3; 20 niches with relaxed constraints 20.4, 25.6, 22.4; one niche with long chains (current) 33.3, 26.9, 31.3; warm started from all of them 38.8, 38.8. The annealer and evolve modes were removed. Hard DPS-floor penalties wall off clusters that need many points first, so constraints are relaxed early in each chain.

## Traps

- PoB's comparison calculator keeps skills granted by the replaced item (a staff's Sigil of Power), so weapons are scored by equipping them. It overstated one staff by 14%.
- PoB reuses freed item ids, so parsed items get their own. Without that, pieces overwrite each other in a kit.
- Only items in `itemOrderList` are written when saving.
- The self-checks in `upgrade.lua` caught all three. Do not remove them; if one fires, fix the cause before reporting numbers.
- The score cannot see some unique effects (for example Prayers for Rain: recharge not interrupted by damage). Say so when a kit drops one.
- Check the Int margin on the chosen kit: each socketed blue support raises the requirement by 5.
- On attack builds, `gems.lua` may pick PoB-conditional cheese supports (`Hit and Run`, `Zerphi's Infamy`) that assume 100% uptime; exclude them via `EXCLUDE`. Pass `W="1,0,1,0,0"` for non-ES builds, and `FULL=1` if `{skills=true}` fast mode trips a self-check (e.g. `mhF` drift on life/armour builds).

## League start (1.0 and later): new character, no PoB build yet

Goal as of 2026-12-08: speedrun the 1.0 league with a new Spark Stormweaver; see memory. Levelling plan page: https://claude.ai/artifact/NekphysiucBXqfebCDwFLb (artifact af55701c-effa-4665-9738-11cc4e1b2278).

1. **Has PoB got the new tree?** `$K/tree_watch.sh` (read-only fetch from `upstream` if configured, else `origin`; exit 0 = a newer tree version is available). If so, ask the user before `git fetch upstream dev && git rebase upstream/dev`. Without the new tree, tree output is for the old tree and must not be followed.
2. **Template before the character exists**: `GEMLVL=10 $K/run.sh $K/new_build.lua $W/sw.xml Sorceress Stormweaver 12 Spark "Controlled Destruction" "Pierce I"` (class and ascendancy names as PoB's tree has them; it asserts every gem is known; run it on the new tree data to catch renamed gems such as Elemental Penetration).
3. **Levelling checkpoints**: `$K/checkpoints.sh $W/sw.xml $W/cp 12:<pts> 24:<pts> 36:<pts> 50:<pts> 65:<pts>` (points = level - 1 + quest points so far; 1.0's quest points are unknown until launch, so ask or read them off the character). The first is from scratch, each next one grows from the previous with at most `MAXREFUND` (2) refunds, so they form a followable path. `LAMBDA` 0.7 by default (clear speed). About 1 minute per checkpoint at `SEC=60`; 150 s default.
   It sets `FULL=1` on the optimiser: reusing the gem setup (the fast path) misses gem requirement changes on fresh low-level builds (self-check caught reqInt 5 vs 65 on 2026-12-08). Keep FULL=1 for any build under about level 40 or with no gear.
   A template has no gear, so DPS and mana numbers are only relative. Once the character exists, pull it, `import.lua new ...`, and rerun the checkpoints from its real gear and level.
4. **Gear in a new league**: the steps above, with the new league name in trade_search/links/price and `RATES` from price.py. Early on, budgets are small: run upgrade.lua at the user's whole currency and at a third of it.
5. 1.0 caster-relevant patch notes, with line numbers: `reference/1.0-caster-notes.md` (the full text was in the session scratchpad only). Check them before trusting pre-1.0 assumptions (crit chance mostly removed from the tree, Spark hit cooldown 1 s, Orb of Storms tier 5, Penetration supports merged into Elemental Penetration, skill-level caps lowered).

optimise_tree.lua fixes from 2026-12-08: score divisors floored at 1 (a build with no ES or recharge scored infinity), and trees over the point budget are infeasible (jumps could force a cluster further than the budget; at 12 points a 45-point tree was saved).

Optimiser fixes from 2026-12-09 (`optimise_tree.lua`, `gems.lua`, `upgrade.lua`):
- **Feasibility**: feasible trees strictly outrank infeasible ones in `localSearch`, `offer`, `polish`, and final selection (which now checks `c.s`, `c.pop`, and `front` so an infeasible tree can never hijack the leader or get saved).
- **Objective**: recharge rate is relative (`rc / es`) with default `W` ES weight `0.3` (prevents triple-counting ES across `es + ehp + rc`), plus an additive 150 ES baseline when `base.es < 100`.
- **Proxy & exploration**: full-tree startup `values()` scan blends raw DPS + mana headroom + resist/attribute steering signals so the `sustain` cliff doesn't blind `grow`/`jump` to cast speed or mana nodes; tests Str/Dex/Int separately and fixes `flip()` to switch uniformly without no-ops; fixes `SCRATCH=1` socket double-counting; includes allowed Keystones as jump targets; loop-breaking BFS-ball fallback in `cut()`; amortised twig-value `prune()` and component-biased branch `cross()`; scaled niche diversity (`max(8, 18% budget)`); warmer annealing (`T0=3.0`) relaxing `MAXREFUND` with `mu` and unlocking forced `keep` clusters at 60%; complementary DPS/defence Phase 1 scan; and `polish` fills unused points, tries all 3 attributes, and runs 2-for-2 twig swaps.

Weapon-set co-optimisation added 2026-12-11 (`optimise_ws.lua`, `optimise_tree.lua`, `pobh.lua`):
- `MODE=ws` (or `SKILL2=...`) dispatches to `optimise_ws.lua`, jointly optimising `(s0, s1, s2)` with dual calculators/caches, `WS1_ONLY`/`WS2_ONLY` aura toggles, `FREEZEW1`/`PINW1`/`SPEEDW1`/`STUNW1` combo-enabler weights, `min(f1, f2)` defence floor, and full apply/save/reload self-checks on both weapon sets.
- `pobh.lua` `H.measure` now records `freezeHit`/`freeze`, `pinHit`/`pin`, and `speed`.
