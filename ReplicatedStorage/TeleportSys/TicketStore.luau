--!strict

local HttpService = game:GetService("HttpService")
local MemoryStoreService = game:GetService("MemoryStoreService")

local AsyncUtil = require(script.Parent.AsyncUtil)
local Config = require(script.Parent.Config)
local Types = require(script.Parent.Types)

type Ticket = Types.Ticket

-- each server saves all of its waiting tickets as one list to save requests
type TicketList = { Ticket }

local MAX_LISTS_PER_READ = 200

local TicketStore = {
	thisServerId = HttpService:GenerateGUID(false),
}
TicketStore.__index = TicketStore

type Fields = {
	_listMap: MemoryStoreSortedMap,
}

export type TicketStore = typeof(setmetatable({} :: Fields, TicketStore))

function TicketStore.new(queueName: string): TicketStore
	return setmetatable({
		_listMap = MemoryStoreService:GetSortedMap(`TeleportSys_Tickets_{queueName}`),
	} :: Fields, TicketStore)
end

-- tickets must be sorted oldest first and the saved copies are returned
function TicketStore.saveThisServer(self: TicketStore, tickets: TicketList): TicketList?
	if #tickets == 0 then
		local wasRemoved = AsyncUtil.tryCall("Clearing tickets", function()
			self._listMap:RemoveAsync(TicketStore.thisServerId)
			return nil
		end)
		return if wasRemoved then {} else nil
	end

	local savedList: TicketList = {}
	local ok = AsyncUtil.tryCall("Saving tickets", function()
		self._listMap:UpdateAsync(TicketStore.thisServerId, function(currentList: TicketList?)
			local currentTicketById: { [string]: Ticket } = {}
			for _, currentTicket in (currentList or {}) :: TicketList do
				currentTicketById[currentTicket.ticketId] = currentTicket
			end
			savedList = {}
			for ticketNumber = 1, math.min(#tickets, Config.maxTicketsPerServer) do
				local ticket = tickets[ticketNumber]
				table.insert(savedList, currentTicketById[ticket.ticketId] or ticket)
			end
			return savedList, savedList[1].joinedAt
		end, Config.ticketLifetime)
		return nil
	end)
	return if ok then savedList else nil
end

-- a player who switched servers can still have an old ticket so drop that one
local function keepNewestTickets(tickets: TicketList): TicketList
	table.sort(tickets, function(ticketA, ticketB)
		return ticketA.joinedAt > ticketB.joinedAt
	end)
	local isUserSeen: { [number]: boolean } = {}
	local newestTickets: TicketList = {}
	for _, ticket in tickets do
		local isDuplicate = false
		for _, userId in ticket.userIds do
			isDuplicate = isDuplicate or isUserSeen[userId] == true
			isUserSeen[userId] = true
		end
		if not isDuplicate then
			table.insert(newestTickets, ticket)
		end
	end
	table.sort(newestTickets, function(ticketA, ticketB)
		return ticketA.joinedAt < ticketB.joinedAt
	end)
	return newestTickets
end

-- servers with the longest waiting players come first
function TicketStore.readUnclaimed(self: TicketStore): (TicketList, number)
	local unclaimedTickets: TicketList = {}
	local listCount = 0
	local lastItem: any = nil

	while #unclaimedTickets < Config.maxTicketsPerBuild do
		local ok, items = AsyncUtil.tryCall("Reading the queue", function()
			local lowerBound = if lastItem then { key = lastItem.key, sortKey = lastItem.sortKey } else nil
			return self._listMap:GetRangeAsync(Enum.SortDirection.Ascending, MAX_LISTS_PER_READ, lowerBound)
		end)
		if not ok then
			break
		end
		for _, item in items do
			for _, ticket: Ticket in item.value do
				if not ticket.claimedByMatchId then
					ticket.serverId = item.key
					table.insert(unclaimedTickets, ticket)
				end
			end
		end
		listCount += #items
		lastItem = items[#items]
		if #items < MAX_LISTS_PER_READ then
			break
		end
	end

	return keepNewestTickets(unclaimedTickets), listCount
end

-- only one match can hold a ticket and the ids that worked are returned
function TicketStore.claim(
	self: TicketStore,
	serverId: string,
	matchIdByTicketId: { [string]: string }
): { [string]: boolean }
	local isClaimed: { [string]: boolean } = {}
	local ok = AsyncUtil.tryCall("Claiming tickets", function()
		self._listMap:UpdateAsync(serverId, function(currentList: TicketList?, sortKey)
			isClaimed = {}
			for _, ticket in (currentList or {}) :: TicketList do
				local matchId = matchIdByTicketId[ticket.ticketId]
				if matchId and not ticket.claimedByMatchId then
					ticket.claimedByMatchId = matchId
					isClaimed[ticket.ticketId] = true
				end
			end
			if next(isClaimed) == nil then
				return nil
			end
			return currentList, sortKey
		end, Config.ticketLifetime)
		return nil
	end)
	return if ok then isClaimed else {}
end

function TicketStore.release(self: TicketStore, serverId: string, matchIdByTicketId: { [string]: string })
	AsyncUtil.tryCall("Releasing tickets", function()
		self._listMap:UpdateAsync(serverId, function(currentList: TicketList?, sortKey)
			local hasChanged = false
			for _, ticket in (currentList or {}) :: TicketList do
				local matchId = matchIdByTicketId[ticket.ticketId]
				if matchId and ticket.claimedByMatchId == matchId then
					ticket.claimedByMatchId = nil
					hasChanged = true
				end
			end
			if not hasChanged then
				return nil
			end
			return currentList, sortKey
		end, Config.ticketLifetime)
		return nil
	end)
end

return TicketStore
