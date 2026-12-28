--!strict
--[[
	TeleportSys
	Place teleports, parties and matchmaking in one module.

	SETUP
	1. Put this module anywhere the server can require it, such as
	   ServerScriptService or ReplicatedStorage. Keep its children inside it.
	2. Require it from a server Script. It does not run on the client.
	3. Put it in the lobby place and in the match place. They can be the same
	   place. All places must be in the same game.

		local TeleportSys = require(path.to.TeleportSys)

	To show things on screen, listen to the signals below and send what you
	need to your own UI with your own remotes.


	TELEPORTS
	TeleportSys.teleport(playerOrPlayers, placeId, settings?) -> (boolean, string?)
		Sends one player or a list of up to 50 to a place.
		Yields. Returns false and a reason if the teleport never started.
		If Roblox fails it later, it is tried again for you.

		settings (all optional):
			data              passed to player:GetJoinData().TeleportData
			reservedServerId  a GUID, everyone who uses the same one meets there
			jobId             the JobId of a public server to join
		Use reservedServerId or jobId, not both.
		Players can see and fake data, so never put coins or items in it.

	TeleportSys.teleportFailed:Connect(function(player, reason) end)
		Fires when a started teleport failed and all retries ran out.


	PARTIES
	A party is a group of players in the same server. It ends when they
	teleport away. A player can be in one party at a time. Players who leave
	the game are removed, and the next player becomes leader if needed.

	TeleportSys.createParty(leader, maxSize?) -> (Party?, string?)
		maxSize is 4 if you leave it out.
	TeleportSys.createRobloxParty(player) -> (Party?, string?)
		Makes a party from the player's Roblox app party.
		Only takes members who are in this server.
	TeleportSys.getParty(player) -> Party?

	party.leader, party.maxSize
	party:add(player) -> (boolean, string?)
	party:remove(player) -> boolean
	party:setLeader(player) -> boolean
	party:getPlayers() -> { Player }
	party:disband()
	party:invite(player) -> (boolean, string?)
		The invite ends after 30 seconds.
	party:acceptInvite(player) -> (boolean, string?)
	party:declineInvite(player)
	party.changed:Connect(function(players) end)
		Fires when someone joins or leaves. The list is empty after a disband.
	TeleportSys.partyInvited:Connect(function(player, party) end)
		Fires for each invite, so you can show it on the player's screen.


	MATCHMAKING
	Players from every server wait in the same queue. When a match is found
	they are all sent to the same new server.

	TeleportSys.createQueue(name, settings) -> Queue
		Call this once per queue in every lobby server, with the same settings.

		settings:
			placeId       where the match is played
			minPlayers    fewest players a match can start with
			maxPlayers    a match with this many starts right away, 50 at most
			waitTime      seconds before a smaller match may start (30)
			teams         number of teams (1), maxPlayers must split evenly
			getRating     function(player) -> number, turns on skill matching
			ratingRange   biggest skill gap at first (100)
			ratingGrowth  how much the gap grows each second waited (10)
			rejoinTime    seconds a player can come back after leaving (0)
			getMatchData  function(userIds) -> any, picks something once per
			              match, like a map. Must not yield.

	queue:join(playerOrParty) -> (boolean, string?)
		A party must fit in one team and is never split up.
		Only yields if your getRating function yields.
	queue:leave(playerOrParty) -> boolean
		If one party member leaves, the whole party leaves the queue.
	queue:getStatus(player) -> "idle" | "waiting" | "matched"
	queue:getWaitTime(player) -> number?
		Seconds this player has waited, or nil if they are not in this queue.
	queue:getStats() -> { playersWaiting, averageWaitTime? }
		Counts every server and updates every few seconds.
		averageWaitTime is nil until a match has been made.
	queue:destroy()
	queue.statusChanged:Connect(function(player, status) end)
	queue.matched:Connect(function(players, matchId) end)
		Fires in each lobby server for its own players, just before they leave.

	How matches are picked:
		The player who waited longest goes first.
		With getRating, a party uses its average rating.
		Before a match starts, teams are made as even as possible.
		Matches that start early never have teams more than 1 player apart.
		A player can only wait in one queue at a time.


	MATCHES WITHOUT A QUEUE
	TeleportSys.startMatch(teams, settings) -> (boolean, string?)
		Yields. For lobby pads and private games. teams is a list of teams,
		each a list of players, such as { { a, b }, { c, d } }.
		50 players at most. getMatch works for these too.

		settings:
			placeId       where the match is played
			rejoinTime    seconds a player can come back after leaving (0)
			matchData     anything the match server needs, like a map name


	REJOINING
	Only for matches with a rejoinTime above 0. Works until the match closes
	or its server shuts down.

	TeleportSys.canRejoin(player) -> boolean
		Yields. Use it when a player joins the lobby, to offer a button.
	TeleportSys.rejoin(player) -> (boolean, string?)
		Yields. Sends the player back to their match.


	IN THE MATCH SERVER
	TeleportSys.getMatch(player) -> Match?
		Yields. Returns the match if the player is on its saved list.
		Returns nil in lobbies and for players who were not picked.
		This is safe to trust because it does not use player data.

	match.matchId, match.queueName, match.matchData
	match:getTeam(player) -> number?
	match:getRoster() -> { [userId]: team }
		Everyone who should be here, even if they are still loading.
	match:waitForPlayers(seconds?) -> (boolean, { number })
		Yields until everyone is here, 30 seconds at most by default.
		Returns true, or false and the user ids still missing.
	match:setRefill(isOpen)
		When true, players who leave lose their slot and waiting players are
		sent in to replace them. With a rejoinTime, the slot is kept that long
		first. Turn it off when the match is almost over.
		Only for matches from a queue.
	match:close()
		Call this when the match is over. Nobody can be sent here or rejoin.


	EXAMPLE, LOBBY
		local queue = TeleportSys.createQueue("Ranked", {
			placeId = 123,
			minPlayers = 4,
			maxPlayers = 8,
			teams = 2,
			getRating = function(player)
				return player:GetAttribute("Rating") or 1000
			end,
		})
		local ok, reason = queue:join(TeleportSys.getParty(player) or player)

	EXAMPLE, MATCH
		Players.PlayerAdded:Connect(function(player)
			local match = TeleportSys.getMatch(player)
			if match then
				match:setRefill(true)
				spawnOnTeam(player, match:getTeam(player))
			end
		end)


	GOOD TO KNOW
	Limits and timings are in the Config child module.
	Matchmaking needs a published game because it uses MemoryStoreService.
	Queue names can be 50 letters at most.
	For very busy games, split players over a few queues, for example one per
	region. Each queue is stored on its own, so they do not slow each other.


	CHANGING THE CODE
	Every child module does one job:
		Config          all limits and timings
		Types           shared types
		Teleporter      starts teleports and retries them
		Party           groups of players in this server
		Queue           joining, leaving and sending matched players
		Matchmaker      one server uses this to build matches for a queue
		MatchBuilder    picks players and teams, no Roblox calls, easy to test
		Match           the match server side, teams, refills and closing
		DirectMatch     starting without a queue, and rejoining
		TicketStore     saves waiting players in MemoryStoreService
		MatchStore      saves matches in MemoryStoreService
		QueueMessenger  tells other servers right away when something happens
		AsyncUtil       safe calls and running things at the same time
		Signal          small event class
	To pick matches your own way, change MatchBuilder.planMatches.
]]

local RunService = game:GetService("RunService")

assert(RunService:IsServer(), "TeleportSys can only be required on the server")

local DirectMatch = require(script.DirectMatch)
local Match = require(script.Match)
local Party = require(script.Party)
local Queue = require(script.Queue)
local Signal = require(script.Signal)
local Teleporter = require(script.Teleporter)
local Types = require(script.Types)

export type Match = Match.Match
export type Party = Party.Party
export type Queue = Queue.Queue
export type QueueSettings = Types.QueueSettings
export type QueueStatus = Types.QueueStatus
export type QueueStats = Types.QueueStats
export type DirectMatchSettings = Types.DirectMatchSettings
export type TeleportSettings = Types.TeleportSettings

return table.freeze({
	teleport = Teleporter.teleport,
	teleportFailed = Teleporter.failed,

	createParty = Party.new,
	createRobloxParty = Party.fromRoblox,
	getParty = Party.get,
	partyInvited = Party.invited :: Signal.Signal<Player, Party.Party>,

	createQueue = Queue.new,
	getMatch = Match.get,

	startMatch = DirectMatch.start,
	canRejoin = DirectMatch.canRejoin,
	rejoin = DirectMatch.rejoin,
})
