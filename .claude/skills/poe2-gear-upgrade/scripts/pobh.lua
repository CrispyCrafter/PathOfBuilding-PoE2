-- Headless PoB helpers. Run with cwd = PoB src/.
io.stdout:setvbuf("line") -- stdout is a pipe through guard.py: without this nothing shows until the run ends
dofile("HeadlessWrapper.lua")
collectgarbage("setpause", 120) -- Launch.lua sets 400, which lets garbage grow to 4x before collecting
local H = {}

local loads = 0
function H.load(path)
	loads = loads + 1
	assert(loads <= 6, "H.load called too often: every full load costs hundreds of MB, use H.try instead")
	local f = assert(io.open(path, "r")); local xml = f:read("*a"); f:close()
	loadBuildFromXML(xml, path:match("([^/]+)%.xml$"))
	return build
end

function H.recalc()
	build.buildFlag = true
	runCallback("OnFrame")
	return build.calcsTab.mainOutput
end

function H.setMainSkill(name)
	for i, group in ipairs(build.skillsTab.socketGroupList) do
		for _, gem in ipairs(group.gemList) do
			if gem.nameSpec == name and not (gem.gemData and gem.gemData.grantedEffect.support) then
				build.mainSocketGroup = i
				return i, group
			end
		end
	end
	error("skill not found: " .. name)
end

function H.setConfig(var, value)
	build.configTab.input[var] = value
	build.configTab:BuildModList()
end

function H.save(path)
	local xml = assert(build:SaveDB(path))
	local f = assert(io.open(path, "w")); f:write(xml); f:close()
end

-- Cheap-fix an equipped item so comparisons are fair: 20% quality on armour, RUNE (default Greater Desert Rune) in empty sockets (or replace = all sockets)
function H.dress(slotName, replace)
	local slot = build.itemsTab.slots[slotName]
	local item = build.itemsTab.items[slot.selItemId]
	if not item or not item.base.armour or item.corrupted then return end
	item.quality = math.max(item.quality or 0, 20)
	item.runes = item.runes or {}
	local changed = false
	for i = 1, item.itemSocketCount or 0 do
		if replace or not item.runes[i] or item.runes[i] == "None" then item.runes[i] = os.getenv("RUNE") or "Greater Desert Rune"; changed = true end
	end
	if changed then item:UpdateRunes() end
	item:BuildAndParseRaw()
	build.itemsTab:PopulateSlots()
end

local nextId = 100000 -- PoB reuses freed ids, so parsed items need their own or they overwrite each other when equipped together
-- Parse trade/character API item JSON into a PoB item without leaving it equipped
function H.parseItem(json, slotName)
	local tab = build.itemsTab
	local slot = tab.slots[slotName]
	local old = slot.selItemId
	build.importTab:ImportItem(json, slotName)
	local item = tab.items[slot.selItemId]
	assert(slot.selItemId ~= old and item, "item did not import")
	if not os.getenv("RAW") then H.dress(slotName) end
	item = tab.items[slot.selItemId]
	slot:SetSelItemId(old)
	tab.items[item.id] = nil
	for i, id in ipairs(tab.itemOrderList) do if id == item.id then table.remove(tab.itemOrderList, i) break end end
	nextId = nextId + 1
	item.id = nextId
	return item
end

-- Stats with one item swapped in, via PoB's comparison calculator (no reload, no build change)
function H.try(calc, slotName, item)
	return calc({ repSlotName = slotName, repItem = item })
end

-- Stats with several { slot=, item= } equipped together. Leaves them equipped until the next tryAll; H.tryAll({}) restores the build.
local applied = {}
function H.tryAll(picks)
	local tab = build.itemsTab
	for _, a in ipairs(applied) do tab.slots[a.slot]:SetSelItemId(a.old); tab.items[a.item.id] = nil end
	applied = {}
	for _, p in ipairs(picks) do
		tab.items[p.item.id] = p.item
		applied[#applied + 1] = { slot = p.slot, item = p.item, old = tab.slots[p.slot].selItemId }
		tab.slots[p.slot]:SetSelItemId(p.item.id)
	end
	return H.measure(H.recalc()) -- recalc also re-creates skill groups granted by items
end

function H.measure(o)
	local s = H.stats(o)
	s.rc, s.dl = o.EnergyShieldRecharge or 0, o.EnergyShieldRechargeDelay or 0
	s.mhF, s.mhP, s.mhC = o.FireMaximumHitTaken or 0, o.PhysicalMaximumHitTaken or 0, o.ChaosMaximumHitTaken or 0
	s.rar = ((o.EffectiveLootRarityMod or 1) - 1) * 100
	s.ms = o.EffectiveMovementSpeedMod or 1
	s.stunHit = o.HeavyStunBuildupAvg or 0
	s.stun = s.stunHit * (o.Speed or 1) * s.sustain
	s.freezeHit = o.FreezeBuildupAvg or 0
	s.freeze = s.freezeHit * (o.Speed or 1) * s.sustain
	s.pinHit = o.PinBuildupAvg or 0
	s.pin = s.pinHit * (o.Speed or 1) * s.sustain
	s.speed = o.Speed or 1
	return s
end

-- Stat summary for the objective: DPS, ES, and whether attribute requirements are met
function H.stats(o)
	local reqOk = (o.Str or 0) >= (o.ReqStr or 0) and (o.Dex or 0) >= (o.ReqDex or 0) and (o.Int or 0) >= (o.ReqInt or 0)
	local cost = o.ManaPerSecondCost or 0
	local recovery = (o.ManaRegenRecovery or 0) + (o.ManaLeechGainRate or 0) + (o.ManaOnHitRate or 0)
	local sustain = cost > 0 and math.min(1, recovery / cost) or 1
	return { dps = o.TotalDPS or 0, sdps = (o.TotalDPS or 0) * sustain, sustain = sustain, manaCost = cost, manaRec = recovery,
		es = o.EnergyShield or 0, life = o.Life or 0, ehp = o.TotalEHP or 0,
		fire = o.FireResist, cold = o.ColdResist, light = o.LightningResist, chaos = o.ChaosResist,
		reqOk = reqOk, str = o.Str, dex = o.Dex, int = o.Int, reqStr = o.ReqStr, reqDex = o.ReqDex, reqInt = o.ReqInt }
end

function H.fmt(s)
	return string.format("sDPS %6.1f (DPS %6.1f, mana %4.1f/%4.1f/s = %3.0f%%)  ES %5.0f  Life %4.0f  EHP %6.0f  Res F/C/L/Ch %d/%d/%d/%d  Attr S/D/I %d/%d/%d (req %d/%d/%d)%s",
		s.sdps, s.dps, s.manaRec, s.manaCost, s.sustain * 100, s.es, s.life, s.ehp, s.fire or 0, s.cold or 0, s.light or 0, s.chaos or 0,
		s.str or 0, s.dex or 0, s.int or 0, s.reqStr or 0, s.reqDex or 0, s.reqInt or 0, s.reqOk and "" or "  REQ NOT MET")
end

return H

