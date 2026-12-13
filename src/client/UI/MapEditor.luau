--!strict
-- Grid editor for ECU tables (ignition and mixture maps by RPM x load, and
-- one-row tables such as boost by RPM). Select cells, nudge them by fine or
-- coarse steps, and see the live operating point and flagged cells.

local Theme = require(script.Parent.Theme)
local Kit = require(script.Parent.Kit)

local MapEditor = {}

local colors = Theme.colors

export type Options = {
	rows: number,
	cols: number,
	rowLabels: { string }, -- index 1 = first row (shown at the bottom)
	colLabels: { string },
	get: (number, number) -> number,
	min: number,
	max: number,
	fine: number,
	coarse: number,
	format: (number) -> string,
	color: (number) -> Color3,
	-- Called with { {row, col, value} } of changed cells.
	apply: ({ { number } }) -> (),
	enabled: boolean?,
	-- Selected cells ("row,col" keys). Pass a table the caller keeps so the
	-- selection survives the editor being rebuilt after each change.
	selection: { [string]: boolean }?,
}

-- Fractional index of `value` on an ascending axis (1..#axis).
function MapEditor.locate(axis: { number }, value: number): number
	local n = #axis
	if n == 0 then
		return 1
	end
	if value <= axis[1] then
		return 1
	elseif value >= axis[n] then
		return n
	end
	for i = 1, n - 1 do
		if value <= axis[i + 1] then
			return i + (value - axis[i]) / math.max(axis[i + 1] - axis[i], 1e-9)
		end
	end
	return n
end

-- New values for the selected cells after adding delta (clamped, rounded
-- to the step). selection keys are "row,col". Unchanged cells are skipped.
function MapEditor.adjust(
	get: (number, number) -> number,
	selection: { [string]: boolean },
	delta: number,
	min: number,
	max: number,
	step: number
): { { number } }
	local cells = {}
	local keys = {}
	for key in selection do
		table.insert(keys, key)
	end
	table.sort(keys)
	for _, key in keys do
		local r, c = key:match("^(%d+),(%d+)$")
		local row, col = tonumber(r), tonumber(c)
		if row and col then
			local old = get(row, col)
			local value = math.clamp(Kit.snap(old + delta, step / 2), min, max)
			value = math.floor(value * 1000 + 0.5) / 1000
			if math.abs(value - old) > 1e-9 then
				table.insert(cells, { row, col, value })
			end
		end
	end
	return cells
end

-- Linear blend between two colours by f in [0, 1].
function MapEditor.blend(a: Color3, b: Color3, f: number): Color3
	f = math.clamp(f, 0, 1)
	return Color3.new(a.R + (b.R - a.R) * f, a.G + (b.G - a.G) * f, a.B + (b.B - a.B) * f)
end

function MapEditor.new(options: Options)
	local rows, cols = options.rows, options.cols
	local cellH = if rows == 1 then 30 else 24
	local frame = Kit.new("Frame", {
		Name = "MapEditor",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
	}, { Kit.list("y", 6) })
	local grid = Kit.new("Frame", {
		Name = "Grid",
		BackgroundColor3 = colors.background,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, rows * cellH + 18),
		LayoutOrder = 1,
		Parent = frame,
	}, { Kit.corner(6) })
	local selection: { [string]: boolean } = options.selection or {}
	-- Drop keys outside this map's size (the map may have changed).
	for key in table.clone(selection) do
		local r, c = string.match(key, "^(%d+),(%d+)$")
		local row, col = tonumber(r), tonumber(c)
		if not row or not col or row < 1 or row > rows or col < 1 or col > cols then
			selection[key] = nil
		end
	end
	local flagged: { [string]: boolean } = {}
	local cells: { [string]: TextButton } = {}
	local enabled = options.enabled ~= false
	local labelW = 34

	local marker = Kit.new("Frame", {
		Name = "Marker",
		BackgroundTransparency = 1,
		Size = UDim2.new(0, 10, 0, 10),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Visible = false,
		ZIndex = 5,
		Parent = grid,
	}, { Kit.corner(5), Kit.stroke(colors.text, 2) })

	local function cellPosition(r: number, c: number): UDim2
		-- Row 1 at the bottom (low load), columns left to right (low RPM).
		return UDim2.new((c - 1) / cols, labelW * (1 - (c - 1) / cols), 0, (rows - r) * cellH)
	end

	for r = 1, rows do
		Kit.label(options.rowLabels[r] or "", {
			Size = UDim2.new(0, labelW - 4, 0, cellH),
			Position = UDim2.new(0, 0, 0, (rows - r) * cellH),
			AutomaticSize = Enum.AutomaticSize.None,
			TextSize = 10,
			TextXAlignment = Enum.TextXAlignment.Right,
			TextColor3 = colors.faint,
			Parent = grid,
		})
		for c = 1, cols do
			local key = r .. "," .. c
			local cell = Kit.new("TextButton", {
				Name = "Cell_" .. key,
				AutoButtonColor = false,
				BorderSizePixel = 0,
				FontFace = Theme.fontMono,
				TextSize = 10,
				TextColor3 = Color3.fromRGB(12, 12, 14),
				Size = UDim2.new(1 / cols, -labelW / cols - 1, 0, cellH - 1),
				Position = cellPosition(r, c),
				Parent = grid,
			})
			cells[key] = cell
			Kit.on(cell, "Activated", function()
				if not enabled then
					return
				end
				if selection[key] then
					selection[key] = nil
				else
					selection[key] = true
				end
				Kit.sound("ui_click")
				MapEditor._paint(cell, key, options, selection, flagged)
			end)
		end
	end
	for c = 1, cols do
		Kit.label(options.colLabels[c] or "", {
			Size = UDim2.new(1 / cols, -labelW / cols, 0, 16),
			Position = UDim2.new((c - 1) / cols, labelW * (1 - (c - 1) / cols), 0, rows * cellH + 1),
			AutomaticSize = Enum.AutomaticSize.None,
			TextSize = 10,
			TextXAlignment = Enum.TextXAlignment.Center,
			TextColor3 = colors.faint,
			Parent = grid,
		})
	end

	local self = {
		frame = frame,
		selection = selection,
		cells = cells,
	}

	function self.paintAll()
		for key, cell in cells do
			MapEditor._paint(cell, key, options, selection, flagged)
		end
	end

	function self.select(predicate: (number, number) -> boolean)
		table.clear(selection)
		for r = 1, rows do
			for c = 1, cols do
				if predicate(r, c) then
					selection[r .. "," .. c] = true
				end
			end
		end
		self.paintAll()
	end

	function self.setFlagged(list: { { number } }?)
		table.clear(flagged)
		if list then
			for _, cell in list do
				flagged[cell[1] .. "," .. cell[2]] = true
			end
		end
		self.paintAll()
	end

	-- Live operating point as fractional (row, col); nil hides it.
	function self.setMarker(row: number?, col: number?)
		if not row or not col then
			marker.Visible = false
			return
		end
		marker.Visible = true
		local colScale = (col - 0.5) / cols
		marker.Position = UDim2.new(colScale, labelW * (1 - colScale), 0, (rows - row + 0.5) * cellH)
	end

	function self.nudge(delta: number)
		if not enabled then
			return
		end
		local changed = MapEditor.adjust(options.get, selection, delta, options.min, options.max, options.fine)
		if #changed > 0 then
			options.apply(changed)
		end
	end

	-- Toolbar: selection helpers and nudges.
	local tools = Kit.buttonRow({
		Kit.button("All", function()
			self.select(function()
				return true
			end)
		end, "ghost", { Name = "SelectAll" }),
		Kit.button("Clear", function()
			self.select(function()
				return false
			end)
		end, "ghost", { Name = "SelectNone" }),
		Kit.button("−" .. options.format(options.coarse), function()
			self.nudge(-options.coarse)
		end, "secondary", { Name = "CoarseDown" }),
		Kit.button("−" .. options.format(options.fine), function()
			self.nudge(-options.fine)
		end, "secondary", { Name = "FineDown" }),
		Kit.button("+" .. options.format(options.fine), function()
			self.nudge(options.fine)
		end, "secondary", { Name = "FineUp" }),
		Kit.button("+" .. options.format(options.coarse), function()
			self.nudge(options.coarse)
		end, "secondary", { Name = "CoarseUp" }),
	})
	tools.LayoutOrder = 2
	tools.Parent = frame
	if not enabled then
		for _, child in tools:GetChildren() do
			if child:IsA("TextButton") then
				Kit.setEnabled(child, false, "Locked")
			end
		end
	end
	self.paintAll()
	return self
end

function MapEditor._paint(
	cell: TextButton,
	key: string,
	options: Options,
	selection: { [string]: boolean },
	flagged: { [string]: boolean }
)
	local r, c = key:match("^(%d+),(%d+)$")
	local value = options.get(tonumber(r) :: number, tonumber(c) :: number)
	cell.Text = options.format(value)
	cell.BackgroundColor3 = options.color(value)
	local want = selection[key] or flagged[key]
	local existing = cell:FindFirstChildOfClass("UIStroke")
	if want and not existing then
		Kit.stroke(colors.text, 2).Parent = cell
	elseif not want and existing then
		existing:Destroy()
	end
	local stroke = cell:FindFirstChildOfClass("UIStroke")
	if stroke then
		stroke.Color = if selection[key] then colors.text else colors.danger
	end
	cell:SetAttribute("Selected", selection[key] == true)
	cell:SetAttribute("Flagged", flagged[key] == true)
end

export type MapEditor = typeof(MapEditor.new(...))

return MapEditor
