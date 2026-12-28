--!strict

local MessagingService = game:GetService("MessagingService")

local AsyncUtil = require(script.Parent.AsyncUtil)
local Config = require(script.Parent.Config)
local Types = require(script.Parent.Types)

-- messages only make things faster because tickets are also checked on a timer
export type Handlers = {
	onBuildRequested: () -> (),
	onBuilderLeft: () -> (),
	onMatchReady: (matchId: string, userIds: { number }) -> (),
	onStats: (stats: Types.QueueStats) -> (),
}

type Message = {
	kind: "buildRequested" | "builderLeft" | "matchReady" | "stats",
	matchId: string?,
	userIds: { number }?,
	stats: Types.QueueStats?,
}

local QueueMessenger = {}
QueueMessenger.__index = QueueMessenger

type Fields = {
	_topic: string,
	_connection: RBXScriptConnection?,
	_isClosed: boolean,
	_lastBuildRequestAt: number,
	_lastStatsAt: number,
}

export type QueueMessenger = typeof(setmetatable({} :: Fields, QueueMessenger))

function QueueMessenger.new(queueName: string, handlers: Handlers): QueueMessenger
	local self = setmetatable({
		_topic = `TeleportSys_{queueName}`,
		_connection = nil,
		_isClosed = false,
		_lastBuildRequestAt = -math.huge,
		_lastStatsAt = -math.huge,
	} :: Fields, QueueMessenger)

	task.spawn(function()
		while not self._isClosed and not self._connection do
			self:_subscribe(handlers)
			if not self._connection then
				task.wait(Config.subscribeRetryDelay)
			end
		end
	end)
	return self
end

function QueueMessenger._subscribe(self: QueueMessenger, handlers: Handlers)
	local ok, connection = AsyncUtil.tryCall("Listening to the queue", function()
		return MessagingService:SubscribeAsync(self._topic, function(envelope)
			local message: Message = envelope.Data
			if message.kind == "buildRequested" then
				handlers.onBuildRequested()
			elseif message.kind == "builderLeft" then
				handlers.onBuilderLeft()
			elseif message.kind == "matchReady" and message.matchId and message.userIds then
				handlers.onMatchReady(message.matchId, message.userIds)
			elseif message.kind == "stats" and message.stats then
				handlers.onStats(message.stats)
			end
		end)
	end)
	if not ok then
		return
	elseif self._isClosed then
		connection:Disconnect()
	else
		self._connection = connection
	end
end

function QueueMessenger._publish(self: QueueMessenger, message: Message): boolean
	-- losing a message is fine so no warning here
	return (pcall(MessagingService.PublishAsync, MessagingService, self._topic, message))
end

function QueueMessenger.requestBuild(self: QueueMessenger)
	if os.clock() - self._lastBuildRequestAt < Config.minSecondsBetweenBuildRequests then
		return
	end
	self._lastBuildRequestAt = os.clock()
	task.spawn(self._publish, self, { kind = "buildRequested" } :: Message)
end

function QueueMessenger.announceBuilderLeft(self: QueueMessenger)
	task.spawn(self._publish, self, { kind = "builderLeft" } :: Message)
end

function QueueMessenger.announceMatchReady(self: QueueMessenger, matchId: string, userIds: { number })
	task.spawn(function()
		local message: Message = { kind = "matchReady", matchId = matchId, userIds = userIds }
		if not self:_publish(message) then
			task.wait(Config.messageRetryDelay)
			self:_publish(message)
		end
	end)
end

function QueueMessenger.shareStats(self: QueueMessenger, stats: Types.QueueStats)
	if os.clock() - self._lastStatsAt < Config.minSecondsBetweenStats then
		return
	end
	self._lastStatsAt = os.clock()
	task.spawn(self._publish, self, { kind = "stats", stats = stats } :: Message)
end

function QueueMessenger.destroy(self: QueueMessenger)
	self._isClosed = true
	if self._connection then
		self._connection:Disconnect()
	end
end

return QueueMessenger
