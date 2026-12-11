-- gems.lua <build.xml> [out.xml] : search the supports of every skill group at once (each group keeps its number of support sockets).
-- Same score as optimise_tree (log sustained DPS vs defence, LAMBDA, W), same constraints (attributes, MINSTR, DPSFLOOR) plus Spirit,
-- one gem per support family in a group, and the lineage limit. Supports elsewhere count through what they do to the main skill
-- (exposure, shock, curses, auras, Int); a secondary skill's own damage does not count, so a group only changes when the score gains.
-- Method: iterated local search. Sweep every support position against every compatible support (first improvement), then perturb the
-- best by a few random swaps and sweep again, until SEC. A screening pass first keeps the TOPK (12) best supports per position. Env: SKILL, SEC (240), SEED (1), LAMBDA (0.3), W, MINSTR, DPSFLOOR,
-- EXCLUDE (support names or families, default Ambrosia,Lifetap,Elemental Focus,Blood Magic,Extraction), GROUPS (skill names to search, default all gem groups), NOLINEAGE=1, CFG (config var=value list), INIT (earlier result xml to start from).
local ARGS, SELF = { ... }, arg[0]
local H = dofile(SELF:gsub("[^/]+$", "") .. "pobh.lua")
local function env(n, d) return tonumber(os.getenv(n) or d) end
local SEC, FLOOR, MINSTR, LAM, STUNW = env("SEC", 240), env("DPSFLOOR", 1), env("MINSTR", 0), env("LAMBDA", 0.3), env("STUNW", 0)
math.randomseed(env("SEED", 1)); for _ = 1, 10 do math.random() end
local w = {} for x in (os.getenv("W") or "1,0.3,1,0.4,0.4"):gmatch("[^,]+") do w[#w + 1] = tonumber(x) end
local excluded = {} for x in (os.getenv("EXCLUDE") or "Ambrosia,Lifetap,Elemental Focus,Blood Magic,Extraction"):gmatch("[^,]+") do excluded[x] = true end
local only = os.getenv("GROUPS") and {} for x in (os.getenv("GROUPS") or ""):gmatch("[^,]+") do only[x] = true end

H.load(ARGS[1]); H.setMainSkill(os.getenv("SKILL") or "Spark")
for k, v in (os.getenv("CFG") or ""):gmatch("([%w_]+)=([^,]+)") do H.setConfig(k, tonumber(v) or v) end -- CFG="SecondsSinceInevitableCrit=2": PoB config values the search should assume
H.recalc()
local data, tab, calc = build.data, build.skillsTab, build.calcsTab:GetMiscCalculator()
local function measure() local o = calc({}); local m = H.measure(o); m.spirit = o.SpiritUnreserved or 0; return m end

-- support positions: { group, index, compatible gem ids }
local supports = {} for id, g in pairs(data.gems) do
	local ge = g.grantedEffect
	if ge and ge.support and not excluded[g.name] and not excluded[g.gemFamily or ""] and not excluded[(g.name:gsub(" [IV]+$", ""))] and not (os.getenv("NOLINEAGE") and ge.isLineage) then supports[#supports + 1] = id end
end
table.sort(supports)
local pos, groups = {}, {}
for gi, grp in ipairs(tab.socketGroupList) do
	local act = grp.displaySkillList and grp.displaySkillList[1]
	local name = act and act.activeEffect.grantedEffect.name
	if grp.enabled ~= false and not grp.source and act and act.activeEffect.gemData and (not only or only[name]) then
		local compat = {} for _, id in ipairs(supports) do
			if calcLib.canGrantedEffectSupportActiveSkill(data.gems[id].grantedEffect, act) then compat[#compat + 1] = id end
		end
		groups[#groups + 1] = { g = grp, name = name }
		for i, gem in ipairs(grp.gemList) do
			if gem.gemData and gem.gemData.grantedEffect.support and gem.enabled ~= false then pos[#pos + 1] = { grp = grp, i = i, compat = compat, gname = name } end
		end
	end
end
assert(#pos > 0, "no support positions found")
local gkey = {} for i, g in ipairs(groups) do gkey[g.g] = i end

-- PoB writes the summoned minion onto gem instances during calcs and never clears it when a support is swapped out; stale tags
-- (Living Lightning) spread to every group and made later runs build phantom minions (tree search: 560 MB -> 2.5 GB). Restore them.
local MF = { "skillMinion", "skillMinionCalcs", "skillMinionItemSet", "skillMinionItemSetCalcs", "skillMinionSkill", "skillMinionSkillCalcs" }
local orig = {} for _, g in ipairs(groups) do for _, gem in ipairs(g.g.gemList) do orig[gem] = {} for _, f in ipairs(MF) do orig[gem][f] = gem[f] end end end
local function clean(grp) for _, gem in ipairs(grp.gemList) do for _, f in ipairs(MF) do gem[f] = orig[gem][f] end end end
local origGem = {} for k, p in ipairs(pos) do local g = p.grp.gemList[p.i]; origGem[k] = { id = g.gemId, level = g.level, quality = g.quality or 0 } end
local function current() local s = {} for k, p in ipairs(pos) do s[k] = p.grp.gemList[p.i].gemId end return s end
local function apply(s)
	local touched = {}
	for k, p in ipairs(pos) do local gem = p.grp.gemList[p.i]
		if gem.gemId ~= s[k] then local gd = data.gems[s[k]]
			local og = origGem[k]
			gem.gemId, gem.nameSpec, gem.skillId = s[k], gd.name, gd.grantedEffectId
			if s[k] == og.id then gem.level, gem.quality = og.level, og.quality
			else gem.level, gem.quality = gd.naturalMaxLevel or 1, og.quality end
			touched[p.grp] = true
		end
	end
	for grp in pairs(touched) do clean(grp); tab:ProcessSocketGroup(grp) end
end
-- rule checks PoB itself only warns about: one per family per group, lineage count
local maxLineage = 1
do local cnt = {} for _, id in ipairs(current()) do if data.gems[id].grantedEffect.isLineage then cnt[id] = (cnt[id] or 0) + 1; maxLineage = math.max(maxLineage, cnt[id]) end end end
local function legal(s)
	local fam, lin = {}, {}
	for k, p in ipairs(pos) do local gd = data.gems[s[k]]
		local f = gkey[p.grp] .. "|" .. (gd.gemFamily or gd.name)
		if fam[f] then return false end; fam[f] = true
		if gd.grantedEffect.isLineage then lin[s[k]] = (lin[s[k]] or 0) + 1; if lin[s[k]] > maxLineage then return false end end
	end
	return true
end

local base = measure()
local esOff = base.es < 100 and 150 or 0
local function rcRate(m) return m.es >= 10 and (m.rc / m.es) or (base.es < 100 and 0.125 or 0.01) end
local ref = { sdps = math.max(base.sdps, 1), stun = math.max(base.stun, 1e-4), es = base.es + esOff, ehp = math.max(base.ehp, 1), rc = math.max(rcRate(base), 0.01), dl = math.max(base.dl, 0.1) }
local wd, wf = 1 + STUNW, w[2] + w[3] + w[4] + (w[5] or 0)
local cache, evals = {}, 0
local function score(s)
	local key = table.concat(s, ",")
	local c = cache[key]
	if c then return c.v, c.p, c.m, c.raw end
	if not legal(s) then cache[key] = { v = -1e9, p = 1e9, raw = -1e9 } return -1e9, 1e9, nil, -1e9 end
	apply(s); local m = measure(); evals = evals + 1
	local d = 100 / wd * (math.log(math.max(m.sdps, 1) / ref.sdps) + (STUNW > 0 and STUNW * math.log(math.max(m.stun, 1e-4) / ref.stun) or 0))
	local f = 100 / wf * (w[2] * math.log(math.max(m.es + esOff, 1) / ref.es) + w[3] * math.log(math.max(m.ehp, 1) / ref.ehp) + w[4] * math.log(math.max(rcRate(m), 0.01) / ref.rc) - (w[5] or 0) * math.log(math.max(m.dl, 0.1) / ref.dl))
	local p = 5 * (math.max(0, (m.reqInt or 0) - m.int) + math.max(0, (m.reqStr or 0) - m.str) + math.max(0, (m.reqDex or 0) - m.dex))
		+ math.max(0, MINSTR - m.str) * 5 + math.max(0, FLOOR - 0.001 - m.sdps / ref.sdps) * 400 + math.max(0, -m.spirit) * 5
	local raw = LAM * d + (1 - LAM) * f
	local v = raw - p
	cache[key] = { v = v, p = p, m = m, raw = raw }
	return v, p, m, raw
end
local function better(va, pa, vb, pb)
	local fa, fb = (pa or 1) == 0, (pb or 1) == 0
	if fa ~= fb then return fa end
	return va > vb + 1e-6
end

local start = current()
local function sweep(s, v, p, deadline)
	local improved = true
	while improved and os.clock() < deadline do
		improved = false
		local order = {} for k = 1, #pos do order[k] = k end
		for k = #order, 2, -1 do local j = math.random(k); order[k], order[j] = order[j], order[k] end
		for _, k in ipairs(order) do
			local old, bestId, bestV, bestP = s[k], s[k], v, p
			for _, id in ipairs(pos[k].compat) do
				if id ~= old then
					s[k] = id; local nv, np = score(s)
					if better(nv, np, bestV, bestP) then bestId, bestV, bestP = id, nv, np end
				end
			end
			s[k] = bestId; if bestId ~= old then v, p, improved = bestV, bestP, true end
			if os.clock() > deadline then break end
		end
	end
	return s, v, p
end
local function copy(s) local c = {} for k, x in ipairs(s) do c[k] = x end return c end

local t0 = os.clock()
local v0, p0 = score(start)
print(("%d groups, %d support positions, %d supports, start score %.2f"):format(#groups, #pos, #supports, v0))
local best, bestV, bestP = copy(start), v0, p0
for path in (os.getenv("INIT") or ""):gmatch("[^,]+") do -- seed from an earlier result: read its gems by group skill and position
	local f = assert(io.open(path)); local x = f:read("*a"); f:close()
	local s = copy(start) -- ponytail: matches groups by order in the file, fine for results of this script on the same build
	local list = {} for grp in x:gmatch("<Skill [^>]*>(.-)</Skill>") do local gl = {} for n in grp:gmatch('<Gem [^>]-nameSpec="([^"]+)"') do gl[#gl + 1] = n end list[#list + 1] = gl end
	for k, p in ipairs(pos) do for gi, g in ipairs(tab.socketGroupList) do if g == p.grp and list[gi] and list[gi][p.i] then
		for _, id in ipairs(p.compat) do if data.gems[id].name == list[gi][p.i] then s[k] = id end end end end end
	local v, p = score(s); if better(v, p, bestV, bestP) then best, bestV, bestP = s, v, p end
end
-- screen: keep TOPK by penalised score PLUS top unpenalised, raw DPS, mana-headroom, and Spirit-saving supports so 2-gem synergies survive
local TOPK = env("TOPK", 12)
for k, p in ipairs(pos) do
	local s, sc = copy(start), {}
	for _, id in ipairs(p.compat) do
		s[k] = id; local v, _, m, raw = score(s)
		if m then sc[#sc + 1] = { id = id, v = v, raw = raw, dps = m.dps, stun = m.stun, mana = m.manaRec / math.max(m.manaCost, 0.1), spirit = m.spirit } end
	end
	local keep, seen = {}, {}
	local function take(field, n)
		table.sort(sc, function(a, b) return a[field] > b[field] end)
		for i = 1, math.min(n, #sc) do local id = sc[i].id; if not seen[id] then seen[id] = true; keep[#keep + 1] = id end end
	end
	take("v", TOPK); take("raw", 4); take("dps", 3); take("mana", 3); take("spirit", 2)
	if STUNW > 0 then take("stun", 4) end
	if not seen[start[k]] then keep[#keep + 1] = start[k] end
	p.compat = keep
end
print(("screened in %.0fs (%d evals), ~%d candidates per position"):format(os.clock() - t0, evals, #pos[1].compat))
local cur, curV, curP = sweep(copy(best), bestV, bestP, t0 + SEC)
if better(curV, curP, bestV, bestP) then best, bestV, bestP = copy(cur), curV, curP end
local kicks = 0
while os.clock() - t0 < SEC do
	kicks = kicks + 1
	local s = copy(best)
	for _ = 1, math.random(2, 4) do local k = math.random(#pos); s[k] = pos[k].compat[math.random(#pos[k].compat)] end
	local v, p = score(s)
	s, v, p = sweep(s, v, p, t0 + SEC)
	if better(v, p, bestV, bestP) then best, bestV, bestP = copy(s), v, p; print(("  kick %d: score %.2f (%.0fs)"):format(kicks, v, os.clock() - t0)) end
end

-- minimal change set: put back any changed position whose change is worth less than MINGAIN (0.1 score), without losing feasibility
local MINGAIN = env("MINGAIN", 0.1)
repeat local reverted = false
	for k in ipairs(pos) do if best[k] ~= start[k] then
		local s = copy(best); s[k] = start[k]; local v, p = score(s)
		if (p == 0 or bestP > 0) and v > bestV - MINGAIN then best, bestV, bestP, reverted = s, v, p, true end
	end end
until not reverted
score(best); local fin = cache[table.concat(best, ",")].m
print(("%d evals, %d kicks in %.0fs, score %.2f -> %.2f"):format(evals, kicks, os.clock() - t0, v0, bestV))
print("before: " .. H.fmt(base) .. (" Spirit %d"):format(base.spirit))
print("after:  " .. H.fmt(fin) .. (" Spirit %d"):format(fin.spirit))
print(("change: sDPS %+.1f%%  ES %+.1f%%  EHP %+.1f%%"):format((fin.sdps / ref.sdps - 1) * 100, (fin.es / ref.es - 1) * 100, (fin.ehp / ref.ehp - 1) * 100) .. (STUNW > 0 and ("  stun %.1f%%/hit (%.1f%%/s, %+.1f%%)"):format(fin.stunHit, fin.stun, (fin.stun / ref.stun - 1) * 100) or ""))
for k, p in ipairs(pos) do if best[k] ~= start[k] then
	print(("  %-28s %-28s -> %s"):format(p.gname, data.gems[start[k]].name, data.gems[best[k]].name)) end end

if ARGS[2] then
	apply(best); for _, g in ipairs(groups) do clean(g.g) end; local o = H.recalc(); local chk = H.measure(o)
	assert(math.abs(chk.sdps - fin.sdps) <= 0.01 * math.max(fin.sdps, 1), ("self-check: search %.1f vs full recalc %.1f"):format(fin.sdps, chk.sdps))
	H.save(ARGS[2]); print("saved " .. ARGS[2])
end
