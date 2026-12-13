--!strict
-- Plays a station's current install job on its EngineView. The server owns
-- the job (startedAt / endsAt in server time) and applies the change when it
-- ends; every client samples the same InstallTimeline from server time, so
-- all players see the same motion, and a client that arrives mid-job picks
-- it up where it is.
--
-- The part being installed is a temporary model until the server's updated
-- build arrives; then the view's own rebuilt slot takes over seamlessly. A
-- cancelled job puts the old part back.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Shared")
local Signal = require(Shared.Util.Signal)
local InstallTimeline = require(script.Parent.InstallTimeline)

local AssemblyAnimator = {}
AssemblyAnimator.__index = AssemblyAnimator

-- How long after a job ends the temporary model waits for the updated
-- build before it is dropped anyway.
AssemblyAnimator.HANDOFF_TIMEOUT = 3

export type Job = {
	action: string, -- "Install" | "Remove"
	slot: string,
	partId: string?,
	replacing: string?,
	startedAt: number,
	endsAt: number,
	duration: number,
}

local function sameJob(a: Job?, b: Job?): boolean
	if a == nil or b == nil then
		return a == b
	end
	return a.slot == b.slot and a.partId == b.partId and a.action == b.action and a.startedAt == b.startedAt
end

function AssemblyAnimator.new(view: any)
	local self = setmetatable({
		view = view,
		job = nil :: Job?,
		timeline = nil :: InstallTimeline.Timeline?,
		temp = nil :: any,
		oldPartId = nil :: string?,
		lastT = 0,
		finishedAt = nil :: number?,
		-- (kind, worldPosition, slot, event): lift, place, seat, ratchet,
		-- torque, loosen, remove, flash. Audio plays the tool sounds.
		Event = Signal.new(),
	}, AssemblyAnimator)
	return self
end

export type Animator = typeof(AssemblyAnimator.new(nil))

-- Restores the installed part of the current job's slot.
function AssemblyAnimator._restoreOld(self: Animator)
	local job = self.job
	if not job then
		return
	end
	local entry = self.view:entry(job.slot)
	if entry then
		self.view:setTransform(entry, CFrame.new())
		self.view:setVisible(entry, true)
		for index in entry.fastenerTransforms do
			self.view:setFastenerTransform(entry, index, nil)
		end
	end
end

function AssemblyAnimator._dropTemp(self: Animator)
	if self.temp then
		self.view:removeTemporary(self.temp)
		self.temp = nil
	end
	self.view:setAutoCut("install", false)
end

-- Ends the current job's animation. `applied`: the server has applied the
-- job to the build (the view already shows the result).
function AssemblyAnimator._finish(self: Animator, applied: boolean)
	if not applied then
		self:_restoreOld()
	end
	self:_dropTemp()
	self.job = nil
	self.timeline = nil
	self.finishedAt = nil
end

-- Whether the view's build already reflects the job.
function AssemblyAnimator._applied(self: Animator, job: Job): boolean
	local installed = self.view.installed
	if job.action == "Remove" then
		return installed[job.slot] == nil
	end
	return installed[job.slot] == job.partId
end

-- Sets the station's current job (nil when idle). Call after updating the
-- view's build from the same station message.
function AssemblyAnimator.setJob(self: Animator, job: Job?)
	if sameJob(job, self.job) then
		return
	end
	if self.job then
		self:_finish(self:_applied(self.job))
	end
	if not job then
		return
	end
	local view = self.view
	local plan = view.plan
	if not plan then
		return
	end
	self.job = job
	local scale = plan.scale
	local oldInfo = nil
	local oldEntry = view:entry(job.slot)
	if oldEntry and (job.action == "Remove" or job.replacing) then
		oldInfo = InstallTimeline.partInfo(oldEntry.build, scale)
	end
	local newInfo = nil
	if job.action == "Install" and job.partId then
		local temp = view:addTemporary(job.slot, job.partId)
		if temp then
			self.temp = temp
			newInfo = InstallTimeline.partInfo(temp.build, scale)
			if temp.build.internal then
				view:setAutoCut("install", true)
			end
		end
	elseif oldEntry and oldEntry.build.internal then
		view:setAutoCut("install", true)
	end
	self.timeline = InstallTimeline.new(job.action, job.duration, view:benchCFrame(), newInfo, oldInfo)
	self.lastT = -math.huge
end

local function applySample(view: any, entry: any, sample: InstallTimeline.Sample)
	view:setTransform(entry, sample.transform)
	view:setVisible(entry, sample.visible)
	for index, cf in sample.fasteners do
		view:setFastenerTransform(entry, index, cf)
	end
end

-- Advances to server time `now`.
function AssemblyAnimator.step(self: Animator, now: number)
	local job, tl = self.job, self.timeline
	if not job or not tl then
		return
	end
	local view = self.view
	local t = math.clamp(now - job.startedAt, 0, tl.duration)
	if self.lastT == -math.huge then
		-- Joined mid-job: no sounds for what already happened.
		self.lastT = t
	end
	for _, event in InstallTimeline.eventsBetween(tl, self.lastT, t) do
		local world = view.mount * view.rock * event.position
		if event.kind == "flash" then
			view:flash(job.slot)
		end
		self.Event:Fire(event.kind, world, job.slot, event)
	end
	self.lastT = t

	local oldEntry = view:entry(job.slot)
	if tl.old and oldEntry then
		applySample(view, oldEntry, InstallTimeline.sampleOld(tl, t))
	end
	if self.temp then
		applySample(view, self.temp, InstallTimeline.sampleNew(tl, t))
		-- The installed slot (if any) is the old part being swapped: keep it
		-- hidden once it has gone to the bench.
	end

	if now >= job.endsAt then
		if self:_applied(job) then
			self:_finish(true)
		else
			self.finishedAt = self.finishedAt or now
			if now - (self.finishedAt :: number) > AssemblyAnimator.HANDOFF_TIMEOUT then
				-- The server rejected the change on completion (it re-validates).
				self:_finish(false)
			end
		end
	end
end

-- Called after the view's build changed: hands over to the rebuilt slot as
-- soon as it shows the job's result.
function AssemblyAnimator.buildChanged(self: Animator)
	local job = self.job
	if job and self:_applied(job) and self.timeline then
		local now = job.startedAt + self.lastT
		if now >= job.endsAt - 0.05 then
			self:_finish(true)
		end
	end
end

function AssemblyAnimator.destroy(self: Animator)
	if self.job then
		self:_finish(false)
	end
	self.Event:DisconnectAll()
end

return AssemblyAnimator
