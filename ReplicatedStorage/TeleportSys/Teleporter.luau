--!strict

local Players = game:GetService("Players")
local TeleportService = game:GetService("TeleportService")

local Config = require(script.Parent.Config)
local Signal = require(script.Parent.Signal)
local Types = require(script.Parent.Types)

type TeleportAttempt = { failureCount: number }

local RETRY_DELAY_BY_RESULT: { [Enum.TeleportResult]: number } = {
	[Enum.TeleportResult.Failure] = Config.teleportRetryDelay,
	[Enum.TeleportResult.Flooded] = Config.teleportFloodDelay,
}

local attemptByPlayer: { [Player]: TeleportAttempt } = {}

local Teleporter = {
	failed = Signal.new() :: Signal.Signal<Player, string>,
}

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

		local ok, result = pcall(function()
			return TeleportService:TeleportAsync(placeId, presentPlayers, teleportOptions)
		end)
		if ok then
			return true, nil
		end

		failureReason = tostring(result)
		if attemptNumber < Config.maxTeleportAttempts then
			task.wait(Config.teleportRetryDelay)
		end
	end
	return false, failureReason
end

function Teleporter.teleport(
	target: Player | { Player },
	placeId: number,
	settings: Types.TeleportSettings?
): (boolean, string?)
	local players: { Player } = if typeof(target) == "Instance" then { target } else target :: { Player }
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

	for _, player in players do
		attemptByPlayer[player] = { failureCount = 0 }
	end

	local ok, failureReason = startTeleport(placeId, players, teleportOptions)
	if not ok then
		for _, player in players do
			attemptByPlayer[player] = nil
		end
	end
	return ok, failureReason
end

local function onTeleportInitFailed(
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
	local failureReason = if errorMessage ~= "" then errorMessage else teleportResult.Name
	local retryDelay = RETRY_DELAY_BY_RESULT[teleportResult]
	if retryDelay and attempt.failureCount < Config.maxTeleportAttempts then
		task.wait(retryDelay)
		-- player left or a newer teleport took over
		if attemptByPlayer[player] ~= attempt then
			return
		end
		local ok, retryFailureReason = startTeleport(placeId, { player }, retryOptions)
		if ok then
			return
		end
		failureReason = retryFailureReason or failureReason
	end

	if attemptByPlayer[player] == attempt then
		attemptByPlayer[player] = nil
		Teleporter.failed:Fire(player, failureReason)
	end
end

TeleportService.TeleportInitFailed:Connect(onTeleportInitFailed :: any)

Players.PlayerRemoving:Connect(function(player)
	attemptByPlayer[player] = nil
end)

return Teleporter
