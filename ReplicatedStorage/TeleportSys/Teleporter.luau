--!strict

local Players = game:GetService("Players")
local TeleportService = game:GetService("TeleportService")

local Config = require(script.Parent.Config)
local Signal = require(script.Parent.Signal)
local Types = require(script.Parent.Types)

type TeleportAttempt = {
	-- everyone from the same teleport call shares this number
	groupNumber: number,
	failureCount: number,
	startCount: number,
}

type RetryGroup = {
	placeId: number,
	teleportOptions: TeleportOptions,
	attemptByPlayer: { [Player]: TeleportAttempt },
}

local attemptByPlayer: { [Player]: TeleportAttempt } = {}
local retryGroupByKey: { [string]: RetryGroup } = {}
local lastGroupNumber = 0

local Teleporter = {
	failed = Signal.new() :: Signal.Signal<Player, string>,
}

-- swapped out by the tests
function Teleporter._teleportAsync(placeId: number, players: { Player }, teleportOptions: TeleportOptions)
	TeleportService:TeleportAsync(placeId, players, teleportOptions)
end

local function giveUp(player: Player, attempt: TeleportAttempt, failureReason: string)
	if attemptByPlayer[player] == attempt then
		attemptByPlayer[player] = nil
		Teleporter.failed:Fire(player, failureReason)
	end
end

-- frees players when Roblox never says if the teleport worked
local function watchForTimeout(player: Player, attempt: TeleportAttempt)
	attempt.startCount += 1
	local startNumber = attempt.startCount
	task.delay(Config.teleportTimeout, function()
		if attempt.startCount == startNumber then
			giveUp(player, attempt, "teleport timed out")
		end
	end)
end

local function startTeleport(placeId: number, players: { Player }, teleportOptions: TeleportOptions): (boolean, string?)
	local failureReason: string? = nil
	for attemptNumber = 1, Config.maxTeleportAttempts do
		local presentPlayers = {}
		for _, player in players do
			if player.Parent then
				table.insert(presentPlayers, player)
			end
		end
		if #presentPlayers == 0 then
			return false, "players left"
		end

		local ok, result: any = pcall(Teleporter._teleportAsync :: any, placeId, presentPlayers, teleportOptions)
		if ok then
			for _, player in presentPlayers do
				local attempt = attemptByPlayer[player]
				if attempt then
					watchForTimeout(player, attempt)
				end
			end
			return true, nil
		end

		failureReason = tostring(result)
		if attemptNumber < Config.maxTeleportAttempts then
			task.wait(Config.teleportRetryDelay * attemptNumber)
		end
	end
	return false, failureReason
end

function Teleporter.teleport(
	playerOrPlayers: Player | { Player },
	placeId: number,
	settings: Types.TeleportSettings?
): (boolean, string?)
	local players: { Player } = if typeof(playerOrPlayers) == "Instance"
		then { playerOrPlayers :: Player }
		else playerOrPlayers :: { Player }
	if #players == 0 then
		return false, "no players"
	elseif #players > Config.maxPlayersPerTeleport then
		return false, `more than {Config.maxPlayersPerTeleport} players`
	end

	local teleportOptions = Instance.new("TeleportOptions")
	if settings then
		if settings.reservedServerId and settings.jobId then
			return false, "use reservedServerId or jobId, not both"
		end
		if settings.reservedServerId then
			teleportOptions.ReservedServerId = settings.reservedServerId
		elseif settings.jobId then
			teleportOptions.ServerInstanceId = settings.jobId
		end
		if settings.data ~= nil then
			teleportOptions:SetTeleportData(settings.data)
		end
	end

	lastGroupNumber += 1
	local startedAttemptByPlayer: { [Player]: TeleportAttempt } = {}
	for _, player in players do
		local attempt = { groupNumber = lastGroupNumber, failureCount = 0, startCount = 0 }
		attemptByPlayer[player] = attempt
		startedAttemptByPlayer[player] = attempt
	end

	local ok, failureReason = startTeleport(placeId, players, teleportOptions)
	if not ok then
		for player, attempt in startedAttemptByPlayer do
			-- a newer teleport may own this player by now
			if attemptByPlayer[player] == attempt then
				attemptByPlayer[player] = nil
			end
		end
	end
	return ok, failureReason
end

-- studio cannot read the server id so the match id also travels with the player
function Teleporter.getMatchSettings(matchId: string): Types.TeleportSettings
	return { reservedServerId = matchId, data = { teleportSysMatchId = matchId } }
end

local function retryTogether(groupKey: string)
	local retryGroup = retryGroupByKey[groupKey]
	retryGroupByKey[groupKey] = nil

	local players: { Player } = {}
	for player, attempt in retryGroup.attemptByPlayer do
		-- skip players who left or started a newer teleport
		if attemptByPlayer[player] == attempt then
			table.insert(players, player)
		end
	end
	if #players == 0 then
		return
	end

	local ok, failureReason = startTeleport(retryGroup.placeId, players, retryGroup.teleportOptions)
	if not ok then
		for _, player in players do
			giveUp(player, retryGroup.attemptByPlayer[player], failureReason or "teleport failed")
		end
	end
end

local function getRetryDelay(teleportResult: Enum.TeleportResult, failureCount: number): number?
	if teleportResult == Enum.TeleportResult.Flooded then
		return Config.teleportFloodDelay
	elseif teleportResult == Enum.TeleportResult.Failure then
		return Config.teleportRetryDelay * 2 ^ (failureCount - 1)
	end
	return nil
end

-- this fires once per player so failed groups are collected first
function Teleporter._onTeleportInitFailed(
	player: Player,
	teleportResult: Enum.TeleportResult,
	errorMessage: string,
	placeId: number,
	retryOptions: TeleportOptions
)
	local attempt = attemptByPlayer[player]
	if not attempt or teleportResult == Enum.TeleportResult.IsTeleporting then
		return
	end

	attempt.failureCount += 1
	-- the timeout should not end a retry that is still waiting
	attempt.startCount += 1
	local retryDelay = getRetryDelay(teleportResult, attempt.failureCount)
	if not retryDelay or attempt.failureCount >= Config.maxTeleportAttempts then
		giveUp(player, attempt, if errorMessage ~= "" then errorMessage else teleportResult.Name)
		return
	end

	local groupKey = `{attempt.groupNumber}_{teleportResult.Name}_{attempt.failureCount}`
	local retryGroup = retryGroupByKey[groupKey]
	if not retryGroup then
		retryGroup = { placeId = placeId, teleportOptions = retryOptions, attemptByPlayer = {} }
		retryGroupByKey[groupKey] = retryGroup
		task.delay(retryDelay, retryTogether, groupKey)
	end
	retryGroup.attemptByPlayer[player] = attempt
end

TeleportService.TeleportInitFailed:Connect(Teleporter._onTeleportInitFailed :: any)

Players.PlayerRemoving:Connect(function(player)
	attemptByPlayer[player] = nil
end)

return Teleporter
