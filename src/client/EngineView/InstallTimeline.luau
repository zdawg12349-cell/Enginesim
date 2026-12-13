--!strict
-- Choreography of one install or removal job, as pure functions of time so
-- every client shows the same motion for the same server job (and tests can
-- check it).
--
-- Install:  pick the part up from the workbench, carry it over in an arc to
--           just off its seat, slide it home along its approach direction,
--           then run every fastener in torque order (finger-started bolts
--           spin down with ratchet clicks and a final torque click) and flash.
-- Removal:  the reverse: fasteners loosen in reverse torque order, the part
--           slides out and is carried to the bench.
-- A swap removes the old part, then installs the new one.
--
-- Transforms are engine-space CFrames applied to the slot's parts (identity
-- = installed). Fastener transforms are applied before a fastener's parts'
-- home CFrames.

local InstallTimeline = {}

export type FastenerInfo = { seat: Vector3, axis: Vector3, length: number }

export type PartInfo = {
	approach: Vector3, -- unit, engine space: direction the part arrives from
	center: Vector3, -- centroid of the installed part (engine space)
	clearance: number, -- how far off its seat the slide starts
	fasteners: { FastenerInfo },
}

export type Event = {
	time: number, -- seconds from the job start
	kind: string, -- lift | place | seat | ratchet | torque | loosen | remove | flash
	part: string, -- "new" | "old"
	fastener: number?,
	position: Vector3, -- engine space
}

export type Sample = {
	transform: CFrame,
	visible: boolean,
	fasteners: { [number]: CFrame },
}

export type Timeline = {
	action: string,
	duration: number,
	removeTime: number, -- seconds spent removing the old part (0 if none)
	bench: CFrame,
	new: PartInfo?,
	old: PartInfo?,
	events: { Event },
}

-- Share of a swap spent removing the old part (Progression.REMOVE_FACTOR
-- relative to the install time).
InstallTimeline.REMOVE_SHARE = 0.55 / 1.55
-- Turns a finger-started bolt makes as it runs down.
InstallTimeline.TURNS = 5
-- Fraction of the install spent on each phase.
InstallTimeline.CARRY_END = 0.3
InstallTimeline.SLIDE_END = 0.48
InstallTimeline.BOLTS_END = 0.94
-- Where parts wait on / return to the bench (bench-local offsets).
InstallTimeline.PICKUP = Vector3.new(-1.6, 0.3, 0)
InstallTimeline.DROP = Vector3.new(2.2, 0.3, 0)

local function smooth(t: number): number
	t = math.clamp(t, 0, 1)
	return t * t * (3 - 2 * t)
end

local function easeOut(t: number): number
	t = math.clamp(t, 0, 1)
	return 1 - (1 - t) ^ 3
end

local function cubic(a: Vector3, b: Vector3, c: Vector3, d: Vector3, t: number): Vector3
	local u = 1 - t
	return a * (u * u * u) + b * (3 * u * u * t) + c * (3 * u * t * t) + d * (t * t * t)
end

-- Fastener order: the builders register fasteners in torque order.
local function fastenerTransform(f: FastenerInfo, out: number): CFrame
	-- `out` 0 = seated, 1 = backed out by its full length (finger-start).
	local angle = out * InstallTimeline.TURNS * 2 * math.pi
	return CFrame.new(f.seat + f.axis * (f.length * out)) * CFrame.fromAxisAngle(f.axis, angle) * CFrame.new(-f.seat)
end
InstallTimeline.fastenerTransform = fastenerTransform

local function benchPoint(bench: CFrame, offset: Vector3): Vector3
	return bench:PointToWorldSpace(offset)
end

-- Carry path from a bench point to the approach point: straight up off the
-- bench, over at a height that clears the engine, and down onto the
-- approach point (higher the further it travels).
local function carry(info: PartInfo, benchAt: Vector3, t: number): Vector3
	local startOffset = benchAt - info.center
	local endOffset = info.approach * info.clearance
	local distance = (endOffset - startOffset).Magnitude
	local height = math.max(startOffset.Y, endOffset.Y) + 1 + 0.1 * distance
	local up1 = Vector3.new(startOffset.X, height, startOffset.Z)
	local up2 = Vector3.new(endOffset.X, height, endOffset.Z)
	return cubic(startOffset, up1, up2, endOffset, smooth(t))
end

-- Phase windows of one fastener during the bolt phase (fractions of the
-- install portion).
local function boltWindow(index: number, count: number, from: number, to: number): (number, number)
	local w = (to - from) / count
	return from + (index - 1) * w, from + index * w
end

local function clicksFor(windowSeconds: number): number
	return math.clamp(math.floor(windowSeconds / 0.14), 1, 4)
end

local function buildEvents(tl: Timeline)
	local events = tl.events
	local function add(time: number, kind: string, part: string, position: Vector3, fastener: number?)
		table.insert(events, { time = time, kind = kind, part = part, position = position, fastener = fastener })
	end
	local old = tl.old
	if old then
		local T = tl.removeTime
		local n = #old.fasteners
		local boltEnd = if n > 0 then 0.4 else 0
		for k = 1, n do
			-- Reverse torque order.
			local i = n - k + 1
			local f = old.fasteners[i]
			local a, b = boltWindow(k, n, 0, boltEnd)
			add(a * T, "loosen", "old", f.seat, i)
			local clicks = clicksFor((b - a) * T * 0.75)
			for c = 1, clicks do
				add((a + (b - a) * 0.75 * c / (clicks + 1)) * T, "ratchet", "old", f.seat, i)
			end
		end
		add((boltEnd + 0.02) * T, "lift", "old", old.center, nil)
		add(T, "remove", "old", benchPoint(tl.bench, InstallTimeline.DROP), nil)
	end
	local new = tl.new
	if new then
		local start = tl.removeTime
		local T = tl.duration - start
		local n = #new.fasteners
		local slideEnd = if n > 0 then InstallTimeline.SLIDE_END else 0.82
		add(start, "lift", "new", benchPoint(tl.bench, InstallTimeline.PICKUP), nil)
		add(start + slideEnd * T, "place", "new", new.center, nil)
		for i, f in new.fasteners do
			local a, b = boltWindow(i, n, slideEnd, InstallTimeline.BOLTS_END)
			local runEnd = a + (b - a) * 0.75
			local clicks = clicksFor((runEnd - a) * T)
			for c = 1, clicks do
				add(start + (a + (runEnd - a) * c / (clicks + 1)) * T, "ratchet", "new", f.seat, i)
			end
			add(start + (a + (b - a) * 0.88) * T, "torque", "new", f.seat, i)
		end
		add(start + InstallTimeline.BOLTS_END * T, "seat", "new", new.center, nil)
		add(start + 0.97 * T, "flash", "new", new.center, nil)
	end
	table.sort(events, function(x, y)
		return x.time < y.time
	end)
end

-- action: "Install" | "Remove"; `new` describes the part being installed,
-- `old` the part being removed (a swap has both).
function InstallTimeline.new(action: string, duration: number, bench: CFrame, new: PartInfo?, old: PartInfo?): Timeline
	local d = math.max(duration, 0.05)
	local removeTime = 0
	if old and new then
		removeTime = d * InstallTimeline.REMOVE_SHARE
	elseif old then
		removeTime = d
	end
	local tl: Timeline = {
		action = action,
		duration = d,
		removeTime = removeTime,
		bench = bench,
		new = new,
		old = old,
		events = {},
	}
	buildEvents(tl)
	return tl
end

-- Pose of the part being removed at `t` seconds.
function InstallTimeline.sampleOld(tl: Timeline, t: number): Sample
	local old = tl.old
	local fasteners: { [number]: CFrame } = {}
	if not old then
		return { transform = CFrame.new(), visible = false, fasteners = fasteners }
	end
	local T = math.max(tl.removeTime, 1e-6)
	local u = t / T
	if u >= 1 then
		return { transform = CFrame.new(), visible = false, fasteners = fasteners }
	end
	local n = #old.fasteners
	local boltEnd = if n > 0 then 0.4 else 0
	for k = 1, n do
		local i = n - k + 1
		local a, b = boltWindow(k, n, 0, boltEnd)
		local out = math.clamp((u - a) / ((b - a) * 0.75), 0, 1)
		fasteners[i] = fastenerTransform(old.fasteners[i], out)
	end
	local transform = CFrame.new()
	local slideEnd = boltEnd + 0.22
	if u > boltEnd and u <= slideEnd then
		local p = smooth((u - boltEnd) / (slideEnd - boltEnd))
		transform = CFrame.new(old.approach * (old.clearance * p))
	elseif u > slideEnd then
		local p = (u - slideEnd) / (1 - slideEnd)
		local offset = carry(old, benchPoint(tl.bench, InstallTimeline.DROP), 1 - p)
		transform = CFrame.new(offset)
	end
	return { transform = transform, visible = true, fasteners = fasteners }
end

-- Pose of the part being installed at `t` seconds.
function InstallTimeline.sampleNew(tl: Timeline, t: number): Sample
	local new = tl.new
	local fasteners: { [number]: CFrame } = {}
	if not new then
		return { transform = CFrame.new(), visible = false, fasteners = fasteners }
	end
	local T = math.max(tl.duration - tl.removeTime, 1e-6)
	local u = (t - tl.removeTime) / T
	local n = #new.fasteners
	local slideEnd = if n > 0 then InstallTimeline.SLIDE_END else 0.82
	-- Fasteners: finger-started until their turn, then run down.
	for i, f in new.fasteners do
		local a, b = boltWindow(i, n, slideEnd, InstallTimeline.BOLTS_END)
		local runEnd = a + (b - a) * 0.75
		local out = 1 - math.clamp((u - a) / (runEnd - a), 0, 1)
		fasteners[i] = fastenerTransform(f, out)
	end
	local transform
	if u <= 0 then
		-- Waiting on the bench while the old part comes off.
		transform = CFrame.new(benchPoint(tl.bench, InstallTimeline.PICKUP) - new.center)
	elseif u < InstallTimeline.CARRY_END then
		local p = u / InstallTimeline.CARRY_END
		transform = CFrame.new(carry(new, benchPoint(tl.bench, InstallTimeline.PICKUP), p))
	elseif u < slideEnd then
		local p = easeOut((u - InstallTimeline.CARRY_END) / (slideEnd - InstallTimeline.CARRY_END))
		transform = CFrame.new(new.approach * (new.clearance * (1 - p)))
	else
		transform = CFrame.new()
	end
	return { transform = transform, visible = true, fasteners = fasteners }
end

-- Events in (t0, t1].
function InstallTimeline.eventsBetween(tl: Timeline, t0: number, t1: number): { Event }
	local out = {}
	for _, event in tl.events do
		if event.time > t0 and event.time <= t1 then
			table.insert(out, event)
		elseif event.time > t1 then
			break
		end
	end
	return out
end

-- Describes a built slot for the timeline.
function InstallTimeline.partInfo(sb: any, scale: number): PartInfo
	local sum = Vector3.zero
	local count = 0
	for _, part in sb.parts do
		sum += sb.home[part].Position
		count += 1
	end
	local center = if count > 0 then sum / count else Vector3.zero
	local approachDir: Vector3 = if sb.approach.Magnitude > 1e-6 then sb.approach.Unit else Vector3.yAxis
	-- Slide in from just beyond the part's own extent along the approach.
	local extent = 0
	for _, part in sb.parts do
		local cf = sb.home[part]
		local size = part.Size
		local reach = math.abs(cf.RightVector:Dot(approachDir)) * size.X
			+ math.abs(cf.UpVector:Dot(approachDir)) * size.Y
			+ math.abs(cf.LookVector:Dot(approachDir)) * size.Z
		extent = math.max(extent, (cf.Position - center):Dot(approachDir) + reach / 2)
	end
	local fasteners = {}
	for _, f in sb.fasteners do
		table.insert(fasteners, { seat = f.seat, axis = f.axis, length = f.length })
	end
	return {
		approach = approachDir,
		center = center,
		clearance = math.clamp(extent, 0.3, 4) + 0.45 * scale,
		fasteners = fasteners,
	}
end

return InstallTimeline
