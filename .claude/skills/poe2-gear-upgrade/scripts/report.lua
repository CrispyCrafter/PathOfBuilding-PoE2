-- report.lua <build.xml>... : headline stats per build (SKILL env = main skill, default Spark)
local ARGS, SELF = { ... }, arg[0]
local H = dofile(SELF:gsub("[^/]+$", "") .. "pobh.lua")
for _, p in ipairs(ARGS) do
	H.load(p); H.setMainSkill(os.getenv("SKILL") or "Spark"); local o = H.recalc(); local s = H.stats(o)
	print(p:match("[^/]+$") .. "\n  " .. H.fmt(s))
	print(("  recharge %.0f/s after %.2fs  maxhit fire %.0f phys %.0f chaos %.0f  points %d"):format(o.EnergyShieldRecharge or 0, o.EnergyShieldRechargeDelay or 0, o.FireMaximumHitTaken or 0, o.PhysicalMaximumHitTaken or 0, o.ChaosMaximumHitTaken or 0, (build.spec:CountAllocNodes())))
end
