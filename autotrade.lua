-- Auto Trade (Crop a Tree): multiple givers, one receiver.
-- Run the same CONFIG on every account in the same server.
-- Only listed usernames / numeric UserIds are trusted (not DisplayName).
-- Stop: getgenv().AutoTrade.stop()
-- AutoTrade Main Core (Loader-compatible; Storm removed)
-- Run the CONFIG loader first. This file reads getgenv().AutoTradeConfig.

local runtime = (type(getgenv) == "function" and getgenv()) or _G
local CONFIG = runtime.AutoTradeConfig
if type(CONFIG) ~= "table" then
    warn("[AutoTrade] Missing AutoTradeConfig. Run the CONFIG loader first.")
    return
end

local requiredTables = { "givers", "fruits", "travel" }
for _, key in ipairs(requiredTables) do
    if type(CONFIG[key]) ~= "table" then
        warn("[AutoTrade] Invalid AutoTradeConfig: " .. key .. " must be a table.")
        return
    end
end

if type(CONFIG.receiver) ~= "string" or CONFIG.receiver == "" then
    warn("[AutoTrade] Invalid AutoTradeConfig: receiver is missing.")
    return
end

if #CONFIG.givers == 0 then
    warn("[AutoTrade] Invalid AutoTradeConfig: givers is empty.")
    return
end


local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local PathfindingService = game:GetService("PathfindingService")
local localPlayer = Players.LocalPlayer
while not localPlayer do
    task.wait(0.1)
    localPlayer = Players.LocalPlayer
end

if type(runtime.AutoTrade) == "table" and type(runtime.AutoTrade.stop) == "function" then
    pcall(runtime.AutoTrade.stop)
end
local state = { alive = true }
runtime.AutoTrade = state

local function log(...)
    if CONFIG.debug then print("[AutoTrade]", ...) end
end

function state.stop()
    state.alive = false
    if state.conn then
        state.conn:Disconnect()
        state.conn = nil
    end
    local char = localPlayer.Character
    local humanoid = char and char:FindFirstChildOfClass("Humanoid")
    if humanoid then humanoid:Move(Vector3.zero) end
end

local function identity(entry)
    if type(entry) == "number" then return "id:" .. tostring(entry) end
    return "name:" .. string.lower(tostring(entry))
end

local function matches(player, entry)
    if not player then return false end
    if type(entry) == "number" then return player.UserId == entry end
    return string.lower(player.Name) == string.lower(tostring(entry))
end

local function findPlayer(entry)
    for _, player in ipairs(Players:GetPlayers()) do
        if matches(player, entry) then return player end
    end
end

local function giverEntry(player)
    for _, entry in ipairs(CONFIG.givers) do
        if matches(player, entry) then return entry end
    end
end

local unique = {}
for _, entry in ipairs(CONFIG.givers) do
    local key = identity(entry)
    if unique[key] or key == identity(CONFIG.receiver) then
        log("Duplicate/invalid account configuration")
        state.stop()
        return
    end
    unique[key] = true
end
local isReceiver = matches(localPlayer, CONFIG.receiver)
local isGiver = giverEntry(localPlayer) ~= nil
if isReceiver == isGiver then state.stop(); return end
local role = isReceiver and "receiver" or "giver"

local totals = { trades = 0, points = 0, chocolate = 0, fruits = 0 }
local completedByGiver = {}


-- Shared rendezvous: use the game's Travel RemoteEvent to go to Trees.
-- No farm ownership / Spawn proximity requirement.
local function rootOf(player)
    local char = player and player.Character
    return char and char:FindFirstChild("HumanoidRootPart")
end

local function distanceTo(player)
    local a, b = rootOf(localPlayer), rootOf(player)
    return a and b and (a.Position - b.Position).Magnitude or math.huge
end

local tradeState = nil
local pending = nil
local settling = false
local currentTrade = nil
local closedTrades = {}
local lastTradeAt = os.clock()
local plan = { points = 0, chocolate = 0 }
local remotes = ReplicatedStorage:WaitForChild("EggGame"):WaitForChild("Remotes")
local remote = remotes:WaitForChild("Trade")

local travelCharacter = nil
local travelSentAt = nil
local nextTravelAt = 0
local travelReady = false
local lastMoveAt = -math.huge
local previousPosition = nil
local stuckTicks = 0
local pathWaypoints = nil
local pathIndex = 1
local pathTarget = nil
local pathExpires = 0
local moving = false

local function status(message)
    if state.status ~= message then
        state.status = message
        log(message)
    end
end

local function resetPath()
    pathWaypoints = nil
    pathIndex = 1
    pathTarget = nil
    pathExpires = 0
    previousPosition = nil
    stuckTicks = 0
end

local function stopMoving()
    if moving then
        local root = rootOf(localPlayer)
        local char = localPlayer.Character
        local humanoid = char and char:FindFirstChildOfClass("Humanoid")
        if root and humanoid then humanoid:MoveTo(root.Position) end
    end
    moving = false
    resetPath()
end

local function ensureTravel()
    if not state.alive or tradeState or pending or settling then return false end
    local char = localPlayer.Character
    local root = rootOf(localPlayer)
    local humanoid = char and char:FindFirstChildOfClass("Humanoid")
    if not root or not humanoid or humanoid.Health <= 0 then
        travelReady = false
        status("Waiting for character")
        return false
    end
    if travelCharacter ~= char then
        travelCharacter = char
        travelSentAt = nil
        nextTravelAt = 0
        travelReady = false
        stopMoving()
    end
    if not CONFIG.travel.enabled then
        travelReady = true
        return true
    end
    if travelSentAt == nil then
        if os.clock() < nextTravelAt then return false end
        nextTravelAt = os.clock() + CONFIG.travel.retrySeconds
        local event = remotes:FindFirstChild("Travel")
        if not event or not event:IsA("RemoteEvent") then
            status("Waiting for Travel RemoteEvent")
            return false
        end
        status("Travel to " .. CONFIG.travel.destination)
        local ok = pcall(function()
            event:FireServer(CONFIG.travel.destination)
        end)
        if not ok then
            status("Travel call failed; retrying")
            return false
        end
        -- FireServer has no delivery confirmation. Wait for the usual relocation,
        -- then verify proximity separately before requesting or accepting trade.
        travelSentAt = os.clock()
        return false
    end
    if os.clock() - travelSentAt < CONFIG.travel.settleSeconds then return false end
    travelReady = true
    return true
end

local function moveTowards(receiver)
    if not state.alive or tradeState or pending or settling or not CONFIG.travel.autoWalk then return end
    local now = os.clock()
    if now - lastMoveAt < CONFIG.travel.moveInterval then return end
    lastMoveAt = now
    local root, target = rootOf(localPlayer), rootOf(receiver)
    local char = localPlayer.Character
    local humanoid = char and char:FindFirstChildOfClass("Humanoid")
    if not root or not target or not humanoid or humanoid.Health <= 0 then return end

    local destination = target.Position
    if previousPosition and (root.Position - previousPosition).Magnitude < 1 then
        stuckTicks += 1
    else
        stuckTicks = 0
    end
    previousPosition = root.Position

    -- Prefer direct walking at short range; use a complete cached path if blocked.
    if pathWaypoints and (now >= pathExpires or not pathTarget
        or (destination - pathTarget).Magnitude > 6 or stuckTicks >= 4) then
        pathWaypoints = nil
        pathIndex = 1
    end
    if not pathWaypoints and stuckTicks >= 2 then
        local ok, path = pcall(function()
            local route = PathfindingService:CreatePath()
            route:ComputeAsync(root.Position, destination)
            return route
        end)
        if not state.alive or tradeState or pending or settling or not root.Parent then return end
        if ok and path.Status == Enum.PathStatus.Success then
            pathWaypoints = path:GetWaypoints()
            pathIndex = 1
            pathTarget = destination
            pathExpires = os.clock() + 8
            stuckTicks = 0
        end
    end
    if pathWaypoints then
        while pathIndex <= #pathWaypoints and (root.Position - pathWaypoints[pathIndex].Position).Magnitude <= 3 do
            pathIndex += 1
        end
        local waypoint = pathWaypoints[pathIndex]
        if waypoint then
            destination = waypoint.Position
            if waypoint.Action == Enum.PathWaypointAction.Jump then humanoid.Jump = true end
        else
            pathWaypoints = nil
        end
    end
    humanoid:MoveTo(destination)
    moving = true
end

local function readyToTrade(receiver)
    if not state.alive or not receiver or not rootOf(localPlayer) or not rootOf(receiver) then
        status("Waiting for receiver")
        return false
    end
    state.lastDistance = distanceTo(receiver)
    if state.lastDistance > CONFIG.travel.tradeDistance then
        status("Moving toward receiver")
        moveTowards(receiver)
        return false
    end
    stopMoving()
    status("Receiver in range")
    return true
end

local function attr(name)
    return math.max(0, math.floor(tonumber(localPlayer:GetAttribute(name)) or 0))
end
local function countItems(offer)
    if type(offer) ~= "table" then return 0 end
    return #(offer.pets or {}) + #(offer.eggs or {}) + #(offer.fruits or {})
end
local function coins(offer)
    offer = type(offer) == "table" and offer or {}
    return tonumber(offer.points) or 0, tonumber(offer.chocolate) or 0
end
local function amountToGive(setting, have, keep)
    local available = math.max(0, have - keep)
    if setting == "all" then return available end
    return math.min(available, math.max(0, math.floor(tonumber(setting) or 0)))
end

local function cancel()
    if currentTrade and not currentTrade.cancelled then
        currentTrade.cancelled = true
        remote:FireServer("cancel")
    end
end

-- ===== fruits =====
local FRUITS = CONFIG.fruits
local MAX_ITEMS = 8 -- the game's Trade.MaxItems (pets + eggs + fruits per offer)

local wantMutation = {}
for _, name in ipairs(FRUITS.mutations or {}) do wantMutation[string.lower(name)] = true end

local function isNormal(mutation)
    return mutation == nil or mutation == "" or string.lower(tostring(mutation)) == "normal"
end

local function ruleMatches(fruit, mutation, rule)
    if string.lower(tostring(fruit)) ~= string.lower(rule.fruit) then return false end
    if rule.mutation == nil or isNormal(rule.mutation) then return isNormal(mutation) end
    return string.lower(tostring(mutation)) == string.lower(rule.mutation)
end

local function fruitTools(secured)
    local list = {}
    -- Build the container list explicitly: ipairs stops at the first nil entry.
    local backpack = localPlayer:FindFirstChildOfClass("Backpack")
    local character = localPlayer.Character
    if backpack then
        for _, tool in ipairs(backpack:GetChildren()) do
            if tool:IsA("Tool") and typeof(tool:GetAttribute("Fruit")) == "string"
                and (not secured or tool:GetAttribute("Secured") == true) then
                table.insert(list, tool)
            end
        end
    end
    if character then
        for _, tool in ipairs(character:GetChildren()) do
            if tool:IsA("Tool") and typeof(tool:GetAttribute("Fruit")) == "string"
                and (not secured or tool:GetAttribute("Secured") == true) then
                table.insert(list, tool)
            end
        end
    end
    return list
end

function countAllFruitTools() return #fruitTools(false) end

-- giver: all fruits matching mutation and Giant, regardless of fruit name or Secured state (max 8 per trade)
local wantedFruitNames = {}
for _, name in ipairs(FRUITS.names or {}) do
    wantedFruitNames[string.lower(tostring(name))] = true
end

local function pickGiveFruits()
    local picked = {}
    if not FRUITS.enabled then return picked end
    local scanned, nameMatches, mutationMatches, giantMatches = 0, 0, 0, 0
    local allFruitTools = fruitTools(false)
    for _, tool in ipairs(allFruitTools) do
        scanned += 1
        local fruit = tostring(tool:GetAttribute("Fruit") or "")
        local mutation = tool:GetAttribute("Mutation")
        local giant = tonumber(tool:GetAttribute("Giant"))
        local nameOk = next(wantedFruitNames) == nil or wantedFruitNames[string.lower(fruit)] == true
        local mutationOk = type(mutation) == "string" and wantMutation[string.lower(mutation)] == true
        local giantOk = FRUITS.minGiant == nil or (giant ~= nil and giant >= FRUITS.minGiant)
        if nameOk then nameMatches += 1 end
        if nameOk and mutationOk then mutationMatches += 1 end
        if nameOk and mutationOk and giantOk then
            giantMatches += 1
            table.insert(picked, tool)
            if #picked >= MAX_ITEMS then break end
        elseif CONFIG.debug then
            log("Skip fruit", fruit, "Mutation=", tostring(mutation), "Giant=", tostring(giant),
                "NameOK=", tostring(nameOk),
                "MutationOK=", tostring(mutationOk), "GiantOK=", tostring(giantOk))
        end
    end
    if CONFIG.debug then
        log("Giver fruit scan", "tools=", scanned, "name=", nameMatches,
            "mutation=", mutationMatches,
            "eligible=", giantMatches, "selected=", #picked)
    end
    return picked
end

-- receiver: the plain fruits to give back in this trade
local function pickGiveBack()
    local picked, used = {}, {}
    if not FRUITS.enabled then return picked end
    for _, rule in ipairs(FRUITS.giveBack or {}) do
        local need = rule.count or 1
        for _, tool in ipairs(fruitTools(true)) do
            if need <= 0 or #picked >= MAX_ITEMS then break end
            if not used[tool] and ruleMatches(tool:GetAttribute("Fruit"), tool:GetAttribute("Mutation"), rule) then
                used[tool] = true
                table.insert(picked, tool)
                need -= 1
            end
        end
    end
    return picked
end

local giveBackTotal = 0
for _, rule in ipairs(FRUITS.giveBack or {}) do giveBackTotal += rule.count or 1 end
if not FRUITS.enabled then giveBackTotal = 0 end

-- the same tools, nothing else, in an offer list from the server state
local function sameTools(offerFruits, tools)
    offerFruits = offerFruits or {}
    if #offerFruits ~= #tools then return false end
    local set = {}
    for _, tool in ipairs(tools) do set[tool] = true end
    for _, entry in ipairs(offerFruits) do
        if not (entry.Tool and set[entry.Tool]) then return false end
    end
    return true
end

local function noPetsOrEggs(offer)
    return type(offer) ~= "table" or (#(offer.pets or {}) == 0 and #(offer.eggs or {}) == 0)
end

-- giver side: the receiver may only offer the configured plain fruits (within their counts)
local function receiverOfferAllowed(theirs)
    if type(theirs) ~= "table" then return true end
    local points, chocolate = coins(theirs)
    if points ~= 0 or chocolate ~= 0 or not noPetsOrEggs(theirs) then return false end
    local left = {}
    for i, rule in ipairs(FRUITS.giveBack or {}) do left[i] = rule.count or 1 end
    for _, entry in ipairs(theirs.fruits or {}) do
        local matched = false
        for i, rule in ipairs(FRUITS.giveBack or {}) do
            if left[i] > 0 and ruleMatches(entry.Fruit, entry.Mutation, rule) then
                left[i] -= 1
                matched = true
                break
            end
        end
        if not matched then return false end
    end
    return true
end

-- receiver side: the giver may only offer coins and fruits that pass the mutation / Giant filter
local function giverOfferAllowed(theirs)
    if type(theirs) ~= "table" then return true end
    if not noPetsOrEggs(theirs) then return false end
    for _, entry in ipairs(theirs.fruits or {}) do
        if not (type(entry.Mutation) == "string" and wantMutation[string.lower(entry.Mutation)]) then return false end
        if entry.Giant ~= nil and (tonumber(entry.Giant) or 0) < (FRUITS.minGiant or 0) then return false end
    end
    return true
end

local function giverStep(s, t)
    if t.cancelled then return end
    local receiver = findPlayer(CONFIG.receiver)
    if not receiver or tonumber(s.partner) ~= receiver.UserId then cancel(); return end
    if not receiverOfferAllowed(s.theirs) then cancel(); return end
    local theirsFruits = #((s.theirs or {}).fruits or {})
    local points, chocolate = coins(s.mine)
    local mineFruits = (s.mine or {}).fruits
    local valid = points == plan.points and chocolate == plan.chocolate
        and noPetsOrEggs(s.mine) and sameTools(mineFruits, plan.fruits)
    if s.countdown ~= nil then
        if valid then
            t.sawCountdown = true
            t.expectedPoints, t.expectedChocolate = points, chocolate
            t.fruitTools, t.expectedFruitsIn = plan.fruits, theirsFruits
        end
        return
    end
    if not valid then
        t.validSince = nil
        if os.clock() - t.lastOfferAt < 0.6 then return end
        t.offerAttempts += 1
        if t.offerAttempts > 6 then cancel(); return end
        t.lastOfferAt = os.clock()
        remote:FireServer("offer", { points = plan.points, chocolate = plan.chocolate, pets = {}, eggs = {}, fruits = plan.fruits })
    elseif not s.readyMine and os.clock() - t.lastReadyAt >= 0.7 then
        t.validSince = t.validSince or os.clock()
        -- give the receiver a few seconds to put the plain fruits back before confirming
        if theirsFruits < giveBackTotal and os.clock() - t.validSince < 6 then return end
        t.lastReadyAt = os.clock()
        remote:FireServer("ready", true, { points = plan.points, chocolate = plan.chocolate })
    end
end

local function receiverStep(s, t)
    if t.cancelled then return end
    local userId = tonumber(s.partner)
    local giver = userId and Players:GetPlayerByUserId(userId)
    if not giverEntry(giver) then cancel(); return end
    local minePoints, mineChocolate = coins(s.mine)
    local points, chocolate = coins(s.theirs)
    local theirsFruits = #((s.theirs or {}).fruits or {})
    -- Receiver gives away nothing except the planned plain fruits.
    t.giveBack = t.giveBack or pickGiveBack()
    local mineFruits = (s.mine or {}).fruits or {}
    local mineOk = minePoints == 0 and mineChocolate == 0 and noPetsOrEggs(s.mine)
    if mineOk and #mineFruits > 0 then
        local set = {}
        for _, tool in ipairs(t.giveBack) do set[tool] = true end
        for _, entry in ipairs(mineFruits) do
            if not (entry.Tool and set[entry.Tool]) then mineOk = false end
        end
    end
    if not mineOk or not giverOfferAllowed(s.theirs) or points < 0 or chocolate < 0 then
        cancel(); return
    end
    if s.countdown ~= nil then
        if points + chocolate + theirsFruits > 0 then
            t.sawCountdown = true
            t.expectedPoints, t.expectedChocolate = points, chocolate
            t.expectedFruitsIn, t.expectedFruitsOut = theirsFruits, #mineFruits
        end
        return
    end
    if points + chocolate + theirsFruits <= 0 then return end
    if #mineFruits ~= #t.giveBack then
        if os.clock() - t.lastOfferAt < 0.6 then return end
        t.offerAttempts += 1
        if t.offerAttempts > 6 then cancel(); return end
        t.lastOfferAt = os.clock()
        remote:FireServer("offer", { points = 0, chocolate = 0, pets = {}, eggs = {}, fruits = t.giveBack })
    elseif s.readyTheirs and not s.readyMine and os.clock() - t.lastReadyAt >= 0.7 then
        t.lastReadyAt = os.clock()
        remote:FireServer("ready", true, { points = 0, chocolate = 0 })
    end
end

state.conn = remote.OnClientEvent:Connect(function(kind, a)
    if not state.alive then return end
    if kind == "requested" and type(a) == "number" then
        local requester = Players:GetPlayerByUserId(a)
        local allowed = role == "receiver" and giverEntry(requester)
        local accepted = allowed and travelReady and not tradeState and not pending and not settling
            and distanceTo(requester) <= CONFIG.travel.tradeDistance
        if accepted then
            pending = { partner = a, since = os.clock() }
            stopMoving()
        end
        -- A busy receiver rejects other requests. Givers retry with jitter.
        remote:FireServer("answer", a, not not accepted)
    elseif kind == "state" and type(a) == "table" then
        if not currentTrade then
            stopMoving()
            local partner = tonumber(a.partner)
            local player = partner and Players:GetPlayerByUserId(partner)
            currentTrade = {
                partner = partner,
                giverKey = role == "receiver" and giverEntry(player) and identity(giverEntry(player)) or nil,
                pointsBefore = attr("TimePoints"),
                chocolateBefore = attr("Chocolate"),
                fruitsBefore = countAllFruitTools(),
                expectedPoints = 0,
                expectedChocolate = 0,
                sawCountdown = false,
                offerAttempts = 0,
                lastOfferAt = -math.huge,
                lastReadyAt = -math.huge,
                startedAt = os.clock(),
            }
            if role == "receiver" and pending and pending.partner ~= partner then
                tradeState = a
                cancel()
                return
            end
        end
        pending = nil
        tradeState = a
        lastTradeAt = os.clock()
        if role == "giver" then giverStep(a, currentTrade) else receiverStep(a, currentTrade) end
    elseif kind == "closed" then
        if currentTrade then
            table.insert(closedTrades, currentTrade)
            settling = true
        end
        currentTrade, tradeState, pending = nil, nil, nil
        lastTradeAt = os.clock()
    end
end)

-- Each actual trade gets its own snapshot. Reject additional incoming trades
-- until settlement completes, so two givers cannot overwrite a snapshot.
local function settleNext()
    if #closedTrades == 0 then return false end
    local t = table.remove(closedTrades, 1)
    task.wait(2.5)
    if not state.alive then return false end
    local afterPoints, afterChocolate = attr("TimePoints"), attr("Chocolate")
    local sign = role == "giver" and -1 or 1
    local points = math.max(0, (afterPoints - t.pointsBefore) * sign)
    local chocolate = math.max(0, (afterChocolate - t.chocolateBefore) * sign)
    -- Use actual net movement, capped to the amount observed at countdown.
    points = math.min(points, t.expectedPoints)
    chocolate = math.min(chocolate, t.expectedChocolate)
    local fruitsMoved = 0
    if role == "giver" then
        for _, tool in ipairs(t.fruitTools or {}) do
            local mine = tool.Parent and (tool:IsDescendantOf(localPlayer)
                or (localPlayer.Character and tool:IsDescendantOf(localPlayer.Character)))
            if not mine then fruitsMoved += 1 end
        end
    else
        local gained = countAllFruitTools() - (t.fruitsBefore or 0) + (t.expectedFruitsOut or 0)
        fruitsMoved = math.min(t.expectedFruitsIn or 0, math.max(0, gained))
    end
    local successful = t.sawCountdown and not t.cancelled and (points > 0 or chocolate > 0 or fruitsMoved > 0)
    if successful then
        totals.trades += 1
        totals.points += points
        totals.chocolate += chocolate
        totals.fruits += fruitsMoved
        if t.giverKey then
            completedByGiver[t.giverKey] = (completedByGiver[t.giverKey] or 0) + 1
        end
        log("Settled", points, chocolate)
    end
    settling = #closedTrades > 0
    lastTradeAt = os.clock()
    return successful
end

local function tickTrade()
    if currentTrade and tradeState then
        if os.clock() - currentTrade.startedAt > 90 then
            cancel()
        elseif role == "giver" then
            giverStep(tradeState, currentTrade)
        else
            receiverStep(tradeState, currentTrade)
        end
    elseif pending and os.clock() - pending.since >= 18 then
        pending = nil
    end
    if #closedTrades > 0 then return settleNext() end
    return false
end

local function runGiver()
    local started = os.clock()
    local nextRequest = 0
    while state.alive do
        if os.clock() - started > CONFIG.maxWaitSeconds then
            if currentTrade then cancel() end
            state.stop()
            localPlayer:Kick("[AutoTrade] Giver timed out.")
            return
        end

        tickTrade()
        if state.alive and not tradeState and not pending and not settling then
            if CONFIG.maxTrades > 0 and totals.trades >= CONFIG.maxTrades then break end
            if ensureTravel() then
                -- Do not treat attributes that have not replicated yet as zero funds.
                local neededPoints = CONFIG.timePoints == "all" or (tonumber(CONFIG.timePoints) or 0) > 0
                local neededChocolate = CONFIG.chocolate == "all" or (tonumber(CONFIG.chocolate) or 0) > 0
                local loaded = (not neededPoints or tonumber(localPlayer:GetAttribute("TimePoints")) ~= nil)
                    and (not neededChocolate or tonumber(localPlayer:GetAttribute("Chocolate")) ~= nil)
                if loaded then
                    plan = {
                        points = amountToGive(CONFIG.timePoints, attr("TimePoints"), CONFIG.keepTimePoints),
                        chocolate = amountToGive(CONFIG.chocolate, attr("Chocolate"), CONFIG.keepChocolate),
                        fruits = pickGiveFruits(),
                    }
                    if plan.points <= 0 and plan.chocolate <= 0 and #plan.fruits == 0 then
                        if FRUITS.enabled then
                            status("Waiting for eligible secured fruits")
                            task.wait(1)
                            continue
                        else
                            break
                        end
                    end
                    -- after the first trade keep going only while matching fruits remain (Time Points keep growing)
                    if FRUITS.enabled and totals.trades > 0 and #plan.fruits == 0 then break end
                    local receiver = findPlayer(CONFIG.receiver)
                    -- Moving is independent of request cooldown.
                    if readyToTrade(receiver) and os.clock() >= nextRequest then
                        pending = { partner = receiver.UserId, since = os.clock() }
                        nextRequest = os.clock() + 18 + math.random() * 6
                        status("Requesting trade")
                        remote:FireServer("request", receiver.UserId)
                    end
                else
                    status("Waiting for currency attributes")
                end
            end
        end
        task.wait(0.25)
    end
    if state.alive then
        state.stop()
        localPlayer:Kick("[AutoTrade] Giver completed.")
    end
end

local function allGiversCompleted()
    if CONFIG.maxTrades <= 0 then return false end
    for _, entry in ipairs(CONFIG.givers) do
        if (completedByGiver[identity(entry)] or 0) < CONFIG.maxTrades then return false end
    end
    return #CONFIG.givers > 0
end

local function runReceiver()
    while state.alive do
        tickTrade()
        if state.alive and not tradeState and not pending and not settling then
            if ensureTravel() then status("Waiting for listed givers") end
            local idleLimit = tonumber(CONFIG.receiverIdleKickSeconds) or 300
            idleLimit = math.max(30, idleLimit)
            if idleLimit > 0 and os.clock() - lastTradeAt >= idleLimit then
                state.stop()
                localPlayer:Kick("[AutoTrade] Receiver idle timeout.")
                return
            end
        end
        task.wait(0.5)
    end
end

if role == "giver" then runGiver() else runReceiver() end
