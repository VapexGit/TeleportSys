--!strict

return table.freeze({
	-- teleports
	maxTeleportAttempts = 5,
	teleportRetryDelay = 1,
	teleportFloodDelay = 15,
	maxPlayersPerTeleport = 50,

	-- parties
	defaultMaxPartySize = 4,

	-- queue settings used when createQueue leaves them out
	defaultWaitTime = 30,
	defaultRatingRange = 100,
	defaultRatingGrowth = 10,

	-- building matches
	loopInterval = 0.1,
	minSecondsBetweenBuilds = 0.5,
	maxSecondsBetweenBuilds = 2,
	-- bigger queues are read less often to stay under the memory store limits
	ticketListsReadPerSecond = 200,
	maxTicketsPerBuild = 2000,
	-- one saved list can only hold 32 KB so extra players wait their turn
	maxTicketsPerServer = 200,
	builderLockLifetime = 12,
	minSecondsBetweenBuildRequests = 2,

	-- tickets
	ticketRefreshInterval = 8,
	minSecondsBetweenSaves = 0.5,
	-- tickets vanish after this if their server dies
	ticketLifetime = 25,
	-- how long an unfinished match can hold a ticket
	ticketClaimTimeout = 6,

	-- matches
	matchRecordLifetime = 900,
	matchReadAttempts = 5,
	refillInterval = 10,
	openMatchLifetime = 30,
	maxOpenMatchesPerBuild = 50,
	-- players who never show up lose their slot after this
	arrivalTimeout = 60,
})
