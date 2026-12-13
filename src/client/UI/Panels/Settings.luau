--!strict
-- Settings: six volume sliders (applied instantly, saved on release), units,
-- fast install, hints, reduced motion, controls reference and audio status.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local AudioAssetIds = require(Shared.Audio.AudioAssetIds)
local UI = script.Parent.Parent
local Client = UI.Parent
local Kit = require(UI.Kit)
local Theme = require(UI.Theme)
local Fmt = require(UI.Fmt)
local Panel = require(UI.Panel)
local AudioController = require(Client.Audio.AudioController)

local Settings = {}

Settings.VOLUME_LABELS = {
	master = "Master",
	engine = "Engine (all engine sound)",
	exhaust = "Exhaust",
	turbo = "Turbo & blow-off",
	mechanical = "Mechanical & tools",
	ui = "Interface",
}

function Settings.new(ctx: Panel.Ctx): Panel.Panel
	local root, body = Panel.scrolling("Settings")
	local state = ctx.state
	local panel: Panel.Panel

	-- Applies a setting locally at once (the server's patch confirms it).
	local function local_(key: string, value: any)
		local settings = state:settings()
		settings[key] = value
	end

	local function refresh()
		Kit.clear(body)
		if not state:isLoaded() then
			Panel.empty(body, "Loading…")
			return
		end
		local settings = state:settings()
		local volumes = AudioController.volumes(settings)

		local audio = Kit.card({ Name = "Audio", LayoutOrder = 1, Parent = body }, 4)
		Kit.label(
			"SOUND",
			{ FontFace = Theme.fontBold, TextColor3 = Theme.colors.faint, TextSize = Theme.text.small, Parent = audio }
		)
		for _, key in AudioController.VOLUME_KEYS do
			local slider = Kit.slider(
				Settings.VOLUME_LABELS[key] or key,
				0,
				1,
				0.05,
				volumes[key],
				function(v: number): string
					return Fmt.percent(v)
				end,
				function(v: number, final: boolean)
					local current = state:settings()
					if type(current.volumes) ~= "table" then
						current.volumes = {}
					end
					current.volumes[key] = v
					if final then
						ctx.request("SetSettings", { volumes = { [key] = v } })
					end
				end
			)
			slider.frame.Name = "Volume_" .. key
			slider.frame.Parent = audio
		end
		local missing = AudioController.missingPacks(AudioAssetIds :: any)
		if #missing > 0 then
			Kit.label(
				"Engine audio is not uploaded for this place yet, so the game is silent. The developer can upload the packs with tools/audio/upload_audio.py (see docs/AUDIO.md).",
				{ Name = "AudioMissing", TextColor3 = Theme.colors.warn, TextSize = Theme.text.small, Parent = audio }
			)
		end

		local general = Kit.card({ Name = "General", LayoutOrder = 2, Parent = body }, 6)
		Kit.label("GENERAL", {
			FontFace = Theme.fontBold,
			TextColor3 = Theme.colors.faint,
			TextSize = Theme.text.small,
			Parent = general,
		})
		Kit.label("Units", { TextColor3 = Theme.colors.muted, TextSize = Theme.text.small, Parent = general })
		local units = Kit.choice(
			{
				{ value = "Metric", text = "Metric (Nm, °C, bar)" },
				{ value = "Imperial", text = "Imperial (lb-ft, °F, psi)" },
			},
			settings.units or "Metric",
			function(v: any)
				local_("units", v)
				ctx.request("SetSettings", { units = v })
			end
		)
		units.Name = "Units"
		units.Parent = general
		for _, item in
			{
				{ "fastInstall", "Fast install (shorter install animations)" },
				{ "showHints", "Show hints" },
				{ "reducedMotion", "Reduced motion (no camera shake)" },
			}
		do
			local key = item[1]
			local row = Kit.toggle(item[2], settings[key] == true, function(on: boolean)
				local_(key, on)
				ctx.request("SetSettings", { [key] = on })
			end)
			row.Name = "Toggle_" .. key
			row.Parent = general
		end

		local help = Kit.card({ Name = "Controls", LayoutOrder = 3, Parent = body }, 2)
		Kit.label(
			"CONTROLS",
			{ FontFace = Theme.fontBold, TextColor3 = Theme.colors.faint, TextSize = Theme.text.small, Parent = help }
		)
		for _, line in
			{
				{ "G", "Inspect your engine / walk again" },
				{ "F", "Engine control on / off" },
				{ "W / ↑", "Full throttle (hold Shift for half)" },
				{ "1 – 9 / 0", "Hold 10–90 % throttle / let go" },
				{ "Space", "Launch control (two-step)" },
				{ "Gamepad", "R2 throttle, X launch, right stick orbit" },
				{ "X / C / Z", "Exploded, cutaway, slow motion" },
				{ "Drag / wheel", "Orbit and zoom while inspecting" },
			}
		do
			Kit.stat(line[1], line[2]).Parent = help
		end
		if ctx.touch then
			Kit.muted("Touch: drag to orbit, pinch to zoom, hold the pedal to rev.", { Parent = help })
		end
	end

	panel = {
		id = "settings",
		title = "Settings",
		frame = root,
		refresh = refresh,
		watches = Panel.set("settings"),
	}
	return panel
end

return Settings
