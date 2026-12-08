-- genq.lua <build.xml> <outdir> <maxPriceEx> <maxLevel> <esWeight> <slot>... : write PoB weighted trade queries (one JSON per slot)
local ARGS, SELF = { ... }, arg[0]
local H = dofile(SELF:gsub("[^/]+$", "") .. "pobh.lua")
local dkjson = require "dkjson"
H.load(ARGS[1]); H.setMainSkill(os.getenv("SKILL") or "Spark"); H.recalc()
local outdir, maxPrice, maxLevel, esW = ARGS[2], tonumber(ARGS[3]), tonumber(ARGS[4]), tonumber(ARGS[5])
main.OpenPopup = function() end; main.ClosePopup = function() end -- headless: no popups
local gen = new("TradeQueryGenerator"):TradeQueryGenerator({ itemsTab = build.itemsTab })
gen.tradeTypeIndex = 2 -- "available": instant buyout + online in-person
for i = 6, #ARGS do
	local slotName = ARGS[i]
	local slot = build.itemsTab.slots[slotName]
	gen.lastMaxPrice, gen.lastMaxLevel = maxPrice, maxLevel; gen.lastMaxPriceTypeIndex = os.getenv("EXONLY") and 2 or nil -- 2 = Exalted Orb only
	gen:StartQuery(slot, {
		statWeights = { { stat = "FullDPS", weightMult = 1 }, { stat = "EnergyShield", weightMult = esW }, { stat = "TotalEHP", weightMult = tonumber(os.getenv("EHPW") or 0) } },
		includeCorrupted = true, includeMirrored = false, maxPrice = maxPrice, maxLevel = maxLevel, jewelType = os.getenv("JEWELTYPE") or "Base",
	})
	assert(gen.calcContext.co, "no query for " .. slotName)
	while coroutine.status(gen.calcContext.co) ~= "dead" do
		local ok, err = coroutine.resume(gen.calcContext.co, gen); assert(ok, err)
	end
	gen.requesterCallback = function(_, q, err)
		assert(not err, err)
		if os.getenv("MINSTAT") then local id, mn = os.getenv("MINSTAT"):match("(.+):(.+)"); q.stats[#q.stats + 1] = { type = "and", filters = { { id = id, value = { min = tonumber(mn) } } } } end
		if os.getenv("MSMIN") then q.stats[#q.stats + 1] = { type = "and", filters = { { id = "explicit.stat_2250533757", value = { min = tonumber(os.getenv("MSMIN")) } } } } end
		if os.getenv("NOMIN") then q.stats[1].value.min = nil end
		local f = io.open(outdir .. "/" .. slotName:gsub(" ", "_") .. ".json", "w"); f:write(dkjson.encode(q)); f:close()
		print(("%s: %d weighted mods, min weight %.1f"):format(slotName, #q.stats[1].filters, q.stats[1].value.min or 0))
		local top = {}
		for k = 1, math.min(6, #gen.modWeights) do top[#top + 1] = ("%s=%.2f"):format(gen.modWeights[k].tradeModId, gen.modWeights[k].weight) end
		print("   top: " .. table.concat(top, "  "))
	end
	gen:FinishQuery()
end
