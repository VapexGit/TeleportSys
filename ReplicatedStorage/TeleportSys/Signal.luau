--!strict

export type Connection = {
	Disconnect: (self: Connection) -> (),
}

export type Signal<T...> = {
	Connect: (self: Signal<T...>, handler: (T...) -> ()) -> Connection,
	Fire: (self: Signal<T...>, T...) -> (),
	Clear: (self: Signal<T...>) -> (),
}

local Signal = {}

function Signal.new<T...>(): Signal<T...>
	local handlers: { [Connection]: (T...) -> () } = {}

	return {
		Connect = function(_, handler)
			local connection: Connection = {
				Disconnect = function(self)
					handlers[self] = nil
				end,
			}
			handlers[connection] = handler
			return connection
		end,

		Fire = function(_, ...)
			for _, handler in table.clone(handlers) do
				task.spawn(handler, ...)
			end
		end,

		Clear = function(_)
			table.clear(handlers)
		end,
	}
end

return Signal
