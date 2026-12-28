--!strict

local Config = require(script.Parent.Config)

local lastWarningAtByAction: { [string]: number } = {}

local AsyncUtil = {}

-- the same warning only shows once in a while so an outage does not spam
function AsyncUtil.tryCall(actionName: string, callback: () -> any): (boolean, any)
	local ok, result = pcall(callback)
	if not ok then
		local lastWarningAt = lastWarningAtByAction[actionName] or -math.huge
		if os.clock() - lastWarningAt >= Config.minSecondsBetweenSameWarning then
			lastWarningAtByAction[actionName] = os.clock()
			warn(`[TeleportSys] {actionName} failed: {result}`)
		end
	end
	return ok, result
end

-- runs the callback on every item at once and waits for all of them
function AsyncUtil.forEachAtOnce<T>(items: { T }, callback: (item: T) -> ())
	local unfinishedCount = #items
	local waitingThread: thread? = nil
	for _, item in items do
		task.spawn(function()
			AsyncUtil.tryCall("Background task", function()
				callback(item)
				return nil
			end)
			unfinishedCount -= 1
			if unfinishedCount == 0 and waitingThread then
				task.spawn(waitingThread)
			end
		end)
	end
	if unfinishedCount > 0 then
		waitingThread = coroutine.running()
		coroutine.yield()
	end
end

function AsyncUtil.runAtOnce(callbacks: { () -> () })
	AsyncUtil.forEachAtOnce(callbacks, function(callback)
		callback()
	end)
end

return AsyncUtil
