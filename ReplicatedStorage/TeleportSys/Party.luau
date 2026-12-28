--!strict

local Players = game:GetService("Players")
local SocialService = game:GetService("SocialService")

local Config = require(script.Parent.Config)
local Signal = require(script.Parent.Signal)

local Party = {
	invited = Signal.new() :: Signal.Signal<Player, any>,
}
Party.__index = Party

type Fields = {
	leader: Player,
	maxSize: number,
	changed: Signal.Signal<{ Player }>,
	_members: { Player },
	_inviteEndsAtByUserId: { [number]: number },
}

export type Party = typeof(setmetatable({} :: Fields, Party))

local partyByPlayer: { [Player]: Party } = {}

function Party.new(leader: Player, maxSize: number?): (Party?, string?)
	if not leader.Parent then
		return nil, "player left"
	elseif partyByPlayer[leader] then
		return nil, "already in a party"
	end

	local self = setmetatable({
		leader = leader,
		maxSize = maxSize or Config.defaultMaxPartySize,
		changed = Signal.new() :: Signal.Signal<{ Player }>,
		_members = { leader },
		_inviteEndsAtByUserId = {},
	} :: Fields, Party)
	partyByPlayer[leader] = self
	return self, nil
end

function Party.fromRoblox(player: Player): (Party?, string?)
	if player.PartyId == "" then
		return nil, "not in a Roblox party"
	end

	local ok, members = pcall(function()
		return SocialService:GetPlayersByPartyId(player.PartyId) :: { Player }
	end)
	if not ok then
		return nil, tostring(members)
	end

	local party, reason = Party.new(player, math.max(#members, Config.defaultMaxPartySize))
	if not party then
		return nil, reason
	end
	for _, member in members do
		if member ~= player then
			party:add(member)
		end
	end
	return party, nil
end

function Party.get(player: Player): Party?
	return partyByPlayer[player]
end

function Party.getPlayers(self: Party): { Player }
	return table.clone(self._members)
end

function Party.add(self: Party, player: Player): (boolean, string?)
	if #self._members == 0 then
		return false, "party is disbanded"
	elseif not player.Parent then
		return false, "player left"
	elseif partyByPlayer[player] then
		return false, "already in a party"
	elseif #self._members >= self.maxSize then
		return false, "party is full"
	end

	self._inviteEndsAtByUserId[player.UserId] = nil
	table.insert(self._members, player)
	partyByPlayer[player] = self
	self.changed:Fire(self:getPlayers())
	return true, nil
end

function Party.invite(self: Party, player: Player): (boolean, string?)
	if #self._members == 0 then
		return false, "party is disbanded"
	elseif not player.Parent then
		return false, "player left"
	elseif partyByPlayer[player] then
		return false, "already in a party"
	elseif self:_isInvited(player) then
		return false, "already invited"
	end
	self._inviteEndsAtByUserId[player.UserId] = os.clock() + Config.partyInviteLifetime
	Party.invited:Fire(player, self)
	return true, nil
end

function Party.acceptInvite(self: Party, player: Player): (boolean, string?)
	if not self:_isInvited(player) then
		return false, "no invite"
	end
	return self:add(player)
end

function Party.declineInvite(self: Party, player: Player)
	self._inviteEndsAtByUserId[player.UserId] = nil
end

function Party._isInvited(self: Party, player: Player): boolean
	return (self._inviteEndsAtByUserId[player.UserId] or 0) > os.clock()
end

function Party.remove(self: Party, player: Player): boolean
	local memberIndex = table.find(self._members, player)
	if not memberIndex then
		return false
	end

	table.remove(self._members, memberIndex)
	partyByPlayer[player] = nil
	if player == self.leader and self._members[1] then
		self.leader = self._members[1]
	end
	self.changed:Fire(self:getPlayers())
	return true
end

function Party.setLeader(self: Party, player: Player): boolean
	if not table.find(self._members, player) then
		return false
	end
	self.leader = player
	return true
end

function Party.disband(self: Party)
	for _, player in self._members do
		partyByPlayer[player] = nil
	end
	table.clear(self._members)
	self.changed:Fire({})
	self.changed:Clear()
end

Players.PlayerRemoving:Connect(function(player)
	local party = partyByPlayer[player]
	if party then
		party:remove(player)
	end
end)

return Party
