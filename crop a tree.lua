-- Auto Mutation Fruit V2 (Fast)
-- Giant Tree + Giant Fruit + Mutation Priority
-- Chocolate: Cut Only
-- Other selected mutations: Cut and Collect

local DEFAULT_CONFIG = {
    Enabled = true,

    TargetMutations = {
        Chocolate = true,
        Divine = true,
        Astral = true,
        Nebula = true,
	Glitched = true,
        Void = false,
        ["Candy Cane"] = true,
        ["Dark Matter"] = false,
    },

    -- Mutation Priority
    MutationPriority = {
        Enabled = true,

        Order = {
            "Divine",
            "Astral",
            "Nebula",
            "Candy Cane",
            "Chocolate",
        },

        GiantFirst = false,
    },

    -- Giant support
    Giant = {
        Enabled = true,
        MinimumValue = 900,
    },

    CutOnlyMutations = {
        Chocolate = true,
    },

    ScanInterval = 0.10,
    TweenCorrectionLimit = 12,
    TweenGroundProbe = 12,
    TweenMaxGroundStep = 5,
    -- เลือกต้นไม้ทุกต้นที่ถูกโหลดแล้ว ไม่จำกัดระยะ 100 studs
    HarvestNearDistance = math.huge,
    WaypointRadius = 10,
    WaypointVerticalTolerance = 15,
    WaypointTimeout = 25,
    NoProgressTimeout = 7,
    MissingZoneGrace = 1.25,
    EndScanGrace = 1.0,
    ZoneWaypoints = {},
    ChopRange = 8,
    TreeStandOff = 3,
    MoveTimeout = 20,
    ChopInterval = 0.36,
    NoDamageTimeout = 5,
    MaxChopSeconds = 90,
    MaxAttemptsPerTree = 2,
    Noclip = true,
    NoclipRadius = 60,
    NoclipUpdateInterval = 0.25,
    CountdownPoll = 0.15,
    CountdownLogInterval = 20,
    Debug = false,
    -- เก็บผลทันทีหลังพบ และยังสแกนต่อเนื่องเผื่อผลเกิดช้า
    DropWaitSeconds = 5,
    AreaFruitScanInterval = 0.35,
    MaxFruitAttempts = 5,
    PickupRetryDelay = 0.4,
    PickupApproachDistance = 6,
    PickupSettleSeconds = 0.08,
    PickupReadyTimeout = 1,
    PickupHoldExtra = 0.08,
    PickupConfirmSeconds = 1.8,
    MovementExtraTimeout = 15,
    RoundReserveSeconds = 8,
    RepeatDelay = 0.15,
    SpeedMultiplier = 1.0,
}

-- รับค่าจาก Part 1 แล้วเติมค่าเริ่มต้นที่ไม่ได้ระบุ
local USER_CONFIG = getgenv().CONFIG or {}

local function deepMerge(defaults, overrides)
    local result = {}
    for key, value in pairs(defaults) do
        if type(value) == "table" then
            result[key] = deepMerge(value, {})
        else
            result[key] = value
        end
    end

    for key, value in pairs(overrides) do
        if type(value) == "table" and type(result[key]) == "table" then
            result[key] = deepMerge(result[key], value)
        else
            result[key] = value
        end
    end
    return result
end

local CONFIG = deepMerge(DEFAULT_CONFIG, USER_CONFIG)

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local LocalPlayer = Players.LocalPlayer
local EggGame = ReplicatedStorage:WaitForChild("EggGame")
local TreesModule = EggGame:WaitForChild("Trees")
local TreesConfig = require(TreesModule)
local Zones = require(EggGame:WaitForChild("Zones"))
local Remotes = EggGame:WaitForChild("Remotes")
local TreeChop = Remotes:WaitForChild("TreeChop")
local Travel = Remotes:WaitForChild("Travel")
local TreeFell = Remotes:FindFirstChild("TreeFell")

-- Cached FruitTree list
local treeList, treeIndex, treeVersion = {}, {}, 0

local function addTree(tree)
    if treeIndex[tree] then return end

    table.insert(treeList, tree)
    treeIndex[tree] = #treeList
    treeVersion = treeVersion + 1
end

local function removeTree(tree)
    local index = treeIndex[tree]
    if not index then return end

    local last = treeList[#treeList]

    treeList[index] = last
    treeIndex[last] = index
    treeList[#treeList] = nil
    treeIndex[tree] = nil

    treeVersion = treeVersion + 1
end

CollectionService:GetInstanceAddedSignal("FruitTree"):Connect(addTree)
CollectionService:GetInstanceRemovedSignal("FruitTree"):Connect(removeTree)

for _, tree in ipairs(CollectionService:GetTagged("FruitTree")) do
    addTree(tree)
end

local running, workerActive = false, false
local toggle, status
local holdingPrompt, pickupObserver, fellObserver

local function log(...)
    if CONFIG.Debug then
        print("[AutoMutationFruit]", ...)
    end
end

local function state(message)
    log(message)
    if status then
        status.Text = message
    end
end

--==================================================
-- MUTATION PRIORITY HELPERS
--==================================================

local function getMutationPriority(mutation)
    for index, name in ipairs(CONFIG.MutationPriority.Order) do
        if name == mutation then
            return index
        end
    end

    -- Mutation ที่ไม่ได้อยู่ใน Order จะอยู่ท้ายสุด
    return math.huge
end

local function sortTargetsByPriority(targets)
    if not CONFIG.MutationPriority.Enabled then
        return targets
    end

    table.sort(targets, function(a, b)
        -- Giant มาก่อน Mutation ปกติ
        if CONFIG.MutationPriority.GiantFirst then
            if a.isGiant ~= b.isGiant then
                return a.isGiant
            end
        end

        local priorityA = getMutationPriority(a.mutation)
        local priorityB = getMutationPriority(b.mutation)

        if priorityA ~= priorityB then
            return priorityA < priorityB
        end

        -- ถ้าความสำคัญเท่ากัน เลือกต้นที่ใกล้กว่า
        if a.distance ~= b.distance then
            return a.distance < b.distance
        end

        return tostring(a.entry.key) < tostring(b.entry.key)
    end)

    return targets
end

--==================================================
-- GIANT ATTRIBUTE HELPERS
--==================================================

local function giantValue(obj)
    if not obj then return nil end

    local value = obj:GetAttribute("Giant")

    if type(value) == "number"
        and value == value
        and value >= 0 then
        return value
    end

    return nil
end

local function isGiantTarget(obj)
    if not CONFIG.Giant.Enabled then
        return false
    end

    local value = giantValue(obj)

    return value ~= nil
        and value >= CONFIG.Giant.MinimumValue
end

local function isCutOnlyMutation(mutation)
    return CONFIG.CutOnlyMutations[mutation] == true
end

local function isSelectedTarget(obj)
    if not obj then return false end

    local mutation = obj:GetAttribute("Mutation")

    if type(mutation) == "string"
        and CONFIG.TargetMutations[mutation] == true then
        return true
    end

    return isGiantTarget(obj)
end

local function characterParts()
    local char = LocalPlayer.Character
    if not char then return end

    local hum = char:FindFirstChildOfClass("Humanoid")
    local root = char:FindFirstChild("HumanoidRootPart")

    if hum and root and hum.Health > 0 then
        return char, hum, root
    end
end

local function positionOf(obj)
    if not obj or not obj.Parent then return nil end

    if obj:IsA("BasePart") then
        return obj.Position
    end

    if obj:IsA("Attachment") then
        return obj.WorldPosition
    end

    if obj:IsA("Model") then
        local ok, cf = pcall(function()
            return obj:GetPivot()
        end)

        if ok and cf then
            return cf.Position
        end
    end
end

local zoneCache = setmetatable({}, {__mode = "k"})

local function zoneNumber(obj)
    local cached = zoneCache[obj]
    if cached then return cached end

    local node = obj

    while node and node ~= workspace do
        local attr = node:GetAttribute("Zone")

        if type(attr) == "number" then
            zoneCache[obj] = attr
            return attr
        end

        local n = node.Name:match("^Zone%s*(%d+)$")

        if n then
            local number = tonumber(n)
            zoneCache[obj] = number
            return number
        end

        node = node.Parent
    end
end

local function readForce()
    local value = LocalPlayer:GetAttribute("Force")

    if type(value) == "number"
        and value == value
        and value >= 0 then
        return value
    end
end

local requiredForceCache = {}

local function requiredForce(index)
    local cached = index and requiredForceCache[index]
    if cached then return cached end

    local zone = index and TreesConfig.Zones and TreesConfig.Zones[index]

    if type(zone) ~= "table"
        or type(zone.Health) ~= "number" then
        return nil
    end

    local ok, value = pcall(TreesConfig.recommendedForce, index)

    if ok and type(value) == "number" and value == value then
        requiredForceCache[index] = value
        return value
    end
end

local function forceAllows(index)
    local force = readForce()
    local required = requiredForce(index)

    return force ~= nil
        and required ~= nil
        and force >= required
end

local function eligibleZones()
    local zones = {}
    local force = readForce()

    if force == nil then return nil end

    for index in ipairs(TreesConfig.Zones) do
        local required = requiredForce(index)

        if required and force >= required then
            table.insert(zones, index)
        end
    end

    return zones
end

local function cycleState()
    local now = workspace:GetServerTimeNow()
    local closed = TreesModule:GetAttribute("CurtainClosed") == true
    local closeAt = TreesModule:GetAttribute("CurtainNextClose")
    local openAt = TreesModule:GetAttribute("CurtainOpenAt")

    if type(closeAt) ~= "number" or closeAt ~= closeAt then
        return nil
    end

    local deadline = closed and type(openAt) == "number" and openAt or closeAt

    return {
        now = now,
        closed = closed,
        closeAt = closeAt,
        seconds = math.max(0, math.ceil(deadline - now))
    }
end

local function sameRound(round)
    if not running then return false end

    local state = cycleState()

    return state ~= nil
        and not state.closed
        and state.now < round
        and math.abs(state.closeAt - round) < 0.1
end

local function waitForOpen(previous)
    local nextLog = 0

    while running do
        local state = cycleState()

        if state and not state.closed and state.closeAt > state.now
            and (not previous or state.closeAt > previous + 0.1) then
            return state.closeAt
        end

        if os.clock() >= nextLog then
            log(state and (state.closed and "ม่านปิด" or "รอรอบใหม่")
                or "รอข้อมูลรอบ", state and state.seconds or "?")

            nextLog = os.clock() + CONFIG.CountdownLogInterval
        end

        task.wait(CONFIG.CountdownPoll)
    end
end

local function carried()
    return LocalPlayer:GetAttribute("CarriedFruit") ~= nil
end

local function occupied()
    return carried() or LocalPlayer:GetAttribute("CarriedGift") ~= nil
end

local function pause(seconds)
    local deadline = os.clock() + seconds

    while running and os.clock() < deadline do
        task.wait(math.min(0.05, math.max(0, deadline - os.clock())))
    end
end

local motion, motionResult

local function stopMoving()
    local old = motion
    motion = nil

    if old then
        if old.connection then
            old.connection:Disconnect()
        end

        old.tween:Cancel()
        old.alpha:Destroy()

        if old.hum.Parent then
            old.hum.AutoRotate = old.autoRotate
        end
    end

    local _, hum = characterParts()

    if hum then
        hum:Move(Vector3.new(0, 0, 0))
    end

    motionResult = nil
end

local function motionFinish(reason)
    stopMoving()
    motionResult = reason
end

local function horizontalDistance(a, b)
    local d = a - b
    return math.sqrt(d.X * d.X + d.Z * d.Z)
end

local function arrived(a, b)
    return horizontalDistance(a, b) <= CONFIG.WaypointRadius
        and math.abs(a.Y - b.Y) <= CONFIG.WaypointVerticalTolerance
end

local function movementSpeed(hum)
    return hum and hum.WalkSpeed * CONFIG.SpeedMultiplier or 0
end

local function startLinearMove(target, round, label)
    stopMoving()

    local char, hum, root = characterParts()

    if not char or not root or not sameRound(round) then
        return false, "no-character-or-round"
    end

    local start = root.Position
    local delta = Vector3.new(target.X - start.X, 0, target.Z - start.Z)
    local length = delta.Magnitude

    if length <= 0.1 then
        motionResult = "arrived"
        return true
    end

    local direction = delta.Unit
    local speed = movementSpeed(hum)

    if speed <= 0 then
        return false, "zero-speed"
    end

    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.RespectCanCollide = true
    params.IgnoreWater = true

    local nextFilterUpdate = 0
    local filterVersion = -1

    local function refreshTreeFilter()
        nextFilterUpdate = os.clock() + math.max(0.05, CONFIG.NoclipUpdateInterval)

        local version = CONFIG.Noclip and treeVersion or 0
        if filterVersion == version then return end

        local excluded = {char}

        if CONFIG.Noclip then
            for _, tree in ipairs(treeList) do
                if tree:IsDescendantOf(workspace) then
                    table.insert(excluded, tree)
                end
            end
        end

        params.FilterDescendantsInstances = excluded
        filterVersion = version
    end

    refreshTreeFilter()

    local function groundAt(x, y, z)
        local lift = CONFIG.TweenMaxGroundStep

        local hit = workspace:Raycast(
            Vector3.new(x, y + lift, z),
            Vector3.new(0, -(CONFIG.TweenGroundProbe + lift), 0),
            params
        )

        return hit and hit.Position.Y
    end

    local ground = groundAt(start.X, start.Y, start.Z)

    if not ground then
        return false, "no-ground"
    end

    local clearance = start.Y - ground

    if clearance <= 0 or clearance > CONFIG.TweenGroundProbe then
        return false, "bad-ground-clearance"
    end

    local alpha = Instance.new("NumberValue")
    alpha.Value = 0

    local tween = TweenService:Create(
        alpha,
        TweenInfo.new(length / speed, Enum.EasingStyle.Linear),
        {Value = 1}
    )

    local record = {
        alpha = alpha,
        tween = tween,
        hum = hum,
        root = root,
        autoRotate = hum.AutoRotate,
        last = start,
        lastGround = ground
    }

    motion = record
    hum.AutoRotate = false
    hum:Move(Vector3.new(0, 0, 0))

    record.connection = RunService.Heartbeat:Connect(function()
        if motion ~= record then return end

        local ok, err = pcall(function()
            local currentChar, _, currentRoot = characterParts()

            if currentChar ~= char or currentRoot ~= root or not sameRound(round) then
                motionFinish("cancelled")
                return
            end

            if (root.Position - record.last).Magnitude > CONFIG.TweenCorrectionLimit then
                motionFinish("position-corrected")
                return
            end

            if CONFIG.Noclip and os.clock() >= nextFilterUpdate then
                refreshTreeFilter()
            end

            local xz = start + delta * math.clamp(alpha.Value, 0, 1)
            local y = groundAt(xz.X, record.last.Y, xz.Z)

            if not y or math.abs(y - record.lastGround) > CONFIG.TweenMaxGroundStep then
                motionFinish("ground-blocked")
                return
            end

            local nextPos = Vector3.new(xz.X, y + clearance, xz.Z)
            local step = nextPos - record.last

            if step.Magnitude > 0.001 then
                if not CONFIG.Noclip then
                    local body = Vector3.new(
                        math.max(1, root.Size.X),
                        math.max(0.5, root.Size.Y * 0.6),
                        math.max(1, root.Size.Z)
                    )

                    local hit = workspace:Blockcast(
                        CFrame.new(record.last), body, step, params
                    )

                    if hit then
                        log("Obstacle:", hit.Instance:GetFullName(),
                            "| Position:", hit.Position)

                        motionFinish("obstacle")
                        return
                    end
                end

                root.CFrame = CFrame.lookAt(nextPos, nextPos + direction)
                record.last, record.lastGround = nextPos, y
            end

            if alpha.Value >= 1 then
                motionFinish("arrived")
            end
        end)

        if not ok and motion == record then
            log("Tween error:", tostring(err))
            motionFinish("error")
        end
    end)

    tween:Play()

    log("Tween start", label,
        "| Distance:", math.floor(length),
        "| Speed:", speed)

    return true
end

local noclipConnection
local pairsByTree = {}

local noclipOverlap = OverlapParams.new()
noclipOverlap.FilterType = Enum.RaycastFilterType.Include
noclipOverlap.RespectCanCollide = true

local noclipVersion, noclipTreeCount = -1, 0

local function clearNoclip()
    for _, bodyPairs in pairs(pairsByTree) do
        for _, constraint in pairs(bodyPairs) do
            constraint:Destroy()
        end
    end

    pairsByTree = {}
end

local function disableNoclip()
    if noclipConnection then
        noclipConnection:Disconnect()
        noclipConnection = nil
    end

    clearNoclip()
end

local function syncNoclip()
    local char, _, root = characterParts()

    if not char then
        clearNoclip()
        return
    end

    local bodies, parts = {}, {}

    for _, part in ipairs(char:GetDescendants()) do
        if part:IsA("BasePart") and part.CanCollide then
            bodies[part] = true
        end
    end

    if noclipVersion ~= treeVersion then
        local trees = {}

        for _, tree in ipairs(treeList) do
            if tree:IsA("Model") and tree:IsDescendantOf(workspace) then
                table.insert(trees, tree)
            end
        end

        noclipOverlap.FilterDescendantsInstances = trees
        noclipTreeCount = #trees
        noclipVersion = treeVersion
    end

    if noclipTreeCount > 0 then
        for _, part in ipairs(workspace:GetPartBoundsInRadius(
            root.Position, CONFIG.NoclipRadius, noclipOverlap
        )) do
            if part:IsA("BasePart") and part.CanCollide then
                parts[part] = true
            end
        end
    end

    for treePart, bodyPairs in pairs(pairsByTree) do
        for bodyPart, constraint in pairs(bodyPairs) do
            if not parts[treePart] or not bodies[bodyPart]
                or constraint.Parent ~= char then
                constraint:Destroy()
                bodyPairs[bodyPart] = nil
            end
        end

        if next(bodyPairs) == nil then
            pairsByTree[treePart] = nil
        end
    end

    for treePart in pairs(parts) do
        local bodyPairs = pairsByTree[treePart] or {}
        pairsByTree[treePart] = bodyPairs

        for bodyPart in pairs(bodies) do
            if not bodyPairs[bodyPart] then
                local constraint = Instance.new("NoCollisionConstraint")
                constraint.Name = "MutationFruitTreeNoclip"
                constraint.Part0, constraint.Part1 = bodyPart, treePart
                constraint.Enabled = true
                constraint.Parent = char
                bodyPairs[bodyPart] = constraint
            end
        end
    end
end

local function enableNoclip(round)
    disableNoclip()

    if not CONFIG.Noclip then return end

    local elapsed = CONFIG.NoclipUpdateInterval

    noclipConnection = RunService.Heartbeat:Connect(function(dt)
        if not sameRound(round) then
            disableNoclip()
            return
        end

        elapsed = elapsed + dt

        if elapsed >= CONFIG.NoclipUpdateInterval then
            elapsed = 0

            local ok, err = pcall(syncNoclip)

            if not ok then
                disableNoclip()
                log("Noclip error:", tostring(err))
            end
        end
    end)
end

--==================================================
-- TARGET VALIDATION
--==================================================

local function validTarget(tree)
    if not tree or not tree:IsA("Model") then return false end
    if not tree:IsDescendantOf(workspace) then return false end
    if not CollectionService:HasTag(tree, "FruitTree") then return false end
    if tree:GetAttribute("State") ~= "Standing" then return false end

    local health = tree:GetAttribute("Health")

    if type(health) ~= "number" or health <= 0 then
        return false
    end

    local owner = tree:GetAttribute("OnlyFor")

    if owner ~= nil and owner ~= LocalPlayer.UserId then
        return false
    end

    if not isSelectedTarget(tree) then
        return false
    end

    return forceAllows(zoneNumber(tree))
end

-- ใช้ Instance เป็น key แทนพิกัด เพื่อให้ต้นไม้เกิดใหม่ตำแหน่งเดิม
-- ถูกมองเป็นต้นไม้คนละต้นและถูกนำเข้าคิวได้อีกครั้ง
local function keyFor(tree, pos)
    return tree
end

local function scanGlobal(attempts, queue, order, root, wantCounts)
    local counts, seen = {}, {}
    local total, eligible, ready, deferred, unavailable = 0, 0, 0, 0, 0

    for _, tree in ipairs(treeList) do
        if tree:IsDescendantOf(workspace) then
            total = total + 1

            if wantCounts then
                local countIndex = zoneNumber(tree)

                if countIndex then
                    counts[countIndex] = (counts[countIndex] or 0) + 1
                end
            end

            if validTarget(tree) then
                eligible = eligible + 1

                local index = zoneNumber(tree)
                local pos, rank = positionOf(tree), order[index]

                if pos and rank then
                    local key = keyFor(tree, pos)

                    if (attempts[key] or 0) < CONFIG.MaxAttemptsPerTree then
                        local entry = queue[key]

                        if not entry then
                            entry = {key = key}
                            queue[key] = entry

                            log("Queue:", tree.Name,
                                "| Mutation:", tree:GetAttribute("Mutation"),
                                "| Giant:", giantValue(tree) or "-",
                                "| Zone:", index)
                        end

                        entry.tree = tree
                        entry.position = pos
                        entry.zone = index
                        entry.order = rank

                        seen[key] = true
                    end
                end
            end
        end
    end

    for key, entry in pairs(queue) do
        if (attempts[key] or 0) >= CONFIG.MaxAttemptsPerTree
            or not forceAllows(entry.zone) then

            queue[key] = nil
        else
            if not seen[key] then
                if entry.tree and entry.tree:IsDescendantOf(workspace) then
                    queue[key] = nil
                else
                    entry.tree = nil
                end
            end

            if queue[key] then
                if not entry.tree then
                    unavailable = unavailable + 1
                elseif (entry.position - root.Position).Magnitude
                    <= CONFIG.HarvestNearDistance then

                    ready = ready + 1
                else
                    deferred = deferred + 1
                end
            end
        end
    end

    return counts, total, eligible, ready, deferred, unavailable
end

--==================================================
-- PICK TARGET WITH MUTATION PRIORITY
--==================================================

local function pickTarget(queue, attempts, root)
    local candidates = {}

    for key, entry in pairs(queue) do
        if entry.tree and validTarget(entry.tree)
            and zoneNumber(entry.tree) == entry.zone
            and (attempts[key] or 0) < CONFIG.MaxAttemptsPerTree then

            local pos = positionOf(entry.tree)

            if pos then
                local distance = (pos - root.Position).Magnitude

                if distance <= CONFIG.HarvestNearDistance then
                    local mutation = entry.tree:GetAttribute("Mutation")

                    table.insert(candidates, {
                        entry = entry,
                        mutation = mutation,
                        isGiant = isGiantTarget(entry.tree),
                        distance = distance,
                    })

                    entry.position = pos
                end
            end
        end
    end

    sortTargetsByPriority(candidates)

    local best = candidates[1]

    if best then
        return best.entry, best.distance
    end

    return nil, nil
end
local function equipAxe()
    local char, hum = characterParts()
    if not char then return false end

    local tool = char:FindFirstChildOfClass("Tool")
    if tool and CollectionService:HasTag(tool, "EggGameAxe") then
        return true
    end

    local backpack = LocalPlayer:FindFirstChildOfClass("Backpack")
    if not backpack then return false end

    for _, item in ipairs(backpack:GetChildren()) do
        if item:IsA("Tool") and CollectionService:HasTag(item, "EggGameAxe") then
            hum:EquipTool(item)
            task.wait(0.25)
            return item.Parent == char
        end
    end

    return false
end

local function harvest(tree, round)
    if not sameRound(round) or not validTarget(tree) then
        return "invalid"
    end

    if not equipAxe() then
        return "axe-missing"
    end

    if not sameRound(round) or not validTarget(tree) then
        return "invalid-or-round-end"
    end

    local _, hum, root = characterParts()
    local pos = positionOf(tree)

    if not root or not hum or not pos then
        return "missing-position"
    end

    local approaching = false
    local now = os.clock()
    local approachDeadline = now
    local maxDistance = CONFIG.ChopRange

    if (root.Position - pos).Magnitude > maxDistance then
        local horizontal = Vector3.new(
            pos.X - root.Position.X,
            0,
            pos.Z - root.Position.Z
        )

        local destination = pos

        if horizontal.Magnitude > CONFIG.TreeStandOff then
            destination = pos - horizontal.Unit * CONFIG.TreeStandOff
        end

        local speed = movementSpeed(hum)
        if speed <= 0 then return "zero-speed" end

        approachDeadline = now + math.max(
            CONFIG.MoveTimeout,
            horizontalDistance(root.Position, destination) / speed + 2
        )

        local ok, reason = startLinearMove(
            destination, round, "detour:" .. tree.Name
        )

        if not ok then
            log("Detour blocked:", reason)
            return "move-failed"
        end

        approaching = true
    else
        stopMoving()
    end

    local lastHealth = tree:GetAttribute("Health")
    local lastProgress, chopDeadline
    local nextChopAt = 0
    local sent = 0

    while sameRound(round) and not occupied() do
        if not tree:IsDescendantOf(workspace) then
            return "unloaded", sent
        end

        local health = tree:GetAttribute("Health")

        if type(health) ~= "number" then
            return "health-missing"
        end

        if health <= 0 or tree:GetAttribute("State") ~= "Standing" then
            return "finished", sent
        end

        if not validTarget(tree) then
            return "invalid"
        end

        local currentChar, _, r = characterParts()
        local currentPos = positionOf(tree)

        if not currentChar or not r or not currentPos then
            return "missing-position"
        end

        now = os.clock()

        local distance = (r.Position - currentPos).Magnitude

        if approaching and motionResult then
            local reason = motionResult
            approaching = false

            if reason ~= "arrived" then
                log("Detour ended:", reason)
                return "move-failed"
            end
        end

        if approaching and now >= approachDeadline then
            return "move-timeout"
        end

        if not approaching and distance > maxDistance then
            return "out-of-range"
        end

        if distance <= maxDistance then
            if not chopDeadline then
                lastProgress = now
                chopDeadline = now + CONFIG.MaxChopSeconds
            end

            if type(lastHealth) ~= "number" or health < lastHealth then
                lastHealth, lastProgress = health, now
            end

            if now >= chopDeadline then
                return "timeout"
            end

            if now - lastProgress >= CONFIG.NoDamageTimeout then
                return "no-damage"
            end

            if now >= nextChopAt then
                if not sameRound(round) or not validTarget(tree) then
                    return "invalid-or-round-end"
                end

                local ok = pcall(function()
                    TreeChop:FireServer(tree)
                end)

                if not ok then
                    return "chop-error"
                end

                nextChopAt = now + CONFIG.ChopInterval
                sent = sent + 1

                if sent == 1 then
                    log("Chop:", tree.Name,
                        "| Mutation:", tree:GetAttribute("Mutation"),
                        "| Giant:", giantValue(tree) or "-",
                        "| Mode:", approaching and "moving" or "in-range",
                        "| Distance:", string.format("%.1f", distance))
                end
            end
        end

        RunService.Heartbeat:Wait()
    end

    return "round-changed"
end

local function routePoint(index)
    local override = CONFIG.ZoneWaypoints[index]
    if typeof(override) == "Vector3" then return override end

    local lobby = workspace:FindFirstChild("Lobby")
    local zones = lobby and lobby:FindFirstChild("TreeZones")

    if not zones then return nil end

    local zone

    for _, item in ipairs(zones:GetChildren()) do
        local n = item:GetAttribute("Zone")

        if type(n) ~= "number" then
            n = tonumber(
                item.Name:match("^Zone%s*(%d+)$")
                or item.Name:match("^(%d+)$")
            )
        end

        if n == index then
            zone = item
            break
        end
    end

    local spots = zone and zone:FindFirstChild("TreeSpots", true)
    if not spots then return nil end

    local positions, sum = {}, Vector3.new(0, 0, 0)

    for _, item in ipairs(spots:GetChildren()) do
        local pos = positionOf(item)

        if pos then
            table.insert(positions, pos)
            sum = sum + pos
        end
    end

    if #positions == 0 then return nil end

    local center = sum / #positions
    local best, distance

    for _, pos in ipairs(positions) do
        local d = (pos - center).Magnitude

        if not distance or d < distance then
            best, distance = pos, d
        end
    end

    return best
end

local function groundOf(index)
    local lobby = workspace:FindFirstChild("Lobby")
    local folder = lobby and lobby:FindFirstChild("TreeZones")
    local zone = folder and folder:FindFirstChild("Zone" .. index)
    local ground = zone and zone:FindFirstChild("Ground")

    if ground and ground:IsA("BasePart") then
        return ground
    end
end

local function inGround(ground, position)
    if not ground or not ground:IsDescendantOf(workspace) or not position then
        return false
    end

    local p = ground.CFrame:PointToObjectSpace(position)

    return math.abs(p.X) <= ground.Size.X / 2
        and math.abs(p.Z) <= ground.Size.Z / 2
        and math.abs(p.Y) <= ground.Size.Y / 2 + 20
end

local function atSafeSide(position)
    return Zones.isLobby(position) and not Zones.isPvP(position)
end

local exitCache

local function exitPoint()
    local lobby = workspace:FindFirstChild("Lobby")
    local curtain = lobby and lobby:FindFirstChild("ForestCurtain")
    local blocker = curtain and curtain:FindFirstChild("Blocker")
    local plate = lobby and lobby:FindFirstChild("Plate")

    if blocker and blocker:IsA("BasePart")
        and plate and plate:IsA("BasePart") then

        local v = plate.Position - blocker.Position
        local direction = Vector3.new(v.X, 0, v.Z)

        if direction.Magnitude > 0.1 then
            local p = blocker.Position + direction.Unit * 10

            local candidate = Vector3.new(
                p.X,
                plate.Position.Y + plate.Size.Y / 2,
                p.Z
            )

            if atSafeSide(candidate) then
                exitCache = candidate
            end
        end
    end

    return exitCache
end

local function moveToPoint(point, round, label, isDone)
    local _, hum, root = characterParts()

    if not root or not sameRound(round) then
        return false, "no-character-or-round"
    end

    if isDone and isDone(root.Position) then
        return true
    end

    local dist = horizontalDistance(root.Position, point)

    local deadline = os.clock()
        + dist / math.max(1, movementSpeed(hum))
        + CONFIG.MovementExtraTimeout

    local ok, reason = startLinearMove(point, round, label)

    if not ok then
        return false, reason
    end

    while sameRound(round) and os.clock() < deadline do
        local _, _, currentRoot = characterParts()

        if not currentRoot then break end

        if isDone and isDone(currentRoot.Position) then
            stopMoving()
            return true
        end

        if motionResult then
            local outcome = motionResult

            local success = outcome == "arrived"
                and (isDone == nil or isDone(currentRoot.Position))

            stopMoving()

            return success, success and nil or outcome
        end

        RunService.Heartbeat:Wait()
    end

    stopMoving()

    return false,
        sameRound(round) and "move-timeout" or "round-changed"
end

local function pickupPrompt(fruit)
    local disabled

    for _, prompt in ipairs(fruit:GetDescendants()) do
        if prompt:IsA("ProximityPrompt") then
            local action = string.lower(prompt.ActionText)
                :gsub("^%s+", "")
                :gsub("%s+$", "")

            if action == "pick up" then
                if prompt.Enabled then
                    return prompt
                end

                disabled = prompt
            end
        end
    end

    if disabled then
        return nil, "prompt-disabled"
    end

    return nil, "pickup-prompt-missing"
end

local function fruitMutation(fruit)
    local direct = fruit:GetAttribute("Mutation")

    if type(direct) == "string" and direct ~= "" then
        return direct, "attribute"
    end

    local best

    -- ตรวจทั้ง Mutation ที่เลือก และ Cut Only
    for mutation in pairs(CONFIG.TargetMutations) do
        local prefix = mutation .. " "

        if fruit.Name:sub(1, #prefix) == prefix
            and #fruit.Name > #prefix
            and (not best or #mutation > #best) then
            best = mutation
        end
    end

    for mutation in pairs(CONFIG.CutOnlyMutations) do
        local prefix = mutation .. " "

        if fruit.Name:sub(1, #prefix) == prefix
            and #fruit.Name > #prefix
            and (not best or #mutation > #best) then
            best = mutation
        end
    end

    if best then
        return best, "name-prefix"
    end

    return nil, "mutation-unavailable"
end

-- Giant fruit ผ่านได้แม้ Mutation เป็น Normal หรือไม่มี Mutation
local function describeFruit(fruit, index)
    local folder = workspace:FindFirstChild("GroundFruits")

    if not folder or fruit.Parent ~= folder or not fruit:IsA("Model") then
        return nil, "fruit-unloaded"
    end

    local owner = fruit:GetAttribute("OnlyFor")

    if owner ~= nil and owner ~= LocalPlayer.UserId then
        return nil, "other-owner"
    end

    local pos = positionOf(fruit)
    local ground = groundOf(index)

    if not ground then
        return nil, "ground-not-loaded"
    end

    local mutation, evidence = fruitMutation(fruit)
    local giant = isGiantTarget(fruit)
    local giantAmount = giantValue(fruit)

    if not giant and (
        not mutation
        or CONFIG.TargetMutations[mutation] ~= true
    ) then
        return nil, "mutation-filter"
    end

    -- Chocolate ยังคง Cut Only แม้เป็น Giant
    if mutation and isCutOnlyMutation(mutation) then
        return nil, "cut-only-mutation"
    end

    local prompt, reason = pickupPrompt(fruit)

    if not prompt then
        return nil, reason
    end

    local point = positionOf(prompt.Parent) or pos

    if not inGround(ground, point) then
        return nil, "prompt-outside-zone"
    end

    return {
        fruit = fruit,
        mutation = mutation or "Giant",
        evidence = giant and "Giant Attribute" or evidence,
        isGiant = giant,
        giantValue = giantAmount,
        zone = index,
        prompt = prompt,
        position = point
    }
end

local function canReturnFrom(point, round, extra)
    local _, hum, root = characterParts()
    local safe = exitPoint()
    local speed = movementSpeed(hum)

    if not root or not safe or speed <= 0 then
        return false
    end

    local duration = (
        horizontalDistance(root.Position, point)
        + horizontalDistance(point, safe)
    ) / speed

    return workspace:GetServerTimeNow()
        + duration
        + (extra or 0)
        + CONFIG.RoundReserveSeconds < round
end

local function scanFruit(index, tried, round)
    local folder = workspace:FindFirstChild("GroundFruits")
    local ground = groundOf(index)
    local _, _, root = characterParts()

    local best, distance
    local zoneCount, matchingCount, pickableCount = 0, 0, 0
    local rejects = {}

    local function reject(reason)
        rejects[reason] = (rejects[reason] or 0) + 1
    end

    if not folder then reject("folder-not-loaded") end
    if not ground then reject("ground-not-loaded") end

    if folder and ground and root then
        for _, fruit in ipairs(folder:GetChildren()) do
            local prompt = fruit:IsA("Model") and pickupPrompt(fruit)
            local point = prompt and positionOf(prompt.Parent)

            if fruit:IsA("Model") and (
                inGround(ground, positionOf(fruit))
                or inGround(ground, point)
            ) then
                zoneCount = zoneCount + 1

                local mutation = fruitMutation(fruit)
                local giant = isGiantTarget(fruit)

                local cutOnly = mutation and isCutOnlyMutation(mutation)

                local selectedMutation = mutation
                    and CONFIG.TargetMutations[mutation] == true

                if not cutOnly and (giant or selectedMutation) then
                    matchingCount = matchingCount + 1
                end

                local attempt = tried[fruit]

                if attempt and attempt.count >= CONFIG.MaxFruitAttempts then
                    reject("attempt-limit")

                elseif attempt and os.clock() - attempt.lastAt
                    < CONFIG.PickupRetryDelay then

                    reject("retry-cooldown")

                else
                    local info, reason = describeFruit(fruit, index)

                    if not info then
                        reject(reason or "unknown")
                    else
                        pickableCount = pickableCount + 1

                        local extra = CONFIG.PickupReadyTimeout
                            + info.prompt.HoldDuration
                            + CONFIG.PickupConfirmSeconds

                        if canReturnFrom(info.position, round, extra) then
                            local d = (root.Position - info.position).Magnitude

                            if not distance or d < distance then
                                best, distance = info, d
                            end
                        else
                            reject("not-enough-return-time")
                        end
                    end
                end
            end
        end
    end

    local details = {}

    for reason, count in pairs(rejects) do
        table.insert(details, reason .. ":" .. count)
    end

    table.sort(details)

    return best, zoneCount, matchingCount, pickableCount,
        folder ~= nil, ground ~= nil, table.concat(details, ", ")
end

local function releasePrompt()
    local prompt = holdingPrompt
    holdingPrompt = nil

    if prompt then
        pcall(function()
            prompt:InputHoldEnd()
        end)
    end

    if pickupObserver then
        pickupObserver:Disconnect()
        pickupObserver = nil
    end
end

local function releaseFellObserver()
    if fellObserver then
        fellObserver:Disconnect()
        fellObserver = nil
    end
end

local function harvestWithEvidence(tree, round)
    releaseFellObserver()

    local observation = {}

    if TreeFell and TreeFell:IsA("RemoteEvent") then
        fellObserver = TreeFell.OnClientEvent:Connect(function(felledTree, cutter)
            if felledTree == tree then
                observation.cutter = cutter
                observation.own = cutter == LocalPlayer
                observation.seen = true
                observation.at = workspace:GetServerTimeNow()
            end
        end)
    end

    local result, sent = harvest(tree, round)

    stopMoving()

    if fellObserver and not observation.seen
        and (sent or 0) > 0
        and (result == "finished" or result == "unloaded") then

        local deadline = os.clock() + 0.6

        while sameRound(round) and not observation.seen
            and os.clock() < deadline do
            RunService.Heartbeat:Wait()
        end
    end

    releaseFellObserver()

    if observation.seen and not observation.own then
        return "other-cutter", sent
    end

    if observation.own then
        return "finished", sent, observation.at, true
    end

    return result, sent, nil, false
end

local function pickFruit(info, round)
    if occupied() or not sameRound(round) then
        return false, "occupied-or-round"
    end

    local fruit, prompt = info.fruit, info.prompt
    local char, _, root = characterParts()

    if not root then
        return false, "no-character"
    end

    local function inRange(pos)
        local live = describeFruit(fruit, info.zone)

        if not live
            or live.prompt ~= prompt
            or live.mutation ~= info.mutation
            or live.isGiant ~= info.isGiant
            or live.giantValue ~= info.giantValue then
            return false
        end

        local max = prompt.MaxActivationDistance

        if max <= 0 then
            return false
        end

        return horizontalDistance(pos, live.position)
                <= math.min(CONFIG.PickupApproachDistance, max * 0.75)
            and (pos - live.position).Magnitude
                <= max - math.min(1, max * 0.10)
    end

    log("Go to fruit:", fruit.Name,
        "| Mutation:", info.mutation,
        "| Giant:", info.giantValue or "-",
        "| Source:", info.evidence,
        "| Prompt:", prompt.Name,
        "| Hold:", prompt.HoldDuration,
        "| MaxDistance:", prompt.MaxActivationDistance)

    local ok, why = moveToPoint(
        info.position, round, "Fruit " .. fruit.Name, inRange
    )

    if not ok then
        local _, _, r = characterParts()
        local live, reason = describeFruit(fruit, info.zone)

        if r and live then
            log("Approach diagnostics:", fruit.Name,
                "| Actual distance:", (r.Position - live.position).Magnitude,
                "| Horizontal:", horizontalDistance(r.Position, live.position),
                "| Max:", live.prompt.MaxActivationDistance)
        else
            log("Approach diagnostics:", fruit.Name,
                "|", reason or "no-character")
        end

        return false, "approach-" .. tostring(why)
    end

    stopMoving()

    local deadline = os.clock() + CONFIG.PickupReadyTimeout
    local stableSince

    while sameRound(round) and os.clock() < deadline do
        if carried() then return true end

        local currentChar, _, r = characterParts()

        if currentChar ~= char or not r or occupied() then
            return false, "character-or-carry-changed"
        end

        if inRange(r.Position) then
            stableSince = stableSince or os.clock()

            if os.clock() - stableSince >= CONFIG.PickupSettleSeconds then
                break
            end
        else
            stableSince = nil
        end

        RunService.Heartbeat:Wait()
    end

    local currentChar, _, r = characterParts()

    if not sameRound(round)
        or currentChar ~= char
        or not r
        or occupied()
        or not stableSince
        or os.clock() - stableSince < CONFIG.PickupSettleSeconds
        or not inRange(r.Position) then

        return false, "not-stable-in-range"
    end

    log("Pickup ready:", fruit.Name,
        "| Distance:",
        (r.Position - (positionOf(prompt.Parent) or info.position)).Magnitude)

    local triggered = false

    pickupObserver = prompt.Triggered:Connect(function()
        triggered = true
        log("Pickup event: Triggered", fruit.Name)
    end)

    holdingPrompt = prompt

    local holdOk, err = pcall(function()
        prompt:InputHoldBegin()
    end)

    if not holdOk then
        releasePrompt()
        return false, "hold-error:" .. tostring(err)
    end

    local holdUntil = os.clock()
        + prompt.HoldDuration
        + CONFIG.PickupHoldExtra

    while sameRound(round) and not carried()
        and os.clock() < holdUntil do

        local cc, _, cr = characterParts()

        if cc ~= char or not cr or triggered or not inRange(cr.Position) then
            break
        end

        RunService.Heartbeat:Wait()
    end

    releasePrompt()

    local confirmUntil = os.clock() + CONFIG.PickupConfirmSeconds

    while running and os.clock() < confirmUntil do
        if carried() then
            log("Holding fruit:", fruit.Name,
                "| Mutation:", info.mutation,
                "| Giant:", info.giantValue or "-")

            return true
        end

        if not sameRound(round) then break end

        task.wait(0.05)
    end

    if carried() then return true end

    return false,
        triggered and "triggered-but-not-holding"
        or "pickup-not-confirmed"
end

local function returnToLobby(round)
    local _, _, root = characterParts()

    if not root then return false, "no-character" end
    if atSafeSide(root.Position) then return true end

    local goal = exitPoint()

    if not goal then
        return false, "missing-lobby-exit"
    end

    state("Returning to lobby")

    return moveToPoint(goal, round, "Forest exit", function(pos)
        return horizontalDistance(pos, goal) <= CONFIG.WaypointRadius
            and atSafeSide(pos)
    end)
end

local function ensureLobby()
    local _, _, root = characterParts()

    if not root then return false end

    if atSafeSide(root.Position) or Zones.isPvP(root.Position) then
        return true
    end

    if occupied() then return false end

    local ok, why = pcall(function()
        Travel:FireServer("Trees")
    end)

    if not ok then
        log("Travel failed:", why)
        return false
    end

    local deadline = os.clock() + 6

    while running and os.clock() < deadline do
        local _, _, r = characterParts()

        if r and (atSafeSide(r.Position) or Zones.isPvP(r.Position)) then
            return true
        end

        task.wait(CONFIG.ScanInterval)
    end

    return false
end

local function returnWithFruit(round)
    stopMoving()

    local _, _, root = characterParts()

    if not root then return false, "no-character" end

    if not atSafeSide(root.Position) then
        if not sameRound(round) then
            return false, "round-changed"
        end

        enableNoclip(round)
        state("Returning to lobby with fruit")

        local ok, why = returnToLobby(round)

        stopMoving()
        disableNoclip()

        if not ok then
            return false, why
        end
    end

    log("Lobby reached | CarriedFruit:",
        LocalPlayer:GetAttribute("CarriedFruit"))

    return true
end

local function scanAndCollect(index, ctx, round)
    local deadline = os.clock() + CONFIG.DropWaitSeconds
    local tried, lastSummary = ctx.fruitTried or {}, nil
    ctx.fruitTried = tried

    log("Zone mutation scan:", index)

    while sameRound(round) and not occupied()
        and os.clock() < deadline do

        local info, count, matching, pickable, loaded, groundLoaded, rejects =
            scanFruit(index, tried, round)

        local summary = table.concat({
            tostring(count),
            tostring(matching),
            tostring(pickable),
            tostring(loaded),
            tostring(groundLoaded),
            rejects
        }, ":")

        if summary ~= lastSummary then
            log("Zone", index,
                "| GroundFruit:", count,
                "| Matching:", matching,
                "| Pickable:", pickable,
                "| Folder loaded:", loaded,
                "| Ground loaded:", groundLoaded,
                "| Rejected:", rejects ~= "" and rejects or "-")

            lastSummary = summary
        end

        if info then
            local attempt = tried[info.fruit]
                or {count = 0, lastAt = 0}

            attempt.count = attempt.count + 1
            tried[info.fruit] = attempt

            log("Pickup attempt:", info.fruit.Name,
                "| Mutation:", info.mutation,
                "| Giant:", info.giantValue or "-",
                "|", attempt.count, "/", CONFIG.MaxFruitAttempts)

            local ok, why = pickFruit(info, round)

            attempt.lastAt = os.clock()

            if carried() then
                ctx.picked = ctx.picked + 1

                log("CarriedFruit confirmed:", info.fruit.Name,
                    "| Mutation:", info.mutation,
                    "| Giant:", info.giantValue or "-")

                return true
            end

            if not ok then
                log("Pickup failed:", info.fruit.Name, "|", why)
            end
        end

        task.wait(CONFIG.ScanInterval)
    end

    if carried() then return true end

    log("Zone scan ended:", index, "| No confirmed carry")

    return false
end

-- สแกนผลที่ตกอยู่ในทุกโซนที่ผู้เล่นมี Force เข้าได้
-- ไม่ผูกกับเหตุการณ์ตัดต้นไม้ของเรา จึงเก็บผลจากต้นที่ผู้เล่นอื่นตัดได้ด้วย
local function scanAreaFruit(zones, tried, round)
    local _, _, root = characterParts()
    if not root then return nil end

    local best, bestDistance

    for _, index in ipairs(zones) do
        if not sameRound(round) or occupied() then break end

        local info = scanFruit(index, tried, round)

        if info then
            local distance = (root.Position - info.position).Magnitude

            if not bestDistance or distance < bestDistance then
                best, bestDistance = info, distance
            end
        end
    end

    return best
end

--==================================================
-- MAIN SWEEP WITH MUTATION PRIORITY
--==================================================

local function sweep(round, zones, ctx)
    if #zones == 0 then return end

    local attempts, queue, order, cached =
        ctx.attempts, {}, {}, {}

    for i, index in ipairs(zones) do
        order[index] = i
    end

    local highest = zones[#zones]
    local completed = 0
    local goal, goalOrder, nav
    local missingSince, finalSince
    local nextLog = 0
    local started = os.clock()
    local nextAreaFruitScan = 0
    ctx.fruitTried = ctx.fruitTried or {}
    local outcome = "round-ended-or-stopped"

    if not exitPoint() then
        return "missing-lobby-exit"
    end

    enableNoclip(round)

    log("Continuous Detour | Destination:", highest,
        "| WalkSpeed:", movementSpeed(select(2, characterParts())))

    local function clearGoal()
        stopMoving()
        goal, goalOrder, nav = nil, nil, nil
    end

    while sameRound(round) and not occupied() do
        local _, hum, root = characterParts()

        if not root then
            stopMoving()
            nav, missingSince, finalSince = nil, nil, nil
            task.wait(0.5)

        else
            local now = os.clock()

            if goal and arrived(root.Position, goal)
                and (not nav or motionResult == "arrived") then

                completed = math.max(completed, goalOrder)

                log("Reached Zone", zones[goalOrder],
                    "| Final:", highest)

                clearGoal()
                finalSince = nil

            elseif nav and motionResult then
                outcome = motionResult == "arrived"
                    and "arrival-not-confirmed"
                    or motionResult

                log("Direct Tween stopped:", outcome)
                break
            end

            local counts, total, eligible, ready, deferred, unavailable =
                scanGlobal(
                    attempts,
                    queue,
                    order,
                    root,
                    CONFIG.Debug and now >= nextLog
                )

            if now >= nextLog then
                local ids, summary = {}, {}

                for index in pairs(counts) do
                    table.insert(ids, index)
                end

                table.sort(ids)

                for _, index in ipairs(ids) do
                    table.insert(summary,
                        tostring(index) .. ":" .. tostring(counts[index]))
                end

                log("Global Scan | FruitTree:", total,
                    "| Visible Z(count):", table.concat(summary, ","),
                    "| Eligible:", eligible,
                    "| Queued:", ready + deferred + unavailable,
                    "| Deferred:", deferred,
                    "| Unloaded:", unavailable,
                    "| Harvested:", ctx.harvested,
                    "| Direct goal:", goalOrder and zones[goalOrder] or "-",
                    "| Final:", highest)

                nextLog = now + 3
            end

            -- ค้นหาผลในพื้นที่เป็นระยะ แม้ไม่มีการตัดต้นไม้ในรอบนี้
            if now >= nextAreaFruitScan and not occupied() then
                nextAreaFruitScan = now + CONFIG.AreaFruitScanInterval

                local fruitInfo = scanAreaFruit(
                    zones, ctx.fruitTried, round
                )

                if fruitInfo then
                    local attempt = ctx.fruitTried[fruitInfo.fruit]
                        or {count = 0, lastAt = 0}

                    attempt.count = attempt.count + 1
                    ctx.fruitTried[fruitInfo.fruit] = attempt

                    log("Area fruit found:", fruitInfo.fruit.Name,
                        "| Mutation:", fruitInfo.mutation,
                        "| Giant:", fruitInfo.giantValue or "-",
                        "| Zone:", fruitInfo.zone,
                        "| Attempt:", attempt.count)

                    local gotFruit, pickupReason = pickFruit(fruitInfo, round)
                    attempt.lastAt = os.clock()

                    if carried() then
                        ctx.picked = ctx.picked + 1
                        log("Area pickup confirmed:", fruitInfo.fruit.Name)
                        outcome = "return-with-fruit"
                        break
                    elseif not gotFruit then
                        log("Area pickup retry:", fruitInfo.fruit.Name,
                            "|", pickupReason)
                    end
                end
            end

            local resuming = false
            local target, distance = pickTarget(queue, attempts, root)

            if target and validTarget(target.tree)
                and (
                    isCutOnlyMutation(target.tree:GetAttribute("Mutation"))
                    or canReturnFrom(
                        target.position,
                        round,
                        CONFIG.DropWaitSeconds
                            + CONFIG.PickupConfirmSeconds + 5
                    )
                ) then

                local tree, key, targetPosition =
                    target.tree, target.key, target.position

                local name = tree.Name
                local mutation = tree:GetAttribute("Mutation")
                local giant = isGiantTarget(tree)
                local giantAmount = giantValue(tree)

                attempts[key] = (attempts[key] or 0) + 1

                log("Priority Target:", name,
                    "| Mutation:", mutation,
                    "| Priority:", getMutationPriority(mutation),
                    "| Giant:", giantAmount or "-",
                    "| Zone:", target.zone,
                    "| Distance:", math.floor(distance))

                nav, finalSince, missingSince = nil, nil, nil

                local result, sent, _, ownFell =
                    harvestWithEvidence(tree, round)

                stopMoving()
                resuming = true

                if result == "finished" then
                    attempts[key] = CONFIG.MaxAttemptsPerTree
                    queue[key] = nil

                    if ownFell or (sent or 0) > 0 then
                        ctx.harvested = ctx.harvested + 1

                        -- Chocolate: Cut Only
                        if mutation and isCutOnlyMutation(mutation) then
                            log("Tree fell | CUT ONLY:", name,
                                "| Mutation:", mutation,
                                "| Giant:", giantAmount or "-",
                                "| Zone:", target.zone,
                                "| Skip fruit pickup")

                        else
                            log("Tree fell:", name,
                                "| Mutation:", mutation,
                                "| Giant:", giantAmount or "-",
                                "| Zone:", target.zone,
                                "| Awaiting drop")

                            if scanAndCollect(target.zone, ctx, round) then
                                outcome = "return-with-fruit"
                                break
                            end
                        end
                    end

                elseif result == "other-cutter" then
                    attempts[key] = CONFIG.MaxAttemptsPerTree
                    queue[key] = nil

                    -- ต้นไม้ถูกผู้เล่นอื่นตัด: ตรวจผลที่ตกใน Zone เดิมด้วย
                    -- scanFruit จะกรอง Mutation/Giant ตาม CONFIG เดิม
                    log("Other player cut tree | Checking dropped fruit:",
                        name, "| Zone:", target.zone)

                    if scanAndCollect(target.zone, ctx, round) then
                        outcome = "return-with-fruit"
                        break
                    end

                elseif result == "unloaded" then
                    target.tree = nil
                end

                local _, _, afterRoot = characterParts()

                if result == "finished" and sameRound(round)
                    and afterRoot and goalOrder
                    and goalOrder < #zones
                    and target.order > goalOrder
                    and (afterRoot.Position - targetPosition).Magnitude
                        <= CONFIG.WaypointRadius then

                    completed = math.max(completed, target.order - 1)
                    clearGoal()
                end

                log("Harvest:", name, result,
                    "| Total:", ctx.harvested,
                    "| Resume direct:", goalOrder and zones[goalOrder] or highest)

            elseif completed >= #zones then
                if not finalSince then
                    finalSince = now
                    log("Destination reached; final global scan")

                elseif now - finalSince >= CONFIG.EndScanGrace then
                    -- ถึงปลายทางแล้วก็อย่าจบ sweep: สแกนต่อในรอบเดิม
                    -- เพื่อรับต้นไม้ที่เพิ่ง respawn หรือถูก stream เข้ามาทีหลัง
                    finalSince = now
                    log("Destination reached; continuing global scan | Harvested:", ctx.harvested)
                end

            else
                if not goal then
                    for i = #zones, completed + 1, -1 do
                        local index = zones[i]

                        if forceAllows(index) then
                            local point = cached[index] or routePoint(index)

                            if point then
                                cached[index] = point
                                goal, goalOrder = point, i

                                if i < #zones then
                                    log("Final waypoint not replicated; temporary direct goal:", index)
                                end

                                break
                            end
                        end
                    end
                end

                if not goal then
                    missingSince = missingSince or now

                    if now - missingSince >= CONFIG.MissingZoneGrace then
                        outcome = "destination-not-replicated"
                        log("Destination not replicated:", highest)
                        break
                    end

                elseif not forceAllows(zones[goalOrder]) then
                    outcome = "force-insufficient"
                    log("Destination Force insufficient:", zones[goalOrder])
                    break

                else
                    missingSince = nil

                    local dist = horizontalDistance(root.Position, goal)

                    if not nav then
                        local speed = movementSpeed(hum)

                        if speed <= 0 then
                            outcome = "zero-speed"
                            break
                        end

                        nav = {
                            best = dist,
                            lastProgress = now,
                            deadline = now + dist / speed + CONFIG.WaypointTimeout
                        }

                        local ok, reason = startLinearMove(
                            goal,
                            round,
                            "Direct Zone " .. zones[goalOrder]
                        )

                        if not ok then
                            outcome = reason or "tween-start-failed"
                            log("Direct Tween blocked:", outcome)
                            break
                        end

                    else
                        if dist < nav.best - 1 then
                            nav.best, nav.lastProgress = dist, now
                        end

                        if now >= nav.deadline
                            or now - nav.lastProgress >= CONFIG.NoProgressTimeout then

                            outcome = "direct-tween-timeout"
                            log("Direct Tween timeout:", zones[goalOrder])
                            break
                        end
                    end
                end
            end

            task.wait(resuming and 0 or CONFIG.ScanInterval)
        end
    end

    stopMoving()
    disableNoclip()

    local pending = 0

    for _ in pairs(queue) do
        pending = pending + 1
    end

    log("Direct Route summary | Destination:", highest,
        "| Reached:", completed >= #zones,
        "| Reason:", outcome,
        "| Harvested:", ctx.harvested,
        "| Pending:", pending,
        "| Seconds:", string.format("%.2f", os.clock() - started))

    return outcome
end
local function farmLoop()
    if not ensureLobby() then
        state("Cannot confirm forest/lobby")
        return
    end

    local previous

    while running do
        local round = waitForOpen(previous)
        if not round then break end

        local ctx = {
            attempts = {},
            harvested = 0,
            picked = 0
        }

        local zones

        while sameRound(round) and not zones do
            zones = eligibleZones()

            if not zones then
                pause(CONFIG.CountdownPoll)
            end
        end

        local _, _, root = characterParts()

        local safeStart = root
            and (atSafeSide(root.Position) or not previous or carried())

        if zones and #zones > 0 and safeStart then
            log("Force:", readForce(),
                "| Eligible:", table.concat(zones, ","))

            local returning = carried()

            while sameRound(round) do
                if returning or carried() then
                    local ok, why = returnWithFruit(round)

                    if not ok then
                        log("Lobby return incomplete:", why)
                        break
                    end

                    if occupied() then
                        state("At lobby; waiting for carry to clear")
                    end

                    while sameRound(round) and occupied() do
                        task.wait(CONFIG.ScanInterval)
                    end

                    if not sameRound(round) then break end

                    returning = false
                    state("Ready for next trip")
                    pause(CONFIG.RepeatDelay)
                end

                if not sameRound(round) or occupied() then
                    break
                end

                state("Scanning trees and matching fruit")

                local outcome = sweep(round, zones, ctx)

                returning = outcome == "return-with-fruit" or carried()

                if not returning then
                    break
                end
            end
        end

        stopMoving()
        disableNoclip()

        log("Round summary | Trees cut:", ctx.harvested,
            "| Pickups confirmed:", ctx.picked)

        previous = round

        if running then
            state("Waiting for next tree round")
        end
    end
end

local function updateToggle()
    if not toggle then return end

    toggle.Text = running and "STOP"
        or (workerActive and "STOPPING..." or "START")

    toggle.BackgroundColor3 = running
        and Color3.fromRGB(55, 150, 85)
        or Color3.fromRGB(55, 110, 180)
end

local function stop()
    running = false

    releasePrompt()
    releaseFellObserver()
    stopMoving()
    disableNoclip()

    updateToggle()
end

local function hasAnyTargetEnabled()
    if CONFIG.Giant.Enabled then
        return true
    end

    for _, enabled in pairs(CONFIG.TargetMutations) do
        if enabled == true then
            return true
        end
    end

    return false
end

local function start()
    if running or workerActive then return end

    if not CONFIG.Enabled then
        state("Auto Farm is disabled in CONFIG")
        return
    end

    if not hasAnyTargetEnabled() then
        state("Select at least one mutation or enable Giant")
        return
    end

    running, workerActive = true, true
    updateToggle()

    task.spawn(function()
        local ok, err = pcall(farmLoop)

        running, workerActive = false, false

        releasePrompt()
        releaseFellObserver()
        stopMoving()
        disableNoclip()
        updateToggle()

        if not ok then
            state("Error - see log")
            warn("[AutoMutationFruit] Error:", err)
        end
    end)
end


-- ไม่มี UI: ควบคุมผ่าน getgenv().StopAutoMutationFruit() ได้
local env = getgenv()
if type(env.__AutoMutationFruitStop) == "function" then
    pcall(env.__AutoMutationFruitStop)
end

env.__AutoMutationFruitStop = stop
env.StopAutoMutationFruit = stop
env.StartAutoMutationFruit = start

log("Loaded | Auto Mutation Fruit V2 | Giant >= "
    .. tostring(CONFIG.Giant.MinimumValue)
    .. " + Mutation Priority + Chocolate Cut Only")

if CONFIG.Enabled then
    start()
end
