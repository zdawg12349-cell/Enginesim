--!strict
-- Tracks resources (instances, connections, callbacks) and releases them together.

local Trove = {}
Trove.__index = Trove

export type Trove = typeof(setmetatable({} :: { _items: { any } }, Trove))

function Trove.new(): Trove
	return setmetatable({ _items = {} }, Trove)
end

function Trove.Add<T>(self: Trove, item: T): T
	table.insert(self._items, item)
	return item
end

function Trove.Connect(self: Trove, signal: any, handler: (...any) -> ()): any
	local connection = signal:Connect(handler)
	table.insert(self._items, connection)
	return connection
end

local function cleanupItem(item: any)
	local kind = typeof(item)
	if kind == "function" then
		item()
	elseif kind == "Instance" then
		item:Destroy()
	elseif kind == "RBXScriptConnection" then
		item:Disconnect()
	elseif kind == "thread" then
		pcall(task.cancel, item)
	elseif kind == "table" then
		if type(item.Destroy) == "function" then
			item:Destroy()
		elseif type(item.Disconnect) == "function" then
			item:Disconnect()
		end
	end
end

function Trove.Clean(self: Trove)
	local items = self._items
	self._items = {}
	for index = #items, 1, -1 do
		cleanupItem(items[index])
	end
end

function Trove.Destroy(self: Trove)
	self:Clean()
end

return Trove
