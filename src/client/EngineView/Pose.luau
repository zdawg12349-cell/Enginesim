--!strict
-- Evaluates a mover (see ModelBuilder) to an engine-local CFrame for the
-- current animation state. Shared by the builder (rest pose), the running
-- animation and the install animation so they always agree.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")
local EngineGeometry = require(Shared.Engine.EngineGeometry)

local Pose = {}

export type State = {
	angles: { [string]: number }, -- crank, fan, turbo1.. (radians)
	channels: { [string]: number }, -- throttle, wastegate, bov (0..1)
	camDuration: number,
}

function Pose.newState(): State
	return { angles = { crank = 0, fan = 0 }, channels = { throttle = 0, wastegate = 0, bov = 0 }, camDuration = 1 }
end

function Pose.of(layout: EngineGeometry.Layout, mover: any, home: CFrame, state: State): CFrame
	local kind = mover.kind
	if kind == "spin" then
		local angle = (state.angles[mover.source] or 0) * mover.ratio + (mover.phase or 0)
		local c = mover.center
		return CFrame.new(c) * CFrame.fromAxisAngle(mover.axis, -angle) * CFrame.new(-c) * home
	elseif kind == "piston" then
		return EngineGeometry.pistonCFrame(layout, layout.cylinders[mover.cyl], state.angles.crank) * mover.offset
	elseif kind == "rod" then
		local cf = EngineGeometry.rodCFrame(layout, layout.cylinders[mover.cyl], state.angles.crank)
		return cf * mover.offset
	elseif kind == "valve" then
		local c = layout.cylinders[mover.cyl]
		local lift = EngineGeometry.valveLift(c, state.angles.crank, mover.exhaust, state.camDuration)
		return home + mover.dir * (mover.lift * lift)
	elseif kind == "rotor" then
		local centre, angle = EngineGeometry.rotorPose(layout, layout.rotors[mover.rotor], state.angles.crank)
		return CFrame.new(centre) * EngineGeometry.spinZ(angle) * mover.offset
	elseif kind == "channel" then
		local v = state.channels[mover.channel] or 0
		if mover.slide then
			return home + mover.slide * v
		end
		local c = mover.center
		return CFrame.new(c) * CFrame.fromAxisAngle(mover.axis, mover.angle * v) * CFrame.new(-c) * home
	end
	return home
end

-- Rest pose (crank angle 0, everything closed) used as a part's `home`.
local REST = Pose.newState()
function Pose.rest(layout: EngineGeometry.Layout, mover: any, home: CFrame): CFrame
	return Pose.of(layout, mover, home, REST)
end

return Pose
