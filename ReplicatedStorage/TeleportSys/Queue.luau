--!strict

local Players = game:GetService("Players")

local AsyncUtil = require(script.Parent.AsyncUtil)
local Config = require(script.Parent.Config)
local MatchStore = require(script.Parent.MatchStore)
local Matchmaker = require(script.Parent.Matchmaker)
local Party = require(script.Parent.Party)
local QueueMessenger = require(script.Parent.QueueMessenger)
local Signal = require(script.Parent.Signal)
local Teleporter = require(script.Parent.Teleporter)
local TicketStore = require(script.Parent.TicketStore)
local Types = require(script.Parent.Types)

local MAX_NAME_LENGTH = 50

local Queue = {}
Queue.__index = Queue

type QueueEntry = {
	queueName: string,
	state: "joining" | "waiting" | "matched" | "left",
	ticket: Types.Ticket,
	players: { Player },
	claimSeenAt: number?,
	partyConnection: Signal.Connection?,
}

type Fields = {
	name: string,
	matched: Signal.Signal<{ Player }, string>,
	statusChanged: Signal.Signal<Player, Types.QueueStatus>,
	_matchmaking: Types.MatchmakingSettings,
	_stats: Types.QueueStats,
	_getRating: ((player: Player) -> number)?,
	_ticketStore: TicketStore.TicketStore,
	_messenger: QueueMessenger.QueueMessenger?,
	_waitingEntries: { [QueueEntry]: boolean },
	_isRunning: boolean,
	_isCleanedUp: boolean,
	_isBuilder: boolean,
	_isBuildRequested: boolean,
	_isSaveRequested: boolean,
	_hasNewTicket: boolean,
	_lastBuildAt: number,
	_earliestNextBuildAt: number,
	_nextRefreshAt: number,
	_earliestNextSaveAt: number,
}

export type Queue = typeof(setmetatable({} :: Fields, Queue))

local queueByName: { [string]: Queue } = {}
-- shared by every queue so nobody can wait in two at once
local entryByUserId: { [number]: QueueEntry } = {}
local lastTicketNumber = 0

local function newTicketId(): string
	lastTicketNumber += 1
	return tostring(lastTicketNumber)
end

local function readRules(settings: Types.QueueSettings): Types.MatchRules
	local teamCount = settings.teams or 1
	local minPlayers, maxPlayers = settings.minPlayers, settings.maxPlayers
	assert(teamCount >= 1 and teamCount % 1 == 0, "teams must be a whole number above 0")
	assert(maxPlayers <= Config.maxPlayersPerTeleport, `maxPlayers can be {Config.maxPlayersPerTeleport} at most`)
	assert(maxPlayers % teamCount == 0, "maxPlayers must split evenly into teams")
	assert(minPlayers >= 1 and minPlayers <= maxPlayers, "minPlayers must be between 1 and maxPlayers")
	return {
		teamCount = teamCount,
		teamSize = maxPlayers // teamCount,
		minPlayers = minPlayers,
		waitTime = settings.waitTime or Config.defaultWaitTime,
		ratingRange = settings.ratingRange or Config.defaultRatingRange,
		ratingGrowth = settings.ratingGrowth or Config.defaultRatingGrowth,
	}
end

local function forgetPlayer(entry: QueueEntry, player: Player)
	if entryByUserId[player.UserId] ~= entry then
		return
	end
	entryByUserId[player.UserId] = nil
	local queue = queueByName[entry.queueName]
	if queue then
		queue.statusChanged:Fire(player, "idle")
	end
end

function Queue.new(name: string, settings: Types.QueueSettings): Queue
	assert(#name > 0 and #name <= MAX_NAME_LENGTH, `queue name must be 1 to {MAX_NAME_LENGTH} letters`)
	assert(not queueByName[name], `queue "{name}" already exists`)

	local self = setmetatable({
		name = name,
		matched = Signal.new() :: Signal.Signal<{ Player }, string>,
		statusChanged = Signal.new() :: Signal.Signal<Player, Types.QueueStatus>,
		_matchmaking = {
			queueName = name,
			placeId = settings.placeId,
			rules = readRules(settings),
			rejoinTime = settings.rejoinTime or 0,
			getMatchData = settings.getMatchData,
		},
		_stats = { playersWaiting = 0 },
		_getRating = settings.getRating,
		_ticketStore = TicketStore.new(name),
		_messenger = nil,
		_waitingEntries = {},
		_isRunning = true,
		_isCleanedUp = false,
		_isBuilder = false,
		_isBuildRequested = false,
		_isSaveRequested = false,
		_hasNewTicket = false,
		_lastBuildAt = 0,
		_earliestNextBuildAt = 0,
		_nextRefreshAt = os.clock() + Config.ticketRefreshInterval,
		_earliestNextSaveAt = 0,
	} :: Fields, Queue)
	queueByName[name] = self

	self._messenger = QueueMessenger.new(name, {
		onBuildRequested = function()
			self._isBuildRequested = self._isBuildRequested or self._isBuilder
		end,
		onBuilderLeft = function()
			Matchmaker.forgetBuilderLock(name)
			self._isBuildRequested = true
		end,
		onMatchReady = function(matchId, userIds)
			self:_startMatch(matchId, userIds)
		end,
		onStats = function(stats)
			self._stats = stats
		end,
	})
	self:_startLoops()
	return self
end

function Queue._getAverageRating(self: Queue, players: { Player }): (boolean, number)
	local getRating = self._getRating
	if not getRating then
		return true, 0
	end
	return AsyncUtil.tryCall("getRating", function()
		local ratingSum = 0
		for _, player in players do
			ratingSum += getRating(player)
		end
		-- a broken rating would mess up the sorting on every server
		assert(math.abs(ratingSum) < math.huge, "rating must be a normal number")
		return ratingSum / #players
	end)
end

function Queue.join(self: Queue, playerOrParty: Player | Party.Party): (boolean, string?)
	local party = if typeof(playerOrParty) == "Instance" then nil else playerOrParty :: Party.Party
	local players: { Player } = if party then party:getPlayers() else { playerOrParty :: Player }
	if not self._isRunning then
		return false, "queue is closed"
	elseif #players == 0 then
		return false, "party is disbanded"
	elseif #players > self._matchmaking.rules.teamSize then
		return false, "party is bigger than a team"
	end

	local userIds: { number } = {}
	for _, player in players do
		if not player.Parent then
			return false, "player left"
		elseif entryByUserId[player.UserId] then
			return false, `{player.Name} is already in a queue`
		end
		table.insert(userIds, player.UserId)
	end

	local ticket: Types.Ticket = {
		ticketId = newTicketId(),
		userIds = userIds,
		rating = 0,
		joinedAt = os.time(),
	}
	local entry: QueueEntry = {
		queueName = self.name,
		state = "joining",
		players = players,
		ticket = ticket,
	}
	for _, userId in userIds do
		entryByUserId[userId] = entry
	end
	if party then
		entry.partyConnection = party.changed:Connect(function()
			self:_dropEntry(entry)
		end)
	end

	local hasRating, averageRating = self:_getAverageRating(players)
	-- the party callback can change the state while getRating yields
	if (entry.state :: string) == "left" then
		return false, "left before joining finished"
	elseif not hasRating then
		self:_dropEntry(entry)
		return false, "getRating failed"
	end

	ticket.rating = averageRating
	entry.state = "waiting"
	self._waitingEntries[entry] = true
	self._hasNewTicket = true
	self._isSaveRequested = true
	for _, player in players do
		self.statusChanged:Fire(player, "waiting")
	end
	return true, nil
end

function Queue.leave(self: Queue, playerOrParty: Player | Party.Party): boolean
	local player = if typeof(playerOrParty) == "Instance"
		then playerOrParty :: Player
		else (playerOrParty :: Party.Party):getPlayers()[1]
	local entry = if player then entryByUserId[player.UserId] else nil
	if not entry or entry.queueName ~= self.name or entry.state == "matched" then
		return false
	end
	self:_dropEntry(entry)
	return true
end

function Queue.getStatus(self: Queue, player: Player): Types.QueueStatus
	local entry = entryByUserId[player.UserId]
	if not entry or entry.queueName ~= self.name then
		return "idle"
	end
	return if entry.state == "matched" then "matched" else "waiting"
end

function Queue.getWaitTime(self: Queue, player: Player): number?
	local entry = entryByUserId[player.UserId]
	if not entry or entry.queueName ~= self.name then
		return nil
	end
	return math.max(os.time() - entry.ticket.joinedAt, 0)
end

function Queue.getStats(self: Queue): Types.QueueStats
	return table.clone(self._stats)
end

function Queue.destroy(self: Queue)
	self._isRunning = false
	for entry in table.clone(self._waitingEntries) do
		self:_dropEntry(entry)
	end
	queueByName[self.name] = nil
	self.matched:Clear()
	self.statusChanged:Clear()
end

function Queue._dropEntry(self: Queue, entry: QueueEntry)
	if entry.state == "matched" or entry.state == "left" then
		return
	end
	entry.state = "left"
	self._waitingEntries[entry] = nil
	self._isSaveRequested = true
	if entry.partyConnection then
		entry.partyConnection:Disconnect()
	end
	for _, player in entry.players do
		forgetPlayer(entry, player)
	end
end

-- saving has its own loop so a slow build never lets tickets expire
function Queue._startLoops(self: Queue)
	local runningLoopCount = 0
	local function startLoop(update: (self: Queue) -> ())
		runningLoopCount += 1
		task.spawn(function()
			while self._isRunning do
				task.wait(Config.loopInterval)
				AsyncUtil.tryCall(`Updating queue "{self.name}"`, function()
					update(self)
					return nil
				end)
			end
			runningLoopCount -= 1
			if runningLoopCount == 0 then
				self:_cleanUp()
			end
		end)
	end
	startLoop(self._updateTickets)
	startLoop(self._updateMatches)
end

function Queue._cleanUp(self: Queue)
	if self._messenger then
		self._messenger:destroy()
	end
	-- a new queue with the same name owns the saved tickets now
	if not queueByName[self.name] then
		AsyncUtil.runAtOnce({
			function()
				self._ticketStore:saveThisServer({})
			end,
			function()
				if self._isBuilder then
					Matchmaker.releaseBuilderLock(self.name)
				end
			end,
		})
	end
	self._isCleanedUp = true
end

function Queue._updateTickets(self: Queue)
	local now = os.clock()
	local isRefreshDue = now >= self._nextRefreshAt
	if isRefreshDue then
		self._nextRefreshAt = now + Config.ticketRefreshInterval
	end
	local isSaveDue = self._isSaveRequested and now >= self._earliestNextSaveAt
	local hasWaitingEntries = next(self._waitingEntries) ~= nil
	if not isSaveDue and not (isRefreshDue and hasWaitingEntries) then
		return
	end

	AsyncUtil.runAtOnce({
		function()
			self:_saveTickets(isRefreshDue)
		end,
		function()
			if self._hasNewTicket then
				Matchmaker.takeBuilderLock(self.name)
			end
		end,
	})
end

function Queue._updateMatches(self: Queue)
	local now = os.clock()
	local isBuildOverdue = self._isBuilder and now - self._lastBuildAt >= Config.maxSecondsBetweenBuilds
	if (self._isBuildRequested or isBuildOverdue) and now >= self._earliestNextBuildAt then
		self:_buildMatches()
	end
end

function Queue._buildMatches(self: Queue)
	local messenger = self._messenger :: QueueMessenger.QueueMessenger
	self._isBuildRequested = false

	if next(self._waitingEntries) == nil then
		if self._isBuilder then
			self._isBuilder = false
			Matchmaker.releaseBuilderLock(self.name)
			messenger:announceBuilderLeft()
			self._stats = { playersWaiting = 0, averageWaitTime = self._stats.averageWaitTime }
			messenger:shareStats(self._stats)
		end
		return
	end

	local hasNewTicket = self._hasNewTicket
	self._hasNewTicket = false
	self._isBuilder = Matchmaker.takeBuilderLock(self.name)
	if not self._isBuilder then
		if hasNewTicket then
			messenger:requestBuild()
		end
		return
	end

	local averageWaitTime = self._stats.averageWaitTime
	local result = Matchmaker.buildMatches(self._matchmaking, self._ticketStore, function(matchId, userIds, waitTime)
		messenger:announceMatchReady(matchId, userIds)
		self:_startMatch(matchId, userIds)
		-- newer matches count more so the average follows the player count
		averageWaitTime = if averageWaitTime then averageWaitTime * 0.8 + waitTime * 0.2 else waitTime
	end)
	self._stats = { playersWaiting = result.playersStillWaiting, averageWaitTime = averageWaitTime }
	messenger:shareStats(self._stats)

	self._lastBuildAt = os.clock()
	local readCooldown = result.ticketListCount / Config.ticketListsReadPerSecond
	local cooldown = math.max(Config.minSecondsBetweenBuilds, readCooldown)
	self._earliestNextBuildAt = self._lastBuildAt + cooldown
end

function Queue._saveTickets(self: Queue, checkForLostMatches: boolean)
	self._isSaveRequested = false
	self._earliestNextSaveAt = os.clock() + Config.minSecondsBetweenSaves
	local entryByTicketId: { [string]: QueueEntry } = {}
	local tickets: { Types.Ticket } = {}
	for entry in self._waitingEntries do
		entryByTicketId[entry.ticket.ticketId] = entry
		table.insert(tickets, entry.ticket)
	end
	table.sort(tickets, function(ticketA, ticketB)
		return ticketA.joinedAt < ticketB.joinedAt
	end)

	local savedTickets = self._ticketStore:saveThisServer(tickets)
	if not savedTickets then
		self._isSaveRequested = true
		self._earliestNextSaveAt = os.clock() + Config.saveRetryDelay
		return
	end
	self._isBuildRequested = true
	if not checkForLostMatches then
		return
	end

	local entriesByMatchId: { [string]: { QueueEntry } } = {}
	for _, savedTicket in savedTickets do
		local entry = entryByTicketId[savedTicket.ticketId]
		local matchId = savedTicket.claimedByMatchId
		if matchId then
			entriesByMatchId[matchId] = entriesByMatchId[matchId] or {}
			table.insert(entriesByMatchId[matchId], entry)
		else
			entry.claimSeenAt = nil
		end
	end
	for matchId, entries in entriesByMatchId do
		self:_checkLostMatch(matchId, entries)
	end
end

-- for matches whose message got lost or whose builder crashed
function Queue._checkLostMatch(self: Queue, matchId: string, entries: { QueueEntry })
	local ok, record = MatchStore.getRecord(matchId)
	if not ok then
		return
	end

	for _, entry in entries do
		local userIds = entry.ticket.userIds
		local claimSeenAt = entry.claimSeenAt or os.clock()
		entry.claimSeenAt = claimSeenAt
		if record and record.roster[tostring(userIds[1])] then
			self:_startMatch(matchId, userIds)
		elseif os.clock() - claimSeenAt >= Config.ticketClaimTimeout then
			-- a new id drops the old claim on the next save
			entry.ticket.ticketId = newTicketId()
			entry.claimSeenAt = nil
			self._isSaveRequested = true
		end
	end
end

-- sends everyone from this server in one teleport
function Queue._startMatch(self: Queue, matchId: string, userIds: { number })
	local players: { Player } = {}
	for _, userId in userIds do
		local entry = entryByUserId[userId]
		if not entry or entry.queueName ~= self.name or entry.state ~= "waiting" then
			continue
		end
		entry.state = "matched"
		self._waitingEntries[entry] = nil
		if entry.partyConnection then
			entry.partyConnection:Disconnect()
		end
		for _, player in entry.players do
			table.insert(players, player)
		end
	end
	if #players == 0 then
		return
	end
	self._isSaveRequested = true

	task.spawn(function()
		local ok, failureReason = Teleporter.teleport(players, self._matchmaking.placeId, Teleporter.getMatchSettings(matchId))
		if ok then
			return
		end
		warn(`[TeleportSys] match teleport failed: {failureReason}`)
		for _, player in players do
			local entry = entryByUserId[player.UserId]
			if entry and entry.state == "matched" then
				forgetPlayer(entry, player)
			end
		end
	end)

	self.matched:Fire(players, matchId)
	for _, player in players do
		self.statusChanged:Fire(player, "matched")
	end
end

Teleporter.failed:Connect(function(player)
	local entry = entryByUserId[player.UserId]
	if entry and entry.state == "matched" then
		forgetPlayer(entry, player)
	end
end)

Players.PlayerRemoving:Connect(function(player)
	local entry = entryByUserId[player.UserId]
	local queue = if entry then queueByName[entry.queueName] else nil
	if queue then
		queue:_dropEntry(entry)
	end
	entryByUserId[player.UserId] = nil
end)

-- without this other servers could match players who are already gone
game:BindToClose(function()
	local closingQueues: { Queue } = {}
	for _, queue in table.clone(queueByName) do
		table.insert(closingQueues, queue)
		queue:destroy()
	end
	local deadline = os.clock() + Config.shutdownCleanupTime
	for _, queue in closingQueues do
		while not queue._isCleanedUp and os.clock() < deadline do
			task.wait()
		end
	end
end)

return Queue
