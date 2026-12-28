TELEPORTSYS
===========

Place teleports, parties and cross-server matchmaking for Roblox.
One module, server only, no other packages needed.

- Teleports that try again by themselves when Roblox fails them
- Parties, including parties made in the Roblox app
- Queues shared by all your servers
- Teams, skill matching and refilling matches when players leave
- Rejoining a match after a disconnect
- Matches without a queue, for lobby pads and private games
- Match servers know who should be there, so nobody can fake their way in


CONTENTS
--------

 1. Install
 2. Quick start
 3. Teleports
 4. Parties
 5. Queues
 6. Matches without a queue
 7. Rejoining
 8. Match servers
 9. How players are matched
10. Config
11. Limits
12. Testing
13. Changing the code
14. License


1. INSTALL
----------

1. Copy the ReplicatedStorage/TeleportSys folder into your game. It becomes a
   ModuleScript named TeleportSys with child modules inside. You can put it
   anywhere the server can require it. Keep the children inside it.
2. Do this in your lobby place and in your match place. They can be the same
   place. All places must belong to the same game.
3. Publish the game. Matchmaking uses MemoryStoreService and
   MessagingService, which need a published game.

The scripts in ServerScriptService are not needed in your game:
  TeleportSysExample   a small demo with /play and /leave chat commands
  TeleportSysTests     the tests


2. QUICK START
--------------

Lobby, in a server Script:

    local Players = game:GetService("Players")
    local TeleportSys = require(game.ReplicatedStorage.TeleportSys)

    local queue = TeleportSys.createQueue("Ranked", {
        placeId = 123456789,
        minPlayers = 4,
        maxPlayers = 8,
        teams = 2,
    })

    playRemote.OnServerEvent:Connect(function(player)
        local party = TeleportSys.getParty(player)
        local ok, reason = queue:join(party or player)
        if not ok then
            warn(reason)
        end
    end)

    queue.statusChanged:Connect(function(player, status)
        statusRemote:FireClient(player, status)
    end)

Match place, in a server Script:

    Players.PlayerAdded:Connect(function(player)
        local match = TeleportSys.getMatch(player)
        if match then
            print(player.Name, "is on team", match:getTeam(player))
        end
    end)

The module has no UI. Use your own remotes to talk to your own UI.


3. TELEPORTS
------------

TeleportSys.teleport(playerOrPlayers, placeId, settings?) -> (boolean, string?)

    Sends one player, or a list of up to 50, to a place. Yields.
    Returns false and a reason if the teleport never started.

    settings, all optional:
      data              any value, read it on arrival with
                        player:GetJoinData().TeleportData
      reservedServerId  a GUID from HttpService:GenerateGUID(false). Everyone
                        sent with the same one ends up in the same new server.
      jobId             the JobId of a public server to join

    Use reservedServerId or jobId, not both.
    Players can see and fake teleport data. Do not put coins, items or
    anything else important in it.

TeleportSys.teleportFailed
    :Connect(function(player, reason) end)

    A teleport can start and still fail a moment later. When that happens it
    is tried again for you. This fires only when every retry failed, or when
    nothing happened for 60 seconds.

Example, send friends to their own new server:

    TeleportSys.teleport({ playerA, playerB }, placeId, {
        reservedServerId = HttpService:GenerateGUID(false),
    })


4. PARTIES
----------

A party is a group of players in the same server. A player can be in one party
at a time. The party ends when its players teleport away.

TeleportSys.createParty(leader, maxSize?) -> (Party?, string?)
    maxSize is 4 if you leave it out.

TeleportSys.createRobloxParty(player) -> (Party?, string?)
    Makes a party from the player's Roblox app party. Only adds members who
    are in this server.

TeleportSys.getParty(player) -> Party?

party.leader                       the leader
party.maxSize                      most players allowed
party:add(player)                  -> (boolean, string?)
party:remove(player)               -> boolean
party:setLeader(player)            -> boolean
party:getPlayers()                 -> { Player }
party:disband()
party:invite(player)               -> (boolean, string?)
party:acceptInvite(player)         -> (boolean, string?)
party:declineInvite(player)
party.changed
    :Connect(function(players) end)
    Fires when someone joins or leaves. The list is empty after a disband.

If a player leaves the game they are removed. If they were the leader, the
player who joined the party next takes over.

TeleportSys.partyInvited
    :Connect(function(player, party) end)
    Fires for each invite, so you can show it on the player's screen. Invites
    end after 30 seconds. Use party:add to skip the invite.


5. QUEUES
---------

TeleportSys.createQueue(name, settings) -> Queue

    Call this once per queue in every lobby server, with the same name and
    settings. Names can be 50 letters at most.

    settings:
      placeId       number    where the match is played
      minPlayers    number    fewest players a match can start with
      maxPlayers    number    a full match, starts right away, 50 at most
      waitTime      number?   seconds before a smaller match may start, 30
      teams         number?   number of teams, 1
                              maxPlayers must split evenly into teams
      getRating     function? (player) -> number, turns on skill matching
      ratingRange   number?   biggest skill gap at first, 100
      ratingGrowth  number?   how much the gap grows each second, 10
      rejoinTime    number?   seconds a player can come back after leaving, 0
      getMatchData  function? (userIds) -> any, runs once per match. Use it to
                              pick a map or mode. Must not yield.

queue:join(playerOrParty) -> (boolean, string?)
    Returns false and a reason if they cannot join. Reasons include
    "party is bigger than a team" and "Name is already in a queue".
    Only yields if your getRating function yields.

queue:leave(playerOrParty) -> boolean
    If one party member leaves, the whole party leaves the queue. The same
    happens when the party changes while it waits.

queue:getStatus(player) -> "idle" | "waiting" | "matched"

queue:getWaitTime(player) -> number?
    Seconds this player has waited, or nil if they are not in this queue.

queue:getStats() -> { playersWaiting, averageWaitTime? }
    Counts players in every server and updates every few seconds.
    averageWaitTime is nil until a match has been made.

queue.statusChanged
    :Connect(function(player, status) end)

queue.matched
    :Connect(function(players, matchId) end)
    Fires in each lobby server for its own players, just before they leave.

queue:destroy()
    Takes everyone out and closes the queue in this server.


6. MATCHES WITHOUT A QUEUE
--------------------------

TeleportSys.startMatch(teams, settings) -> (boolean, string?)

    For lobby pads and private games. Yields. teams is a list of teams, and
    each team is a list of players. 50 players at most.

    settings:
      placeId       number    where the match is played
      rejoinTime    number?   seconds a player can come back after leaving, 0
      matchData     any?      anything the match server needs, like a map name

Example:

    TeleportSys.startMatch({ { playerA, playerB }, { playerC, playerD } }, {
        placeId = 123456789,
        matchData = { map = "Castle" },
    })

getMatch works for these matches too. They cannot use setRefill.


7. REJOINING
------------

Give the match a rejoinTime above 0. A player who leaves or disconnects can
then come back within that time, until the match closes or its server shuts
down.

TeleportSys.canRejoin(player) -> boolean
    Yields. Call it when a player joins the lobby, to offer a rejoin button.

TeleportSys.rejoin(player) -> (boolean, string?)
    Yields. Sends the player back to their match and team.


8. MATCH SERVERS
----------------

TeleportSys.getMatch(player) -> Match?

    Yields. Returns the match if the player was picked for it. Returns nil in
    lobbies and for players who were not picked.

match.matchId                      id of the match and its server
match.queueName                    the queue it came from, "" without a queue
match.matchData                    what getMatchData or startMatch gave
match:getTeam(player)              -> number?
match:getRoster()                  -> { [userId]: team }
    Everyone who should be here, even if they are still loading.
match:waitForPlayers(seconds?)     -> (boolean, { number })
    Yields until everyone is here, 30 seconds at most by default. Returns
    true, or false and the user ids still missing. Someone can always leave at
    the last moment, so start the match anyway when it returns false.
match:setRefill(isOpen)
    When true, players who leave lose their slot, and waiting players are sent
    in to replace them. With a rejoinTime, the slot is kept that long first.
    Players who never arrive lose their slot after 60 seconds. Set it to false
    when the match is nearly over.
match:close()
    Call this when the match is over. Nobody can be sent here or rejoin.


9. HOW PLAYERS ARE MATCHED
--------------------------

- Running matches that want more players are filled first.
- The player who waited longest goes first after that.
- A match with maxPlayers starts right away. After waitTime, a match can start
  with minPlayers, but only if no team is more than 1 player bigger than
  another.
- Parties are never split and always share a team.
- With getRating, a party uses its average rating. The allowed gap is
  ratingRange, and it grows by ratingGrowth for every second waited.
- Before a match starts, teams are made as even as possible in size and rating.


10. CONFIG
----------

All limits and timings are in the Config child module. The ones you are most
likely to change:

  maxTeleportAttempts        5    tries before a teleport is given up
  defaultMaxPartySize        4
  defaultWaitTime            30
  minSecondsBetweenBuilds    0.5  lower is faster but uses more requests
  ticketRefreshInterval      8    keep it well under ticketLifetime
  ticketLifetime             25   how long players of a crashed server stay
  arrivalTimeout             60   seconds before a missing player loses a slot


11. LIMITS
----------

- 50 players per teleport and per match. This is a Roblox limit.
- Each lobby server saves up to 150 waiting players or parties per queue. Any
  more wait for their turn.
- Each queue is stored on its own. For very busy games, split players over a
  few queues, for example one per region.
- If a lobby server crashes, its players can still be picked for up to 25
  seconds, so a match can start short. Use setRefill to fill the gap.
- Update all servers when you change queue settings. The server building the
  matches uses its own settings.


12. TESTING
-----------

Start a playtest in a published place, then run this on the server:

    print(require(game.ServerScriptService.TeleportSysTests)())

The tests copy the module a few times so each copy acts like its own server.
They use the real MemoryStoreService, and take about 20 seconds.

Teleports between your places also work in a Studio playtest. The place you
arrive in is the last saved version, not your unsaved changes.


13. CHANGING THE CODE
---------------------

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

To pick matches your own way, change planMatches in MatchBuilder. To store
players somewhere else, change TicketStore and MatchStore.


14. LICENSE
-----------

MIT. See the LICENSE file.
