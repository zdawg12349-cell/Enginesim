--!strict
-- Client side of the request channel. Every player action is one call:
--   local ok, result = remote:request("Install", { slot = "Turbo", partId = "..." })
-- result is the server's data on success or its reason on failure. Calls
-- yield, so UI code runs them in their own thread (remote:send).
--
-- The same action cannot be sent again while it is still in flight (a
-- double-clicked "Buy" button sends one purchase), and network errors are
-- reported as a normal failure instead of throwing into UI code.

local Remote = {}
Remote.__index = Remote

export type Invoke = (action: string, payload: { [string]: any }?) -> any

type Fields = {
	invoke: Invoke,
	pending: { [string]: boolean },
	onFailure: ((action: string, reason: string) -> ())?,
}

export type Remote = typeof(setmetatable({} :: Fields, Remote))

function Remote.new(invoke: Invoke, onFailure: ((string, string) -> ())?): Remote
	local self: Fields = { invoke = invoke, pending = {}, onFailure = onFailure }
	return setmetatable(self, Remote)
end

-- Wraps the "Request" RemoteFunction.
function Remote.fromRemoteFunction(remote: RemoteFunction, onFailure: ((string, string) -> ())?): Remote
	return Remote.new(function(action, payload)
		return remote:InvokeServer(action, payload)
	end, onFailure)
end

function Remote.isPending(self: Remote, action: string): boolean
	return self.pending[action] == true
end

-- Sends a request and waits for the answer. Returns ok, data-or-reason.
function Remote.request(self: Remote, action: string, payload: { [string]: any }?): (boolean, any)
	if self.pending[action] then
		return false, "Please wait…"
	end
	self.pending[action] = true
	local called, response = pcall(self.invoke, action, payload)
	self.pending[action] = nil
	local ok, value
	if not called then
		ok, value = false, "Could not reach the server. Please try again."
	elseif type(response) ~= "table" then
		ok, value = false, "The server did not answer the request."
	elseif response.ok == true then
		ok, value = true, response.data
	else
		ok, value = false, if type(response.reason) == "string" then response.reason else "Request failed."
	end
	if not ok and self.onFailure then
		self.onFailure(action, value)
	end
	return ok, value
end

-- Fire-and-forget variant for UI handlers; callback(ok, value) runs when the
-- answer arrives.
function Remote.send(self: Remote, action: string, payload: { [string]: any }?, callback: ((boolean, any) -> ())?)
	task.spawn(function()
		local ok, value = Remote.request(self, action, payload)
		if callback then
			callback(ok, value)
		end
	end)
end

return Remote
