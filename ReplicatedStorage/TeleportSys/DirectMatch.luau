--!strict

local HttpService = game:GetService("HttpService")

local MatchStore = require(script.Parent.MatchStore)
local Teleporter = require(script.Parent.Teleporter)
local Types = require(script.Parent.Types)

-- ways into a match that skip the queue
local DirectMatch = {}

function DirectMatch.start(teams: { { Player } }, settings: Types.DirectMatchSettings): (boolean, string?)
	local now = os.time()
	local players: { Player } = {}
	local roster: { [string]: Types.RosterEntry } = {}
	local teamSize = 0
	for teamNumber, teamPlayers in teams do
		teamSize = math.max(teamSize, #teamPlayers)
		for _, player in teamPlayers do
			local userId = tostring(player.UserId)
			if roster[userId] then
				return false, `{player.Name} is on two teams`
			end
			roster[userId] = { team = teamNumber, addedAt = now }
			table.insert(players, player)
		end
	end
	if #players == 0 then
		return false, "no players"
	end

	local matchId = HttpService:GenerateGUID(false)
	local isSaved = MatchStore.saveRecord({
		matchId = matchId,
		queueName = "",
		placeId = settings.placeId,
		createdAt = now,
		rejoinTime = settings.rejoinTime or 0,
		matchData = settings.matchData,
		teamCount = #teams,
		teamSize = teamSize,
		averageRating = 0,
		isRefillOpen = false,
		roster = roster,
	})
	if not isSaved then
		return false, "could not save the match"
	end
	return Teleporter.teleport(players, settings.placeId, Teleporter.getMatchSettings(matchId))
end

local function findRejoinTicket(player: Player): (Types.RejoinTicket?, string?)
	local ticketOk, rejoinTicket = MatchStore.getRejoinTicket(player.UserId)
	if not ticketOk then
		return nil, "could not read the match"
	elseif not rejoinTicket then
		return nil, "no match to rejoin"
	end

	local recordOk, record = MatchStore.getRecord(rejoinTicket.matchId)
	if not recordOk then
		return nil, "could not read the match"
	elseif not record then
		return nil, "match is over"
	elseif not record.roster[tostring(player.UserId)] then
		return nil, "someone took the slot"
	end
	return rejoinTicket, nil
end

function DirectMatch.canRejoin(player: Player): boolean
	return findRejoinTicket(player) ~= nil
end

function DirectMatch.rejoin(player: Player): (boolean, string?)
	local rejoinTicket, failureReason = findRejoinTicket(player)
	if not rejoinTicket then
		return false, failureReason
	end
	return Teleporter.teleport(player, rejoinTicket.placeId, Teleporter.getMatchSettings(rejoinTicket.matchId))
end

return DirectMatch
