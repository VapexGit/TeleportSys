--!strict

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TextChatService = game:GetService("TextChatService")

local TeleportSys = require(ReplicatedStorage.TeleportSys)

local queue = TeleportSys.createQueue("Example", {
	placeId = game.PlaceId,
	minPlayers = 2,
	maxPlayers = 4,
	teams = 2,
	waitTime = 15,
})

local function setStat(player: Player, name: string, value: string)
	local stats = (player:FindFirstChild("leaderstats") or Instance.new("Folder")) :: Instance
	stats.Name = "leaderstats"
	local stat = (stats:FindFirstChild(name) or Instance.new("StringValue")) :: StringValue
	stat.Name = name
	stat.Value = value
	stat.Parent = stats
	stats.Parent = player
end

local function addCommand(name: string, callback: (player: Player) -> ())
	local command = Instance.new("TextChatCommand")
	command.Name = `TeleportSys_{name}`
	command.PrimaryAlias = `/{name}`
	command.Triggered:Connect(function(source)
		local player = Players:GetPlayerByUserId(source.UserId)
		if player then
			callback(player)
		end
	end)
	command.Parent = TextChatService
end

local function onPlayerAdded(player: Player)
	setStat(player, "Queue", "idle")
	local match = TeleportSys.getMatch(player)
	if match then
		setStat(player, "Queue", "in match")
		setStat(player, "Team", tostring(match:getTeam(player)))
		match:setRefill(true)
	end
end

addCommand("play", function(player)
	local ok, reason = queue:join(TeleportSys.getParty(player) or player)
	if not ok then
		setStat(player, "Queue", reason or "failed")
	end
end)

addCommand("leave", function(player)
	queue:leave(player)
end)

queue.statusChanged:Connect(function(player, status)
	setStat(player, "Queue", status)
end)

Players.PlayerAdded:Connect(onPlayerAdded)
for _, player in Players:GetPlayers() do
	task.spawn(onPlayerAdded, player)
end
