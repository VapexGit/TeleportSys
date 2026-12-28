--!strict

local MessagingService = game:GetService("MessagingService")

local AsyncUtil = require(script.Parent.AsyncUtil)
local Config = require(script.Parent.Config)

-- messages only make things faster because tickets are also checked on a timer
export type Handlers = {
	onBuildRequested: () -> (),
	onBuilderLeft: () -> (),
	onMatchReady: (matchId: string, userIds: { number }) -> (),
}

type Message = {
	kind: "buildRequested" | "builderLeft" | "matchReady",
	matchId: string?,
	userIds: { number }?,
}

local QueueMessenger = {}
QueueMessenger.__index = QueueMessenger

type Fields = {
	_topic: string,
	_connection: RBXScriptConnection?,
	_isClosed: boolean,
	_lastBuildRequestAt: number,
}

export type QueueMessenger = typeof(setmetatable({} :: Fields, QueueMessenger))

function QueueMessenger.new(queueName: string, handlers: Handlers): QueueMessenger
	local self = setmetatable({
		_topic = `TeleportSys_{queueName}`,
		_connection = nil,
		_isClosed = false,
		_lastBuildRequestAt = -math.huge,
	} :: Fields, QueueMessenger)

	task.spawn(function()
		local ok, connection = AsyncUtil.tryCall("Listening to the queue", function()
			return MessagingService:SubscribeAsync(self._topic, function(envelope)
				local message: Message = envelope.Data
				if message.kind == "buildRequested" then
					handlers.onBuildRequested()
				elseif message.kind == "builderLeft" then
					handlers.onBuilderLeft()
				elseif message.kind == "matchReady" and message.matchId and message.userIds then
					handlers.onMatchReady(message.matchId, message.userIds)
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
	end)
	return self
end

function QueueMessenger._publish(self: QueueMessenger, message: Message)
	task.spawn(function()
		-- losing a message is fine so no warning here
		pcall(MessagingService.PublishAsync, MessagingService, self._topic, message)
	end)
end

function QueueMessenger.requestBuild(self: QueueMessenger)
	if os.clock() - self._lastBuildRequestAt < Config.minSecondsBetweenBuildRequests then
		return
	end
	self._lastBuildRequestAt = os.clock()
	self:_publish({ kind = "buildRequested" })
end

function QueueMessenger.announceBuilderLeft(self: QueueMessenger)
	self:_publish({ kind = "builderLeft" })
end

function QueueMessenger.announceMatchReady(self: QueueMessenger, matchId: string, userIds: { number })
	self:_publish({ kind = "matchReady", matchId = matchId, userIds = userIds })
end

function QueueMessenger.destroy(self: QueueMessenger)
	self._isClosed = true
	if self._connection then
		self._connection:Disconnect()
	end
end

return QueueMessenger
