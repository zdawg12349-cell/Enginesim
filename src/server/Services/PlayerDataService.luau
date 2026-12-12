--!strict
-- Loads, holds and saves player profiles, and syncs them to their owners.
--
-- * Live servers use the "PlayerData_v1" store; Studio sessions use
--   "PlayerData_v1_STUDIO" so testing never touches real player data.
-- * Profiles are session-locked (Core/Store) and sanitised on load.
-- * Every change goes through `run(player, fn)`, which hands the pure
--   Economy/BuildOps code a context and then pushes the changed sections and
--   toasts to the client. Clients never write profile data directly.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local DataStoreService = game:GetService("DataStoreService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Signal = require(Shared.Util.Signal)
local Progression = require(Shared.Data.Progression)

local Core = script.Parent.Parent.Core
local Profile = require(Core.Profile)
local Store = require(Core.Store)
local LocalDataStore = require(Core.LocalDataStore)
local Context = require(Core.Context)
local Economy = require(Core.Economy)
local BuildOps = require(Core.BuildOps)

local PlayerDataService = {}

PlayerDataService.STORE_NAME = "PlayerData_v1"
PlayerDataService.AUTOSAVE_SECONDS = 120

PlayerDataService.Loaded = Signal.new() -- (player, profile)
PlayerDataService.BeforeSave = Signal.new() -- (player, profile): flush live state into the profile
PlayerDataService.Changed = Signal.new() -- (player, dirty)

type Session = {
	profile: { [string]: any },
	key: string,
	lastSave: number,
	releasing: boolean,
	saving: boolean,
}

local sessions: { [Player]: Session } = {}
-- Keys whose final (lock-releasing) save is still in flight. A rejoin to the
-- same server waits for it so it never loads the pre-save data.
local releasingKeys: { [string]: boolean } = {}
local persistent = true
local remotes: any = nil
local store: any = nil

local function now(): number
	return os.time()
end

function PlayerDataService.storeName(): string
	if RunService:IsStudio() then
		return PlayerDataService.STORE_NAME .. "_STUDIO"
	end
	return PlayerDataService.STORE_NAME
end

function PlayerDataService.get(player: Player): { [string]: any }?
	local session = sessions[player]
	return session and session.profile
end

function PlayerDataService.isLoaded(player: Player): boolean
	return sessions[player] ~= nil
end

-- False when running on the in-memory fallback store (Studio without
-- DataStore access): progress is not kept after the session.
function PlayerDataService.isPersistent(): boolean
	return persistent
end

--------------------------------------------------------------------------------
-- Client sync
--------------------------------------------------------------------------------

local SECTION_KEYS = {
	"money",
	"ownedEngines",
	"ownedParts",
	"buildOrder",
	"activeBuild",
	"stats",
	"daily",
	"challenges",
	"achievements",
	"engineBest",
	"settings",
	"workshop",
}

-- Sends changed profile sections to the owner.
function PlayerDataService.push(player: Player, dirty: { [string]: any })
	local profile = PlayerDataService.get(player)
	if not profile or not remotes then
		return
	end
	local patch: { [string]: any } = {}
	local any = false
	for _, key in SECTION_KEYS do
		if dirty[key] then
			patch[key] = profile[key]
			any = true
		end
	end
	if dirty.activeBuild and profile.activeBuild == nil then
		patch.activeBuild = false -- nil would be dropped by the remote
	end
	if dirty.builds then
		local builds = {}
		for id in dirty.builds do
			builds[id] = profile.builds[id] or false
		end
		patch.builds = builds
		any = true
	end
	if any then
		remotes.events.Profile:FireClient(player, { kind = "patch", data = patch, serverTime = now() })
	end
end

function PlayerDataService.notify(player: Player, kind: string, text: string)
	if remotes then
		remotes.events.Notify:FireClient(player, { kind = kind, text = text })
	end
end

-- Runs fn(ctx) against the player's profile, then syncs changes. Returns
-- whatever fn returns (or false, reason when the profile is not loaded).
function PlayerDataService.run(player: Player, fn: (any) -> ...any): ...any
	local profile = PlayerDataService.get(player)
	if not profile then
		return false, "Your data is still loading."
	end
	local ctx = Context.new(profile, now())
	local results = table.pack(fn(ctx))
	PlayerDataService.push(player, ctx.dirty)
	for _, item in ctx.notes do
		PlayerDataService.notify(player, item.kind, item.text)
	end
	if next(ctx.dirty) ~= nil then
		PlayerDataService.Changed:Fire(player, ctx.dirty)
	end
	return table.unpack(results, 1, results.n)
end

--------------------------------------------------------------------------------
-- Load / save
--------------------------------------------------------------------------------

local function keyFor(player: Player): string
	return "u_" .. player.UserId
end

local function waitUntil(condition: () -> boolean, timeout: number)
	local started = os.clock()
	while not condition() and os.clock() - started < timeout do
		task.wait(0.1)
	end
end

-- Saves are serialised per session: an autosave still in flight must finish
-- before the final release save, or it could land afterwards and re-lock the
-- profile to this server after the player has left.
local function saveSession(player: Player, session: Session, release: boolean): boolean
	if session.saving then
		if not release then
			return false -- an autosave is already running
		end
		waitUntil(function()
			return not session.saving
		end, 30)
	end
	session.saving = true
	PlayerDataService.BeforeSave:Fire(player, session.profile)
	session.profile.lastOnline = now()
	local ok, reason = store:save(session.key, session.profile, release)
	session.lastSave = os.clock()
	session.saving = false
	if not ok then
		warn(string.format("[PlayerData] save failed for %d: %s", player.UserId, tostring(reason)))
	end
	return ok
end

local function onPlayerAdded(player: Player)
	local key = keyFor(player)
	if releasingKeys[key] then
		waitUntil(function()
			return not releasingKeys[key]
		end, 30)
	end
	local ok, data = store:load(key)
	if not player.Parent then
		-- Left while loading: release the lock we just took.
		if ok then
			store:save(key, data or Profile.new(now()), true)
		end
		return
	end
	if not ok then
		if data == "locked" then
			player:Kick("Your progress is still being saved by another server. Please rejoin in a minute.")
		else
			player:Kick("Could not load your saved progress (Roblox data service error). Please rejoin shortly.")
		end
		return
	end
	local profile = Profile.sanitize(data, now())
	local session: Session = { profile = profile, key = key, lastSave = os.clock(), releasing = false, saving = false }
	sessions[player] = session

	-- Session start: offline earnings, daily challenges, a starter build.
	local ctx = Context.new(profile, now())
	Economy.payOffline(ctx)
	Economy.refreshChallenges(ctx)
	if #profile.buildOrder == 0 then
		BuildOps.create(ctx, Progression.STARTER_ENGINE, nil)
	end
	Economy.checkAchievements(ctx)

	remotes.events.Profile:FireClient(player, { kind = "full", data = profile, serverTime = now() })
	for _, item in ctx.notes do
		PlayerDataService.notify(player, item.kind, item.text)
	end
	if not persistent then
		PlayerDataService.notify(
			player,
			"Warning",
			"Studio test session without DataStore access: progress will not be saved."
		)
	end
	PlayerDataService.Loaded:Fire(player, profile)
end

local function onPlayerRemoving(player: Player)
	local session = sessions[player]
	if not session or session.releasing then
		return
	end
	session.releasing = true
	releasingKeys[session.key] = true
	saveSession(player, session, true)
	sessions[player] = nil
	releasingKeys[session.key] = nil
end

-- Live servers use the real store and never fall back: failing to load kicks
-- the player instead of risking their data. In Studio, an unpublished place
-- or one without API access falls back to an in-memory store.
local function openStore(): (any, boolean)
	local name = PlayerDataService.storeName()
	if not RunService:IsStudio() then
		return DataStoreService:GetDataStore(name), true
	end
	local ok, dataStore = pcall(function()
		return DataStoreService:GetDataStore(name)
	end)
	if ok then
		local probeOk = pcall(function()
			dataStore:GetAsync("__probe")
		end)
		if probeOk then
			return dataStore, true
		end
	end
	warn(
		"[PlayerData] DataStores are unavailable in this Studio session (publish the place and enable "
			.. "Studio Access to API Services to test saving). Using an in-memory store."
	)
	return LocalDataStore.new(), false
end

function PlayerDataService.init(remoteSet: any)
	remotes = remoteSet
	local dataStore, isPersistent = openStore()
	persistent = isPersistent
	store = Store.new(dataStore, {
		jobId = if game.JobId ~= "" then game.JobId else "studio-" .. tostring(os.clock()),
		now = now,
		wait = function(seconds: number)
			task.wait(seconds)
		end,
		log = function(message: string)
			warn("[PlayerData] " .. message)
		end,
	})
end

function PlayerDataService.start()
	Players.PlayerAdded:Connect(function(player)
		task.spawn(onPlayerAdded, player)
	end)
	for _, player in Players:GetPlayers() do
		task.spawn(onPlayerAdded, player)
	end
	Players.PlayerRemoving:Connect(function(player)
		task.spawn(onPlayerRemoving, player)
	end)

	-- Autosave and playtime.
	task.spawn(function()
		local last = os.clock()
		while true do
			task.wait(5)
			local dt = os.clock() - last
			last = os.clock()
			for player, session in sessions do
				if not session.releasing then
					PlayerDataService.run(player, function(ctx)
						Economy.tickPlaytime(ctx, dt)
					end)
					if os.clock() - session.lastSave >= PlayerDataService.AUTOSAVE_SECONDS then
						task.spawn(saveSession, player, session, false)
					end
				end
			end
		end
	end)

	game:BindToClose(function()
		local pending = 0
		for player, session in sessions do
			if not session.releasing then
				session.releasing = true
				pending += 1
				task.spawn(function()
					saveSession(player, session, true)
					pending -= 1
				end)
			end
		end
		local started = os.clock()
		while pending > 0 and os.clock() - started < 25 do
			task.wait(0.1)
		end
	end)
end

return PlayerDataService
