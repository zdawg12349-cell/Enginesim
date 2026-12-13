--!strict
-- Small helpers over Roblox's audio objects (AudioPlayer, AudioFader,
-- AudioFilter, AudioEmitter, Wire ...). Property writes are protected so a
-- property missing on an older client degrades one effect instead of
-- breaking the whole audio system.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local AudioBanks = require(Shared.Audio.AudioBanks)
local AudioAssetIds = require(Shared.Audio.AudioAssetIds)

local AudioGraph = {}

function AudioGraph.set(instance: Instance, property: string, value: any): boolean
	local ok = pcall(function()
		(instance :: any)[property] = value
	end)
	return ok
end

function AudioGraph.create(className: string, name: string, parent: Instance?, props: { [string]: any }?): Instance?
	local ok, instance = pcall(Instance.new, className)
	if not ok or not instance then
		return nil
	end
	instance.Name = name
	if props then
		for key, value in props do
			AudioGraph.set(instance, key, value)
		end
	end
	instance.Parent = parent
	return instance
end

-- Connects source's output to target's input.
function AudioGraph.wire(source: Instance?, target: Instance?, parent: Instance?): Instance?
	if not source or not target then
		return nil
	end
	return AudioGraph.create("Wire", "Wire", parent or source, {
		SourceInstance = source,
		TargetInstance = target,
	})
end

-- "rbxassetid://..." for a pack, or nil when it has not been uploaded.
function AudioGraph.assetFor(pack: string): string?
	local id = (AudioAssetIds :: any)[pack]
	if type(id) == "number" and id > 0 then
		return "rbxassetid://" .. tostring(math.floor(id))
	elseif type(id) == "string" and id:match("^%d+$") then
		return "rbxassetid://" .. id
	end
	return nil
end

function AudioGraph.available(pack: string): boolean
	return AudioGraph.assetFor(pack) ~= nil
end

-- Points a player at a bank region (loop or one-shot). Returns false when
-- the region's pack is not uploaded.
function AudioGraph.setRegion(player: Instance, key: string): boolean
	local region = AudioBanks.REGIONS[key]
	if not region then
		return false
	end
	local asset = AudioGraph.assetFor(region.pack)
	if not asset then
		return false
	end
	if (player :: any).Asset ~= asset then
		AudioGraph.set(player, "Asset", asset)
	end
	AudioGraph.set(player, "PlaybackRegion", NumberRange.new(region.start, region.stop))
	if region.loop and region.loopStart and region.loopEnd then
		AudioGraph.set(player, "LoopRegion", NumberRange.new(region.loopStart, region.loopEnd))
		AudioGraph.set(player, "Looping", true)
	else
		AudioGraph.set(player, "LoopRegion", NumberRange.new(0, 0))
		AudioGraph.set(player, "Looping", false)
	end
	player:SetAttribute("Region", key)
	return true
end

-- Starts a looping player at a random point of its loop (so layers and
-- stations never phase-lock).
function AudioGraph.startLoop(player: Instance, random: () -> number)
	local key = player:GetAttribute("Region")
	local region = if type(key) == "string" then AudioBanks.REGIONS[key] else nil
	if region and region.loopStart and region.loopEnd then
		AudioGraph.set(player, "TimePosition", region.loopStart + random() * (region.loopEnd - region.loopStart))
	end
	pcall(function()
		(player :: any):Play()
	end)
end

function AudioGraph.playFromStart(player: Instance)
	local key = player:GetAttribute("Region")
	local region = if type(key) == "string" then AudioBanks.REGIONS[key] else nil
	if region then
		AudioGraph.set(player, "TimePosition", region.start)
	end
	pcall(function()
		(player :: any):Play()
	end)
end

function AudioGraph.stop(player: Instance)
	pcall(function()
		(player :: any):Stop()
	end)
end

-- Distance roll-off of an engine emitter: loud up close, audible across
-- the workshop, silent beyond.
function AudioGraph.engineAttenuation(emitter: Instance, reach: number)
	local ok = pcall(function()
		(emitter :: any):SetDistanceAttenuation({
			[0] = 1,
			[8] = 0.85,
			[reach * 0.25] = 0.45,
			[reach * 0.6] = 0.12,
			[reach] = 0,
		})
	end)
	if not ok then
		AudioGraph.set(emitter, "DistanceAttenuationMode", Enum.DistanceAttenuationMode.InverseTapered)
		AudioGraph.set(emitter, "DistanceAttenuationBounds", NumberRange.new(6, reach))
	end
end

return AudioGraph
