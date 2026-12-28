--!strict

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Config = require(script.Parent.Config)
local MatchBuilder = require(script.Parent.MatchBuilder)
local MatchStore = require(script.Parent.MatchStore)
local Types = require(script.Parent.Types)

local Match = {}
Match.__index = Match

type Fields = {
	matchId: string,
	queueName: string,
	_record: Types.MatchRecord,
	_isRefillOpen: boolean,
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
		_record = record,
		_isRefillOpen = false,
		_refillLoopNumber = 0,
		_lastSeenByUserId = {},
	} :: Fields, Match)

	-- stops new players being sent to a server that is closing
	game:BindToClose(function()
		if self._isRefillOpen then
			self._isRefillOpen = false
			self._refillLoopNumber += 1
			self:_syncRefill()
		end
	end)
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

function Match.setRefill(self: Match, isOpen: boolean)
	if self._isRefillOpen == isOpen then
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
			local hasLeft = (self._lastSeenByUserId[userId] or 0) >= rosterEntry.addedAt
			local neverArrived = now - rosterEntry.addedAt > Config.arrivalTimeout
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
	-- refill was switched while saving so the newer call handles it
	if self._isRefillOpen ~= isOpen then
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
