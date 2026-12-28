--!strict

local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local originalModule = ReplicatedStorage.TeleportSys

local PLACE_ID = 1
local MATCH_TIMEOUT = 40

local Tests = {}

local nextUserId = 0

local function fakePlayer(): any
	nextUserId += 1
	return { UserId = -1000 - nextUserId, Name = `Fake{nextUserId}`, Parent = true, PartyId = "" }
end

local function fakeTicket(ticketId: string, playerCount: number, rating: number, joinedAt: number): any
	return { ticketId = ticketId, userIds = table.create(playerCount, 0), rating = rating, joinedAt = joinedAt }
end

local function fakeRules(changes: { [string]: number }?): any
	local rules: { [string]: number } = {
		teamCount = 2,
		teamSize = 4,
		minPlayers = 2,
		waitTime = 30,
		ratingRange = 100,
		ratingGrowth = 10,
	}
	for key, value in changes or {} :: { [string]: number } do
		rules[key] = value
	end
	return rules
end

local function waitUntil(check: () -> boolean, timeout: number): boolean
	local deadline = os.clock() + timeout
	while not check() and os.clock() < deadline do
		task.wait(0.1)
	end
	return check()
end

-- every clone acts like its own game server
local function fakeServer(): any
	local moduleClone = originalModule:Clone()
	moduleClone.Parent = ReplicatedStorage
	local modules: any = {}
	for _, child in moduleClone:GetChildren() do
		modules[child.Name] = (require :: any)(child)
	end
	local matchIdByPlayer: { [any]: string } = {}
	modules.Teleporter.teleport = function(players, _, options)
		for _, player in players do
			matchIdByPlayer[player] = options.reservedServerId
		end
		return true
	end
	modules.matchIdByPlayer = matchIdByPlayer
	modules.api = (require :: any)(moduleClone)
	modules.stop = function()
		moduleClone:Destroy()
	end
	return modules
end

local function joinSolo(server: any, queue: any): any
	local player = fakePlayer()
	local party = server.api.createParty(player)
	assert(queue:join(party))
	return player
end

function Tests.fullMatchUsesPackedTeams()
	local MatchBuilder = (require :: any)(originalModule.MatchBuilder)
	local tickets = {
		fakeTicket("a", 1, 0, 1),
		fakeTicket("b", 3, 0, 2),
		fakeTicket("c", 2, 0, 3),
		fakeTicket("d", 2, 0, 4),
	}
	local plans = MatchBuilder.planMatches(tickets, fakeRules(), 5)
	assert(#plans == 1 and plans[1].playerCount == 8, "expected one full match")
	for _, team in plans[1].teams do
		assert(team.playerCount == 4, "teams should be 4v4")
	end
end

function Tests.earlyStartNeedsWaitAndEvenTeams()
	local MatchBuilder = (require :: any)(originalModule.MatchBuilder)
	local solos = { fakeTicket("a", 1, 0, 0), fakeTicket("b", 1, 0, 0) }
	assert(#MatchBuilder.planMatches(solos, fakeRules(), 10) == 0, "started before waitTime")
	assert(#MatchBuilder.planMatches(solos, fakeRules(), 30) == 1, "did not start after waitTime")
	local uneven = { fakeTicket("a", 3, 0, 0), fakeTicket("b", 1, 0, 0) }
	assert(#MatchBuilder.planMatches(uneven, fakeRules(), 30) == 0, "started a 3v1")
end

function Tests.ratingRangeGrows()
	local MatchBuilder = (require :: any)(originalModule.MatchBuilder)
	local rules = fakeRules({ teamSize = 1 })
	local tickets = { fakeTicket("a", 1, 1000, 0), fakeTicket("b", 1, 1250, 0) }
	assert(#MatchBuilder.planMatches(tickets, rules, 5) == 0, "matched outside the range")
	assert(#MatchBuilder.planMatches(tickets, rules, 15) == 1, "range did not grow")
end

function Tests.teamsAreBalancedByRating()
	local MatchBuilder = (require :: any)(originalModule.MatchBuilder)
	local rules = fakeRules({ teamSize = 2, ratingRange = 1000 })
	local tickets = {}
	for ticketNumber, rating in { 400, 300, 200, 100 } do
		table.insert(tickets, fakeTicket(tostring(ticketNumber), 1, rating, 0))
	end
	local plan = MatchBuilder.planMatches(tickets, rules, 0)[1]
	assert(plan.teams[1].ratingSum == 500 and plan.teams[2].ratingSum == 500, "teams are not balanced")
end

function Tests.fillKeepsPartiesTogether()
	local MatchBuilder = (require :: any)(originalModule.MatchBuilder)
	local openMatches = { { matchId = "open", averageRating = 0, freeSlotsByTeam = { 1, 1 } } }
	local tickets = { fakeTicket("duo", 2, 0, 0), fakeTicket("solo", 1, 0, 0) }
	local refillPlans, leftoverTickets = MatchBuilder.planRefills(tickets, openMatches, fakeRules(), 0)
	assert(#refillPlans == 1 and refillPlans[1].ticket.ticketId == "solo", "wrong player filled the match")
	assert(#leftoverTickets == 1 and leftoverTickets[1].ticketId == "duo", "party was lost")
end

function Tests.partyRules()
	local server = fakeServer()
	local a, b, c = fakePlayer(), fakePlayer(), fakePlayer()
	local party = server.api.createParty(a, 2)
	assert(party:add(b) and not party:add(c), "maxSize was ignored")
	assert(server.api.createParty(b) == nil, "player joined two parties")
	party:remove(a)
	assert(party.leader == b, "leader did not move on")
	party:disband()
	assert(server.api.getParty(b) == nil, "disband kept a player")
	server.stop()
end

function Tests.teleportGivesUpWithReason()
	local moduleClone = originalModule:Clone()
	moduleClone.Parent = ReplicatedStorage
	local Teleporter = (require :: any)(moduleClone.Teleporter)
	local ok, reason = Teleporter.teleport({ fakePlayer() }, PLACE_ID)
	assert(ok == false and type(reason) == "string", "bad teleport did not fail")
	moduleClone:Destroy()
end

function Tests.matchAcrossServersThenRefill()
	local lobbyA, lobbyB, arena = fakeServer(), fakeServer(), fakeServer()
	local name = `Test_{HttpService:GenerateGUID(false)}`
	local settings = { placeId = PLACE_ID, minPlayers = 4, maxPlayers = 4, teams = 2 }
	local queueA = lobbyA.api.createQueue(name, settings)
	local queueB = lobbyB.api.createQueue(name, settings)

	local a1, a2 = fakePlayer(), fakePlayer()
	local duo = lobbyA.api.createParty(a1)
	duo:add(a2)
	assert(queueA:join(duo))
	assert(not queueA:join(duo), "joined twice")
	local b1, b2 = joinSolo(lobbyB, queueB), joinSolo(lobbyB, queueB)
	assert(queueB:getStatus(b1) == "waiting")

	local queuedAt = os.clock()
	local wasMatched = waitUntil(function()
		return lobbyA.matchIdByPlayer[a1] ~= nil and lobbyB.matchIdByPlayer[b1] ~= nil and lobbyB.matchIdByPlayer[b2] ~= nil
	end, MATCH_TIMEOUT)
	assert(wasMatched, "no match was made")
	local matchSeconds = os.clock() - queuedAt
	local matchId = lobbyA.matchIdByPlayer[a1]
	assert(lobbyB.matchIdByPlayer[b1] == matchId and lobbyB.matchIdByPlayer[b2] == matchId, "players went to different servers")
	assert(queueB:getStatus(b1) == "matched")

	arena.Match._findMatchId = function()
		return matchId
	end
	local match = arena.api.getMatch(a1)
	assert(match and match:getTeam(a1) == match:getTeam(a2), "party was split")
	assert(match:getTeam(b1) == match:getTeam(b2) and match:getTeam(b1) ~= match:getTeam(a1), "bad teams")
	assert(arena.api.getMatch(fakePlayer()) == nil, "let in a player who was not picked")

	-- pretend b1 showed up and left
	match._lastSeenByUserId[tostring(b1.UserId)] = os.time()
	local openTeam = match:getTeam(b1)
	match:setRefill(true)
	local late = joinSolo(lobbyA, queueA)
	assert(waitUntil(function()
		return lobbyA.matchIdByPlayer[late] ~= nil
	end, MATCH_TIMEOUT), "refill never happened")
	assert(lobbyA.matchIdByPlayer[late] == matchId, "refill went to another match")
	local refilled = arena.api.getMatch(late)
	assert(refilled and refilled:getTeam(late) == openTeam, "refill got the wrong team")

	match:setRefill(false)
	assert(matchSeconds < 6, `match took {matchSeconds} seconds`)
	queueA:destroy()
	queueB:destroy()
	task.wait(1)
	lobbyA.stop()
	lobbyB.stop()
	arena.stop()
end

function Tests.leavingStopsTheMatch()
	local server = fakeServer()
	local queue = server.api.createQueue(`Test_{HttpService:GenerateGUID(false)}`, {
		placeId = PLACE_ID,
		minPlayers = 2,
		maxPlayers = 2,
	})
	local quitter = fakePlayer()
	local party = server.api.createParty(quitter)
	assert(queue:join(party) and queue:leave(party))
	local stayer = joinSolo(server, queue)
	task.wait(10)
	assert(server.matchIdByPlayer[stayer] == nil, "matched with someone who left")
	assert(queue:getStatus(quitter) == "idle" and queue:getStatus(stayer) == "waiting")
	queue:destroy()
	task.wait(1)
	server.stop()
end

local function newQueueSettings(maxPlayers: number, teams: number?): any
	return { placeId = PLACE_ID, minPlayers = maxPlayers, maxPlayers = maxPlayers, teams = teams }
end

function Tests.lostMessagesStillMatch()
	local lobbyA, lobbyB = fakeServer(), fakeServer()
	for _, lobby in { lobbyA, lobbyB } do
		lobby.QueueMessenger._publish = function() end
	end
	local name = `Test_{HttpService:GenerateGUID(false)}`
	local queueA = lobbyA.api.createQueue(name, newQueueSettings(2))
	local queueB = lobbyB.api.createQueue(name, newQueueSettings(2))
	local playerA, playerB = joinSolo(lobbyA, queueA), joinSolo(lobbyB, queueB)
	local wasMatched = waitUntil(function()
		return lobbyA.matchIdByPlayer[playerA] ~= nil and lobbyB.matchIdByPlayer[playerB] ~= nil
	end, MATCH_TIMEOUT)
	queueA:destroy()
	queueB:destroy()
	task.wait(1)
	lobbyA.stop()
	lobbyB.stop()
	assert(wasMatched, "players got stuck")
	assert(lobbyA.matchIdByPlayer[playerA] == lobbyB.matchIdByPlayer[playerB], "players were split")
end

function Tests.crashedBuilderFreesTickets()
	local lobby = fakeServer()
	local queue = lobby.api.createQueue(`Test_{HttpService:GenerateGUID(false)}`, newQueueSettings(2))
	local firstPlayer = joinSolo(lobby, queue)
	local firstEntry = next(queue._waitingEntries)
	assert(waitUntil(function()
		return #queue._ticketStore:readUnclaimed() == 1
	end, MATCH_TIMEOUT), "ticket was never saved")
	local ticketId = firstEntry.ticket.ticketId
	local claimedTickets = queue._ticketStore:claim(lobby.TicketStore.thisServerId, { [ticketId] = "crashed" })
	assert(claimedTickets[ticketId], "could not claim the ticket")
	local secondPlayer = joinSolo(lobby, queue)
	local wasMatched = waitUntil(function()
		return lobby.matchIdByPlayer[firstPlayer] ~= nil and lobby.matchIdByPlayer[secondPlayer] ~= nil
	end, MATCH_TIMEOUT)
	queue:destroy()
	task.wait(1)
	lobby.stop()
	assert(wasMatched, "claimed ticket was never freed")
end

function Tests.manyPlayersFromManyServers()
	local lobbies = { fakeServer(), fakeServer(), fakeServer() }
	local name = `Test_{HttpService:GenerateGUID(false)}`
	local queues = {}
	for lobbyNumber, lobby in lobbies do
		queues[lobbyNumber] = lobby.api.createQueue(name, newQueueSettings(8, 2))
	end
	local lobbyByPlayer: { [any]: any } = {}
	for playerNumber = 1, 48 do
		task.spawn(function()
			local lobbyNumber = playerNumber % #lobbies + 1
			lobbyByPlayer[joinSolo(lobbies[lobbyNumber], queues[lobbyNumber])] = lobbies[lobbyNumber]
		end)
	end

	local countByMatchId: { [string]: number } = {}
	waitUntil(function()
		local matchedCount = 0
		table.clear(countByMatchId)
		for player, lobby in lobbyByPlayer do
			local matchId = lobby.matchIdByPlayer[player]
			if matchId then
				matchedCount += 1
				countByMatchId[matchId] = (countByMatchId[matchId] or 0) + 1
			end
		end
		return matchedCount == 48
	end, MATCH_TIMEOUT)
	for lobbyNumber, lobby in lobbies do
		queues[lobbyNumber]:destroy()
		task.delay(1, lobby.stop)
	end

	local matchCount = 0
	for _, playerCount in countByMatchId do
		matchCount += 1
		assert(playerCount == 8, `a match had {playerCount} players`)
	end
	assert(matchCount == 6, `made {matchCount} matches instead of 6`)
end

function Tests.bigQueueIsPlannedFast()
	local MatchBuilder = (require :: any)(originalModule.MatchBuilder)
	local tickets = {}
	for ticketNumber = 1, 1000 do
		table.insert(tickets, fakeTicket(tostring(ticketNumber), ticketNumber % 3 + 1, ticketNumber * 7 % 2000, 0))
	end
	local startedAt = os.clock()
	local plans = MatchBuilder.planMatches(tickets, fakeRules(), 20)
	local elapsed = os.clock() - startedAt
	assert(#plans > 150, `only made {#plans} matches`)
	assert(elapsed < 0.1, `took {elapsed} seconds`)
end

return function(): { string }
	local results = {}
	local running = 0
	for name, test in Tests :: { [string]: () -> () } do
		running += 1
		task.spawn(function()
			local ok, message: any = pcall(test :: () -> any)
			table.insert(results, if ok then `PASS {name}` else `FAIL {name}: {message}`)
			running -= 1
		end)
	end
	while running > 0 do
		task.wait()
	end
	table.sort(results)
	return results
end
