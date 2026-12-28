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
