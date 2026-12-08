-- mkbase.lua <in.xml> <out.xml> <slot>... : save a scoring base with the cheap fixes applied (dress each slot; "Slot!" replaces existing runes too)
local ARGS, SELF = { ... }, arg[0]
local H = dofile(SELF:gsub("[^/]+$", "") .. "pobh.lua")
H.load(ARGS[1]); H.recalc()
for i = 3, #ARGS do local n, bang = ARGS[i]:match("^(.-)(!?)$"); H.dress(n, bang == "!") end
H.recalc(); H.save(ARGS[2])
