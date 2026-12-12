--!nocheck
-- Network codec round-trips and is robust; progression rules are sane.

local T = require("../TestLib")
local F = require("../Fixtures")
local expect = T.expect
local M = F.M
local StateCodec = M.StateCodec
local Progression = M.Progression

T.suite("State codec")

T.it("round-trips a live snapshot within quantisation error", function()
	local sim = F.sim("v6_tt_35")
	F.warmStart(sim)
	F.run(sim, 2, { throttle = 0.7 })
	local snap = sim:snapshot()
	local encoded = StateCodec.encode({ { userId = 123456789, snap = snap } })
	local decoded = StateCodec.decode(encoded)
	expect.truthy(decoded and #decoded == 1, "decoded one entry")
	local entry = decoded[1]
	expect.equal(entry.userId, 123456789, "user id")
	for _, field in StateCodec.FIELDS do
		local name, scale = field[1], field[2]
		expect.near(entry.snap[name], snap[name], 0.51 / scale + 1e-9, name)
	end
	expect.equal(entry.snap.running, snap.running, "running")
	expect.equal(#entry.snap.turbos, #snap.turbos, "turbo count")
	for i, speed in snap.turbos do
		expect.near(entry.snap.turbos[i], speed, 1 / 50000 + 1e-9, "turbo " .. i)
	end
end)

T.it("encodes several engines and NA engines without a turbo block", function()
	local a = F.sim("i4_na_20")
	local b = F.sim("d6_30_tt")
	F.warmStart(a)
	F.warmStart(b)
	local encoded = StateCodec.encode({ { userId = 1, snap = a:snapshot() }, { userId = 2, snap = b:snapshot() } })
	local decoded = StateCodec.decode(encoded)
	expect.equal(#decoded, 2, "two entries")
	expect.equal(decoded[1].snap.turbos, nil, "NA has no turbo block")
	expect.equal(#decoded[2].snap.turbos, 2, "twin turbo diesel")
end)

T.it("clamps hostile values and rejects malformed buffers", function()
	local snap = { rpm = 0 / 0, torque = math.huge, map = -1e9, running = true }
	local decoded = StateCodec.decode(StateCodec.encode({ { userId = 5, snap = snap } }))
	for _, field in StateCodec.FIELDS do
		expect.finite(decoded[1].snap[field[1]], field[1])
	end
	expect.equal(StateCodec.decode(nil), nil, "nil")
	expect.equal(StateCodec.decode("abc"), nil, "string")
	expect.equal(StateCodec.decode(buffer.create(0)), nil, "empty")
	local truncated = buffer.create(5)
	buffer.writeu8(truncated, 0, 3)
	expect.equal(StateCodec.decode(truncated), nil, "truncated")
end)

T.suite("Progression rules")

T.it("daily challenges are deterministic, distinct and three per day", function()
	for day = 19000, 19030 do
		local a = Progression.dailyChallenges(day)
		local b = Progression.dailyChallenges(day)
		expect.equal(#a, 3, "three challenges")
		local ids = {}
		for i, challenge in a do
			expect.equal(b[i].id, challenge.id, "deterministic")
			expect.falsy(ids[challenge.id], "distinct")
			ids[challenge.id] = true
		end
	end
	local differs = false
	local first = Progression.dailyChallenges(20000)
	for day = 20001, 20010 do
		if Progression.dailyChallenges(day)[1].id ~= first[1].id then
			differs = true
		end
	end
	expect.truthy(differs, "challenges rotate between days")
end)

T.it("offline earnings are capped and need a minimum absence", function()
	expect.equal(Progression.offlineEarnings(300, 60), 0, "below minimum")
	local capped = Progression.offlineEarnings(300, 100 * 3600)
	expect.equal(capped, Progression.offlineEarnings(300, Progression.OFFLINE_CAP_SECONDS), "capped at 8h")
	expect.greater(
		Progression.offlineEarnings(600, 3600),
		Progression.offlineEarnings(150, 3600),
		"better builds earn more"
	)
end)

T.it("dyno rewards favour improvement and diminish on repeats", function()
	local first = Progression.dynoReward(300, 0, 0)
	local repeated = Progression.dynoReward(300, 0, 3)
	local improved = Progression.dynoReward(300, 20, 0)
	expect.greater(first, repeated, "repeat penalty")
	expect.greater(improved, first, "improvement bonus")
	expect.greater(Progression.dynoReward(600, 0, 0), first, "more power pays more")
	expect.greater(repeated, 0, "never zero")
end)

T.it("install times are positive and fast install is quicker", function()
	for _, slot in M.PartSlots.list do
		local normal = Progression.installTime(slot.key, false)
		local fast = Progression.installTime(slot.key, true)
		expect.greater(normal, 0.5, slot.key)
		expect.less(fast, normal, slot.key .. " fast")
		expect.truthy(Progression.INSTALL_TIME[slot.key] ~= nil, slot.key .. " has an install time")
	end
end)

T.it("achievements and paints are well formed", function()
	local ids = {}
	for _, a in Progression.ACHIEVEMENTS do
		expect.falsy(ids[a.id], "duplicate achievement " .. a.id)
		ids[a.id] = true
		expect.greater(a.reward, 0, a.id)
		expect.greater(a.target, 0, a.id)
	end
	for _, c in Progression.PAINT_COLORS do
		expect.equal(#c.rgb, 3, c.id)
	end
end)
