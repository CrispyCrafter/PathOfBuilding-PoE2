-- optimise_tree.lua <build.xml> [out.xml] : passive tree search at a fixed point budget.
-- MODE=frontier (default): evolutionary search for one DPS-vs-defence weighting (LAMBDA) and refund limit; WIDE=1 uses 20 such niches (MOEA/D).
--   First every promising cluster is forced and locked while the rest adapts, then a population of 8 structurally different trees evolves.
--   Children come from crossover (union of two trees, always connected as they share the class start, pruned to budget), directed jumps to
--   distant notables, or partial rebuilds, then a long anneal with constraints relaxed early.
-- MODE=greedy: the old method (drop 3 worst leaves, add best per point, stop when no gain), as a baseline.
-- Env: SKILL, W, SEC (total seconds, default 240), SEED (1), POINTS (default: points now used), LOCAL (evals per child, 1500),
--   INIT (earlier result builds to start from), WIDE=1 (20 niches: a quick frontier map, weaker per niche), KEEP (trees per niche),
--   SCRATCH=1 (start from an empty tree: no current node, keystone or refund cost is favoured; keystones allowed),
--   LAMBDA (DPS weight of the tree that is printed and saved, 0.3), MAXREFUND (its refund limit), CHANGE (cost per refunded node, 0.02), DPSFLOOR (1), MINSTR, EXCLUDE (node names), KEYSTONES=1 to allow new keystones.
-- The tree is tested through the calculator's add/remove sets; nothing is edited until the winner is applied and re-verified.
local ARGS, SELF = { ... }, arg[0]
if (os.getenv("MODE") == "ws") or os.getenv("SKILL2") then
	return assert(loadfile(SELF:gsub("[^/]+$", "") .. "optimise_ws.lua"))(...)
end
local H = dofile(SELF:gsub("[^/]+$", "") .. "pobh.lua")
collectgarbage("setpause", 200) -- 1.4x faster than pobh.lua's 120 for about 110 MB more heap
local function env(n, d) return tonumber(os.getenv(n) or d) end
local SCRATCH, FAR = os.getenv("SCRATCH") ~= nil, os.getenv("SCRATCH") and 45 or 22
local SEC, CHANGE, FLOOR, MINSTR, MAXREFUND, STUNW = env("SEC", 240), env("CHANGE", SCRATCH and 0 or 0.02), env("DPSFLOOR", 1), env("MINSTR", 0), env("MAXREFUND", 1e9), env("STUNW", 0)
local MODE, SKILL = os.getenv("MODE") or "frontier", os.getenv("SKILL") or "Spark"
math.randomseed(env("SEED", 1)); for _ = 1, 10 do math.random() end
local w = {} for x in (os.getenv("W") or "1,0.3,1,0.4,0.4"):gmatch("[^,]+") do w[#w + 1] = tonumber(x) end -- sustained DPS, ES, EHP, recharge rate (%/s), recharge start
local excluded = {} for x in (os.getenv("EXCLUDE") or "Ambrosia,Extraction,Lifetap,Elemental Focus,Necromantic Talisman"):gmatch("[^,]+") do excluded[x] = true end

H.load(ARGS[1]); H.setMainSkill(SKILL); H.recalc()
-- Companion damage-sharing (Loyalty): with reused skills PoB re-adds the companion's mods every calc and keeps them (+50 KB per calc,
-- 2.5 GB in 30 s). Pinning the companion life pool to its full-calc value slows it 3x but does not stop it: for runs over ~60 s take Loyalty out and put it back after. ponytail: tree nodes that raise minion life are then ignored.
if build.calcsTab.mainEnv.player.modDB:HasMod("BASE", nil, "TakenFromCompanionBeforeYou", "TakenFromCompanionBeforeYouFromDeflected") then
	local cl = build.calcsTab.mainEnv.player.modDB:Sum("BASE", nil, "TotalCompanionLife")
	H.setConfig("TotalCompanionLife", cl); H.recalc(); print(("companion life pinned at %d (Loyalty leak workaround)"):format(cl))
end
local spec, calc = build.spec, build.calcsTab:GetMiscCalculator()
local base = H.measure(calc({}))
-- divisors for the log scores, with an additive ES floor on low-ES builds so 0 -> 5 ES doesn't explode, and relative recharge rate (rc/es) so ES isn't triple-counted
local esOff = base.es < 100 and 150 or 0
local function rcRate(m) return m.es >= 10 and (m.rc / m.es) or (base.es < 100 and 0.125 or 0.01) end
local ref = { sdps = math.max(base.sdps, 1), stun = math.max(base.stun, 1e-4), es = base.es + esOff, ehp = math.max(base.ehp, 1), rc = math.max(rcRate(base), 0.01), dl = math.max(base.dl, 0.1) }
-- tree changes leave the gem setup alone, so reuse it: 2x faster, identical on 1,000 random trees and all 4,009 single nodes except Necromantic Talisman (banned)
-- FULL=1 turns reuse off: on fresh low-level builds the tree changes gem requirements, which reuse misses (self-check caught reqInt 5 vs 65)
local FAST = not os.getenv("FULL") and { skills = true } or nil
local function fast(o) return calc(o, false, FAST) end
fast({}) -- the first call builds the reusable environment from the unchanged build
local budget = env("POINTS", (spec:CountAllocNodes()))

-- node universe and graph (plain tables keyed by id; ascendancy and item-granted nodes stay as they are)
local U, root, start, locked, banned = {}, nil, {}, {}, {} -- banned: allocated now, but the rules for new nodes forbid it (SCRATCH only)
local nStart, jewelAt = 0, nil -- jewelAt: the socket holding the jewel; from scratch it may go in any socket
for id, n in pairs(spec.nodes) do
	if n.type == "ClassStart" and n.alloc then root = n end
	local ok = not n.ascendancyName and not n.isFreeAllocate and not n.isMultipleChoiceOption and not n.isProxy
		and n.type ~= "Mastery" and n.type ~= "ClassStart" and n.type ~= "AscendClassStart" and n.type ~= "OnlyImage"
	if ok and (SCRATCH or not n.alloc) then
		if n.unlockConstraint or excluded[n.dn] or (n.type == "Keystone" and not SCRATCH and not os.getenv("KEYSTONES")) then ok = false end
		for _, l in ipairs(n.sd or {}) do if l:match("[Cc]osts? Life") or l:match("Life Cost") then ok = false end end
		-- PoB treats these as always on, but the build's own hits switch them off (Spark shocks and crits)
		local txt = table.concat(n.sd or {}, " "):gsub("\n", " ")
		for _, p in ipairs({ "by no Elemental Ailments", "haven't dealt a Critical", "haven't been Hit", "on Full Life", "on Full Energy Shield" }) do if txt:match(p) then ok = false end end
		if not ok and n.alloc then banned[id] = true; ok = true end
	end
	if ok then
		U[id] = n
		if n.alloc then
			assert((n.allocMode or 0) == 0, "weapon-set passives are not supported")
			start[id] = true; nStart = nStart + 1
			if SCRATCH then
				if (spec.jewels[id] or 0) ~= 0 then assert(not jewelAt and not build.itemsTab.items[spec.jewels[id]].jewelRadiusIndex, "SCRATCH supports one non-radius jewel"); jewelAt = id end
			elseif n.type == "Keystone" or n.type == "Socket" or n.unlockConstraint then locked[id] = true end -- sockets may hold jewels
		end
	end
end
assert(root, "no class start"); assert(nStart == spec:CountAllocNodes(), ("universe holds %d of %d points"):format(nStart, (spec:CountAllocNodes())))
local adj = {}
for id, n in pairs(U) do adj[id] = {}; for _, o in ipairs(n.linked) do if U[o.id] then adj[id][#adj[id] + 1] = o.id end end end
local rootAdj = {} for _, o in ipairs(root.linked) do if U[o.id] then rootAdj[o.id] = true end end

-- attribute nodes: 1 Str, 2 Dex, 3 Int, as clones so the build is untouched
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
for id in pairs(start) do if U[id].isAttribute then for i, nm in ipairs(ATTR) do if U[id].dn == nm then attr0[id] = i end end end end

-- state: { set = {id=true}, n = points, at = {id=1..3} }
local function copy(s) local c = { set = {}, at = {}, n = s.n }; for k in pairs(s.set) do c.set[k] = true end; for k, v in pairs(s.at) do c.at[k] = v end; return c end
local function reach(set, skip) -- ids of set connected to the class start, without skip
	local seen, q, c = {}, {}, 0
	for id in pairs(rootAdj) do if set[id] and id ~= skip then seen[id] = true; q[#q + 1] = id; c = c + 1 end end
	while #q > 0 do local id = table.remove(q); for _, o in ipairs(adj[id]) do if set[o] and o ~= skip and not seen[o] then seen[o] = true; q[#q + 1] = o; c = c + 1 end end end
	return seen, c
end
local evals, cache, cacheN = 0, {}, 0
local function jewelSocket(s) -- where the jewel goes, or nil
	if not jewelAt then return end
	if s.set[jewelAt] then return jewelAt end
	local b; for id in pairs(s.set) do if U[id].type == "Socket" and not U[id].sinister and (not b or id < b) then b = id end end
	return b
end
local function rawEval(s, full)
	local add, rem = {}, {}
	for id in pairs(s.set) do
		local n = U[id]
		if n.isAttribute and s.at[id] and s.at[id] ~= attr0[id] then add[attrClone(id, s.at[id])] = true; if start[id] then rem[n] = true end
		elseif not start[id] then add[n] = true end
	end
	local j = jewelSocket(s)
	for id in pairs(start) do if not s.set[id] and not (j and id == jewelAt) then rem[U[id]] = true end end -- a socket has no stats of its own: keeping the old one allocated models moving the jewel
	evals = evals + 1
	return H.measure((full and calc or fast)({ addNodes = add, removeNodes = rem }))
end
-- two objectives on one scale (1 = about 1%): d = sustained DPS (+ Heavy Stun Buildup/s when STUNW > 0), f = defence (weighted mean of ES, EHP, recharge %/s, recharge start)
local wd, wf = 1 + STUNW, w[2] + w[3] + w[4] + (w[5] or 0)
local function objectives(m)
	local d = 100 / wd * (math.log(math.max(m.sdps, 1) / ref.sdps) + (STUNW > 0 and STUNW * math.log(math.max(m.stun, 1e-4) / ref.stun) or 0))
	return d,
		100 / wf * (w[2] * math.log(math.max(m.es + esOff, 1) / ref.es) + w[3] * math.log(math.max(m.ehp, 1) / ref.ehp) + w[4] * math.log(math.max(rcRate(m), 0.01) / ref.rc) - (w[5] or 0) * math.log(math.max(m.dl, 0.1) / ref.dl))
end
local function refunds(s) local c = 0; for id in pairs(start) do if not s.set[id] then c = c + 1 end end return c end
-- constraint violation, smooth (no fixed cost) so a search can cross it: attributes, MINSTR, DPS floor. 0 = feasible
local function penalty(m)
	return 5 * (math.max(0, (m.reqInt or 0) - m.int) + math.max(0, (m.reqStr or 0) - m.str) + math.max(0, (m.reqDex or 0) - m.dex))
		+ math.max(0, MINSTR - m.str) * 5 + math.max(0, FLOOR - 0.001 - m.sdps / ref.sdps) * 400 -- 0.1% slack: the fast path can sit a hair under the full calc (Deliberation build: no tree was feasible, not even the current one)
end
-- value of a state for one subproblem (mu relaxes both hard constraints and MAXREFUND early in annealing)
local goal = { lam = env("LAMBDA", 0.3), cap = MAXREFUND }
local function feasible(s, g) return s.p == 0 and s.n <= budget and s.r <= (g and g.cap or MAXREFUND) end
local function val(s, g, mu)
	local m = mu or 1
	return g.lam * s.d + (1 - g.lam) * s.f - (s.p + math.max(0, s.r - g.cap) * 10) * m - CHANGE * s.r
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
local function legacy(s) return w[1] * s.d + wf * s.f - s.p - 0.05 * s.r end -- earlier single-score style summary
local function eval(s)
	local ids = {} for id in pairs(s.set) do ids[#ids + 1] = id * 4 + (U[id].isAttribute and s.at[id] or 0) end
	table.sort(ids); local key = table.concat(ids, ",")
	local c = cache[key]
	if not c then
		if cacheN > 20000 then cache, cacheN = {}, 0 end
		local m = rawEval(s); local d, f = objectives(m); c = { m = m, d = d, f = f, p = penalty(m), r = refunds(s) }; cache[key] = c; cacheN = cacheN + 1
	end
	s.m, s.d, s.f, s.p, s.r = c.m, c.d, c.f, c.p + math.max(0, s.n - budget) * 50, c.r -- over budget is infeasible: jumps can force a cluster further away than the budget
	s.v = val(s, goal)
	return s.v
end
local function within(set, limit) -- shortest-path distances and parents from the set outwards, random among ties
	local dist, par, q = {}, {}, {}
	for id in pairs(set) do dist[id] = 0; q[#q + 1] = id end
	for id in pairs(rootAdj) do if not dist[id] then dist[id] = 1; par[id] = false; end end
	local qs = 1
	local extra = {} for id in pairs(rootAdj) do if dist[id] == 1 then extra[#extra + 1] = id end end
	if #q == 0 then q, extra = extra, nil end -- empty tree
	local function relax(id) for _, o in ipairs(adj[id]) do local d = dist[id] + 1
		if d <= limit and (not dist[o] or (dist[o] == d and not set[o] and math.random() < 0.3 and par[o] ~= nil and par[o] ~= false)) then if not dist[o] then q[#q + 1] = o end; dist[o] = d; par[o] = id end end end
	while qs <= #q do
		local id = q[qs]; qs = qs + 1
		if extra and dist[id] >= 1 then for _, e in ipairs(extra) do q[#q + 1] = e end; extra = nil end
		relax(id)
		if extra and qs > #q then for _, e in ipairs(extra) do q[#q + 1] = e end; extra = nil end
	end
	return dist, par
end
-- single-node estimates for both objectives around a state: used only to steer regrowth, never to score
local bestAttr = 3
local function values(s, allNodes)
	local vd, vf, seen = {}, {}, {}
	local cm = rawEval(s); local cd, cf = objectives(cm)
	local cMana = math.max(cm.manaRec / math.max(cm.manaCost, 0.1), 1e-3)
	local cDps, cStun = math.max(cm.dps, 1), math.max(cm.stunHit, 1e-4)
	local function steer(m, d, f)
		-- raw DPS, stun-per-hit, and mana-headroom signals prevent the sustain=min(1,rec/cost) cliff from blinding the proxy
		local rd = 100 * math.log(math.max(m.dps, 1) / cDps)
		local md = 100 * math.log(math.max(m.manaRec / math.max(m.manaCost, 0.1), 1e-3) / cMana)
		local sd = STUNW > 0 and (100 * math.log(math.max(m.stunHit, 1e-4) / cStun)) or 0
		local dd = math.max(d - cd, 0.25 * rd, 0.15 * md, 0.35 * sd)
		local df = f - cf
		if (m.fire or 0) > (cm.fire or 0) or (m.cold or 0) > (cm.cold or 0) or (m.light or 0) > (cm.light or 0) or (m.chaos or 0) > (cm.chaos or 0) then df = math.max(df, 0.15) end
		if m.str > cm.str or m.dex > cm.dex or m.int > cm.int then df = math.max(df, 0.08) end
		return dd, df
	end
	local scope = allNodes and U or within(s.set, FAR + 2)
	local attrBestD, attrBestF
	for id in pairs(scope) do
		local n = U[id]
		if s.set[id] then
			local t = copy(s); t.set[id] = nil; local m = rawEval(t); local d, f = objectives(m); vd[id], vf[id] = cd - d, cf - f
		elseif n.isAttribute then
			if not attrBestD then
				local bScore = -1e9
				for ai = 1, 3 do
					local t = copy(s); t.set[id] = true; t.at[id] = ai
					local m = rawEval(t); local d, f = objectives(m); local dd, df = steer(m, d, f)
					local sc = goal.lam * dd + (1 - goal.lam) * df - (penalty(m) - penalty(cm))
					if sc > bScore then bScore, attrBestD, attrBestF, bestAttr = sc, dd, df, ai end
				end
			end
			vd[id], vf[id] = attrBestD, attrBestF
		else
			local k = SCRATCH and n.type == "Socket" and "socket" or n.modKey
			if k == "" then vd[id], vf[id] = 0, 0
			else
				if not seen[k] then
					local t = copy(s); t.set[id] = true
					local m = rawEval(t); local d, f = objectives(m)
					seen[k] = { steer(m, d, f) }
				end
				vd[id], vf[id] = seen[k][1], seen[k][2]
			end
		end
	end
	return vd, vf
end
local function addPath(s, id, par)
	while id and not s.set[id] do
		s.set[id] = true; s.n = s.n + 1
		if U[id].isAttribute then s.at[id] = s.at[id] or attr0[id] or bestAttr end
		id = par[id]
	end
end
local function grow(s, v, greed)
	while s.n < budget do
		local free = budget - s.n
		local dist, par = within(s.set, free)
		local hasSock = SCRATCH and jewelAt and jewelSocket(s) ~= nil
		local explore = math.random() < 0.15
		local opts, total = {}, 0
		for id, d in pairs(dist) do
			if d > 0 then
				local n = U[id]
				local vi = (hasSock and n.type == "Socket") and 0 or (v[id] or 0)
				local floor = (n.type == "Keystone" and 0.35) or (n.type == "Notable" and 0.12) or (explore and 0.04 or 0)
				if vi > 0 or floor > 0 then
					local sum, p = 0, id
					while p and not s.set[p] do
						local vp = (hasSock and U[p].type == "Socket") and 0 or (v[p] or 0)
						sum = sum + math.max(vp, p == id and floor or 0)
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
		for _, o in ipairs(opts) do r = r - o[2]; if r <= 0 then addPath(s, o[1], par); break end end
		if r > 0 then addPath(s, opts[#opts][1], par) end
	end
end
local KS = { 1, 1, 2, 2, 3, 3, 4, 5, 6, 8, 10, 14 }
local function cut(s)
	local ids = {} for id in pairs(s.set) do if not locked[id] then ids[#ids + 1] = id end end
	if #ids == 0 then return end
	local k = KS[math.random(#KS)]
	-- of 30 sampled nodes, cut the largest branch that fits in k; occasionally (or if cycles block big cuts) cut a connected BFS ball to break loops
	local bestSeen, bestSize = nil, 0
	if math.random() >= 0.25 then
		for _ = 1, 30 do
			local id = ids[math.random(#ids)]
			local seen, c = reach(s.set, id)
			local size = s.n - c
			if size <= k and size > bestSize then
				local ok = true
				for o in pairs(s.set) do if not seen[o] and locked[o] then ok = false break end end
				if ok then bestSeen, bestSize = seen, size; if size == k then break end end
			end
		end
	end
	if not bestSeen or (k >= 5 and bestSize <= 2 and math.random() < 0.5) then
		for _ = 1, 8 do
			local seed = ids[math.random(#ids)]
			local drop, q, qs = { [seed] = true }, { seed }, 1
			local dn = 1
			while qs <= #q and dn < k do
				local cur = q[qs]; qs = qs + 1
				for _, o in ipairs(adj[cur]) do
					if dn < k and s.set[o] and not locked[o] and not drop[o] and math.random() < 0.7 then
						drop[o] = true; dn = dn + 1; q[#q + 1] = o
					end
				end
			end
			local keepSet = {} for o in pairs(s.set) do if not drop[o] then keepSet[o] = true end end
			local seen, c = reach(keepSet)
			local size = s.n - c
			if size > 0 and size <= k + 4 then
				local ok = true
				for o in pairs(s.set) do if not seen[o] and locked[o] then ok = false break end end
				if ok then bestSeen, bestSize = seen, size; break end
			end
		end
	end
	if bestSeen then for o in pairs(copy(s).set) do if not bestSeen[o] then s.set[o] = nil; s.n = s.n - 1; s.at[o] = attr0[o] end end end
end
local function flip(s)
	local ids = {} for id in pairs(s.set) do if U[id].isAttribute then ids[#ids + 1] = id end end
	if #ids == 0 then return false end
	local id = ids[math.random(#ids)]
	local cur = s.at[id] or attr0[id] or bestAttr
	s.at[id] = (cur + math.random(2) - 1) % 3 + 1 -- uniform over the other 2 attributes, never a no-op
	return true
end
local s0 = { set = {}, at = {}, n = nStart }
for id in pairs(start) do s0.set[id] = true; s0.at[id] = attr0[id] end
eval(s0)
do local _, c = reach(s0.set); assert(c == nStart, ("only %d of %d allocated nodes reach the start"):format(c, nStart)) end
assert(math.abs(s0.m.es - base.es) < 1 and math.abs(s0.m.sdps - base.sdps) < 1, "self-check: unchanged tree scores differently")
print("start: " .. H.fmt(s0.m) .. (" rc %.0f after %.2fs, points %d of %d"):format(s0.m.rc, s0.m.dl, nStart, budget))

if SCRATCH then
	for id in pairs(adj) do for i = #adj[id], 1, -1 do if banned[adj[id][i]] then table.remove(adj[id], i) end end end
	for id in pairs(banned) do adj[id] = {}; rootAdj[id] = nil; print("not allowed from scratch: " .. U[id].dn .. " " .. id .. " " .. table.concat(U[id].sd or {}, " / "):gsub("\n", " ")) end
	s0 = { set = {}, at = {}, n = 0 }; eval(s0)
	print("empty: " .. H.fmt(s0.m))
end
if os.getenv("PROF") then require("jit.p").start("Fm1", os.getenv("PROF")) end
local t0 = os.clock()
local best = s0
local function leafIds(s) local out = {} for id in pairs(s.set) do if not locked[id] then local _, c = reach(s.set, id); if c == s.n - 1 then out[#out + 1] = id end end end return out end
if MODE == "greedy" then
	local s = copy(s0); eval(s)
	for round = 1, 12 do
		for _ = 1, 3 do
			local bv, bt
			for _, id in ipairs(leafIds(s)) do local t = copy(s); t.set[id] = nil; t.n = t.n - 1; t.at[id] = attr0[id]; eval(t); if not bv or t.v > bv then bv, bt = t.v, t end end
			s = bt
		end
		while s.n < budget do
			local dist, par = within(s.set, math.min(4, budget - s.n))
			local bg, bt = 0, nil
			for id, d in pairs(dist) do if d > 0 and U[id].modKey ~= "" then
				local t = copy(s); addPath(t, id, par); eval(t); local g = (t.v - s.v) / d
				if g > bg then bg, bt = g, t end end end
			if not bt then break end
			s = bt
		end
		if s.v > best.v + 1e-6 then best = copy(s); eval(best) else break end
	end
else
	local tEnd, LOCAL = t0 + SEC, env("LOCAL", 1500)
	local VD, VF = values(s0, true)
	local tInit = os.clock()
	local function mix(lam) local v = {}; for id, x in pairs(VD) do v[id] = lam * x + (1 - lam) * VF[id] end return v end
	local LAMS, CAPS = { env("LAMBDA", 0.3) }, { MAXREFUND } -- one goal per run: long chains on one niche beat many niches with short ones
	if os.getenv("WIDE") then LAMS, CAPS = { 0.1, 0.3, 0.5, 0.7, 0.9 }, { 5, 10, 18, 1e9 } end
	local cells = {}
	for li, l in ipairs(LAMS) do for ci, c in ipairs(CAPS) do cells[#cells + 1] = { lam = l, cap = c, li = li, ci = ci, s = s0, pop = { s0 } } end end
	if MAXREFUND < 1e9 then for _, c in ipairs(cells) do c.cap = math.min(c.cap, MAXREFUND) end end
	local front = {} -- non-dominated feasible trees on (DPS, defence, refunds)
	local KEEP = env("KEEP", os.getenv("WIDE") and 5 or 8)
	local NICHE_DIFF = math.max(8, math.floor(budget * 0.18))
	local function symDiff(a, b)
		local da, db = 0, 0
		for id in pairs(a.set) do if not b.set[id] then da = da + 1 end end
		for id in pairs(b.set) do if not a.set[id] then db = db + 1 end end
		return math.max(da, db)
	end
	local function offer(s)
		local won = 0
		for _, c in ipairs(cells) do
			if better(s, c.s, c) then c.s = s; won = won + 1 end
			-- up to KEEP trees per niche differing by NICHE_DIFF+ nodes so distinct macro-skeletons survive to mature
			local blocked, weaker = false, {}
			for i, p in ipairs(c.pop) do
				if symDiff(p, s) < NICHE_DIFF then
					if not better(s, p, c) then blocked = true break else weaker[#weaker + 1] = i end
				end
			end
			if not blocked then
				for i = #weaker, 1, -1 do table.remove(c.pop, weaker[i]) end
				c.pop[#c.pop + 1] = s
				table.sort(c.pop, function(p, q) return cmpState(p, q, c) end)
				if #c.pop > KEEP then table.remove(c.pop) end
			end
		end
		if s.p == 0 and s.n <= budget then
			for _, p in ipairs(front) do if p.d >= s.d - 1e-9 and p.f >= s.f - 1e-9 and p.r <= s.r then return won end end
			for i = #front, 1, -1 do local p = front[i]; if s.d >= p.d and s.f >= p.f and s.r <= p.r then table.remove(front, i) end end
			front[#front + 1] = s
		end
		return won
	end
	local function localSearch(s, n, T0, c, v, keep)
		local added = {} -- protect a forced cluster for the first 60% while the rest adapts, then unlock so paths/nodes can refine
		for id in pairs(keep or {}) do if s.set[id] and not locked[id] then locked[id] = true; added[#added + 1] = id end end
		local releaseAt = math.floor(n * 0.6)
		local cur, top = s, s
		for i = 1, n do
			if os.clock() > tEnd then break end
			if i == releaseAt and #added > 0 then for _, id in ipairs(added) do locked[id] = nil end; added = {} end
			local f = i / n
			local T, mu = T0 * (0.05 / T0) ^ f, math.min(1, 0.04 * (1 / 0.04) ^ (f / 0.7))
			local t = copy(cur)
			if not (math.random() < 0.08 and flip(t)) then cut(t); grow(t, v, 0.5 + 2.5 * math.random()) end
			eval(t)
			local x, y = val(t, c, mu), val(cur, c, mu)
			if x > y or math.random() < math.exp((x - y) / T) then cur = t end
			if better(t, top, c) then top = t end
		end
		for _, id in ipairs(added) do locked[id] = nil end
		return top
	end
	local function prune(s, limit, v, keep) -- drop cheapest removable twigs by amortised stem value-per-point + noise
		while s.n > limit do
			local bid, bx
			for _, id in ipairs(leafIds(s)) do
				if not (keep and keep[id]) then
					local sum, len, prev, cur = v[id] or 0, 1, nil, id
					for _ = 1, 5 do
						local nxt, deg = nil, 0
						for _, o in ipairs(adj[cur]) do if s.set[o] then deg = deg + 1; if o ~= prev then nxt = o end end end
						if deg > 2 or not nxt or locked[nxt] or (keep and keep[nxt]) then break end
						sum = sum + (v[nxt] or 0); len = len + 1; prev, cur = cur, nxt
					end
					local x = math.min(v[id] or 0, sum / len) + math.random() * 0.6
					if not bx or x < bx then bid, bx = id, x end
				end
			end
			if not bid then return end
			s.set[bid] = nil; s.n = s.n - 1; s.at[bid] = attr0[bid]
		end
	end
	local targets, keystones = {}, {}
	for id, n in pairs(U) do
		if n.type == "Notable" then targets[#targets + 1] = id
		elseif n.type == "Keystone" then targets[#targets + 1] = id; keystones[#keystones + 1] = id end
	end
	table.sort(targets); table.sort(keystones)
	local cluster, nearNotables = {}, {} -- cluster: non-attribute passives up to 5 hops; nearNotables: same wheel (<= 2 hops)
	for _, id in ipairs(targets) do
		local seen, q, qs = { [id] = 0 }, { id }, 1
		local near = {}
		while qs <= #q do
			local x = q[qs]; qs = qs + 1
			for _, o in ipairs(adj[x]) do
				if seen[x] < 5 and seen[o] == nil and not U[o].isAttribute and (U[o].type == "Normal" or U[o].type == "Notable") then
					seen[o] = seen[x] + 1; q[#q + 1] = o
					if seen[o] <= 2 and U[o].type == "Notable" then near[#near + 1] = o end
				end
			end
		end
		table.remove(q, 1); cluster[id] = q; nearNotables[id] = near
	end
	local ops = {
		cross = function(a, b, v)
			local c = copy(a)
			for id in pairs(b.set) do if not c.set[id] then c.set[id] = true; c.n = c.n + 1; c.at[id] = b.at[id] end end
			-- bias connected components of the symmetric difference randomly so whole branches recombine instead of collapsing to v-greedy tips
			local pv = {} for id, x in pairs(v) do pv[id] = x end
			local seenDiff = {}
			for id in pairs(c.set) do
				if not seenDiff[id] and (a.set[id] ~= b.set[id]) then
					local bias = (math.random() - 0.5) * 4.0
					local q, qs = { id }, 1; seenDiff[id] = true
					while qs <= #q do
						local cur = q[qs]; qs = qs + 1
						pv[cur] = (pv[cur] or 0) + bias
						for _, o in ipairs(adj[cur]) do if c.set[o] and not seenDiff[o] and (a.set[o] ~= b.set[o]) then seenDiff[o] = true; q[#q + 1] = o end end
					end
				end
			end
			prune(c, budget, pv)
			return c
		end,
		jump = function(a, _, v, only)
			local s = copy(a)
			local dist, par = within(s.set, FAR)
			local opts, total = {}, 0
			for _, id in ipairs(only and { only } or targets) do if dist[id] and dist[id] > 0 then
				local baseV = U[id].type == "Keystone" and math.max(v[id] or 0, 2.5) or math.max(v[id] or 0, 0.05)
				local x = baseV; for _, q in ipairs(cluster[id]) do if not s.set[q] then x = x + math.max(v[q] or 0, 0) end end
				x = math.max(x / (dist[id] + 2), 1e-9) ^ 1.5; total = total + x; opts[#opts + 1] = { id, x } end end
			local r = math.random() * total
			for _, o in ipairs(opts) do r = r - o[2]; if r <= 0 then
				local keep, p = {}, o[1]; while p and not s.set[p] do keep[p] = true; p = par[p] end
				addPath(s, o[1], par)
				-- the whole cluster, outwards from the notable: some clusters only pay when taken complete
				local extra = {}
				for _, q in ipairs(cluster[o[1]]) do
					local touching = false; for _, z in ipairs(adj[q]) do touching = touching or s.set[z] end
					if touching and not s.set[q] and (v[q] or 0) > 0 then s.set[q] = true; s.n = s.n + 1; keep[q] = true; extra[q] = true end
				end
				prune(s, budget, v, keep)
				if s.n > budget then for q in pairs(extra) do keep[q] = nil end; prune(s, budget, v, keep) end
				if s.n > budget then prune(s, budget, v) end
				return s, keep
			end end
			return s
		end,
		rebuild = function(a) local s = copy(a); local target = budget * (0.4 + 0.45 * math.random()); for _ = 1, 80 do if s.n <= target then break end; cut(s) end return s end,
	}
	local names, stat = { "cross", "jump", "rebuild" }, {}
	for _, n in ipairs(names) do stat[n] = { 0, 0 } end
	offer(s0)
	-- warm start: trees from earlier runs (INIT = comma-separated build files), only where every node is allowed here
	for path in (os.getenv("INIT") or ""):gmatch("[^,]+") do
		local f = assert(io.open(path)); local x = f:read("*a"); f:close()
		local s = { set = {}, at = {}, n = 0 }
		local idx = { str = 1, dex = 2, int = 3 }
		for id in x:match('<Spec [^>]*nodes="([^"]*)"'):gmatch("%d+") do id = tonumber(id); if U[id] then s.set[id] = true; s.n = s.n + 1; if U[id].isAttribute then s.at[id] = attr0[id] or bestAttr end end end
		local ov = x:match("<AttributeOverride [^>]*>") or ""
		for k, i in pairs(idx) do for id in (ov:match(k .. 'Nodes="([^"]*)"') or ""):gmatch("%d+") do id = tonumber(id); if s.set[id] then s.at[id] = i end end end
		local ok = true; for id in pairs(locked) do ok = ok and s.set[id] end
		local _, c = reach(s.set)
		if ok and c == s.n and s.n <= budget then eval(s); offer(s) else print("INIT skipped " .. path) end
	end
	-- phase 1: force promising clusters across both target and complementary DPS/defence rankings (+ allowed keystones)
	local scanned, hits = 0, 0
	do
		local free = {} for _, c in ipairs(cells) do if c.ci == #CAPS then free[c.li] = c end end
		local done = {}
		local dist = within(s0.set, FAR)
		local scanSpecs = #LAMS > 1 and { { 2, LAMS[2] }, { 4, LAMS[4] } } or { { 1, LAMS[1] }, { 1, LAMS[1] <= 0.5 and 0.85 or 0.15 } }
		local lists = {}
		for _, sp in ipairs(scanSpecs) do
			local v, l = mix(sp[2]), {}
			for _, id in ipairs(targets) do if dist[id] and dist[id] > 0 then
				local baseV = U[id].type == "Keystone" and math.max(v[id] or 0, 2.5) or math.max(v[id] or 0, 0)
				local x, size = baseV, dist[id]
				for _, q in ipairs(cluster[id]) do if not s0.set[q] and (v[q] or 0) > 0 then x = x + v[q]; size = size + 1 end end
				if x > 0 then l[#l + 1] = { id, x / size } end
			end end
			table.sort(l, function(a, b) return a[2] > b[2] end); lists[#lists + 1] = { sp[1], v, l }
		end
		local tScan = tInit + (os.getenv("INIT") and 0.15 or 0.30) * math.max(1, tEnd - tInit)
		for i = 1, 60 do for _, x in ipairs(lists) do
			local o = x[3][i]
			if o and not done[o[1]] and os.clock() < tScan then
				done[o[1]] = true; for _, q in ipairs(nearNotables[o[1]] or {}) do done[q] = true end
				local s, keep = ops.jump(s0, nil, x[2], o[1]); grow(s, x[2], 1.5); eval(s)
				s = localSearch(s, LOCAL, 3.0, free[x[1]], x[2], keep)
				scanned = scanned + 1; if offer(s) > 0 then hits = hits + 1 end
			end
		end end
	end
	print(("cluster scan: %d clusters forced, %d won a niche, %.0fs"):format(scanned, hits, os.clock() - t0))
	local gen = 0
	while os.clock() < tEnd do
		gen = gen + 1
		local c
		repeat c = cells[math.random(#cells)] until os.clock() > t0 + 0.7 * SEC or c.ci == #CAPS -- relocate freely first, then specialise
		-- parent pool: the niche and its neighbours, sometimes any niche
		local pool = {}
		local far = math.random() < 0.25
		for _, x in ipairs(cells) do if far or (math.abs(x.li - c.li) <= 1 and math.abs(x.ci - c.ci) <= 1) then pool[#pool + 1] = x.pop[math.random(#x.pop)] end end
		local a, b = c.pop[math.min(math.random(#c.pop), math.random(#c.pop))], pool[math.random(#pool)]
		if c.ci < #CAPS and math.random() < 0.25 then b = s0 end -- pull big respecs back towards the current tree
		if math.random() < 0.3 then a = pool[math.random(#pool)] end
		local op = names[math.random(#names)]
		if op == "cross" and a == b then op = "jump" end
		local v = mix(c.lam)
		local s, keep = ops[op](a, b, v); grow(s, v, 1.5); eval(s)
		s = localSearch(s, LOCAL, 3.0, c, v, keep)
		stat[op][1] = stat[op][1] + 1; if offer(s) > 0 then stat[op][2] = stat[op][2] + 1 end
		if gen % math.ceil(6000 / LOCAL) == 0 then
			local p = c.pop[math.random(#c.pop)]
			local nd, nf = values(p, false)
			for id, x in pairs(nd) do VD[id] = VD[id] and (0.3 * VD[id] + 0.7 * x) or x; VF[id] = VF[id] and (0.3 * VF[id] + 0.7 * nf[id]) or nf[id] end
			collectgarbage("collect")
		end
	end
	local t = {} for _, n in ipairs(names) do t[#t + 1] = ("%s %d/%d"):format(n, stat[n][2], stat[n][1]) end
	print(("search: %d generations, %d evals, %.1f ms/eval; children that won a niche: %s"):format(gen, evals, (os.clock() - t0) * 1000 / evals, table.concat(t, ", ")))
	local top
	local function checkBest(s)
		if feasible(s, goal) and (not top or legacy(s) > legacy(top)) then top = s end
		if better(s, best, goal) then best = s end
	end
	for _, c in ipairs(cells) do checkBest(c.s); for _, p in ipairs(c.pop) do checkBest(p) end end
	for _, p in ipairs(front) do checkBest(p) end
	if top then print(("comparison score (earlier single score): %.2f"):format(legacy(top))) else print("no feasible tree found in the population") end
	eval(best)
	table.sort(front, function(x, y) if x.r ~= y.r then return x.r < y.r end return x.d > y.d end)
	print(("## Frontier: %d non-dominated trees. Best per niche:"):format(#front))
	local seen = {}
	for ci = 1, #CAPS do for li = #LAMS, 1, -1 do for _, c in ipairs(cells) do if c.li == li and c.ci == ci and c.s.p == 0 then
		local k = ("%.2f/%.2f/%d"):format(c.s.d, c.s.f, c.s.r)
		if not seen[k] then seen[k] = true; print(("  refund %2d  DPS wt %.1f  sDPS %6.0f (%+.1f%%) burst %6.0f  ES %5.0f  EHP %6.0f  recharge %4.0f after %.2fs  mana %3.0f%%"):format(c.s.r, c.lam, c.s.m.sdps, (c.s.m.sdps / base.sdps - 1) * 100, c.s.m.dps, c.s.m.es, c.s.m.ehp, c.s.m.rc, c.s.m.dl, c.s.m.sustain * 100)) end
	end end end end
end
if os.getenv("PROF") then require("jit.p").stop() end
-- polish: fill any unused points, then try 1-for-1 swaps (all attribute choices) and 2-for-2 twig swaps without breaking feasibility
local swaps, pStart = 0, os.clock()
if MODE ~= "greedy" then
	local pLimit = env("POLISH", 60)
	local function tryAdd(baseState, o, par, curBest)
		local bt = curBest
		if U[o].isAttribute then
			for ai = 1, 3 do
				local t = copy(baseState); addPath(t, o, par); t.at[o] = ai; eval(t)
				if better(t, bt, goal) then bt = t end
			end
		else
			local t = copy(baseState); addPath(t, o, par); eval(t)
			if better(t, bt, goal) then bt = t end
		end
		return bt
	end
	while best.n < budget and os.clock() - pStart < pLimit do
		local dist, par = within(best.set, 1)
		local bt = best
		for o, d in pairs(dist) do if d == 1 then bt = tryAdd(best, o, par, bt) end end
		if bt == best then break end
		best = bt; swaps = swaps + 1
	end
	local improved = true
	while improved and os.clock() - pStart < pLimit do
		improved = false
		for id in pairs(copy(best).set) do if U[id].isAttribute then for i = 1, 3 do local t = copy(best); t.at[id] = i; eval(t); if better(t, best, goal) then best = t; improved = true; swaps = swaps + 1 end end end end
		for _, id in ipairs(leafIds(best)) do
			if os.clock() - pStart >= pLimit then break end
			local c = copy(best)
			if c.set[id] then
				c.set[id] = nil; c.n = c.n - 1; c.at[id] = attr0[id]
				local dist, par = within(c.set, 1)
				local bt = best
				for o, d in pairs(dist) do if d == 1 and o ~= id then bt = tryAdd(c, o, par, bt) end end
				if bt ~= best then best = bt; improved = true; swaps = swaps + 1; break end
			end
		end
		if not improved and os.clock() - pStart < pLimit then
			-- 2-for-2 twig swaps: drop a 2-node twig, try adding a distance-2 notable/node
			for _, id in ipairs(leafIds(best)) do
				if os.clock() - pStart >= pLimit then break end
				local parent
				for _, o in ipairs(adj[id]) do if best.set[o] then if parent then parent = false break else parent = o end end end
				if parent and not locked[parent] then
					local c = copy(best); c.set[id] = nil; c.set[parent] = nil; c.n = c.n - 2; c.at[id] = attr0[id]; c.at[parent] = attr0[parent]
					local _, rc = reach(c.set)
					if rc == c.n then
						local dist, par = within(c.set, 2)
						local bt = best
						for o, d in pairs(dist) do if d == 2 and o ~= id and o ~= parent then bt = tryAdd(c, o, par, bt) end end
						if bt ~= best then best = bt; improved = true; swaps = swaps + 1; break end
					end
				end
			end
		end
	end
	print(("polish: %d swaps, %s"):format(swaps, improved and "stopped on time" or "no single/2-twig swap improves it"))
end
print(("%s: %d evals in %.0fs, score %.2f -> %.2f, comparison score %.2f"):format(MODE, evals, os.clock() - t0, s0.v, best.v, legacy(best)))
local m = best.m
do local x = rawEval(best, true); for k, v in pairs(x) do if type(v) == "number" then assert(math.abs(v - m[k]) <= 1e-6 * math.max(1, math.abs(v)), ("self-check: fast and full calculation disagree on %s: fast %s full %s"):format(k, tostring(m[k]), tostring(v))) end end end
print("best:  " .. H.fmt(m) .. (" rc %.0f after %.2fs maxhit fire %.0f phys %.0f chaos %.0f"):format(m.rc, m.dl, m.mhF, m.mhP, m.mhC) .. (STUNW > 0 and (" stun %.1f%%/hit (%.1f%%/s)"):format(m.stunHit, m.stun) or ""))
print(("change: sDPS %+.1f%% raw %+.1f%% ES %+d recharge %+d EHP %+d Life %+d  valid %s Str %d Int %d/%d"):format((m.sdps / base.sdps - 1) * 100, (m.dps / base.dps - 1) * 100, m.es - base.es, m.rc - base.rc, m.ehp - base.ehp, m.life - base.life, tostring(m.reqOk), m.str, m.int, m.reqInt) .. (STUNW > 0 and (" stun/s %+.1f%%"):format((m.stun / ref.stun - 1) * 100) or ""))
local function line(id) return ("%s[%d]%s %s"):format(U[id].isAttribute and (ATTR[best.at[id] or attr0[id] or 3]) or U[id].dn, id, U[id].type == "Notable" and "*" or "", U[id].isAttribute and "" or table.concat(U[id].sd or {}, " / "):gsub("\n", " "):sub(1, 110)) end
local outN, inN, swN = {}, {}, {}
for id in pairs(start) do if not best.set[id] then outN[#outN + 1] = id elseif best.at[id] ~= attr0[id] then swN[#swN + 1] = id end end
-- additions in an order that always connects
local have = {} for id in pairs(start) do if best.set[id] and not SCRATCH then have[id] = true end end
have = reach(have)
local orphans = {} for id in pairs(best.set) do if start[id] and not have[id] and not SCRATCH then orphans[id] = true end end
local more = true
while more do more = false; for id in pairs(best.set) do if not have[id] then local ok = rootAdj[id]; for _, o in ipairs(adj[id]) do ok = ok or have[o] end; if ok then have[id] = true; more = true; if SCRATCH or not start[id] then inN[#inN + 1] = id end end end end end
if SCRATCH then -- the whole tree in take order, entered only through the class's own first nodes
	assert(#inN == best.n and rootAdj[inN[1]], "self-check: tree does not grow from the class start"); outN, swN = {}, {}
	local t = {} for id in pairs(rootAdj) do t[#t + 1] = ("%s[%d] %s"):format(U[id].dn, id, best.set[id] and "taken" or "not taken") end
	print("class entry nodes: " .. table.concat(t, ", "))
end
print(("## refund %d, add %d, switch %d attributes"):format(#outN, #inN, #swN))
for _, id in ipairs(outN) do print("  - " .. line(id)) end
for _, id in ipairs(inN) do print("  + " .. line(id)) end
for _, id in ipairs(swN) do print("  ~ " .. ATTR[attr0[id]] .. " -> " .. line(id)) end
if next(orphans) then local t = {} for id in pairs(orphans) do t[#t + 1] = id end print("  note: kept nodes that need an added path first: " .. table.concat(t, ",")) end

if ARGS[2] then
	for id in pairs(start) do if U[id].isAttribute then spec.hashOverrides[id] = nil end; spec:DeallocSingleNode(U[id]) end
	for id in pairs(best.set) do
		local n = spec.nodes[id]; n.alloc = true; n.allocMode = 0; spec.allocNodes[id] = n
		if n.isAttribute then spec:SwitchAttributeNode(id, best.at[id] or 3) end
	end
	spec:BuildAllDependsAndPaths()
	assert(spec:CountAllocNodes() == best.n, ("self-check: PoB kept %d of %d nodes, so the tree was not connected"):format((spec:CountAllocNodes()), best.n))
	local j = jewelSocket(best)
	if j and j ~= jewelAt then
		local it, id = build.itemsTab, spec.jewels[jewelAt]
		it.sockets[jewelAt]:SetSelItemId(0); it.sockets[j]:SetSelItemId(id); print("jewel moved to socket " .. j)
	end
	local a = H.measure(H.recalc())
	assert(math.abs(a.es - m.es) < 2 and math.abs(a.sdps / m.sdps - 1) < 0.005 and math.abs(a.ehp / m.ehp - 1) < 0.005, ("self-check: applied ES %.0f sDPS %.0f EHP %.0f vs searched %.0f %.0f %.0f"):format(a.es, a.sdps, a.ehp, m.es, m.sdps, m.ehp))
	H.save(ARGS[2])
	H.load(ARGS[2]); H.setMainSkill(SKILL); local r = H.measure(H.recalc())
	assert(math.abs(r.es - m.es) < 2 and math.abs(r.sdps / m.sdps - 1) < 0.005, "self-check: saved build reloads differently")
	print("applied, saved and reloaded identically: " .. ARGS[2])
end
