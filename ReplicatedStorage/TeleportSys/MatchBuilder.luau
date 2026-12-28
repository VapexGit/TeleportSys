--!strict

local Types = require(script.Parent.Types)

type Ticket = Types.Ticket
type MatchRules = Types.MatchRules
type OpenMatch = Types.OpenMatch

type Team = { playerCount: number, ratingSum: number }

export type MatchPlan = {
	tickets: { Ticket },
	teamByTicket: { [Ticket]: number },
	teams: { Team },
	playerCount: number,
}

export type RefillPlan = {
	ticket: Ticket,
	matchId: string,
}

-- how many times a full match worth of players to look at per try
local CANDIDATE_MULTIPLIER = 4

local MatchBuilder = {}

local function sortBiggestFirst(tickets: { Ticket }): { Ticket }
	local sortedTickets = table.clone(tickets)
	table.sort(sortedTickets, function(ticketA, ticketB)
		if #ticketA.userIds ~= #ticketB.userIds then
			return #ticketA.userIds > #ticketB.userIds
		elseif ticketA.rating ~= ticketB.rating then
			return ticketA.rating > ticketB.rating
		end
		return ticketA.ticketId < ticketB.ticketId
	end)
	return sortedTickets
end

-- fullestFirst packs parties tightly while the other way keeps teams even
local function planTeams(tickets: { Ticket }, rules: MatchRules, fullestFirst: boolean): MatchPlan
	local plan: MatchPlan = { tickets = {}, teamByTicket = {}, teams = {}, playerCount = 0 }
	for teamNumber = 1, rules.teamCount do
		plan.teams[teamNumber] = { playerCount = 0, ratingSum = 0 }
	end

	local function isBetterTeam(team: Team, bestTeam: Team): boolean
		if team.playerCount ~= bestTeam.playerCount then
			return (team.playerCount > bestTeam.playerCount) == fullestFirst
		end
		return team.ratingSum < bestTeam.ratingSum
	end

	for _, ticket in tickets do
		local ticketSize = #ticket.userIds
		local bestTeamNumber: number? = nil
		for teamNumber, team in plan.teams do
			local hasRoom = team.playerCount + ticketSize <= rules.teamSize
			if hasRoom and (not bestTeamNumber or isBetterTeam(team, plan.teams[bestTeamNumber])) then
				bestTeamNumber = teamNumber
			end
		end
		if bestTeamNumber then
			local team = plan.teams[bestTeamNumber]
			team.playerCount += ticketSize
			team.ratingSum += ticket.rating * ticketSize
			plan.playerCount += ticketSize
			plan.teamByTicket[ticket] = bestTeamNumber
			table.insert(plan.tickets, ticket)
		end
	end
	return plan
end

local function hasEvenTeams(plan: MatchPlan): boolean
	local smallestCount, biggestCount = math.huge, 0
	for _, team in plan.teams do
		smallestCount = math.min(smallestCount, team.playerCount)
		biggestCount = math.max(biggestCount, team.playerCount)
	end
	return biggestCount - smallestCount <= 1
end

local function getAllowedRatingGap(ticket: Ticket, rules: MatchRules, now: number): number
	return rules.ratingRange + rules.ratingGrowth * math.max(now - ticket.joinedAt, 0)
end

-- walks outwards from the first ticket so the closest ratings come first
local function findCandidates(
	firstTicket: Ticket,
	firstIndex: number,
	ticketsByRating: { Ticket },
	isUsed: { [Ticket]: boolean },
	allowedGap: number,
	maxPlayerCount: number
): ({ Ticket }, number)
	local candidates = {}
	local playerCount = 0
	local lowerIndex, upperIndex = firstIndex - 1, firstIndex + 1

	while playerCount < maxPlayerCount do
		while ticketsByRating[lowerIndex] and isUsed[ticketsByRating[lowerIndex]] do
			lowerIndex -= 1
		end
		while ticketsByRating[upperIndex] and isUsed[ticketsByRating[upperIndex]] do
			upperIndex += 1
		end
		local lowerTicket, upperTicket = ticketsByRating[lowerIndex], ticketsByRating[upperIndex]
		local lowerGap = if lowerTicket then firstTicket.rating - lowerTicket.rating else math.huge
		local upperGap = if upperTicket then upperTicket.rating - firstTicket.rating else math.huge
		if math.min(lowerGap, upperGap) > allowedGap then
			break
		end

		local closestTicket = if lowerGap <= upperGap then lowerTicket else upperTicket
		if closestTicket == lowerTicket then
			lowerIndex -= 1
		else
			upperIndex += 1
		end
		playerCount += #closestTicket.userIds
		table.insert(candidates, closestTicket)
	end
	return candidates, playerCount
end

local function planMatch(firstTicket: Ticket, candidates: { Ticket }, rules: MatchRules, canStartEarly: boolean): MatchPlan?
	local maxPlayers = rules.teamCount * rules.teamSize
	local closestFirst = table.clone(candidates)
	table.insert(closestFirst, 1, firstTicket)
	local plan = planTeams(closestFirst, rules, false)

	if plan.playerCount < maxPlayers then
		local biggestFirst = sortBiggestFirst(candidates)
		table.insert(biggestFirst, 1, firstTicket)
		local packedPlan = planTeams(biggestFirst, rules, true)
		if packedPlan.playerCount == maxPlayers then
			plan = packedPlan
		end
	end

	-- same players again but spread so sizes and ratings are close
	local balancedPlan = planTeams(sortBiggestFirst(plan.tickets), rules, false)
	if balancedPlan.playerCount == plan.playerCount then
		plan = balancedPlan
	end

	if plan.playerCount == maxPlayers then
		return plan
	elseif canStartEarly and plan.playerCount >= rules.minPlayers and hasEvenTeams(plan) then
		return plan
	end
	return nil
end

-- tickets must be sorted oldest first
function MatchBuilder.planMatches(tickets: { Ticket }, rules: MatchRules, now: number): { MatchPlan }
	local ticketsByRating = table.clone(tickets)
	table.sort(ticketsByRating, function(ticketA, ticketB)
		if ticketA.rating ~= ticketB.rating then
			return ticketA.rating < ticketB.rating
		elseif ticketA.joinedAt ~= ticketB.joinedAt then
			return ticketA.joinedAt < ticketB.joinedAt
		end
		return ticketA.ticketId < ticketB.ticketId
	end)
	local indexByTicket: { [Ticket]: number } = {}
	for index, ticket in ticketsByRating do
		indexByTicket[ticket] = index
	end

	local plans: { MatchPlan } = {}
	local isUsed: { [Ticket]: boolean } = {}
	local maxPlayers = rules.teamCount * rules.teamSize
	for _, firstTicket in tickets do
		if isUsed[firstTicket] then
			continue
		end
		local candidates, candidateCount = findCandidates(
			firstTicket,
			indexByTicket[firstTicket],
			ticketsByRating,
			isUsed,
			getAllowedRatingGap(firstTicket, rules, now),
			maxPlayers * CANDIDATE_MULTIPLIER
		)
		local canStartEarly = now - firstTicket.joinedAt >= rules.waitTime
		local neededCount = if canStartEarly then rules.minPlayers else maxPlayers
		if candidateCount + #firstTicket.userIds < neededCount then
			continue
		end

		local plan = planMatch(firstTicket, candidates, rules, canStartEarly)
		if plan then
			table.insert(plans, plan)
			for _, ticket in plan.tickets do
				isUsed[ticket] = true
			end
		end
	end
	return plans
end

function MatchBuilder.getFreeSlots(record: Types.MatchRecord): { number }
	local freeSlotsByTeam = table.create(record.teamCount, record.teamSize)
	for _, rosterEntry in record.roster do
		freeSlotsByTeam[rosterEntry.team] -= 1
	end
	return freeSlotsByTeam
end

function MatchBuilder.findTeamWithRoom(freeSlotsByTeam: { number }, playerCount: number): number?
	local bestTeamNumber: number? = nil
	for teamNumber, freeSlots in freeSlotsByTeam do
		if freeSlots >= playerCount and (not bestTeamNumber or freeSlots > freeSlotsByTeam[bestTeamNumber]) then
			bestTeamNumber = teamNumber
		end
	end
	return bestTeamNumber
end

-- picks waiting tickets for running matches and returns the tickets left over
function MatchBuilder.planRefills(
	tickets: { Ticket },
	openMatches: { OpenMatch },
	rules: MatchRules,
	now: number
): ({ RefillPlan }, { Ticket })
	local refillPlans: { RefillPlan } = {}
	local leftoverTickets: { Ticket } = {}
	local freeSlotsByMatch: { [OpenMatch]: { number } } = {}
	for _, openMatch in openMatches do
		freeSlotsByMatch[openMatch] = table.clone(openMatch.freeSlotsByTeam)
	end

	for _, ticket in tickets do
		local ticketSize = #ticket.userIds
		local allowedGap = getAllowedRatingGap(ticket, rules, now)
		local chosenMatch: OpenMatch? = nil
		for _, openMatch in openMatches do
			local freeSlotsByTeam = freeSlotsByMatch[openMatch]
			local teamNumber = MatchBuilder.findTeamWithRoom(freeSlotsByTeam, ticketSize)
			if teamNumber and math.abs(ticket.rating - openMatch.averageRating) <= allowedGap then
				freeSlotsByTeam[teamNumber] -= ticketSize
				chosenMatch = openMatch
				break
			end
		end
		if chosenMatch then
			table.insert(refillPlans, { ticket = ticket, matchId = chosenMatch.matchId })
		else
			table.insert(leftoverTickets, ticket)
		end
	end
	return refillPlans, leftoverTickets
end

return MatchBuilder
