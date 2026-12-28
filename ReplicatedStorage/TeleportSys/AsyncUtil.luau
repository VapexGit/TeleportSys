--!strict

local AsyncUtil = {}

function AsyncUtil.tryCall(actionName: string, callback: () -> any): (boolean, any)
	local ok, result = pcall(callback)
	if not ok then
		warn(`[TeleportSys] {actionName} failed: {result}`)
	end
	return ok, result
end

-- runs the callback on every item at once and waits for all of them
function AsyncUtil.forEachAtOnce<T>(items: { T }, callback: (item: T) -> ())
	local unfinishedCount = #items
	for _, item in items do
		task.spawn(function()
			AsyncUtil.tryCall("Background task", function()
				callback(item)
				return nil
			end)
			unfinishedCount -= 1
		end)
	end
	while unfinishedCount > 0 do
		task.wait()
	end
end

function AsyncUtil.runAtOnce(callbacks: { () -> () })
	AsyncUtil.forEachAtOnce(callbacks, function(callback)
		callback()
	end)
end

return AsyncUtil
