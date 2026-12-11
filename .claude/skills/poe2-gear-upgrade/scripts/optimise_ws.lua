-- optimise_ws.lua <build.xml> [out.xml] : joint Weapon-Set 1 + Weapon-Set 2 passive tree co-optimiser (MODE=ws).
-- Optimises three disjoint node sets (s0 = shared trunk, s1 = WS1-only, s2 = WS2-only) simultaneously:
--   - s0 connected to class start; s0 U s1 connected; s0 U s2 connected
--   - Keystones and Jewel Sockets live in s0 only (PoE2 rule)
--   - |s0| + max(|s1|, |s2|) <= POINTS, and max(|s1|, |s2|) <= WS_POINTS
--   - Separate calculators and caches for WS1 and WS2 so branch-only moves cost 1x eval instead of 2x
--   - Objective: offense = w1*d1 + w2*d2 (with optional FREEZEW1/PINW1/STUNW1/SPEEDW1 for combo enablers),
--                defense = min(f1, f2) so neither weapon set is squishy.
-- Env: SKILL (WS1 active skill), SKILL2 (WS2 active skill, default SKILL),
--   WS1_ONLY / WS2_ONLY (comma-separated aura/skill names enabled only on WS1 / WS2),
--   WSW ("0.35,0.65" WS1,WS2 offense weights), WS_POINTS (max WS points, default current or 24),
--   POINTS (total passive budget, default current), FREEZEW1 (0), PINW1 (0), SPEEDW1 (0), STUNW1 (0), STUNW2 (0),
--   W ("1,0.3,1,0.4,0.4"), LAMBDA (0.3), SEC (240), SEED (1), LOCAL (1200), POLISH (60),
--   MAXREFUND (1e9), CHANGE (0.02), DPSFLOOR (1), DPSFLOOR1 (DPSFLOOR), DPSFLOOR2 (DPSFLOOR),
--   MINSTR (0), EXCLUDE, KEYSTONES=1, FULL=1.
local ARGS, SELF = { ... }, arg[0]
local H = dofile(SELF:gsub("[^/]+$", "") .. "pobh.lua")
collectgarbage("setpause", 200)

local function env(n, d) return tonumber(os.getenv(n) or d) end
local SEC = env("SEC", 240)
local CHANGE = env("CHANGE", 0.02)
local FLOOR = env("DPSFLOOR", 1)
local FLOOR1 = env("DPSFLOOR1", FLOOR)
local FLOOR2 = env("DPSFLOOR2", FLOOR)
local MINSTR = env("MINSTR", 0)
local MAXREFUND = env("MAXREFUND", 1e9)
local FREEZEW1, PINW1, SPEEDW1, STUNW1 = env("FREEZEW1", 0), env("PINW1", 0), env("SPEEDW1", 0), env("STUNW1", 0)
local FREEZEW2, STUNW2 = env("FREEZEW2", 0), env("STUNW2", 0)
local SKILL1 = os.getenv("SKILL") or "Spark"
local SKILL2 = os.getenv("SKILL2") or SKILL1
local FAR = 22
math.randomseed(env("SEED", 1)); for _ = 1, 10 do math.random() end

local w = {} for x in (os.getenv("W") or "1,0.3,1,0.4,0.4"):gmatch("[^,]+") do w[#w + 1] = tonumber(x) end
local wsw = {} for x in (os.getenv("WSW") or "0.35,0.65"):gmatch("[^,]+") do wsw[#wsw + 1] = tonumber(x) end
local ws1W, ws2W = wsw[1] or 0.35, wsw[2] or 0.65
do local s = ws1W + ws2W; ws1W, ws2W = ws1W / s, ws2W / s end

local excluded = {} for x in (os.getenv("EXCLUDE") or "Ambrosia,Extraction,Lifetap,Elemental Focus,Necromantic Talisman"):gmatch("[^,]+") do excluded[x] = true end
local wsOnly = { {}, {} }
for x in (os.getenv("WS1_ONLY") or ""):gmatch("[^,]+") do wsOnly[1][x:match("^%s*(.-)%s*$")] = true end
for x in (os.getenv("WS2_ONLY") or ""):gmatch("[^,]+") do wsOnly[2][x:match("^%s*(.-)%s*$")] = true end

H.load(ARGS[1])

-- Locate both main socket groups and record original enabled flags for WS-specific skill groups
local function findGroup(name)
	for i, group in ipairs(build.skillsTab.socketGroupList) do
		for _, gem in ipairs(group.gemList) do
			if gem.nameSpec == name and not (gem.gemData and gem.gemData.grantedEffect.support) then return i, group end
		end
	end
	error("skill not found: " .. name)
end
local grp1 = findGroup(SKILL1)
local grp2 = findGroup(SKILL2)

local origEnabled, wsGroups = {}, { {}, {} }
for i, group in ipairs(build.skillsTab.socketGroupList) do
	origEnabled[i] = group.enabled
	for _, gem in ipairs(group.gemList) do
		if gem.nameSpec and not (gem.gemData and gem.gemData.grantedEffect.support) then
			if wsOnly[1][gem.nameSpec] then wsGroups[1][#wsGroups[1] + 1] = i end
			if wsOnly[2][gem.nameSpec] then wsGroups[2][#wsGroups[2] + 1] = i end
		end
	end
end

local activeWS = nil
local function switchBuildWS(which)
	if activeWS == which then return end
	activeWS = which
	build.mainSocketGroup = (which == 1) and grp1 or grp2
	build.itemsTab.activeItemSet.weaponSet = which
	build.itemsTab.activeItemSet.useSecondWeaponSet = (which == 2)
	for _, gi in ipairs(wsGroups[1]) do build.skillsTab.socketGroupList[gi].enabled = (which == 1) end
	for _, gi in ipairs(wsGroups[2]) do build.skillsTab.socketGroupList[gi].enabled = (which == 2) end
end

local function restoreSkills()
	for i, en in pairs(origEnabled) do build.skillsTab.socketGroupList[i].enabled = en end
	activeWS = nil
end

-- Measure untouched original build on both weapon sets BEFORE touching build.spec
switchBuildWS(1); local origM1 = H.measure(H.recalc())
switchBuildWS(2); local origM2 = H.measure(H.recalc())

-- Node universe and starting (s0, s1, s2)
local spec = build.spec
local U, root, startM, locked, canBranch = {}, nil, {}, {}, {}
local nStart0, nStart1, nStart2 = 0, 0, 0
for id, n in pairs(spec.nodes) do
	if n.type == "ClassStart" and n.alloc then root = n end
	local ok = not n.ascendancyName and not n.isFreeAllocate and not n.isMultipleChoiceOption and not n.isProxy
		and n.type ~= "Mastery" and n.type ~= "ClassStart" and n.type ~= "AscendClassStart" and n.type ~= "OnlyImage"
	if ok and not n.alloc then
		if n.unlockConstraint or excluded[n.dn] or (n.type == "Keystone" and not os.getenv("KEYSTONES")) then ok = false end
		for _, l in ipairs(n.sd or {}) do if l:match("[Cc]osts? Life") or l:match("Life Cost") then ok = false end end
		local txt = table.concat(n.sd or {}, " "):gsub("\n", " ")
		for _, p in ipairs({ "by no Elemental Ailments", "haven't dealt a Critical", "haven't been Hit", "on Full Life", "on Full Energy Shield" }) do
			if txt:match(p) then ok = false end
		end
	end
	if ok then
		U[id] = n
		canBranch[id] = (n.type ~= "Keystone" and n.type ~= "Socket" and not n.containJewelSocket and not n.unlockConstraint)
		if n.alloc then
			local md = n.allocMode or 0
			startM[id] = md
			if md == 0 then nStart0 = nStart0 + 1
			elseif md == 1 then nStart1 = nStart1 + 1
			elseif md == 2 then nStart2 = nStart2 + 1
			else error("unexpected allocMode " .. tostring(md)) end
			if n.type == "Keystone" or n.type == "Socket" or n.unlockConstraint then locked[id] = true end
		end
	end
end
assert(root, "no class start")
local nStartTotal = nStart0 + math.max(nStart1, nStart2)
local budget = env("POINTS", nStartTotal)
local wsCap = env("WS_POINTS", math.max(nStart1, nStart2) > 0 and math.max(nStart1, nStart2) or 24)
assert(wsCap <= budget, "WS_POINTS exceeds POINTS")

local adj = {}
for id, n in pairs(U) do adj[id] = {}; for _, o in ipairs(n.linked) do if U[o.id] then adj[id][#adj[id] + 1] = o.id end end end
local rootAdj = {} for _, o in ipairs(root.linked) do if U[o.id] then rootAdj[o.id] = true end end

-- Attribute node clones (all allocMode = 0)
local ATTR = { "Strength", "Dexterity", "Intelligence" }
local clones = {}
local function attrClone(id, i)
	local k = id * 4 + i
	if not clones[k] then
		local c = copyTableSafe(spec.tree.nodes[id], false, true)
		spec:ReplaceNode(c, c.options[i]); spec.tree:ProcessStats(c); c.allocMode = 0
		clones[k] = c
	end
	return clones[k]
end
local attr0 = {}
for id in pairs(startM) do if U[id].isAttribute then for i, nm in ipairs(ATTR) do if U[id].dn == nm then attr0[id] = i end end end end

-- Temporarily strip WS1/WS2 nodes from spec so spec holds ONLY start0 (all allocMode = 0).
-- Then every evaluation on WS1 or WS2 passes pure allocMode=0 diffs relative to start0!
local start0 = {}
for id, md in pairs(startM) do
	if md == 0 then start0[id] = true
	else spec:DeallocSingleNode(U[id]); U[id].allocMode = 0 end
end
spec:BuildAllDependsAndPaths()

local FAST = not os.getenv("FULL") and { skills = true } or nil
switchBuildWS(1); H.recalc(); local calc1 = build.calcsTab:GetMiscCalculator()
switchBuildWS(2); H.recalc(); local calc2 = build.calcsTab:GetMiscCalculator()
local calcsByWS = { calc1, calc2 }
-- Prime fast environments
if FAST then
	switchBuildWS(1); calc1({}, false, FAST)
	switchBuildWS(2); calc2({}, false, FAST)
end

-- State: { m = { [id] = 0|1|2 }, at = { [id] = 1..3 }, n0, n1, n2 }
local function copy(s)
	local c = { m = {}, at = {}, n0 = s.n0, n1 = s.n1, n2 = s.n2 }
	for k, v in pairs(s.m) do c.m[k] = v end
	for k, v in pairs(s.at) do c.at[k] = v end
	return c
end
local function nTotal(s) return s.n0 + math.max(s.n1, s.n2) end
local function wsUsed(s) return math.max(s.n1, s.n2) end
local function setNode(s, id, md)
	local old = s.m[id]
	if old == md then return end
	if old == 0 then s.n0 = s.n0 - 1 elseif old == 1 then s.n1 = s.n1 - 1 elseif old == 2 then s.n2 = s.n2 - 1 end
	s.m[id] = md
	if md == 0 then s.n0 = s.n0 + 1 elseif md == 1 then s.n1 = s.n1 + 1 elseif md == 2 then s.n2 = s.n2 + 1 end
	if not md then s.at[id] = attr0[id] end
end

-- Connectivity helper: mode=0 checks trunk only; mode=1 checks s0 U s1; mode=2 checks s0 U s2
local function reachMode(m, mode, skip)
	local seen, q, c = {}, {}, 0
	local function ok(id)
		if id == skip then return false end
		local v = m[id]
		return v == 0 or (mode > 0 and v == mode)
	end
	for id in pairs(rootAdj) do if ok(id) then seen[id] = true; q[#q + 1] = id; c = c + 1 end end
	while #q > 0 do
		local id = table.remove(q)
		for _, o in ipairs(adj[id]) do if ok(o) and not seen[o] then seen[o] = true; q[#q + 1] = o; c = c + 1 end end
	end
	return seen, c
end

local function checkConnected(s)
	local _, c0 = reachMode(s.m, 0)
	if c0 ~= s.n0 then return false end
	local _, c1 = reachMode(s.m, 1)
	if c1 ~= s.n0 + s.n1 then return false end
	local _, c2 = reachMode(s.m, 2)
	if c2 ~= s.n0 + s.n2 then return false end
	return true
end

-- Remove any nodes no longer connected to root in their respective mode
local function cleanDisconnected(s)
	local seen0 = reachMode(s.m, 0)
	for id, md in pairs(copy(s).m) do if md == 0 and not seen0[id] then setNode(s, id, nil) end end
	local seen1 = reachMode(s.m, 1)
	for id, md in pairs(copy(s).m) do if md == 1 and not seen1[id] then setNode(s, id, nil) end end
	local seen2 = reachMode(s.m, 2)
	for id, md in pairs(copy(s).m) do if md == 2 and not seen2[id] then setNode(s, id, nil) end end
end

-- Dual-cached evaluation (branch-only changes hit the other set's cache in O(1))
local evals, hits = { 0, 0 }, { 0, 0 }
local cache, cacheN = { {}, {} }, { 0, 0 }

local function evalSet(which, s, full)
	local ids = {}
	for id, md in pairs(s.m) do
		if md == 0 or md == which then
			ids[#ids + 1] = id * 4 + (U[id].isAttribute and (s.at[id] or attr0[id] or 3) or 0)
		end
	end
	table.sort(ids)
	local key = table.concat(ids, ",")
	if not full then
		local hit = cache[which][key]
		if hit then hits[which] = hits[which] + 1; return hit end
	end
	local add, rem = {}, {}
	for id, md in pairs(s.m) do
		if md == 0 or md == which then
			local n = U[id]
			if n.isAttribute and s.at[id] and s.at[id] ~= attr0[id] then
				add[attrClone(id, s.at[id])] = true
				if start0[id] then rem[n] = true end
			elseif not start0[id] then
				add[n] = true
			end
		end
	end
	for id in pairs(start0) do
		local md = s.m[id]
		if md ~= 0 and md ~= which then rem[U[id]] = true end
	end
	switchBuildWS(which)
	evals[which] = evals[which] + 1
	local out = calcsByWS[which]({ addNodes = add, removeNodes = rem, weaponSet = which }, false, full and nil or FAST)
	local m = H.measure(out)
	if not full then
		if cacheN[which] > 20000 then cache[which], cacheN[which] = {}, 0 end
		cache[which][key] = m
		cacheN[which] = cacheN[which] + 1
	end
	return m
end

-- Reference scales from original untouched build
local esOff1 = origM1.es < 100 and 150 or 0
local esOff2 = origM2.es < 100 and 150 or 0
local function rcRate(m, baseES) return m.es >= 10 and (m.rc / m.es) or (baseES < 100 and 0.125 or 0.01) end
local ref1 = { sdps = math.max(origM1.sdps, 1), freeze = math.max(origM1.freeze, 1e-4), pin = math.max(origM1.pin, 1e-4), stun = math.max(origM1.stun, 1e-4), speed = math.max(origM1.speed, 0.1), es = origM1.es + esOff1, ehp = math.max(origM1.ehp, 1), rc = math.max(rcRate(origM1, origM1.es), 0.01), dl = math.max(origM1.dl, 0.1) }
local ref2 = { sdps = math.max(origM2.sdps, 1), freeze = math.max(origM2.freeze, 1e-4), pin = math.max(origM2.pin, 1e-4), stun = math.max(origM2.stun, 1e-4), speed = math.max(origM2.speed, 0.1), es = origM2.es + esOff2, ehp = math.max(origM2.ehp, 1), rc = math.max(rcRate(origM2, origM2.es), 0.01), dl = math.max(origM2.dl, 0.1) }

local wd1 = 1 + FREEZEW1 + PINW1 + STUNW1 + SPEEDW1
local wd2 = 1 + FREEZEW2 + STUNW2
local wf = w[2] + w[3] + w[4] + (w[5] or 0)

local function obj1(m)
	local d = 100 / wd1 * (
		math.log(math.max(m.sdps, 1) / ref1.sdps)
		+ (FREEZEW1 > 0 and FREEZEW1 * math.log(math.max(m.freeze, 1e-4) / ref1.freeze) or 0)
		+ (PINW1 > 0 and PINW1 * math.log(math.max(m.pin, 1e-4) / ref1.pin) or 0)
		+ (STUNW1 > 0 and STUNW1 * math.log(math.max(m.stun, 1e-4) / ref1.stun) or 0)
		+ (SPEEDW1 > 0 and SPEEDW1 * math.log(math.max(m.speed, 0.1) / ref1.speed) or 0)
	)
	local f = 100 / wf * (w[2] * math.log(math.max(m.es + esOff1, 1) / ref1.es) + w[3] * math.log(math.max(m.ehp, 1) / ref1.ehp) + w[4] * math.log(math.max(rcRate(m, origM1.es), 0.01) / ref1.rc) - (w[5] or 0) * math.log(math.max(m.dl, 0.1) / ref1.dl))
	return d, f
end
local function obj2(m)
	local d = 100 / wd2 * (
		math.log(math.max(m.sdps, 1) / ref2.sdps)
		+ (FREEZEW2 > 0 and FREEZEW2 * math.log(math.max(m.freeze, 1e-4) / ref2.freeze) or 0)
		+ (STUNW2 > 0 and STUNW2 * math.log(math.max(m.stun, 1e-4) / ref2.stun) or 0)
	)
	local f = 100 / wf * (w[2] * math.log(math.max(m.es + esOff2, 1) / ref2.es) + w[3] * math.log(math.max(m.ehp, 1) / ref2.ehp) + w[4] * math.log(math.max(rcRate(m, origM2.es), 0.01) / ref2.rc) - (w[5] or 0) * math.log(math.max(m.dl, 0.1) / ref2.dl))
	return d, f
end

local function penOne(m, ref, fl)
	return 5 * (math.max(0, (m.reqInt or 0) - m.int) + math.max(0, (m.reqStr or 0) - m.str) + math.max(0, (m.reqDex or 0) - m.dex))
		+ math.max(0, MINSTR - m.str) * 5
		+ math.max(0, fl - 0.001 - m.sdps / ref.sdps) * 400
end
local function refunds(s)
	local c = 0
	for id, md in pairs(startM) do if s.m[id] ~= md then c = c + 1 end end
	return c
end

local goal = { lam = env("LAMBDA", 0.3), cap = MAXREFUND }
local function feasible(s, g) return s.p == 0 and nTotal(s) <= budget and wsUsed(s) <= wsCap and s.r <= (g and g.cap or MAXREFUND) end
local function val(s, g, mu)
	local mm = mu or 1
	return g.lam * s.d + (1 - g.lam) * s.f - (s.p + math.max(0, s.r - g.cap) * 10) * mm - CHANGE * s.r
end
local function better(a, b, g)
	local fa, fb = feasible(a, g), feasible(b, g)
	if fa ~= fb then return fa end
	return val(a, g) > val(b, g) + 1e-6
end
local function cmpState(a, b, g)
	local fa, fb = feasible(a, g), feasible(b, g)
	if fa ~= fb then return fa end
	return val(a, g) > val(b, g)
end

local function eval(s)
	local m1 = evalSet(1, s)
	local m2 = evalSet(2, s)
	local d1, f1 = obj1(m1)
	local d2, f2 = obj2(m2)
	s.m1, s.m2 = m1, m2
	s.d1, s.f1, s.d2, s.f2 = d1, f1, d2, f2
	s.d = ws1W * d1 + ws2W * d2
	s.f = math.min(f1, f2)
	s.p = penOne(m1, ref1, FLOOR1) + penOne(m2, ref2, FLOOR2)
		+ math.max(0, nTotal(s) - budget) * 50
		+ math.max(0, wsUsed(s) - wsCap) * 50
	s.r = refunds(s)
	s.v = val(s, goal)
	return s.v
end

-- Shortest-path BFS from currently active set for targetMode (0 = from s0 avoiding s1/s2; 1 = from s0Us1 avoiding s2 & non-branch; 2 = from s0Us2 avoiding s1 & non-branch)
local function withinMode(m, targetMode, limit)
	local dist, par, q = {}, {}, {}
	local function inSet(id) return m[id] == 0 or (targetMode > 0 and m[id] == targetMode) end
	local function canEnter(id)
		if inSet(id) then return false end
		if m[id] ~= nil then return false end -- avoid colliding with other set
		if targetMode > 0 and not canBranch[id] then return false end
		return true
	end
	for id in pairs(m) do if inSet(id) then dist[id] = 0; q[#q + 1] = id end end
	local extra = {}
	for id in pairs(rootAdj) do if canEnter(id) then dist[id] = 1; par[id] = false; extra[#extra + 1] = id end end
	if #q == 0 then q, extra = extra, nil end
	local qs = 1
	while qs <= #q do
		local id = q[qs]; qs = qs + 1
		if extra and dist[id] >= 1 then for _, e in ipairs(extra) do q[#q + 1] = e end; extra = nil end
		local d = dist[id] + 1
		if d <= limit then
			for _, o in ipairs(adj[id]) do
				if canEnter(o) then
					if not dist[o] then dist[o] = d; par[o] = id; q[#q + 1] = o
					elseif dist[o] == d and math.random() < 0.3 and par[o] ~= nil and par[o] ~= false then par[o] = id end
				end
			end
		end
		if extra and qs > #q then for _, e in ipairs(extra) do q[#q + 1] = e end; extra = nil end
	end
	return dist, par
end

local bestAttr = 3
local function addPathMode(s, id, par, md)
	while id and s.m[id] == nil do
		setNode(s, id, md)
		if U[id].isAttribute then s.at[id] = s.at[id] or attr0[id] or bestAttr end
		id = par[id]
	end
end

-- Proxy single-node value scan around state s for BOTH WS1 and WS2
local function valuesWS(s, allNodes)
	local vd1, vf1, vd2, vf2 = {}, {}, {}, {}
	local cm1, cm2 = evalSet(1, s), evalSet(2, s)
	local cd1, cf1 = obj1(cm1)
	local cd2, cf2 = obj2(cm2)
	local cMana1 = math.max(cm1.manaRec / math.max(cm1.manaCost, 0.1), 1e-3)
	local cMana2 = math.max(cm2.manaRec / math.max(cm2.manaCost, 0.1), 1e-3)
	local cDps1, cDps2 = math.max(cm1.dps, 1), math.max(cm2.dps, 1)
	local cFrz1 = math.max(cm1.freezeHit, 1e-4)

	local function steer(m, cm, d, f, cd, cf, cDps, cMana, frzW, cFrz)
		local rd = 100 * math.log(math.max(m.dps, 1) / cDps)
		local md = 100 * math.log(math.max(m.manaRec / math.max(m.manaCost, 0.1), 1e-3) / cMana)
		local fd = frzW > 0 and (100 * math.log(math.max(m.freezeHit, 1e-4) / cFrz)) or 0
		local dd = math.max(d - cd, 0.25 * rd, 0.15 * md, 0.35 * fd)
		local df = f - cf
		if (m.fire or 0) > (cm.fire or 0) or (m.cold or 0) > (cm.cold or 0) or (m.light or 0) > (cm.light or 0) or (m.chaos or 0) > (cm.chaos or 0) then df = math.max(df, 0.15) end
		if m.str > cm.str or m.dex > cm.dex or m.int > cm.int then df = math.max(df, 0.08) end
		return dd, df
	end

	local scope = allNodes and U or withinMode(s.m, 0, FAR + 2)
	local seen1, seen2 = {}, {}
	local attrD1, attrF1, attrD2, attrF2
	for id in pairs(scope) do
		local n = U[id]
		if s.m[id] ~= nil then
			local md = s.m[id]
			if md == 0 or md == 1 then
				local t = copy(s); setNode(t, id, nil); local m1 = evalSet(1, t); local d1, f1 = obj1(m1); vd1[id], vf1[id] = cd1 - d1, cf1 - f1
			else
				local t = copy(s); setNode(t, id, 0); local m1 = evalSet(1, t); local d1, f1 = obj1(m1); vd1[id], vf1[id] = steer(m1, cm1, d1, f1, cd1, cf1, cDps1, cMana1, FREEZEW1, cFrz1)
			end
			if md == 0 or md == 2 then
				local t = copy(s); setNode(t, id, nil); local m2 = evalSet(2, t); local d2, f2 = obj2(m2); vd2[id], vf2[id] = cd2 - d2, cf2 - f2
			else
				local t = copy(s); setNode(t, id, 0); local m2 = evalSet(2, t); local d2, f2 = obj2(m2); vd2[id], vf2[id] = steer(m2, cm2, d2, f2, cd2, cf2, cDps2, cMana2, FREEZEW2, 1)
			end
		elseif n.isAttribute then
			if not attrD1 then
				local bScore = -1e9
				for ai = 1, 3 do
					local t = copy(s); setNode(t, id, 0); t.at[id] = ai
					local m1, m2 = evalSet(1, t), evalSet(2, t)
					local d1, f1 = obj1(m1); local dd1, df1 = steer(m1, cm1, d1, f1, cd1, cf1, cDps1, cMana1, FREEZEW1, cFrz1)
					local d2, f2 = obj2(m2); local dd2, df2 = steer(m2, cm2, d2, f2, cd2, cf2, cDps2, cMana2, FREEZEW2, 1)
					local sc = goal.lam * (ws1W * dd1 + ws2W * dd2) + (1 - goal.lam) * math.min(df1, df2)
					if sc > bScore then bScore, attrD1, attrF1, attrD2, attrF2, bestAttr = sc, dd1, df1, dd2, df2, ai end
				end
			end
			vd1[id], vf1[id], vd2[id], vf2[id] = attrD1, attrF1, attrD2, attrF2
		else
			local k = n.modKey
			if k == "" then vd1[id], vf1[id], vd2[id], vf2[id] = 0, 0, 0, 0
			else
				if not seen1[k] then
					local t = copy(s); setNode(t, id, 0)
					local m1, m2 = evalSet(1, t), evalSet(2, t)
					local d1, f1 = obj1(m1); local d2, f2 = obj2(m2)
					seen1[k] = { steer(m1, cm1, d1, f1, cd1, cf1, cDps1, cMana1, FREEZEW1, cFrz1) }
					seen2[k] = { steer(m2, cm2, d2, f2, cd2, cf2, cDps2, cMana2, FREEZEW2, 1) }
				end
				vd1[id], vf1[id] = seen1[k][1], seen1[k][2]
				vd2[id], vf2[id] = seen2[k][1], seen2[k][2]
			end
		end
	end
	return vd1, vf1, vd2, vf2
end

-- Grow a specific mode (0, 1, or 2) up to targetCount for that mode
local function growMode(s, md, targetCount, v, greed)
	while true do
		local cur = (md == 0 and s.n0) or (md == 1 and s.n1) or s.n2
		local free = targetCount - cur
		if free <= 0 then return end
		local dist, par = withinMode(s.m, md, free)
		local explore = math.random() < 0.15
		local opts, total = {}, 0
		for id, d in pairs(dist) do
			if d > 0 then
				local n = U[id]
				local vi = v[id] or 0
				local floor = (n.type == "Keystone" and 0.35) or (n.type == "Notable" and 0.12) or (explore and 0.04 or 0)
				if vi > 0 or floor > 0 then
					local sum, p = 0, id
					while p and s.m[p] == nil do
						sum = sum + math.max(v[p] or 0, p == id and floor or 0)
						p = par[p]
					end
					local x = math.max(sum / d, 1e-6) ^ greed
					total = total + x; opts[#opts + 1] = { id, x }
				end
			end
		end
		if total <= 0 then
			for id, d in pairs(dist) do if d > 0 then local x = 1 / d; total = total + x; opts[#opts + 1] = { id, x } end end
			if total <= 0 then return end
		end
		local r = math.random() * total
		local picked = opts[#opts][1]
		for _, o in ipairs(opts) do r = r - o[2]; if r <= 0 then picked = o[1]; break end end
		addPathMode(s, picked, par, md)
	end
end

-- Fill remaining trunk first (up to budget - wsCap), then WS1 and WS2 branches (up to min(wsCap, budget - n0)), then any spare trunk points
local function refill(s, v0, v1, v2, greed)
	local trunkTarget = budget - wsCap
	if s.n0 < trunkTarget then growMode(s, 0, trunkTarget, v0, greed) end
	local maxBranch = math.min(wsCap, budget - s.n0)
	if maxBranch < 0 then return end
	if s.n1 < maxBranch then growMode(s, 1, maxBranch, v1, greed) end
	if s.n2 < maxBranch then growMode(s, 2, maxBranch, v2, greed) end
	local used = nTotal(s)
	if used < budget then growMode(s, 0, s.n0 + (budget - used), v0, greed) end
end

local function leafIdsMode(s, md)
	local out = {}
	for id, v in pairs(s.m) do
		if v == md and not locked[id] then
			if md == 0 then
				-- Removable trunk leaf must leave s0, s0Us1, and s0Us2 all connected
				local _, c0 = reachMode(s.m, 0, id)
				if c0 == s.n0 - 1 then
					local _, c1 = reachMode(s.m, 1, id)
					if c1 == s.n0 + s.n1 - 1 then
						local _, c2 = reachMode(s.m, 2, id)
						if c2 == s.n0 + s.n2 - 1 then out[#out + 1] = id end
					end
				end
			else
				local _, c = reachMode(s.m, md, id)
				if c == s.n0 + (md == 1 and s.n1 or s.n2) - 1 then out[#out + 1] = id end
			end
		end
	end
	return out
end

local function pruneMode(s, md, limit, v, keep)
	while ((md == 0 and s.n0) or (md == 1 and s.n1) or s.n2) > limit do
		local bid, bx
		for _, id in ipairs(leafIdsMode(s, md)) do
			if not (keep and keep[id]) then
				local x = (v[id] or 0) + math.random() * 0.6
				if not bx or x < bx then bid, bx = id, x end
			end
		end
		if not bid then return end
		setNode(s, bid, nil)
	end
end

local function pruneToBudget(s, v0, v1, v2, keep)
	if s.n1 > wsCap then pruneMode(s, 1, wsCap, v1, keep) end
	if s.n2 > wsCap then pruneMode(s, 2, wsCap, v2, keep) end
	while nTotal(s) > budget do
		-- Prefer pruning trunk leaves if branches are locked, else cheapest among trunk/branches
		local dropped = false
		if s.n0 > budget - wsCap then
			local l0 = leafIdsMode(s, 0)
			local bid, bx
			for _, id in ipairs(l0) do
				if not (keep and keep[id]) then
					local x = (v0[id] or 0) + math.random() * 0.5
					if not bx or x < bx then bid, bx = id, x end
				end
			end
			if bid then setNode(s, bid, nil); dropped = true end
		end
		if not dropped then
			local md = (s.n1 >= s.n2) and 1 or 2
			local l = leafIdsMode(s, md)
			local bid, bx
			local vv = (md == 1) and v1 or v2
			for _, id in ipairs(l) do
				if not (keep and keep[id]) then
					local x = (vv[id] or 0) + math.random() * 0.5
					if not bx or x < bx then bid, bx = id, x end
				end
			end
			if bid then setNode(s, bid, nil); dropped = true end
		end
		if not dropped then
			-- Fallback ignoring keep
			if keep then keep = nil else break end
		end
	end
end

local KS = { 1, 1, 2, 2, 3, 3, 4, 5, 6, 8, 10 }
local function cutBranch(s, md)
	local ids = {}
	for id, v in pairs(s.m) do if v == md and not locked[id] then ids[#ids + 1] = id end end
	if #ids == 0 then return false end
	local k = KS[math.random(#KS)]
	local bestDrop, bestSize = nil, 0
	for _ = 1, 20 do
		local id = ids[math.random(#ids)]
		if md == 0 then
			local seen0 = reachMode(s.m, 0, id)
			local ok, drop = true, {}
			for o, v in pairs(s.m) do
				if v == 0 and not seen0[o] then
					if locked[o] then ok = false break end
					drop[o] = true
				end
			end
			if ok then
				-- Also drop any s1/s2 nodes detached by losing those trunk nodes
				local tmp = {} for o, v in pairs(s.m) do if not drop[o] then tmp[o] = v end end
				local seen1 = reachMode(tmp, 1)
				local seen2 = reachMode(tmp, 2)
				local sz = 0
				for o, v in pairs(s.m) do
					if drop[o] or (v == 1 and not seen1[o]) or (v == 2 and not seen2[o]) then
						drop[o] = true; sz = sz + 1
					end
				end
				if sz > 0 and sz <= k + 4 and sz > bestSize then bestDrop, bestSize = drop, sz; if sz >= k then break end end
			end
		else
			local seen = reachMode(s.m, md, id)
			local drop, sz = {}, 0
			for o, v in pairs(s.m) do if v == md and not seen[o] then drop[o] = true; sz = sz + 1 end end
			if sz > 0 and sz <= k and sz > bestSize then bestDrop, bestSize = drop, sz; if sz == k then break end end
		end
	end
	if not bestDrop then return false end
	for o in pairs(bestDrop) do setNode(s, o, nil) end
	return true
end

local function promoteOrDemote(s, v0, v1, v2)
	if math.random() < 0.5 then
		-- Demote a removable branchable trunk leaf into WS1 or WS2 (if wsCap allows)
		local cands = {}
		for _, id in ipairs(leafIdsMode(s, 0)) do if canBranch[id] then cands[#cands + 1] = id end end
		if #cands == 0 then return false end
		local id = cands[math.random(#cands)]
		local toMd = ((v1[id] or 0) >= (v2[id] or 0)) and 1 or 2
		if math.random() < 0.3 then toMd = 3 - toMd end
		local curBranch = (toMd == 1) and s.n1 or s.n2
		if curBranch >= wsCap then return false end
		setNode(s, id, toMd)
		return true
	else
		-- Promote a WS1 or WS2 node adjacent to trunk (or rootAdj) into s0
		local cands = {}
		for id, md in pairs(s.m) do
			if md == 1 or md == 2 then
				local adj0 = rootAdj[id] or false
				if not adj0 then for _, o in ipairs(adj[id]) do if s.m[o] == 0 then adj0 = true break end end end
				if adj0 then cands[#cands + 1] = id end
			end
		end
		if #cands == 0 then return false end
		local id = cands[math.random(#cands)]
		setNode(s, id, 0)
		pruneToBudget(s, v0, v1, v2)
		return true
	end
end

local function flip(s)
	local ids = {} for id in pairs(s.m) do if U[id].isAttribute then ids[#ids + 1] = id end end
	if #ids == 0 then return false end
	local id = ids[math.random(#ids)]
	local cur = s.at[id] or attr0[id] or bestAttr
	s.at[id] = (cur + math.random(2) - 1) % 3 + 1
	return true
end

-- Build initial state s0 and verify exact match with untouched build!
local s0 = { m = {}, at = {}, n0 = nStart0, n1 = nStart1, n2 = nStart2 }
for id, md in pairs(startM) do s0.m[id] = md; s0.at[id] = attr0[id] end
assert(checkConnected(s0), "starting weapon-set tree is not connected")
eval(s0)
assert(math.abs(s0.m1.sdps - origM1.sdps) < 1 and math.abs(s0.m2.sdps - origM2.sdps) < 1,
	("self-check: start WS1/WS2 sDPS mismatch (%.1f vs %.1f, %.1f vs %.1f)"):format(s0.m1.sdps, origM1.sdps, s0.m2.sdps, origM2.sdps))
print(("=== MODE=ws: WS1=%s (wt %.2f, frzW %.2f) | WS2=%s (wt %.2f) | points %d/%d (trunk %d, ws1 %d, ws2 %d, wsCap %d) ==="):format(
	SKILL1, ws1W, FREEZEW1, SKILL2, ws2W, nTotal(s0), budget, s0.n0, s0.n1, s0.n2, wsCap))
print("start WS1: " .. H.fmt(s0.m1) .. (" frz %.3f/s pin %.3f/s"):format(s0.m1.freeze, s0.m1.pin))
print("start WS2: " .. H.fmt(s0.m2))

local t0 = os.clock()
local tEnd, LOCAL = t0 + SEC, env("LOCAL", 1200)
local VD1, VF1, VD2, VF2 = valuesWS(s0, true)
local tInit = os.clock()

local function mixAll(lam)
	local v0, v1, v2 = {}, {}, {}
	for id in pairs(U) do
		local x1 = lam * (VD1[id] or 0) + (1 - lam) * (VF1[id] or 0)
		local x2 = lam * (VD2[id] or 0) + (1 - lam) * (VF2[id] or 0)
		v1[id], v2[id] = x1, x2
		v0[id] = ws1W * x1 + ws2W * x2
	end
	return v0, v1, v2
end

local targets = {}
for id, n in pairs(U) do if n.type == "Notable" or n.type == "Keystone" then targets[#targets + 1] = id end end
table.sort(targets)
local cluster = {}
for _, id in ipairs(targets) do
	local seen, q, qs = { [id] = 0 }, { id }, 1
	while qs <= #q do
		local x = q[qs]; qs = qs + 1
		for _, o in ipairs(adj[x]) do
			if seen[x] < 5 and seen[o] == nil and not U[o].isAttribute and (U[o].type == "Normal" or U[o].type == "Notable") then
				seen[o] = seen[x] + 1; q[#q + 1] = o
			end
		end
	end
	table.remove(q, 1); cluster[id] = q
end

local cell = { lam = goal.lam, cap = MAXREFUND, s = s0, pop = { s0 } }
local KEEP = env("KEEP", 8)
local NICHE_DIFF = math.max(8, math.floor(budget * 0.16))
local function symDiff(a, b)
	local d = 0
	for id, md in pairs(a.m) do if b.m[id] ~= md then d = d + 1 end end
	for id in pairs(b.m) do if a.m[id] == nil then d = d + 1 end end
	return d
end
local function offer(s)
	local won = 0
	if better(s, cell.s, cell) then cell.s = s; won = 1 end
	local blocked, weaker = false, {}
	for i, p in ipairs(cell.pop) do
		if symDiff(p, s) < NICHE_DIFF then
			if not better(s, p, cell) then blocked = true break else weaker[#weaker + 1] = i end
		end
	end
	if not blocked then
		for i = #weaker, 1, -1 do table.remove(cell.pop, weaker[i]) end
		cell.pop[#cell.pop + 1] = s
		table.sort(cell.pop, function(p, q) return cmpState(p, q, cell) end)
		if #cell.pop > KEEP then table.remove(cell.pop) end
	end
	return won
end

local function localSearch(s, n, T0, v0, v1, v2, keep)
	local added = {}
	for id in pairs(keep or {}) do if s.m[id] ~= nil and not locked[id] then locked[id] = true; added[#added + 1] = id end end
	local releaseAt = math.floor(n * 0.6)
	local cur, top = s, s
	for i = 1, n do
		if os.clock() > tEnd then break end
		if i == releaseAt and #added > 0 then for _, id in ipairs(added) do locked[id] = nil end; added = {} end
		local f = i / n
		local T, mu = T0 * (0.05 / T0) ^ f, math.min(1, 0.04 * (1 / 0.04) ^ (f / 0.7))
		local t = copy(cur)
		local r = math.random()
		local greed = 0.5 + 2.5 * math.random()
		if r < 0.05 then
			if not flip(t) then cutBranch(t, math.random() < 0.5 and 1 or 2) end
		elseif r < 0.12 then
			promoteOrDemote(t, v0, v1, v2)
		elseif r < 0.42 then
			cutBranch(t, 1)
		elseif r < 0.72 then
			cutBranch(t, 2)
		else
			cutBranch(t, 0)
		end
		refill(t, v0, v1, v2, greed)
		eval(t)
		local x, y = val(t, cell, mu), val(cur, cell, mu)
		if x > y or math.random() < math.exp((x - y) / T) then cur = t end
		if better(t, top, cell) then top = t end
	end
	for _, id in ipairs(added) do locked[id] = nil end
	return top
end

local function jumpMode(a, md, v0, v1, v2, only)
	local s = copy(a)
	local vv = (md == 0 and v0) or (md == 1 and v1) or v2
	local lim = (md == 0) and FAR or math.min(FAR, wsCap)
	local dist, par = withinMode(s.m, md, lim)
	local opts, total = {}, 0
	for _, id in ipairs(only and { only } or targets) do
		if dist[id] and dist[id] > 0 and (md == 0 or canBranch[id]) then
			local baseV = U[id].type == "Keystone" and math.max(vv[id] or 0, 2.5) or math.max(vv[id] or 0, 0.05)
			local x = baseV
			for _, q in ipairs(cluster[id]) do if s.m[q] == nil and (md == 0 or canBranch[q]) then x = x + math.max(vv[q] or 0, 0) end end
			x = math.max(x / (dist[id] + 2), 1e-9) ^ 1.5
			total = total + x; opts[#opts + 1] = { id, x }
		end
	end
	if total <= 0 then return s end
	local r = math.random() * total
	local pick = opts[#opts][1]
	for _, o in ipairs(opts) do r = r - o[2]; if r <= 0 then pick = o[1]; break end end
	local keep, p = {}, pick
	while p and s.m[p] == nil do keep[p] = true; p = par[p] end
	addPathMode(s, pick, par, md)
	for _, q in ipairs(cluster[pick]) do
		if s.m[q] == nil and (md == 0 or canBranch[q]) and (vv[q] or 0) > 0 then
			local touching = false
			for _, z in ipairs(adj[q]) do if s.m[z] == 0 or (md > 0 and s.m[z] == md) then touching = true break end end
			if touching then setNode(s, q, md); keep[q] = true end
		end
	end
	pruneToBudget(s, v0, v1, v2, keep)
	refill(s, v0, v1, v2, 1.5)
	return s, keep
end

local function crossWS(a, b, v0, v1, v2)
	local c = copy(a)
	-- Union trunks first; any node in b's trunk overrides a's branch
	for id, md in pairs(b.m) do
		if md == 0 then setNode(c, id, 0); if U[id].isAttribute then c.at[id] = b.at[id] end end
	end
	-- Bring over b's branch nodes where empty (or flip coin if conflicting branch)
	for id, md in pairs(b.m) do
		if md == 1 or md == 2 then
			if c.m[id] == nil then setNode(c, id, md); if U[id].isAttribute then c.at[id] = b.at[id] end
			elseif c.m[id] == (3 - md) and math.random() < 0.5 then setNode(c, id, md) end
		end
	end
	cleanDisconnected(c)
	pruneToBudget(c, v0, v1, v2)
	refill(c, v0, v1, v2, 1.5)
	return c
end

local v0, v1, v2 = mixAll(goal.lam)
-- Phase 1: jump scan across trunk, WS1, and WS2 top clusters
local scanned, scHits = 0, 0
do
	local tScan = tInit + 0.30 * math.max(1, tEnd - tInit)
	local lists = {}
	for _, md in ipairs({ 0, 1, 2 }) do
		local vv = (md == 0 and v0) or (md == 1 and v1) or v2
		local dist = withinMode(s0.m, md, md == 0 and FAR or math.min(FAR, wsCap))
		local l = {}
		for _, id in ipairs(targets) do
			if dist[id] and dist[id] > 0 and (md == 0 or canBranch[id]) then
				local x, sz = math.max(vv[id] or 0, 0), dist[id]
				for _, q in ipairs(cluster[id]) do if s0.m[q] == nil and (vv[q] or 0) > 0 then x = x + vv[q]; sz = sz + 1 end end
				if x > 0 then l[#l + 1] = { id, x / sz } end
			end
		end
		table.sort(l, function(a, b) return a[2] > b[2] end)
		lists[#lists + 1] = { md, l }
	end
	local done = {}
	for i = 1, 25 do
		for _, item in ipairs(lists) do
			local md, o = item[1], item[2][i]
			if o and not done[md .. ":" .. o[1]] and os.clock() < tScan then
				done[md .. ":" .. o[1]] = true
				local s, keep = jumpMode(s0, md, v0, v1, v2, o[1])
				eval(s)
				s = localSearch(s, LOCAL, 3.0, v0, v1, v2, keep)
				scanned = scanned + 1
				if offer(s) > 0 then scHits = scHits + 1 end
			end
		end
	end
end
print(("cluster scan: %d clusters forced, %d won, %.0fs (evals WS1=%d/%d hits, WS2=%d/%d hits)"):format(
	scanned, scHits, os.clock() - t0, evals[1], hits[1], evals[2], hits[2]))

-- Phase 2: evolutionary search
local gen = 0
while os.clock() < tEnd do
	gen = gen + 1
	local a = cell.pop[math.min(math.random(#cell.pop), math.random(#cell.pop))]
	local b = cell.pop[math.random(#cell.pop)]
	local op = math.random()
	local s, keep
	if op < 0.35 and a ~= b then
		s = crossWS(a, b, v0, v1, v2)
	elseif op < 0.75 then
		local md = math.random() < 0.4 and 0 or (math.random() < 0.5 and 1 or 2)
		s, keep = jumpMode(a, md, v0, v1, v2)
	else
		s = copy(a)
		for _ = 1, 5 do cutBranch(s, math.random() < 0.4 and 0 or (math.random() < 0.5 and 1 or 2)) end
		refill(s, v0, v1, v2, 1.5)
	end
	eval(s)
	s = localSearch(s, LOCAL, 3.0, v0, v1, v2, keep)
	offer(s)
	if gen % 4 == 0 then
		local p = cell.pop[math.random(#cell.pop)]
		local nd1, nf1, nd2, nf2 = valuesWS(p, false)
		for id, x in pairs(nd1) do VD1[id] = VD1[id] and (0.3 * VD1[id] + 0.7 * x) or x; VF1[id] = VF1[id] and (0.3 * VF1[id] + 0.7 * nf1[id]) or nf1[id] end
		for id, x in pairs(nd2) do VD2[id] = VD2[id] and (0.3 * VD2[id] + 0.7 * x) or x; VF2[id] = VF2[id] and (0.3 * VF2[id] + 0.7 * nf2[id]) or nf2[id] end
		v0, v1, v2 = mixAll(goal.lam)
		collectgarbage("collect")
	end
end

local best = cell.s
for _, p in ipairs(cell.pop) do if better(p, best, cell) then best = p end end
print(("search: %d gens, %.0fs (evals WS1=%d [%d cache hits], WS2=%d [%d cache hits])"):format(
	gen, os.clock() - t0, evals[1], hits[1], evals[2], hits[2]))

-- Phase 3: deterministic polish (attribute flips + 1-for-1 leaf swaps in s1, s2, s0 + promote/demote)
local swaps, pStart, pLimit = 0, os.clock(), env("POLISH", 60)
local function tryAddOne(baseState, o, par, md, curBest)
	local bt = curBest
	if U[o].isAttribute then
		for ai = 1, 3 do
			local t = copy(baseState); addPathMode(t, o, par, md); t.at[o] = ai; eval(t)
			if better(t, bt, goal) then bt = t end
		end
	else
		local t = copy(baseState); addPathMode(t, o, par, md); eval(t)
		if better(t, bt, goal) then bt = t end
	end
	return bt
end

local improved = true
while improved and os.clock() - pStart < pLimit do
	improved = false
	-- Fill any unused slots first
	for _, md in ipairs({ 1, 2, 0 }) do
		local lim = (md == 0) and (budget - wsUsed(best)) or math.min(wsCap, budget - best.n0)
		local cur = (md == 0 and best.n0) or (md == 1 and best.n1) or best.n2
		if cur < lim then
			local dist, par = withinMode(best.m, md, 1)
			local bt = best
			for o, d in pairs(dist) do if d == 1 then bt = tryAddOne(best, o, par, md, bt) end end
			if bt ~= best then best = bt; improved = true; swaps = swaps + 1 end
		end
	end
	-- Attribute flips
	for id in pairs(copy(best).m) do
		if os.clock() - pStart >= pLimit then break end
		if U[id].isAttribute then
			for ai = 1, 3 do
				local t = copy(best); t.at[id] = ai; eval(t)
				if better(t, best, goal) then best = t; improved = true; swaps = swaps + 1 end
			end
		end
	end
	-- 1-for-1 leaf swaps per mode (WS1 and WS2 swaps are 1x eval thanks to dual cache!)
	for _, md in ipairs({ 1, 2, 0 }) do
		for _, id in ipairs(leafIdsMode(best, md)) do
			if os.clock() - pStart >= pLimit then break end
			local c = copy(best); setNode(c, id, nil)
			local dist, par = withinMode(c.m, md, 1)
			local bt = best
			for o, d in pairs(dist) do if d == 1 and o ~= id then bt = tryAddOne(c, o, par, md, bt) end end
			if bt ~= best then best = bt; improved = true; swaps = swaps + 1; break end
		end
		if improved then break end
	end
	-- Try demoting a trunk leaf to WS1 or WS2 + filling the freed trunk/other-branch point
	if not improved and os.clock() - pStart < pLimit then
		for _, id in ipairs(leafIdsMode(best, 0)) do
			if os.clock() - pStart >= pLimit then break end
			if canBranch[id] then
				for _, toMd in ipairs({ 1, 2 }) do
					local curB = (toMd == 1) and best.n1 or best.n2
					if curB < wsCap then
						local c = copy(best); setNode(c, id, toMd)
						local otherMd = 3 - toMd
						local dist, par = withinMode(c.m, otherMd, 1)
						local bt = best
						for o, d in pairs(dist) do if d == 1 then bt = tryAddOne(c, o, par, otherMd, bt) end end
						if bt ~= best then best = bt; improved = true; swaps = swaps + 1; break end
					end
				end
				if improved then break end
			end
		end
	end
end
print(("polish: %d swaps in %.0fs"):format(swaps, os.clock() - pStart))

-- Full calculation self-check on BOTH WS1 and WS2
local full1 = evalSet(1, best, true)
local full2 = evalSet(2, best, true)
for _, pair in ipairs({ { "WS1", best.m1, full1 }, { "WS2", best.m2, full2 } }) do
	local tag, fastM, fullM = pair[1], pair[2], pair[3]
	for k, fv in pairs(fullM) do
		if type(fv) == "number" then
			assert(math.abs(fv - fastM[k]) <= 1e-5 * math.max(1, math.abs(fv)),
				("self-check %s: fast vs full disagree on %s: fast=%s full=%s"):format(tag, k, tostring(fastM[k]), tostring(fv)))
		end
	end
end

print(("result: score %.2f -> %.2f | points %d/%d (trunk %d, ws1 %d, ws2 %d) | refunds %d | valid %s"):format(
	s0.v, best.v, nTotal(best), budget, best.n0, best.n1, best.n2, best.r, tostring(feasible(best, goal))))
print("best WS1:  " .. H.fmt(best.m1) .. (" frz %.3f/s (%+.1f%%) pin %.3f/s maxhit P=%.0f F=%.0f C=%.0f"):format(
	best.m1.freeze, (best.m1.freeze / ref1.freeze - 1) * 100, best.m1.pin, best.m1.mhP, best.m1.mhF, best.m1.mhC))
print("best WS2:  " .. H.fmt(best.m2) .. (" maxhit P=%.0f F=%.0f C=%.0f"):format(best.m2.mhP, best.m2.mhF, best.m2.mhC))
print(("change WS1: sDPS %+.1f%% raw %+.1f%% frz %+.1f%% EHP %+d (%+.1f%%)"):format(
	(best.m1.sdps / origM1.sdps - 1) * 100, (best.m1.dps / origM1.dps - 1) * 100,
	(best.m1.freeze / ref1.freeze - 1) * 100, best.m1.ehp - origM1.ehp, (best.m1.ehp / origM1.ehp - 1) * 100))
print(("change WS2: sDPS %+.1f%% raw %+.1f%% EHP %+d (%+.1f%%)"):format(
	(best.m2.sdps / origM2.sdps - 1) * 100, (best.m2.dps / origM2.dps - 1) * 100,
	best.m2.ehp - origM2.ehp, (best.m2.ehp / origM2.ehp - 1) * 100))

local function fmtNode(id)
	return ("%s[%d]%s %s"):format(
		U[id].isAttribute and (ATTR[best.at[id] or attr0[id] or 3]) or U[id].dn,
		id, U[id].type == "Notable" and "*" or (U[id].type == "Keystone" and "!" or ""),
		U[id].isAttribute and "" or table.concat(U[id].sd or {}, " / "):gsub("\n", " "):sub(1, 100))
end
print("## Weapon Set 1 nodes (" .. best.n1 .. "):")
for id, md in pairs(best.m) do if md == 1 then print("  [WS1] " .. fmtNode(id)) end end
print("## Weapon Set 2 nodes (" .. best.n2 .. "):")
for id, md in pairs(best.m) do if md == 2 then print("  [WS2] " .. fmtNode(id)) end end
print("## Trunk Notables/Keystones (" .. best.n0 .. " total trunk):")
for id, md in pairs(best.m) do if md == 0 and (U[id].type == "Notable" or U[id].type == "Keystone" or U[id].type == "Socket") then print("  [TRK] " .. fmtNode(id)) end end

if ARGS[2] then
	for id in pairs(start0) do if U[id].isAttribute then spec.hashOverrides[id] = nil end; spec:DeallocSingleNode(U[id]) end
	for id, md in pairs(best.m) do
		local n = spec.nodes[id]
		n.alloc = true; n.allocMode = md; spec.allocNodes[id] = n
		if n.isAttribute then spec:SwitchAttributeNode(id, best.at[id] or attr0[id] or 3) end
	end
	spec:BuildAllDependsAndPaths()
	assert(spec:CountAllocNodes() == best.n0 + best.n1 + best.n2,
		("self-check: PoB kept %d of %d nodes"):format((spec:CountAllocNodes()), best.n0 + best.n1 + best.n2))
	-- Verify applied build on BOTH WS1 and WS2
	switchBuildWS(1); local a1 = H.measure(H.recalc())
	switchBuildWS(2); local a2 = H.measure(H.recalc())
	assert(math.abs(a1.sdps / best.m1.sdps - 1) < 0.005 and math.abs(a1.ehp / best.m1.ehp - 1) < 0.005,
		("self-check WS1 applied mismatch: sDPS %.0f vs %.0f, EHP %.0f vs %.0f"):format(a1.sdps, best.m1.sdps, a1.ehp, best.m1.ehp))
	assert(math.abs(a2.sdps / best.m2.sdps - 1) < 0.005 and math.abs(a2.ehp / best.m2.ehp - 1) < 0.005,
		("self-check WS2 applied mismatch: sDPS %.0f vs %.0f, EHP %.0f vs %.0f"):format(a2.sdps, best.m2.sdps, a2.ehp, best.m2.ehp))
	restoreSkills()
	H.save(ARGS[2])
	-- Reload and re-verify both weapon sets!
	H.load(ARGS[2])
	grp1, grp2 = findGroup(SKILL1), findGroup(SKILL2)
	wsGroups = { {}, {} }
	for i, group in ipairs(build.skillsTab.socketGroupList) do
		for _, gem in ipairs(group.gemList) do
			if gem.nameSpec and not (gem.gemData and gem.gemData.grantedEffect.support) then
				if wsOnly[1][gem.nameSpec] then wsGroups[1][#wsGroups[1] + 1] = i end
				if wsOnly[2][gem.nameSpec] then wsGroups[2][#wsGroups[2] + 1] = i end
			end
		end
	end
	activeWS = nil
	switchBuildWS(1); local r1 = H.measure(H.recalc())
	switchBuildWS(2); local r2 = H.measure(H.recalc())
	assert(math.abs(r1.sdps / best.m1.sdps - 1) < 0.005 and math.abs(r2.sdps / best.m2.sdps - 1) < 0.005,
		("self-check reload mismatch: WS1 %.0f/%.0f WS2 %.0f/%.0f"):format(r1.sdps, best.m1.sdps, r2.sdps, best.m2.sdps))
	print("applied, saved and reloaded identically on BOTH weapon sets: " .. ARGS[2])
end
