--!strict

export type TeleportSettings = {
	data: any?,
	reservedServerId: string?,
	jobId: string?,
}

export type QueueSettings = {
	placeId: number,
	minPlayers: number,
	maxPlayers: number,
	waitTime: number?,
	teams: number?,
	getRating: ((player: Player) -> number)?,
	ratingRange: number?,
	ratingGrowth: number?,
	rejoinTime: number?,
	getMatchData: ((userIds: { number }) -> any)?,
}

export type QueueStatus = "idle" | "waiting" | "matched"

export type QueueStats = {
	playersWaiting: number,
	averageWaitTime: number?,
}

export type DirectMatchSettings = {
	placeId: number,
	rejoinTime: number?,
	matchData: any?,
}

export type MatchRules = {
	teamCount: number,
	teamSize: number,
	minPlayers: number,
	waitTime: number,
	ratingRange: number,
	ratingGrowth: number,
}

-- everything a builder needs to know about a queue
export type MatchmakingSettings = {
	queueName: string,
	placeId: number,
	rules: MatchRules,
	rejoinTime: number,
	getMatchData: ((userIds: { number }) -> any)?,
}

-- one player or party waiting in a queue
export type Ticket = {
	ticketId: string,
	userIds: { number },
	rating: number,
	joinedAt: number,
	claimedByMatchId: string?,
	-- only filled in when a builder reads the queue
	serverId: string?,
}

export type RosterEntry = {
	team: number,
	addedAt: number,
}

export type MatchRecord = {
	matchId: string,
	queueName: string,
	placeId: number,
	createdAt: number,
	rejoinTime: number,
	matchData: any?,
	teamCount: number,
	teamSize: number,
	averageRating: number,
	isRefillOpen: boolean,
	roster: { [string]: RosterEntry },
}

-- lets a player who dropped out find their match again
export type RejoinTicket = {
	matchId: string,
	placeId: number,
}

-- a running match that wants more players
export type OpenMatch = {
	matchId: string,
	averageRating: number,
	freeSlotsByTeam: { number },
}

return nil
