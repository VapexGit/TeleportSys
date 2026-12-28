--!strict

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local AsyncUtil = require(script.Parent.AsyncUtil)
local Config = require(script.Parent.Config)
local MatchBuilder = require(script.Parent.MatchBuilder)
local MatchStore = require(script.Parent.MatchStore)
local Types = require(script.Parent.Types)

local Match = {}
Match.__index = Match

type Fields = {
	matchId: string,
	queueName: string,
	matchData: any?,
	_record: Types.MatchRecord,
	_isRefillOpen: boolean,
	_isClosed: boolean,
	-- goes up on every setRefill call so old loops stop
	_refillLoopNumber: number,
	_lastSeenByUserId: { [string]: number },
}

export type Match = typeof(setmetatable({} :: Fields, Match))

-- a server only ever hosts one match
local currentMatch: Match? = nil

local function findMatchId(player: Player): string?
	if RunService:IsStudio() then
		-- studio leaves PrivateServerId empty so use teleport data there
		local teleportData: any = player:GetJoinData().TeleportData
		return if type(teleportData) == "table" then teleportData.teleportSysMatchId else nil
	end
	local isReservedServer = game.PrivateServerId ~= "" and game.PrivateServerOwnerId == 0
	return if isReservedServer then game.PrivateServerId else nil
end

local function readRecord(matchId: string): Types.MatchRecord?
	for _ = 1, Config.matchReadAttempts do
		local ok, record = MatchStore.getRecord(matchId)
		if ok then
			return record
		end
		task.wait(1)
	end
	return nil
end

local function newMatch(record: Types.MatchRecord): Match
	local self = setmetatable({
		matchId = record.matchId,
		queueName = record.queueName,
		matchData = record.matchData,
		_record = record,
		_isRefillOpen = false,
		_isClosed = false,
		_refillLoopNumber = 0,
		_lastSeenByUserId = {},
	} :: Fields, Match)

	game:BindToClose(function()
		self:_onServerClosing()
	end)
	if record.rejoinTime > 0 then
		self:_startRejoinSupport()
	end
	return self
end

function Match.get(player: Player): Match?
	if currentMatch and currentMatch:getTeam(player) then
		return currentMatch
	end
	local matchId = Match._findMatchId(player)
	local record = if matchId then readRecord(matchId) else nil
	if not record then
		return nil
	end

	local match = currentMatch
	if match then
		match._record = record
	else
		match = newMatch(record)
		currentMatch = match
	end
	return if match and match:getTeam(player) then match else nil
end

function Match.getTeam(self: Match, player: Player): number?
	local rosterEntry = self._record.roster[tostring(player.UserId)]
	return if rosterEntry then rosterEntry.team else nil
end

function Match.getRoster(self: Match): { [number]: number }
	local teamByUserId = {}
	for userId, rosterEntry in self._record.roster do
		teamByUserId[tonumber(userId) :: number] = rosterEntry.team
	end
	return teamByUserId
end

-- waits for everyone on the roster and returns the user ids still missing
function Match.waitForPlayers(self: Match, seconds: number?): (boolean, { number })
	local deadline = os.clock() + (seconds or Config.defaultWaitForPlayersTime)
	while true do
		local missingUserIds: { number } = {}
		for userId in self:getRoster() do
			if not Players:GetPlayerByUserId(userId) then
				table.insert(missingUserIds, userId)
			end
		end
		if #missingUserIds == 0 or os.clock() >= deadline then
			return #missingUserIds == 0, missingUserIds
		end
		task.wait(0.25)
	end
end

-- call this when the match is over so nobody new or old is sent here
function Match.close(self: Match)
	if self._isClosed then
		return
	end
	self._isClosed = true
	self._isRefillOpen = false
	self._refillLoopNumber += 1
	task.spawn(self._removeFromStore, self)
end

function Match._removeFromStore(self: Match)
	AsyncUtil.runAtOnce({
		function()
			MatchStore.removeRecord(self.matchId)
		end,
		function()
			if self.queueName ~= "" then
				MatchStore.removeOpenMatch(self.queueName, self.matchId)
			end
		end,
	})
end

function Match._onServerClosing(self: Match)
	if self._isClosed then
		return
	end
	-- early on the other players may still be on their way here
	local isTooNew = os.time() - self._record.createdAt < Config.arrivalTimeout
	if not isTooNew then
		self._isClosed = true
		self._refillLoopNumber += 1
		self:_removeFromStore()
	elseif self._isRefillOpen then
		self._isRefillOpen = false
		self._refillLoopNumber += 1
		self:_syncRefill()
	end
end

function Match._startRejoinSupport(self: Match)
	Players.PlayerRemoving:Connect(function(player)
		self:_saveRejoinTicket(player)
	end)
	task.spawn(function()
		while true do
			task.wait(Config.matchKeepAliveInterval)
			if self._isClosed then
				return
			elseif not self._isRefillOpen then
				self:_syncRefill()
			end
		end
	end)
end

function Match._saveRejoinTicket(self: Match, player: Player)
	if self._isClosed or not self:getTeam(player) then
		return
	end
	MatchStore.saveRejoinTicket(player.UserId, {
		matchId = self.matchId,
		placeId = self._record.placeId,
	}, self._record.rejoinTime)
end

function Match.setRefill(self: Match, isOpen: boolean)
	assert(self.queueName ~= "", "only matches from a queue can be refilled")
	if self._isClosed or self._isRefillOpen == isOpen then
		return
	end
	self._isRefillOpen = isOpen
	self._refillLoopNumber += 1
	local loopNumber = self._refillLoopNumber

	task.spawn(function()
		self:_syncRefill()
		while isOpen and self._refillLoopNumber == loopNumber do
			task.wait(Config.refillInterval)
			if self._refillLoopNumber == loopNumber then
				self:_syncRefill()
			end
		end
	end)
end

-- frees the slots of players who left and shares what is open
function Match._syncRefill(self: Match)
	local isOpen = self._isRefillOpen
	local now = os.time()
	local isPresent: { [string]: boolean } = {}
	for _, player in Players:GetPlayers() do
		local userId = tostring(player.UserId)
		isPresent[userId] = true
		self._lastSeenByUserId[userId] = now
	end

	local savedRecord = MatchStore.updateRecord(self.matchId, function(currentRecord)
		local record = currentRecord or self._record
		record.isRefillOpen = isOpen
		if not isOpen then
			return record
		end
		for userId, rosterEntry in table.clone(record.roster) do
			local lastSeen = self._lastSeenByUserId[userId] or 0
			local hasArrived = lastSeen >= rosterEntry.addedAt
			local hasLeft = hasArrived and now - lastSeen >= record.rejoinTime
			local neverArrived = not hasArrived and now - rosterEntry.addedAt > Config.arrivalTimeout
			if not isPresent[userId] and (hasLeft or neverArrived) then
				record.roster[userId] = nil
			end
		end
		return record
	end)
	if not savedRecord then
		return
	end
	self._record = savedRecord
	if self._isClosed then
		self:_removeFromStore()
		return
	end
	-- refill was switched while saving so the newer call handles it
	if self._isRefillOpen ~= isOpen or self.queueName == "" then
		return
	end

	local freeSlotsByTeam = MatchBuilder.getFreeSlots(savedRecord)
	if isOpen and math.max(table.unpack(freeSlotsByTeam)) > 0 then
		MatchStore.saveOpenMatch(self.queueName, {
			matchId = self.matchId,
			averageRating = savedRecord.averageRating,
			freeSlotsByTeam = freeSlotsByTeam,
		})
	else
		MatchStore.removeOpenMatch(self.queueName, self.matchId)
	end
end

-- swapped out by the tests
Match._findMatchId = findMatchId

return Match
