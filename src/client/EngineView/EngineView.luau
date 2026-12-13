--!strict
-- One engine on its stand. Builds the procedural model of a station's build,
-- keeps it in sync with the installed parts (rebuilding only what changed),
-- animates it from the engine's telemetry and provides the inspection views:
-- exploded, cutaway, highlight and the ghost preview of a part before it is
-- installed. Anchors (exhaust tips, intake mouth, turbos...) are exposed as
-- attachments for audio and effects.
--
-- World CFrame of a part:
--   mount * rock * offset(slot) * fastener transform * pose(part)
-- with pose the engine-local CFrame (Pose.of for moving parts), offset the
-- exploded-view offset times any transform the install animation sets.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local EngineDefinitions = require(Shared.Data.EngineDefinitions)
local PartCatalog = require(Shared.Data.PartCatalog)
local Progression = require(Shared.Data.Progression)
local BuildModel = require(Shared.Engine.BuildModel)
local EngineGeometry = require(Shared.Engine.EngineGeometry)
local Signal = require(Shared.Util.Signal)
local Parts = require(script.Parent.Parts)
local Plan = require(script.Parent.Plan)
local Pose = require(script.Parent.Pose)
local ModelBuilder = require(script.Parent.ModelBuilder)

local EngineView = {}
EngineView.__index = EngineView

export type Telemetry = {
	rpm: number,
	throttle: number,
	torque: number, -- Nm
	egt: number, -- deg C
	fan: number, -- 0..1
	turbos: { number }?, -- shaft speed, fraction of each unit's maximum
	wastegate: number, -- 0..1
	bov: number, -- 0..1
	running: boolean,
	cranking: boolean,
}

export type Entry = {
	slot: string,
	build: Parts.SlotBuild,
	statics: { BasePart },
	fastenerOf: { [BasePart]: number },
	fastenerTransforms: { [number]: CFrame? },
	transform: CFrame,
	visible: boolean,
	temporary: boolean,
	dirty: boolean,
	shown: boolean,
}

export type Options = {
	parent: Instance,
	mount: CFrame, -- engine origin (crank centreline) in the world
	mountFaceZ: number, -- stand mount head face, engine model space
	bench: CFrame?, -- workbench top in the world (install animation)
	name: string?,
}

-- Distances (studs) for the level of detail.
EngineView.NEAR = 42
EngineView.MID = 120
-- Visual crank speed limit in revolutions per frame: faster rotation aliases
-- (a piston at 7000 RPM moves almost two turns per 60 Hz frame).
EngineView.MAX_REVS_PER_FRAME = 0.4
-- Turbo and fan wheels alias far sooner (six blades).
EngineView.WHEEL_REVS_PER_FRAME = 0.07
EngineView.SLOW_MOTION = 0.05

local GHOST_OK = Color3.fromRGB(80, 220, 120)
local GHOST_BAD = Color3.fromRGB(235, 70, 60)
local HIGHLIGHT = Color3.fromRGB(255, 196, 60)

local bulkMoveSupported: boolean? = nil
local function bulkMove(parts: { BasePart }, cframes: { CFrame })
	if #parts == 0 then
		return
	end
	if bulkMoveSupported ~= false then
		local ok = pcall(function()
			Workspace:BulkMoveTo(parts, cframes, Enum.BulkMoveMode.FireCFrameChanged)
		end)
		if ok then
			bulkMoveSupported = true
			return
		end
		bulkMoveSupported = false
	end
	for i, part in parts do
		part.CFrame = cframes[i]
	end
end

local function blank(): Telemetry
	return {
		rpm = 0,
		throttle = 0,
		torque = 0,
		egt = 20,
		fan = 0,
		turbos = nil,
		wastegate = 0,
		bov = 0,
		running = false,
		cranking = false,
	}
end

local function approach(current: number, target: number, dt: number, tau: number): number
	return current + (target - current) * (1 - math.exp(-dt / tau))
end

-- Compresses a rotation speed (rev/s) so it never exceeds `cap` (rev/s)
-- while keeping slow speeds exact and the mapping monotonic.
local function visualRate(revsPerSecond: number, cap: number): number
	if cap <= 0 then
		return 0
	end
	local sign = if revsPerSecond < 0 then -1 else 1
	return sign * cap * (1 - math.exp(-math.abs(revsPerSecond) / cap))
end
EngineView.visualRate = visualRate

function EngineView.new(options: Options)
	local model = Instance.new("Model")
	model.Name = options.name or "EngineView"
	local root = Instance.new("Part")
	root.Name = "EngineRoot"
	root.Anchored = true
	root.CanCollide = false
	root.CanTouch = false
	root.CanQuery = false
	root.Transparency = 1
	root.Size = Vector3.new(0.2, 0.2, 0.2)
	root.CFrame = options.mount
	root.Parent = model
	local highlight = Instance.new("Highlight")
	highlight.Name = "SlotHighlight"
	highlight.Enabled = false
	highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
	highlight.FillColor = HIGHLIGHT
	highlight.OutlineColor = HIGHLIGHT
	highlight.FillTransparency = 0.72
	highlight.OutlineTransparency = 0
	highlight.Parent = model
	model.Parent = options.parent

	local self = setmetatable({
		options = options,
		model = model,
		root = root,
		mount = options.mount,
		highlight = highlight,
		engine = nil :: any,
		installed = {} :: { [string]: string },
		paint = {} :: { [string]: any },
		private = false,
		layout = nil :: EngineGeometry.Layout?,
		plan = nil :: Plan.PlanData?,
		geometryKey = "",
		entries = {} :: { [string]: Entry },
		temporaries = {} :: { Entry },
		adapter = nil :: Model?,
		adapterHomes = {} :: { [BasePart]: CFrame },
		torqueRef = 250,
		state = Pose.newState(),
		target = blank(),
		smooth = blank(),
		rock = CFrame.new(),
		rockActive = false,
		explode = 0,
		explodeTarget = 0,
		cutaway = false,
		autoCut = {} :: { [string]: boolean? },
		reveal = {} :: { [string]: boolean },
		slowMotion = false,
		lod = "near",
		forceNear = false,
		staticDirty = true,
		midAccumulator = 0,
		glowLevel = -1,
		glowTimer = 0,
		light = nil :: PointLight?,
		highlightSlot = nil :: string?,
		flashTime = 0,
		ghost = nil :: Entry?,
		ghostClock = 0,
		dyno = nil :: Entry?,
		dynoWanted = false,
		anchors = {} :: { [string]: CFrame },
		destroyed = false,
		-- Fired after the model was rebuilt (anchors may have moved).
		Rebuilt = Signal.new(),
	}, EngineView)
	return self
end

export type View = typeof(EngineView.new({} :: Options))

--------------------------------------------------------------------------------
-- Entries
--------------------------------------------------------------------------------

local function makeEntry(slot: string, sb: Parts.SlotBuild, temporary: boolean): Entry
	local moving: { [BasePart]: boolean } = {}
	for _, m in sb.movers do
		moving[m.part] = true
	end
	local statics = {}
	for _, part in sb.parts do
		if not moving[part] then
			table.insert(statics, part)
		end
	end
	local fastenerOf = {}
	for i, f in sb.fasteners do
		for _, part in f.parts do
			fastenerOf[part] = i
		end
	end
	return {
		slot = slot,
		build = sb,
		statics = statics,
		fastenerOf = fastenerOf,
		fastenerTransforms = {},
		transform = CFrame.new(),
		visible = true,
		temporary = temporary,
		dirty = true,
		shown = false,
	}
end

local function destroyEntry(entry: Entry)
	entry.build.folder:Destroy()
end

function EngineView._clearAll(self: View)
	for slot, entry in self.entries do
		destroyEntry(entry)
		self.entries[slot] = nil
	end
	if self.adapter then
		self.adapter:Destroy()
		self.adapter = nil
		self.adapterHomes = {}
	end
	self:clearGhost()
	if self.dyno then
		self:removeTemporary(self.dyno)
		self.dyno = nil
	end
end

-- Engine-local CFrames of a static model's parts (the stand adapter).
local function homesOf(model: Model): { [BasePart]: CFrame }
	local homes = {}
	for _, child in model:GetChildren() do
		if child:IsA("BasePart") then
			homes[child] = child.CFrame
		end
	end
	return homes
end

--------------------------------------------------------------------------------
-- Build sync
--------------------------------------------------------------------------------

-- Relative cam duration for the valve animation: hotter cams (which move
-- the power peak up) hold the valves open longer.
local function camDuration(installed: { [string]: string }): number
	local cam = installed.Camshaft and PartCatalog.byId[installed.Camshaft]
	local shift = cam and cam.mods and cam.mods.rpmShift
	return if type(shift) == "number" then 1 + shift / 6500 else 1
end

-- Shows a build. `installed` is the station's installed map; a private build
-- shows a covered engine (only the engine type is public).
function EngineView.setBuild(
	self: View,
	engineId: string?,
	installed: { [string]: string }?,
	paint: { [string]: any }?,
	private: boolean?
)
	local engine = engineId and EngineDefinitions.byId[engineId]
	if not engine then
		self:_clearAll()
		self.engine = nil
		self.installed = {}
		self.layout = nil
		self.plan = nil
		self.geometryKey = ""
		self.Rebuilt:Fire()
		return
	end
	local isPrivate = private == true
	-- Only known parts in their own slots (the server sanitises builds; this
	-- keeps a bad message from breaking the model).
	local wanted: { [string]: string } = {}
	if not isPrivate and installed then
		for slot, partId in installed do
			local part = PartCatalog.byId[partId]
			if part and part.slot == slot then
				wanted[slot] = partId
			end
		end
	end
	local spec = BuildModel.derive(engine.id, if isPrivate then engine.stock else wanted)
	local layout = EngineGeometry.layout(engine, spec)
	local key = ModelBuilder.geometryKey(layout) .. (if isPrivate then "|private" else "")
	local full = key ~= self.geometryKey or self.engine ~= engine or isPrivate ~= self.private
	local rebuild: { [string]: boolean }
	if full then
		self:_clearAll()
		rebuild = {}
		for slot in wanted do
			rebuild[slot] = true
		end
	else
		rebuild = ModelBuilder.slotsToRebuild(self.installed, wanted)
	end
	self.engine = engine
	self.private = isPrivate
	self.layout = layout
	-- Reference for the torque-reaction roll: a strong engine of this size.
	self.torqueRef = math.max(60, 140 * (spec.displacement or 2))
	self.geometryKey = key
	self.installed = wanted
	local plan = Plan.compute(layout, if isPrivate then engine.stock else wanted)
	self.plan = plan
	self.state.camDuration = camDuration(wanted)
	for slot in rebuild do
		local old = self.entries[slot]
		if old then
			destroyEntry(old)
			self.entries[slot] = nil
		end
		local partId = wanted[slot]
		if partId then
			local sb = ModelBuilder.buildSlot(engine, layout, plan, wanted, slot, partId)
			local entry = makeEntry(slot, sb, false)
			sb.folder.Parent = self.model
			entry.shown = true
			self.entries[slot] = entry
		end
	end
	if full then
		local adapter = ModelBuilder.buildAdapter(layout, plan, self.options.mountFaceZ)
		self.adapterHomes = homesOf(adapter)
		adapter.Parent = self.model
		self.adapter = adapter
		if isPrivate then
			self:_buildCover(layout, plan)
		end
	end
	if self.dynoWanted and not self.dyno then
		self:setDyno(true)
	end
	self:setPaint(if isPrivate then {} else paint or {})
	self:_refreshAnchors()
	self:_refreshCutaway()
	self.glowLevel = -1
	self.staticDirty = true
	if self.highlightSlot and not self.entries[self.highlightSlot] then
		self:setHighlight(nil)
	elseif self.highlightSlot then
		self.highlight.Adornee = self.entries[self.highlightSlot].build.folder
	end
	self.Rebuilt:Fire()
end

-- Covered engine for private builds: a tarp over the stock envelope.
function EngineView._buildCover(self: View, layout: EngineGeometry.Layout, plan: Plan.PlanData)
	local sb = Parts.newSlot("Cover", "private")
	local size = Vector3.new(plan.xMax - plan.xMin + 0.5, plan.yTop - plan.panBottom + 0.4, layout.length + 0.5)
	local center = Vector3.new((plan.xMax + plan.xMin) / 2, (plan.yTop + plan.panBottom) / 2, 0)
	local tarp = Parts.box(
		sb,
		size,
		CFrame.new(center),
		{ color = Color3.fromRGB(34, 52, 86), material = Enum.Material.Fabric },
		{ name = "Tarp" }
	)
	Parts.label(tarp, Enum.NormalId.Right, "PRIVATE BUILD", Color3.fromRGB(235, 235, 240))
	Parts.label(tarp, Enum.NormalId.Top, "PRIVATE BUILD", Color3.fromRGB(235, 235, 240))
	local entry = makeEntry("Cover", sb, true)
	sb.folder.Parent = self.model
	entry.shown = true
	self.entries.Cover = entry
end

function EngineView._refreshAnchors(self: View)
	local anchors: { [string]: CFrame } = {}
	for _, entry in self.entries do
		for name, cf in entry.build.anchors do
			anchors[name] = cf
		end
	end
	self.anchors = anchors
	for _, child in self.root:GetChildren() do
		if child:IsA("Attachment") and not anchors[child.Name] then
			child:Destroy()
		end
	end
	for name, cf in anchors do
		local attachment = self.root:FindFirstChild(name)
		if not attachment then
			local new = Instance.new("Attachment")
			new.Name = name
			new.Parent = self.root
			attachment = new
		end
		(attachment :: Attachment).CFrame = cf
	end
	-- Exhaust glow light at the (first) collector.
	local collector = self.root:FindFirstChild("Collector1")
	if collector and not self.light then
		local light = Instance.new("PointLight")
		light.Name = "ExhaustGlow"
		light.Color = Color3.fromRGB(255, 120, 40)
		light.Range = 7
		light.Brightness = 0
		light.Shadows = false
		light.Parent = collector
		self.light = light
	elseif collector and self.light and self.light.Parent ~= collector then
		self.light.Parent = collector
	elseif not collector and self.light then
		self.light:Destroy()
		self.light = nil
	end
end

-- Engine-local CFrame of a named anchor (nil when the part providing it is
-- not installed).
function EngineView.anchor(self: View, name: string): CFrame?
	return self.anchors[name]
end

function EngineView.anchorWorld(self: View, name: string): CFrame?
	local cf = self.anchors[name]
	return if cf then self.mount * self.rock * cf else nil
end

function EngineView.attachment(self: View, name: string): Attachment?
	local child = self.root:FindFirstChild(name)
	return if child and child:IsA("Attachment") then child else nil
end

--------------------------------------------------------------------------------
-- Paint and glow
--------------------------------------------------------------------------------

local function restore(part: BasePart)
	local color = part:GetAttribute("BaseColor")
	local material = part:GetAttribute("BaseMaterial")
	local reflectance = part:GetAttribute("BaseReflectance")
	if typeof(color) == "Color3" then
		part.Color = color
	end
	if type(material) == "string" then
		local ok, value = pcall(function()
			return (Enum.Material :: any)[material]
		end)
		if ok and value then
			part.Material = value
		end
	end
	if type(reflectance) == "number" then
		part.Reflectance = reflectance
	end
end

-- paint: { [zone] = { color = paint id, finish = finish name } }
function EngineView.setPaint(self: View, paint: { [string]: any })
	self.paint = paint
	for _, entry in self.entries do
		for _, part in entry.build.parts do
			local zone = part:GetAttribute("PaintZone")
			if type(zone) == "string" then
				local choice = paint[zone]
				if type(choice) == "table" and choice.color and choice.color ~= "Natural" then
					part.Color = Progression.paintColor(choice.color)
					local finish = Parts.PAINT_FINISH[choice.finish] or Parts.PAINT_FINISH.Gloss
					part.Material = finish.material
					part.Reflectance = finish.reflectance
				else
					restore(part)
				end
			end
		end
	end
end

-- Exhaust glow colour for an amount 0..1 (dull red to yellow-orange).
local function glowColor(amount: number): Color3
	local dull = Color3.fromRGB(120, 24, 10)
	local hot = Color3.fromRGB(255, 120, 30)
	local white = Color3.fromRGB(255, 200, 120)
	if amount < 0.6 then
		return dull:Lerp(hot, amount / 0.6)
	end
	return hot:Lerp(white, (amount - 0.6) / 0.4)
end

-- 0 below 520 C, 1 at 1050 C (manifolds visibly glow from about 550 C).
function EngineView.glowAmount(egt: number): number
	return math.clamp((egt - 520) / 530, 0, 1)
end

function EngineView._applyGlow(self: View, amount: number)
	self.glowLevel = amount
	local color = glowColor(amount)
	for _, entry in self.entries do
		for _, part in entry.build.parts do
			if part:GetAttribute("Glow") then
				local base = part:GetAttribute("BaseColor")
				if amount <= 0 then
					restore(part)
				elseif typeof(base) == "Color3" then
					part.Color = base:Lerp(color, math.min(1, amount * 1.4))
					if amount > 0.45 then
						part.Material = Enum.Material.Neon
					else
						restore(part)
						part.Color = base:Lerp(color, math.min(1, amount * 1.4))
					end
				end
			end
		end
	end
	if self.light then
		self.light.Brightness = amount * 2.2
	end
end

--------------------------------------------------------------------------------
-- Views: exploded, cutaway, highlight, ghost
--------------------------------------------------------------------------------

function EngineView.setExploded(self: View, on: boolean)
	self.explodeTarget = if on then 1 else 0
end

function EngineView.isExploded(self: View): boolean
	return self.explodeTarget > 0
end

function EngineView.setCutaway(self: View, on: boolean)
	self.cutaway = on
	self:_refreshCutaway()
end

-- Temporary cutaway requested by e.g. the install of an internal part.
function EngineView.setAutoCut(self: View, key: string, on: boolean)
	self.autoCut[key] = if on then true else nil
	self:_refreshCutaway()
end

function EngineView.isCut(self: View): boolean
	return self.cutaway or next(self.autoCut) ~= nil
end

function EngineView._refreshCutaway(self: View)
	local cut = self:isCut()
	local function apply(entry: Entry)
		for _, part in entry.build.parts do
			if part:GetAttribute("Cut") then
				part.LocalTransparencyModifier = if cut then 1 else 0
			end
		end
	end
	for _, entry in self.entries do
		apply(entry)
	end
	for _, entry in self.temporaries do
		apply(entry)
	end
	self.staticDirty = true
end

function EngineView.setSlowMotion(self: View, on: boolean)
	self.slowMotion = on
end

function EngineView.setHighlight(self: View, slot: string?, color: Color3?)
	self.highlightSlot = slot
	local entry = slot and self.entries[slot]
	if entry then
		self.reveal = { [entry.slot] = true }
		self.highlight.Adornee = entry.build.folder
		self.highlight.FillColor = color or HIGHLIGHT
		self.highlight.OutlineColor = color or HIGHLIGHT
		self.highlight.Enabled = true
	else
		self.reveal = {}
		self.highlight.Adornee = nil
		self.highlight.Enabled = false
	end
	self.staticDirty = true
end

-- Brief highlight pulse (e.g. a part finished installing).
function EngineView.flash(self: View, slot: string)
	local entry = self.entries[slot]
	if entry then
		self.highlight.Adornee = entry.build.folder
		self.highlight.FillColor = Color3.fromRGB(120, 255, 160)
		self.highlight.OutlineColor = Color3.fromRGB(120, 255, 160)
		self.highlight.Enabled = true
		self.flashTime = 0.7
	end
end

-- Builds a part as it would be installed now (plan with it projected).
function EngineView._buildProjected(self: View, slot: string, partId: string): Parts.SlotBuild?
	local engine, layout = self.engine, self.layout
	if not engine or not layout or not PartCatalog.byId[partId] then
		return nil
	end
	local projected = table.clone(self.installed)
	projected[slot] = partId
	local plan = Plan.compute(layout, projected)
	return ModelBuilder.buildSlot(engine, layout, plan, projected, slot, partId)
end

-- Ghost preview of a part hovering just off its installed position: green
-- when it can be installed, red when it cannot.
function EngineView.showGhost(self: View, slot: string, partId: string, ok: boolean)
	self:clearGhost()
	local sb = self:_buildProjected(slot, partId)
	if not sb then
		return
	end
	for _, part in sb.parts do
		part.Material = Enum.Material.ForceField
		part.Color = if ok then GHOST_OK else GHOST_BAD
		part.CastShadow = false
		part.Reflectance = 0
	end
	local entry = makeEntry(slot, sb, true)
	sb.folder.Name = "Ghost"
	sb.folder.Parent = self.model
	entry.shown = true
	self.ghost = entry
	self.ghostClock = 0
	table.insert(self.temporaries, entry)
	if sb.internal then
		self:setAutoCut("ghost", true)
	end
end

function EngineView.clearGhost(self: View)
	local ghost = self.ghost
	if ghost then
		self.ghost = nil
		self:removeTemporary(ghost)
		self:setAutoCut("ghost", false)
	end
end

-- Temporary part model driven by the install animation (the build only
-- changes once the server completes the job).
function EngineView.addTemporary(self: View, slot: string, partId: string): Entry?
	local sb = self:_buildProjected(slot, partId)
	if not sb then
		return nil
	end
	local entry = makeEntry(slot, sb, true)
	sb.folder.Name = slot .. "Install"
	sb.folder.Parent = self.model
	entry.shown = true
	table.insert(self.temporaries, entry)
	if self:isCut() then
		self:_refreshCutaway()
	end
	return entry
end

function EngineView.removeTemporary(self: View, entry: Entry)
	local index = table.find(self.temporaries, entry)
	if index then
		table.remove(self.temporaries, index)
	end
	destroyEntry(entry)
end

function EngineView.entry(self: View, slot: string): Entry?
	return self.entries[slot]
end

function EngineView.setTransform(_self: View, entry: Entry, cf: CFrame)
	entry.transform = cf
	entry.dirty = true
end

function EngineView.setFastenerTransform(_self: View, entry: Entry, index: number, cf: CFrame?)
	entry.fastenerTransforms[index] = cf
	entry.dirty = true
end

function EngineView.setVisible(_self: View, entry: Entry, visible: boolean)
	entry.visible = visible
	entry.dirty = true
end

-- Engine-space bounding box of a set of entries' parts at their home poses.
local function entryBounds(entries: { Entry }): (Vector3?, Vector3?)
	local lo: Vector3? = nil
	local hi: Vector3? = nil
	for _, entry in entries do
		for _, part in entry.build.parts do
			local home = entry.build.home[part]
			if home then
				local half = part.Size.Magnitude / 2
				local p = home.Position
				local a = p - Vector3.new(half, half, half)
				local b = p + Vector3.new(half, half, half)
				lo = if lo then lo:Min(a) else a
				hi = if hi then hi:Max(b) else b
			end
		end
	end
	return lo, hi
end

-- World-space centre and radius of a slot's parts (camera focus), or of the
-- whole engine when slot is nil. nil when there is nothing to frame.
function EngineView.focusOf(self: View, slot: string?): (Vector3?, number)
	local list: { Entry } = {}
	if slot then
		local entry = self.entries[slot]
		if entry then
			table.insert(list, entry)
		end
	else
		for _, entry in self.entries do
			table.insert(list, entry)
		end
	end
	local lo, hi = entryBounds(list)
	if not lo or not hi then
		return nil, 0
	end
	local center = (lo + hi) / 2
	local radius = (hi - lo).Magnitude / 2
	return (self.mount * self.rock * CFrame.new(center)).Position, radius
end

-- Workbench top in engine space (where parts are picked up and set down).
function EngineView.benchCFrame(self: View): CFrame
	local bench = self.options.bench
	if bench then
		return self.mount:ToObjectSpace(bench)
	end
	return CFrame.new(0, 1, -6)
end

-- Dyno absorber on a cart in front of the engine, driven off the crank
-- snout by a spinning shaft while a pull runs.
function EngineView.setDyno(self: View, active: boolean)
	self.dynoWanted = active
	if not active then
		if self.dyno then
			self:removeTemporary(self.dyno)
			self.dyno = nil
		end
		return
	end
	local plan = self.plan
	if self.dyno or not plan then
		return
	end
	local sb = Parts.newSlot("Dyno", "dyno")
	local z = plan.pulleyZ - 1.25
	local steel = Parts.LOOKS.darkSteel
	Parts.cyl(sb, Vector3.new(0, 0, z - 0.35), Vector3.zAxis, 0.7, 1.2, Parts.LOOKS.blue, { name = "Absorber" })
	Parts.box(sb, Vector3.new(1.4, 0.12, 1.4), CFrame.new(0, plan.floorY + 0.5, z - 0.35), steel, { name = "CartDeck" })
	Parts.box(
		sb,
		Vector3.new(0.3, -0.6 - plan.floorY - 0.5, 0.3),
		CFrame.new(0, (plan.floorY + 0.5 - 0.6) / 2, z - 0.35),
		steel,
		{
			name = "Pedestal",
		}
	)
	Parts.box(sb, Vector3.new(0.06, 0.5, 0.06), CFrame.new(0.75, -0.25, z - 0.35), Parts.LOOKS.yellow, {
		name = "LoadCellArm",
	})
	local shaftStart = Vector3.new(0, 0, plan.pulleyZ - 0.06)
	local shaftEnd = Vector3.new(0, 0, z)
	local shaft = Parts.cyl(
		sb,
		(shaftStart + shaftEnd) / 2,
		Vector3.zAxis,
		(shaftStart - shaftEnd).Magnitude,
		0.14,
		Parts.LOOKS.steel,
		{ name = "DriveShaft" }
	)
	local stripe = Parts.box(
		sb,
		Vector3.new(0.02, 0.15, (shaftStart - shaftEnd).Magnitude * 0.9),
		CFrame.new(0, 0.07, (shaftStart.Z + shaftEnd.Z) / 2),
		Parts.LOOKS.yellow,
		{
			name = "ShaftStripe",
			shadow = false,
		}
	)
	for _, part in { shaft, stripe } do
		Parts.mover(
			sb,
			part,
			{ kind = "spin", source = "crank", center = Vector3.zero, axis = Vector3.zAxis, ratio = 1 }
		)
	end
	local entry = makeEntry("Dyno", sb, true)
	sb.folder.Parent = self.model
	entry.shown = true
	table.insert(self.temporaries, entry)
	self.dyno = entry
end

--------------------------------------------------------------------------------
-- Telemetry and animation
--------------------------------------------------------------------------------

function EngineView.setTelemetry(self: View, telemetry: Telemetry)
	self.target = telemetry
end

-- Converts a StateCodec snapshot to telemetry.
function EngineView.fromSnapshot(snap: any): Telemetry
	return {
		rpm = snap.rpm or 0,
		throttle = snap.throttle or 0,
		torque = snap.torque or 0,
		egt = snap.egt or 20,
		fan = snap.fan or 0,
		turbos = snap.turbos,
		wastegate = snap.wastegate or 0,
		bov = snap.bov or 0,
		running = snap.running == true,
		cranking = snap.cranking == true,
	}
end

-- Keeps animating every moving part regardless of distance (own engine
-- while its menus are open).
function EngineView.setForceNear(self: View, on: boolean)
	self.forceNear = on
end

function EngineView._covered(self: View, slot: string): boolean
	local layout = self.layout
	if not layout then
		return false
	end
	local map: { [string]: { string } } = if layout.isRotary
		then ModelBuilder.ROTARY_COVERED_BY
		else ModelBuilder.COVERED_BY
	local covers = map[slot]
	if not covers then
		return false
	end
	for _, cover in covers do
		if not self.installed[cover] then
			return false
		end
	end
	return true
end

-- Whether a slot's parts can be seen at all right now.
function EngineView._exposed(self: View, entry: Entry): boolean
	if entry.temporary or not self:_covered(entry.slot) then
		return true
	end
	return self:isCut() or self.explode > 0.001 or self.reveal[entry.slot] == true
end

function EngineView._integrate(self: View, dt: number)
	local s, t = self.smooth, self.target
	s.rpm = approach(s.rpm, t.rpm, dt, 0.08)
	s.throttle = approach(s.throttle, t.throttle, dt, 0.05)
	s.torque = approach(s.torque, t.torque, dt, 0.12)
	s.egt = approach(s.egt, t.egt, dt, 0.6)
	s.fan = approach(s.fan, t.fan, dt, 0.8)
	s.wastegate = approach(s.wastegate, t.wastegate, dt, 0.06)
	s.bov = approach(s.bov, t.bov, dt, 0.04)
	s.running = t.running
	s.cranking = t.cranking
	local turbos = t.turbos
	local smoothTurbos: { number } = s.turbos or {}
	if turbos then
		for i, speed in turbos do
			smoothTurbos[i] = approach(smoothTurbos[i] or 0, speed, dt, 0.15)
		end
	end
	s.turbos = smoothTurbos

	local frame = math.max(dt, 1 / 240)
	local crankCap = EngineView.MAX_REVS_PER_FRAME / frame
	local wheelCap = EngineView.WHEEL_REVS_PER_FRAME / frame
	local slow = if self.slowMotion then EngineView.SLOW_MOTION else 1
	local crankRevs = visualRate(s.rpm / 60 * slow, crankCap)
	local angles = self.state.angles
	angles.crank = ((angles.crank or 0) + crankRevs * 2 * math.pi * dt) % (12 * math.pi)
	-- Electric fan up to about 2400 RPM.
	local fanRevs = visualRate(s.fan * 40 * slow, wheelCap)
	angles.fan = ((angles.fan or 0) + fanRevs * 2 * math.pi * dt) % (2 * math.pi)
	-- Turbo shafts (up to ~150 000 RPM) compressed into a visible spin that
	-- still shows spool-up.
	for i, speed in smoothTurbos do
		local key = "turbo" .. i
		local revs = visualRate(math.clamp(speed, 0, 1.5) * 2500 * slow, wheelCap)
		angles[key] = ((angles[key] or 0) + revs * 2 * math.pi * dt) % (2 * math.pi)
	end
	local channels = self.state.channels
	channels.throttle = math.clamp(s.throttle, 0, 1)
	channels.wastegate = math.clamp(s.wastegate, 0, 1)
	channels.bov = math.clamp(s.bov, 0, 1)
end

-- Torque reaction roll about the crank plus firing shake at low RPM.
-- Returns the rock and whether it is active.
function EngineView._computeRock(self: View): (CFrame, boolean)
	local s = self.smooth
	local engine = self.engine
	local layout = self.layout
	if not engine or not layout or not (s.running or s.cranking) or self.lod ~= "near" then
		return CFrame.new(), false
	end
	local roll = -math.clamp(s.torque / self.torqueRef, -1.5, 1.5) * 0.006
	local pulses = if layout.isRotary then #layout.rotors else (engine.cylinders or 4) / 2
	local character = if layout.isDiesel then 1.6 elseif layout.isRotary then 0.4 else 1
	local amplitude = 0.0022 * character * math.clamp(1 - s.rpm / 3200, 0.15, 1)
	if s.cranking and not s.running then
		amplitude = 0.004 * character
	end
	local shake = math.sin(self.state.angles.crank * pulses) * amplitude
	return CFrame.Angles(0, 0, roll + shake), true
end

-- Advances the animation and poses every part that needs it. `focus` is the
-- camera position (level of detail).
function EngineView.step(self: View, dt: number, focus: Vector3?)
	if self.destroyed then
		return
	end
	local distance = if focus then (focus - self.mount.Position).Magnitude else 0
	local lod = if self.forceNear or distance <= EngineView.NEAR
		then "near"
		elseif distance <= EngineView.MID then "mid"
		else "far"
	if lod ~= self.lod then
		self.lod = lod
		self.staticDirty = true
	end
	self:_integrate(dt)

	-- Exploded view eases in and out.
	if math.abs(self.explode - self.explodeTarget) > 1e-4 then
		self.explode = approach(self.explode, self.explodeTarget, dt, 0.14)
		if math.abs(self.explode - self.explodeTarget) < 0.002 then
			self.explode = self.explodeTarget
		end
		self.staticDirty = true
	end

	local rock, rocking = self:_computeRock()
	if rocking or self.rockActive then
		self.staticDirty = true
	end
	self.rock = rock
	self.rockActive = rocking

	-- Ghost bobs just off its seat.
	local ghost = self.ghost
	if ghost then
		self.ghostClock += dt
		local plan = self.plan
		local scale = if plan then plan.scale else 1
		local lift = (0.35 + 0.06 * math.sin(self.ghostClock * 3)) * scale
		ghost.transform = CFrame.new(ghost.build.approach * lift)
		ghost.dirty = true
	end

	-- Highlight flash.
	if self.flashTime > 0 then
		self.flashTime -= dt
		if self.flashTime <= 0 then
			self:setHighlight(self.highlightSlot)
		else
			self.highlight.FillTransparency = 0.45 + 0.4 * (1 - self.flashTime / 0.7)
		end
	end

	-- Glow at 5 Hz, only when it changes visibly.
	self.glowTimer -= dt
	if self.glowTimer <= 0 then
		self.glowTimer = 0.2
		local amount = EngineView.glowAmount(self.smooth.egt)
		if math.abs(amount - self.glowLevel) > 0.02 then
			self:_applyGlow(amount)
		end
	end

	local animateMovers = true
	if lod == "mid" then
		self.midAccumulator += dt
		animateMovers = self.midAccumulator >= 1 / 30
		if animateMovers then
			self.midAccumulator = 0
		end
	elseif lod == "far" then
		animateMovers = false
	end
	self:_pose(animateMovers)
end

function EngineView._slotOffset(self: View, entry: Entry): CFrame
	local explode = entry.build.explode
	if self.explode > 0 and not entry.temporary and explode ~= Vector3.zero then
		return CFrame.new(explode * self.explode) * entry.transform
	end
	return entry.transform
end

function EngineView._pose(self: View, animateMovers: boolean)
	local base = self.mount * self.rock
	local layout = self.layout
	local parts: { BasePart } = {}
	local cframes: { CFrame } = {}
	local staticDirty = self.staticDirty
	local function poseEntry(entry: Entry)
		local exposed = self:_exposed(entry)
		local shown = entry.visible and exposed
		if shown ~= entry.shown then
			entry.build.folder.Parent = if shown then self.model else nil
			entry.shown = shown
			entry.dirty = true
		end
		if not shown then
			return
		end
		local slotCf = base * self:_slotOffset(entry)
		local sb = entry.build
		if staticDirty or entry.dirty then
			for _, part in entry.statics do
				local home = sb.home[part]
				local index = entry.fastenerOf[part]
				local fastener = index and entry.fastenerTransforms[index]
				table.insert(parts, part)
				table.insert(cframes, if fastener then slotCf * fastener * home else slotCf * home)
			end
		end
		local moveNow = staticDirty or entry.dirty or (animateMovers and (self.lod == "near" or not sb.internal))
		if moveNow and layout then
			for _, m in sb.movers do
				table.insert(parts, m.part)
				table.insert(cframes, slotCf * Pose.of(layout, m, sb.home[m.part], self.state))
			end
		end
		entry.dirty = false
	end
	for _, entry in self.entries do
		poseEntry(entry)
	end
	for _, entry in self.temporaries do
		poseEntry(entry)
	end
	if staticDirty then
		for part, home in self.adapterHomes do
			table.insert(parts, part)
			table.insert(cframes, base * home)
		end
		table.insert(parts, self.root)
		table.insert(cframes, base)
	end
	self.staticDirty = false
	bulkMove(parts, cframes)
end

function EngineView.setMount(self: View, mount: CFrame)
	self.mount = mount
	self.staticDirty = true
end

function EngineView.destroy(self: View)
	if self.destroyed then
		return
	end
	self.destroyed = true
	self:_clearAll()
	for _, entry in table.clone(self.temporaries) do
		self:removeTemporary(entry)
	end
	self.Rebuilt:DisconnectAll()
	self.model:Destroy()
end

return EngineView
