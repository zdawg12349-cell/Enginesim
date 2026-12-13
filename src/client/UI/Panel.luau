--!strict
-- What every interface panel gets (Ctx) and provides (Panel), plus shared
-- helpers for build/engine lookups.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local EngineDefinitions = require(Shared.Data.EngineDefinitions)
local BuildModel = require(Shared.Engine.BuildModel)
local PartCatalog = require(Shared.Data.PartCatalog)
local Kit = require(script.Parent.Kit)

local Panel = {}

export type Ctx = {
	app: any,
	state: any,
	-- Sends a request; done(ok, dataOrReason) runs on the reply.
	request: (string, { [string]: any }?, ((boolean, any) -> ())?) -> (),
	open: (string, any?) -> (),
	close: () -> (),
	sound: (string) -> (),
	units: () -> string,
	touch: boolean,
}

export type Panel = {
	id: string,
	title: string,
	frame: Frame,
	refresh: () -> (),
	step: ((number) -> ())?,
	opened: ((any?) -> ())?,
	closed: (() -> ())?,
	-- State changes that need a refresh: profile sections plus "jobs",
	-- "engine", "dyno", "stations" and "leaderboards".
	watches: { [string]: boolean },
}

-- The panel's root frame (fills the panel host).
function Panel.root(id: string): Frame
	return Kit.new("Frame", {
		Name = id,
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 1, 0),
	})
end

-- A root frame holding one scrolling list (most panels).
function Panel.scrolling(id: string): (Frame, ScrollingFrame)
	local root = Panel.root(id)
	local body = Kit.scroll({ Name = "Body", Parent = root })
	return root, body
end

function Panel.set(...: string): { [string]: boolean }
	local out = {}
	for _, key in { ... } do
		out[key] = true
	end
	return out
end

-- Active build, its engine definition and its derived spec (nil when no
-- build is selected).
function Panel.activeBuild(state: any): (any?, any?, any?)
	local build = state:activeBuild()
	if not build then
		return nil, nil, nil
	end
	local engine = EngineDefinitions.byId[build.engineId]
	if not engine then
		return nil, nil, nil
	end
	local ok, spec = pcall(BuildModel.derive, engine.id, build.installed or {})
	return build, engine, if ok then spec else nil
end

-- Installed parts once the current and queued jobs finish (what the
-- server checks new installs against).
function Panel.projected(build: any, jobs: any): { [string]: string }
	local installed = table.clone(build.installed or {})
	local list = {}
	if jobs and jobs.current then
		table.insert(list, jobs.current)
	end
	for _, job in (jobs and jobs.queued) or {} do
		table.insert(list, job)
	end
	for _, job in list do
		if job.action == "Install" and job.partId then
			installed[job.slot] = job.partId
		elseif job.action == "Remove" then
			installed[job.slot] = nil
		end
	end
	return installed
end

function Panel.partName(partId: string?): string
	local part = partId and PartCatalog.byId[partId]
	return if part then part.name else "—"
end

-- ECU tier of a build (mirrors the server's BuildOps.ecuTier).
function Panel.ecuTier(build: any): number
	local ecu = build and build.installed and build.installed.ECU and PartCatalog.byId[build.installed.ECU]
	return if ecu and type(ecu.mods.tier) == "number" then ecu.mods.tier else 0
end

-- A message shown in place of a panel's content.
function Panel.empty(parent: Instance, text: string, action: string?, onAction: (() -> ())?)
	local card = Kit.card({ Parent = parent })
	Kit.label(text, { TextColor3 = Color3.fromRGB(150, 157, 168), Parent = card })
	if action and onAction then
		Kit.button(action, onAction, "primary", { Parent = card })
	end
	return card
end

return Panel
