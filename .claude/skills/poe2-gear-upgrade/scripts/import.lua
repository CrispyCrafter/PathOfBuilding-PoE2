-- import.lua <build.xml|new> <char.json> <out.xml> : headless "Import tree + items/skills" from a pull.py file ("new" starts from an empty build)
local ARGS, SELF = { ... }, arg[0]
local H = dofile(SELF:gsub("[^/]+$", "") .. "pobh.lua")
local dkjson = require "dkjson"
if ARGS[1] == "new" then newBuild() else H.load(ARGS[1]) end
local f = io.open(ARGS[2]); local char = dkjson.decode(f:read("*a")).character; f:close()
build.importTab:ImportPassiveTreeAndJewels(char)
build.importTab:ImportItemsAndSkills(char)
H.recalc()
print(("imported %s level %d, tree points %d"):format(char.name, build.characterLevel, build.spec:CountAllocNodes()))
H.save(ARGS[3])
