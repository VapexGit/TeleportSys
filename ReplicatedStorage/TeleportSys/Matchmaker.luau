--!strict

local HttpService = game:GetService("HttpService")
local MemoryStoreService = game:GetService("MemoryStoreService")

local AsyncUtil = require(script.Parent.AsyncUtil)
local Config = require(script.Parent.Config)
local MatchBuilder = require(script.Parent.MatchBuilder)
local MatchStore = require(script.Parent.MatchStore)
local TicketStore = require(script.Parent.TicketStore)
local Types = require(script.Parent.Types)

type OnMatchReady = (matchId: string, userIds: { number }, waitTime: number) -> ()

export type BuildResult = {
	ticketListCount: number,
	playersStillWaiting: number,
}

-- players picked for a match who still have to be claimed
type Proposal = {
	matchId: string,
	tickets: { Types.Ticket },
	save: () -> boolean,
}

type MatchIdByTicketId = { [string]: string }

local builderLockMap = MemoryStoreService:GetHashMap("TeleportSys_BuilderLocks")

type BuilderLock = { serverId: string, expiresAt: number }

-- remembered so most calls do not need a request
local knownLockByQueue: { [string]: BuilderLock } = {}

local Matchmaker = {}

-- one server builds matches for the whole queue
function Matchmaker.takeBuilderLock(queueName: string): boolean
	local knownLock = knownLockByQueue[queueName]
	if knownLock then
		local secondsLeft = knownLock.expiresAt - os.time()
		local isOurs = knownLock.serverId == TicketStore.thisServerId
		if secondsLeft > (if isOurs then Config.builderLockLifetime / 2 else 0) then
			return isOurs
		end
	end

	local newLock: BuilderLock? = nil
	local ok = AsyncUtil.tryCall("Taking the builder lock", function()
		builderLockMap:UpdateAsync(queueName, function(currentLock: BuilderLock?): any
			local now = os.time()
			if currentLock and currentLock.serverId ~= TicketStore.thisServerId and currentLock.expiresAt > now then
				newLock = currentLock
				return nil
			end
			newLock = { serverId = TicketStore.thisServerId, expiresAt = now + Config.builderLockLifetime }
			return newLock
		end, Config.builderLockLifetime)
		return nil
	end)
	if not ok or not newLock then
		return false
	end
	knownLockByQueue[queueName] = newLock
	return newLock.serverId == TicketStore.thisServerId
end

function Matchmaker.forgetBuilderLock(queueName: string)
	knownLockByQueue[queueName] = nil
end

function Matchmaker.releaseBuilderLock(queueName: string)
	Matchmaker.forgetBuilderLock(queueName)
	AsyncUtil.tryCall("Releasing the builder lock", function()
		builderLockMap:UpdateAsync(queueName, function(currentLock: BuilderLock?): any
			if currentLock == nil or currentLock.serverId ~= TicketStore.thisServerId then
				return nil
			end
			return { serverId = "", expiresAt = 0 }
		end, Config.builderLockLifetime)
		return nil
	end)
end

local function proposeMatch(settings: Types.MatchmakingSettings, plan: MatchBuilder.MatchPlan): Proposal
	local now = os.time()
	local roster: { [string]: Types.RosterEntry } = {}
	local userIds: { number } = {}
	local ratingSum = 0
	for _, ticket in plan.tickets do
		ratingSum += ticket.rating * #ticket.userIds
		for _, userId in ticket.userIds do
			roster[tostring(userId)] = { team = plan.teamByTicket[ticket], addedAt = now }
			table.insert(userIds, userId)
		end
	end

	local matchData: any = nil
	local getMatchData = settings.getMatchData
	if getMatchData then
		local ok, result = AsyncUtil.tryCall("getMatchData", function()
			return getMatchData(userIds)
		end)
		matchData = if ok then result else nil
	end

	local record: Types.MatchRecord = {
		matchId = HttpService:GenerateGUID(false),
		queueName = settings.queueName,
		placeId = settings.placeId,
		createdAt = now,
		rejoinTime = settings.rejoinTime,
		matchData = matchData,
		teamCount = settings.rules.teamCount,
		teamSize = settings.rules.teamSize,
		averageRating = ratingSum / plan.playerCount,
		isRefillOpen = false,
		roster = roster,
	}
	return {
		matchId = record.matchId,
		tickets = plan.tickets,
		save = function()
			return MatchStore.saveRecord(record)
		end,
	}
end

local function proposeRefill(refillPlan: MatchBuilder.RefillPlan): Proposal
	local userIds = refillPlan.ticket.userIds
	return {
		matchId = refillPlan.matchId,
		tickets = { refillPlan.ticket },
		save = function()
			local savedRecord = MatchStore.updateRecord(refillPlan.matchId, function(currentRecord)
				if currentRecord == nil or not currentRecord.isRefillOpen then
					return nil
				end
				local freeSlotsByTeam = MatchBuilder.getFreeSlots(currentRecord)
				local teamNumber = MatchBuilder.findTeamWithRoom(freeSlotsByTeam, #userIds)
				if not teamNumber then
					return nil
				end
				for _, userId in userIds do
					currentRecord.roster[tostring(userId)] = { team = teamNumber, addedAt = os.time() }
				end
				return currentRecord
			end)
			return savedRecord ~= nil
		end,
	}
end

-- one request per server no matter how many of its players were picked
local function groupByServer(proposals: { Proposal }): ({ string }, { [string]: MatchIdByTicketId })
	local serverIds: { string } = {}
	local ticketsByServer: { [string]: MatchIdByTicketId } = {}
	for _, proposal in proposals do
		for _, ticket in proposal.tickets do
			local serverId = ticket.serverId :: string
			if not ticketsByServer[serverId] then
				ticketsByServer[serverId] = {}
				table.insert(serverIds, serverId)
			end
			ticketsByServer[serverId][ticket.ticketId] = proposal.matchId
		end
	end
	return serverIds, ticketsByServer
end

local function startProposals(
	ticketStore: TicketStore.TicketStore,
	proposals: { Proposal },
	onMatchReady: OnMatchReady
): number
	local startedAt = os.clock()
	local claimedByServer: { [string]: { [string]: boolean } } = {}
	local serverIds, ticketsByServer = groupByServer(proposals)
	AsyncUtil.forEachAtOnce(serverIds, function(serverId)
		claimedByServer[serverId] = ticketStore:claim(serverId, ticketsByServer[serverId])
	end)
	-- too slow means other servers may be about to take their tickets back
	local isInTime = os.clock() - startedAt < Config.ticketClaimTimeout / 2

	local startedPlayerCount = 0
	local failedProposals: { Proposal } = {}
	AsyncUtil.forEachAtOnce(proposals, function(proposal)
		local canStart = isInTime
		local userIds: { number } = {}
		local oldestJoinedAt = math.huge
		for _, ticket in proposal.tickets do
			oldestJoinedAt = math.min(oldestJoinedAt, ticket.joinedAt)
			local claimedTickets = claimedByServer[ticket.serverId :: string]
			canStart = canStart and claimedTickets ~= nil and claimedTickets[ticket.ticketId] == true
			table.move(ticket.userIds, 1, #ticket.userIds, #userIds + 1, userIds)
		end
		if canStart and proposal.save() then
			startedPlayerCount += #userIds
			onMatchReady(proposal.matchId, userIds, math.max(os.time() - oldestJoinedAt, 0))
		else
			table.insert(failedProposals, proposal)
		end
	end)

	local failedServerIds, failedTicketsByServer = groupByServer(failedProposals)
	AsyncUtil.forEachAtOnce(failedServerIds, function(serverId)
		ticketStore:release(serverId, failedTicketsByServer[serverId])
	end)
	return startedPlayerCount
end

function Matchmaker.buildMatches(
	settings: Types.MatchmakingSettings,
	ticketStore: TicketStore.TicketStore,
	onMatchReady: OnMatchReady
): BuildResult
	local tickets: { Types.Ticket } = {}
	local openMatches: { Types.OpenMatch } = {}
	local ticketListCount = 0
	AsyncUtil.runAtOnce({
		function()
			tickets, ticketListCount = ticketStore:readUnclaimed()
		end,
		function()
			openMatches = MatchStore.readOpenMatches(settings.queueName)
		end,
	})

	local now = os.time()
	local refillPlans, leftoverTickets = MatchBuilder.planRefills(tickets, openMatches, settings.rules, now)
	local matchPlans = MatchBuilder.planMatches(leftoverTickets, settings.rules, now)

	local proposals: { Proposal } = {}
	for _, refillPlan in refillPlans do
		table.insert(proposals, proposeRefill(refillPlan))
	end
	for _, matchPlan in matchPlans do
		table.insert(proposals, proposeMatch(settings, matchPlan))
	end
	local startedPlayerCount = startProposals(ticketStore, proposals, onMatchReady)

	local playerCount = 0
	for _, ticket in tickets do
		playerCount += #ticket.userIds
	end
	return {
		ticketListCount = ticketListCount,
		playersStillWaiting = playerCount - startedPlayerCount,
	}
end

return Matchmaker
