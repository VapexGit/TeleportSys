--!strict

local MemoryStoreService = game:GetService("MemoryStoreService")

local AsyncUtil = require(script.Parent.AsyncUtil)
local Config = require(script.Parent.Config)
local Types = require(script.Parent.Types)

type MatchRecord = Types.MatchRecord
type OpenMatch = Types.OpenMatch

local recordMap = MemoryStoreService:GetHashMap("TeleportSys_Matches")
local rejoinMap = MemoryStoreService:GetHashMap("TeleportSys_Rejoins")

local MatchStore = {}

local function getOpenMatchMap(queueName: string): MemoryStoreSortedMap
	return MemoryStoreService:GetSortedMap(`TeleportSys_OpenMatches_{queueName}`)
end

function MatchStore.getRecord(matchId: string): (boolean, MatchRecord?)
	return AsyncUtil.tryCall("Reading a match", function()
		return recordMap:GetAsync(matchId)
	end)
end

function MatchStore.saveRecord(record: MatchRecord): boolean
	return (AsyncUtil.tryCall("Saving a match", function()
		return recordMap:SetAsync(record.matchId, record, Config.matchRecordLifetime)
	end))
end

-- returns the saved record or nil if the change was turned down
function MatchStore.updateRecord(
	matchId: string,
	changeRecord: (currentRecord: MatchRecord?) -> MatchRecord?
): MatchRecord?
	local savedRecord: MatchRecord? = nil
	local ok = AsyncUtil.tryCall("Updating a match", function()
		recordMap:UpdateAsync(matchId, function(currentRecord)
			savedRecord = changeRecord(currentRecord)
			return savedRecord
		end, Config.matchRecordLifetime)
		return nil
	end)
	return if ok then savedRecord else nil
end

function MatchStore.removeRecord(matchId: string)
	AsyncUtil.tryCall("Removing a match", function()
		recordMap:RemoveAsync(matchId)
		return nil
	end)
end

function MatchStore.saveRejoinTicket(userId: number, rejoinTicket: Types.RejoinTicket, lifetime: number)
	AsyncUtil.tryCall("Saving a rejoin", function()
		return rejoinMap:SetAsync(tostring(userId), rejoinTicket, lifetime)
	end)
end

function MatchStore.getRejoinTicket(userId: number): (boolean, Types.RejoinTicket?)
	return AsyncUtil.tryCall("Reading a rejoin", function()
		return rejoinMap:GetAsync(tostring(userId))
	end)
end

function MatchStore.saveOpenMatch(queueName: string, openMatch: OpenMatch)
	AsyncUtil.tryCall("Saving open slots", function()
		return getOpenMatchMap(queueName):SetAsync(openMatch.matchId, openMatch, Config.openMatchLifetime)
	end)
end

function MatchStore.removeOpenMatch(queueName: string, matchId: string)
	AsyncUtil.tryCall("Removing open slots", function()
		getOpenMatchMap(queueName):RemoveAsync(matchId)
		return nil
	end)
end

function MatchStore.readOpenMatches(queueName: string): { OpenMatch }
	local ok, items = AsyncUtil.tryCall("Reading open matches", function()
		return getOpenMatchMap(queueName):GetRangeAsync(Enum.SortDirection.Ascending, Config.maxOpenMatchesPerBuild)
	end)
	local openMatches: { OpenMatch } = {}
	if ok then
		for _, item in items do
			table.insert(openMatches, item.value)
		end
	end
	return openMatches
end

return MatchStore
