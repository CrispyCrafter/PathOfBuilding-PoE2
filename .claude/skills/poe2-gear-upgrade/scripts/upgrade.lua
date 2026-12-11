-- upgrade.lua <base.xml> <qdir> <budgetEx> : score every <slot>.results.json listing, then find the best combination within budget.
-- One process, one build load. Env: SKILL, W, RATES, TOP (rows per slot), MINMS (min movement speed delta %)
local ARGS, SELF = { ... }, arg[0]
local H = dofile(SELF:gsub("[^/]+$", "") .. "pobh.lua")
local dkjson = require "dkjson"
local qdir, budget, TOP = ARGS[2], tonumber(ARGS[3]), tonumber(os.getenv("TOP") or 5)
local FILES = { Helmet = { "Helmet" }, Body_Armour = { "Body Armour" }, Gloves = { "Gloves" }, Boots = { "Boots" }, Belt = { "Belt" }, Amulet = { "Amulet" },
	Ring_1 = { "Ring 1", "Ring 2" }, Ring_2 = { "Ring 1", "Ring 2" }, Weapon_1 = { "Weapon 1" } }
local ORDER = { "Helmet", "Body Armour", "Gloves", "Boots", "Belt", "Amulet", "Ring 1", "Ring 2", "Weapon 1" }
-- JEWELS="21984,61419": socket node ids; any Jewel_<id> results file is tried in every listed socket
local socks = {} for id in (os.getenv("JEWELS") or ""):gmatch("%d+") do socks[#socks + 1] = "Jewel " .. id; ORDER[#ORDER + 1] = "Jewel " .. id end
for _, s in ipairs(socks) do FILES[s:gsub(" ", "_")] = socks end
local rates = {} for k, v in (os.getenv("RATES") or ""):gmatch("([%w-]+)=([%d.]+)") do rates[k] = tonumber(v) end
rates.exalted = 1
-- log-scaled so +10% counts the same everywhere: DPS, ES, EHP, recharge (%/s), item rarity
local w = {} for x in (os.getenv("W") or "1,0.3,1,0.4,0"):gmatch("[^,]+") do w[#w + 1] = tonumber(x) end
local function plain(t) return (t:gsub("%[([^%]|]+)|([^%]]+)%]", "%2"):gsub("%[([^%]]+)%]", "%1")) end

H.load(ARGS[1]); H.setMainSkill(os.getenv("SKILL") or "Spark"); H.recalc()
local calc = build.calcsTab:GetMiscCalculator()
local base = H.measure(calc({}))
local esOff = base.es < 100 and 150 or 0
local function rcRate(m) return m.es >= 10 and (m.rc / m.es) or (base.es < 100 and 0.125 or 0.01) end
local ref = { sdps = math.max(base.sdps, 1), es = base.es + esOff, ehp = math.max(base.ehp, 1), rc = math.max(rcRate(base), 0.01) }
local function score(m) return 100 * (w[1] * math.log(math.max(m.sdps, 1) / ref.sdps) + w[2] * math.log(math.max(m.es + esOff, 1) / ref.es) + w[3] * math.log(math.max(m.ehp, 1) / ref.ehp) + w[4] * math.log(math.max(rcRate(m), 0.01) / ref.rc) + (w[5] or 0) * math.log((100 + m.rar) / (100 + base.rar))) end
local function show(r, m)
	return ("%+6.1f %4.0fex sDPS %+5.1f%% (raw %+5.1f%%, mana %3.0f%%) ES %+5d rc %+4d EHP %+5d Life %+4d mhF %+5d mhP %+5d mhC %+5d res %+d/%+d/%+d/%+d MS %+.0f%% rarity %d%%%s"):format(score(m), r.ex,
		(m.sdps / base.sdps - 1) * 100, (m.dps / base.dps - 1) * 100, m.sustain * 100, m.es - base.es, m.rc - base.rc, m.ehp - base.ehp, m.life - base.life,
		m.mhF - base.mhF, m.mhP - base.mhP, m.mhC - base.mhC, m.fire - base.fire, m.cold - base.cold, m.light - base.light, m.chaos - base.chaos, (m.ms - base.ms) * 100, m.rar,
		m.reqOk and "" or (" REQ(S%d/%d D%d/%d I%d/%d)"):format(m.str, m.reqStr, m.dex, m.reqDex, m.int, m.reqInt))
end
print("base: " .. H.fmt(base) .. (" recharge %.0f"):format(base.rc))

local bySlot, seen, n, skipped, t0 = {}, {}, 0, { price = 0, dup = 0, bad = 0 }, os.clock()
for file, slots in pairs(FILES) do
	local f = io.open(qdir .. "/" .. file .. ".results.json")
	for _, l in ipairs(f and dkjson.decode(f:read("*a")) or {}) do
		local p = l.listing.price or {}
		local ex = rates[p.currency or ""] and p.amount * rates[p.currency]
		if seen[l.id] then skipped.dup = skipped.dup + 1
		elseif not ex or ex > budget then skipped.price = skipped.price + 1
		else
			seen[l.id] = true
			for k, v in pairs(l.item) do if type(v) == "table" and k:match("Mods$") then for i, m in ipairs(v) do v[i] = plain(type(m) == "table" and (m.description or "") or m) end end end
			for _, slot in ipairs(slots) do
				local ok, item = pcall(H.parseItem, l.item, slot)
				if ok then
					n = n + 1
					-- the calculator keeps skills granted by the replaced item (e.g. a staff's Sigil of Power), so weapons must really be equipped
					local m = slot:match("^Weapon") and H.tryAll({ { slot = slot, item = item } }); if m then H.tryAll({}) end
					m = m or H.measure(H.try(calc, slot, item))
					bySlot[slot] = bySlot[slot] or {}
					table.insert(bySlot[slot], { slot = slot, item = item, m = m, sc = score(m), ex = ex, id = l.id, seller = l.listing.account.name,
						price = p.amount .. " " .. p.currency, name = (l.item.name ~= "" and l.item.name .. ", " or "") .. (l.item.typeLine or ""),
						mods = table.concat(l.item.implicitMods or {}, " / ") .. " || " .. table.concat(l.item.explicitMods or {}, " / ") })
				else skipped.bad = skipped.bad + 1; io.write("parse failed: ", tostring(item), "\n") end
			end
		end
	end
	if f then f:close() end
	collectgarbage("collect")
end
print(("scored %d in %.1fs (%.0f ms each), skipped %d over budget/unpriced, %d duplicates, %d unparsed"):format(n, os.clock() - t0, (os.clock() - t0) / math.max(n, 1) * 1000, skipped.price, skipped.dup, skipped.bad))

-- keep per slot only listings no cheaper one beats (a listing short on attributes may be rescued by another piece, so it does not evict valid ones)
local front = {}
for _, slot in ipairs(ORDER) do
	local rows = bySlot[slot] or {}
	table.sort(rows, function(a, b) return a.sc > b.sc end)
	if #rows > 0 then print("## " .. slot) end
	for i = 1, math.min(TOP, #rows) do print("  " .. show(rows[i], rows[i].m) .. "\n      " .. rows[i].name .. " (" .. rows[i].price .. ") " .. rows[i].mods:sub(1, 280) .. " | " .. rows[i].id:sub(1, 10) .. " @" .. rows[i].seller) end
	table.sort(rows, function(a, b) if a.ex ~= b.ex then return a.ex < b.ex end return a.sc > b.sc end)
	local keep, best, bestReq = {}, 0, 0
	for _, r in ipairs(rows) do
		if r.m.reqOk and r.sc > best + 0.5 then best = r.sc; keep[#keep + 1] = r
		elseif not r.m.reqOk and r.sc > bestReq + 0.5 then bestReq = r.sc; keep[#keep + 1] = r end
	end
	front[#front + 1] = keep
end
H.tryAll({})
-- self-check: equipping must reproduce the calculator for each slot's best single item, and ids must be unique
do
	local ids = {}
	for _, slot in ipairs(ORDER) do
		local r; for _, x in ipairs(bySlot[slot] or {}) do if not r or x.sc > r.sc then r = x end end
		if r then
			local m = H.tryAll({ r }); H.tryAll({})
			assert(math.abs(m.es - r.m.es) < 1.5 and math.abs(m.sdps / r.m.sdps - 1) < 0.005, ("self-check: %s equip ES %.0f DPS %.0f vs scored ES %.0f DPS %.0f"):format(slot, m.es, m.sdps, r.m.es, r.m.sdps))
			assert(not ids[r.item.id], "duplicate item id"); ids[r.item.id] = true
		end
	end
end
-- Hill climb on true recalculations. Constraints: attributes met, MINSTR, sustained DPS >= DPSFLOOR x base, spend <= budget.
-- A move sets one slot to a candidate (or back to current gear); a swap also frees a second slot so budget can shift. Several seeds.
local floor, minStr = tonumber(os.getenv("DPSFLOOR") or 1), tonumber(os.getenv("MINSTR") or 0)
local evals, cache = 0, {}
-- RESCAP=1: fire/cold/lightning may not fall below min(current, 75)
local function resShort(m)
	if not os.getenv("RESCAP") then return 0 end
	local n = 0
	for _, k in ipairs({ "fire", "cold", "light" }) do n = n + math.max(0, math.min(base[k] or 75, 75) - (m[k] or 0)) end
	return n
end
local function value(pick)
	local list, ex, ids, key = {}, 0, {}, {}
	for _, s in ipairs(ORDER) do local r = pick[s]; if r then
		if ids[r.id] then return -1e9 end; ids[r.id] = true
		list[#list + 1] = r; ex = ex + r.ex; key[#key + 1] = s .. r.id end end
	if ex > budget then return -1e9 end
	key = table.concat(key, "|")
	local c = cache[key]
	if not c then
		evals = evals + 1
		local m = H.tryAll(list)
		local pen = (m.reqOk and 0 or 1000) + math.max(0, minStr - m.str) * 100 + math.max(0, floor - 0.001 - m.sdps / ref.sdps) * 1000 + resShort(m) * 100
		c = { m = m, ex = ex, list = list, p = pen, v = score(m) - pen }
		cache[key] = c
	end
	return c.v, c
end
local cands = {}
for i, slot in ipairs(ORDER) do
	local rows = front[i]; table.sort(rows, function(a, b) return a.sc > b.sc end)
	-- add best value-for-money, DPS, raw pool (ignoring single-slot resist dips), resist, mana, and attribute pieces so multi-slot synergies survive
	local all = bySlot[slot] or {}
	local function topBy(fn, n)
		local t = { unpack(all) }
		table.sort(t, function(a, b) return fn(a) > fn(b) end)
		return { t, n }
	end
	local lists = {
		{ rows, 8 },
		topBy(function(a) return a.sc / (a.ex + 20) end, 3),
		topBy(function(a) return a.m.sdps end, 2),
		topBy(function(a) return math.log(math.max(a.m.dps, 1) / math.max(base.dps, 1)) + math.log(math.max(a.m.es + esOff, 1) / ref.es) end, 2),
		topBy(function(a) return (a.m.fire or 0) + (a.m.cold or 0) + (a.m.light or 0) + (a.m.chaos or 0) end, 2),
		topBy(function(a) return a.m.manaRec / math.max(a.m.manaCost, 0.1) end, 2),
		topBy(function(a) return (a.m.str or 0) + (a.m.dex or 0) + (a.m.int or 0) end, 1),
	}
	local set, out = {}, {}
	for _, t in ipairs(lists) do for j = 1, math.min(t[2], #t[1]) do local r = t[1][j]; if not set[r.id] then set[r.id] = true; out[#out + 1] = r end end end
	-- START pieces are always candidates
	for _, r in ipairs(all) do if not set[r.id] and (os.getenv("START") or ""):find(r.id:sub(1, 10), 1, true) then set[r.id] = true; out[#out + 1] = r end end
	cands[slot] = out
end
local tStart, results = os.clock(), {}
local function climb(pick)
	local v = value(pick)
	while true do
		local bestV, bestP = v, nil
		for _, s in ipairs(ORDER) do
			for j = 0, #cands[s] do
				local p = {}; for k, x in pairs(pick) do p[k] = x end; p[s] = cands[s][j]
				local nv = value(p); if nv > bestV + 0.05 then bestV, bestP = nv, p end
				if nv == -1e9 and cands[s][j] then for _, o in ipairs(ORDER) do if o ~= s and p[o] then -- over budget: free one other slot
					local q = {}; for k, x in pairs(p) do if k ~= o then q[k] = x end end
					local qv = value(q); if qv > bestV + 0.05 then bestV, bestP = qv, q end
				end end end
			end
		end
		if not bestP and os.getenv("PAIRS") then -- no single move helps: change two slots at once
			for i, s1 in ipairs(ORDER) do for j = i + 1, #ORDER do local s2 = ORDER[j]
				for a = 0, #cands[s1] do for b = 0, #cands[s2] do
					local p = {}; for k, x in pairs(pick) do p[k] = x end; p[s1], p[s2] = cands[s1][a], cands[s2][b]
					local nv = value(p); if nv > bestV + 0.05 then bestV, bestP = nv, p end
				end end
			end end
		end
		if not bestP then break end
		pick, v = bestP, bestV
	end
	local _, c = value(pick); results[#results + 1] = c
end
-- seeds: additive beam search over the candidates, best kits re-scored for real; climbing from one start gets stuck in local optima
local beam = { { ex = 0, sc = 0, pick = {}, ids = {} } }
for _, s in ipairs(ORDER) do
	local nxt = {}
	for _, b in ipairs(beam) do
		nxt[#nxt + 1] = b
		for _, r in ipairs(cands[s]) do if not b.ids[r.id] and b.ex + r.ex <= budget then
			local p, ids = {}, {}; for k, x in pairs(b.pick) do p[k] = x; ids[x.id] = true end; p[s] = r; ids[r.id] = true
			nxt[#nxt + 1] = { ex = b.ex + r.ex, sc = b.sc + r.sc, pick = p, ids = ids }
		end end
	end
	table.sort(nxt, function(a, b) return a.sc > b.sc end)
	beam = {}; for i = 1, math.min(1500, #nxt) do beam[i] = nxt[i] end
end
local seeds = {}
for i = 1, math.min(tonumber(os.getenv("SEEDS") or 150), #beam) do seeds[i] = { pick = beam[i].pick, v = (value(beam[i].pick)) } end
table.sort(seeds, function(a, b) return a.v > b.v end)
local climbed = {}
for _, sd in ipairs(seeds) do
	local distinct = true
	for _, prev in ipairs(climbed) do
		local d = 0; for _, s in ipairs(ORDER) do if (sd.pick[s] and sd.pick[s].id) ~= (prev[s] and prev[s].id) then d = d + 1 end end
		if d < 2 then distinct = false break end
	end
	if distinct then climbed[#climbed + 1] = sd.pick; climb(sd.pick); if #climbed >= 5 then break end end
end
climb({})
if os.getenv("START") then -- START="Slot=idprefix,...": also climb from this kit
	local p = {}
	for s, id in os.getenv("START"):gmatch("([^=,]+)=(%x+)") do
		for _, r in ipairs(cands[s]) do if r.id:sub(1, #id) == id then p[s] = r end end
		assert(p[s], "START piece not found or over budget: " .. s)
	end
	local v, c = value(p); print(("start kit: value %.1f "):format(v) .. show(c or { ex = 0 }, c.m))
	climb(p)
end
H.tryAll({})
table.sort(results, function(a, b)
	local fa, fb = (a.p or 0) == 0, (b.p or 0) == 0
	if fa ~= fb then return fa end
	return a.v > b.v
end)
print(("## Best kits within %d ex (%d true evaluations, %.0fs)"):format(budget, evals, os.clock() - tStart))
local shown = {}
for _, c in ipairs(results) do
	local k = {}; for _, p in ipairs(c.list) do k[#k + 1] = p.id end; k = table.concat(k)
	if not shown[k] then shown[k] = true
		print((c.v < -50 and "INVALID " or "") .. show(c, c.m) .. (" Str %d Int %d/%d"):format(c.m.str, c.m.int, c.m.reqInt))
		for _, p in ipairs(c.list) do print(("   %-12s %4.0fex (%s) %s | %s @%s\n        %s"):format(p.slot, p.ex, p.price, p.name, p.id:sub(1, 10), p.seller, p.mods:sub(1, 300))) end
	end
end
-- buying order for the best kit: each step the piece that helps most per ex, given what is already bought
local best, have, left = results[1], {}, {}
for _, p in ipairs(best.list) do left[#left + 1] = p end
print("## Buying order (best kit)")
while #left > 0 do
	local bi, bv, bc
	for i, p in ipairs(left) do
		local t = { unpack(have) }; t[#t + 1] = p
		local m = H.tryAll(t); local v = (m.reqOk and 0 or -1000) - math.max(0, floor - m.sdps / base.sdps) * 300 + score(m) / (p.ex + 10)
		if not bv or v > bv then bi, bv, bc = i, v, m end
	end
	have[#have + 1] = table.remove(left, bi)
	local ex = 0; for _, p in ipairs(have) do ex = ex + p.ex end
	print(("   +%-12s total "):format(have[#have].slot) .. show({ ex = ex }, bc))
end
H.tryAll({})
if os.getenv("SAVE") then
	local m = H.tryAll(best.list)
	for _, p in ipairs(best.list) do table.insert(build.itemsTab.itemOrderList, p.item.id) end -- only listed items are written
	H.save(os.getenv("SAVE"))
	for _ = 1, #best.list do table.remove(build.itemsTab.itemOrderList) end
	H.tryAll({})
	-- self-check: the saved file must reload to the same numbers
	H.load(os.getenv("SAVE")); H.setMainSkill(os.getenv("SKILL") or "Spark")
	local r = H.measure(H.recalc())
	print(("saved %s, reloaded: %s"):format(os.getenv("SAVE"), H.fmt(r)))
	assert(math.abs(r.es - m.es) < 2 and math.abs(r.sdps / m.sdps - 1) < 0.01, "self-check: saved kit reloads differently")
	H.load(ARGS[1]); H.setMainSkill(os.getenv("SKILL") or "Spark")
end
local after = H.measure(H.recalc())
assert(math.abs(after.es - base.es) < 1 and math.abs(after.sdps - base.sdps) < 1, "self-check failed: build was not restored after combinations")
