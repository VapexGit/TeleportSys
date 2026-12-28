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
}

export type QueueStatus = "idle" | "waiting" | "matched"

export type MatchRules = {
	teamCount: number,
	teamSize: number,
	minPlayers: number,
	waitTime: number,
	ratingRange: number,
	ratingGrowth: number,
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
	teamCount: number,
	teamSize: number,
	averageRating: number,
	isRefillOpen: boolean,
	roster: { [string]: RosterEntry },
}

-- a running match that wants more players
export type OpenMatch = {
	matchId: string,
	averageRating: number,
	freeSlotsByTeam: { number },
}

return nil
