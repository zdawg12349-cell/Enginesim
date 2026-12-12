--!strict
-- Request context passed to the pure Economy/BuildOps functions.

local Context = {}

export type Context = {
	profile: { [string]: any },
	now: number,
	notes: { { kind: string, text: string } },
	dirty: { [string]: any },
}

function Context.new(profile: { [string]: any }, now: number): Context
	return { profile = profile, now = now, notes = {}, dirty = {} }
end

return Context
