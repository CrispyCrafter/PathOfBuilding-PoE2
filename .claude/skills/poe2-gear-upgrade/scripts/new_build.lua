-- new_build.lua <out.xml> <class> <ascendancy> <level> ["Gem" ...] : a fresh build with no tree or gear, for a character that doesn't exist yet.
-- The first gem is the main skill, the rest are its supports (GEMLVL, default 20). Example:
--   new_build.lua /abs/sw.xml Sorceress Stormweaver 30 Spark "Controlled Destruction" Pierce
local ARGS, SELF = { ... }, arg[0]
local H = dofile(SELF:gsub("[^/]+$", "") .. "pobh.lua")
newBuild()
local spec = build.spec
local classId, ascId
for id, c in pairs(spec.tree.classes) do
	if c.name == ARGS[2] then classId = id
		for aid, a in pairs(c.classes) do if a.name == ARGS[3] then ascId = aid end end
	end
end
assert(classId, "no class " .. tostring(ARGS[2]))
assert(ascId or ARGS[3] == "None", "no ascendancy " .. tostring(ARGS[3]) .. " for " .. ARGS[2])
spec:SelectClass(classId); if ascId then spec:SelectAscendClass(ascId) end
spec:BuildAllDependsAndPaths()
build.characterLevel, build.characterLevelAutoMode = tonumber(ARGS[4]), false
local lvl, lines = os.getenv("GEMLVL") or "20", {}
for i = 5, #ARGS do lines[#lines + 1] = ("%s %s/0  1"):format(ARGS[i], lvl) end
if #lines > 0 then
	build.skillsTab:PasteSocketGroup(table.concat(lines, "\n"))
	local g = build.skillsTab.socketGroupList[#build.skillsTab.socketGroupList]
	assert(g and #g.gemList == #lines, "some gems were not recognised")
	build.mainSocketGroup = #build.skillsTab.socketGroupList
end
local o = H.recalc()
for _, g in ipairs(build.skillsTab.socketGroupList[build.mainSocketGroup] and build.skillsTab.socketGroupList[build.mainSocketGroup].gemList or {}) do
	assert(g.gemData, "unknown gem: " .. g.nameSpec)
end
print(("new %s %s level %d, main skill %s, DPS %.1f"):format(ARGS[2], ARGS[3], build.characterLevel, ARGS[5] or "none", o.TotalDPS or 0))
H.save(ARGS[1])
