--==============================================================
-- 1. GUARD & SERVICES
--==============================================================
do
    local env = (getgenv and getgenv()) or _G
    if env.FarmAFishLoaded then
        warn("[FarmAFish] sudah jalan")
        return
    end
    env.FarmAFishLoaded = true
end

local RS                = game:GetService("ReplicatedStorage")
local Players           = game:GetService("Players")
local CollectionService = game:GetService("CollectionService")
local HttpService       = game:GetService("HttpService")
local Lighting          = game:GetService("Lighting")
local RunService        = game:GetService("RunService")
local TweenService      = game:GetService("TweenService")
local UserInputService  = game:GetService("UserInputService")
local VIM               = game:GetService("VirtualInputManager")
local VirtualUser       = game:GetService("VirtualUser")
local player            = Players.LocalPlayer

local function requireWithRetry(pathFn, name, maxRetry)
    for _ = 1, maxRetry or 30 do
        local ok, result = pcall(pathFn)
        if ok and result then return result end
        task.wait(1)
    end
    warn("[requireWithRetry] GAGAL load: " .. name)
    return nil
end

local function tryRequire(fn)
    local ok, r = pcall(fn)
    return ok and r or nil
end

local function countKeys(t)
    local n = 0
    for _ in pairs(t) do n += 1 end
    return n
end

--==============================================================
-- 2. GAME MODULES & REMOTES
--==============================================================
local TS = RS:WaitForChild("TS", 30)
if not TS then return end

local playerDataMod = requireWithRetry(function()
    return require(TS:WaitForChild("state", 10):WaitForChild("player-data", 10))
end, "player-data")
if not playerDataMod then return end

local getPlayerData = playerDataMod.getPlayerData

local function getData()
    local ok, d = pcall(playerDataMod.getPlayerDataById, tostring(player.UserId))
    return ok and d or nil
end

local remotes = require(TS:WaitForChild("remotes")).default
local shopMod = require(TS.state:WaitForChild("shop-restock"))
local shopRestock, ShopType, personalRestockItems =
    shopMod.shopRestock, shopMod.ShopType, shopMod.personalRestockItems
local travellingMerchants = require(TS.state:WaitForChild("travelling-merchant")).travellingMerchants

local craftingUtils = requireWithRetry(function()
    return require(TS:WaitForChild("utils"):WaitForChild("crafting.utils"))
end, "crafting.utils")

local petAgeUtils = requireWithRetry(function()
    return require(TS:WaitForChild("utils"):WaitForChild("pet-age.utils"))
end, "pet-age.utils")

local invState = requireWithRetry(function()
    repeat task.wait(0.5) until player:FindFirstChild("PlayerScripts")
    return require(player.PlayerScripts.TS.ui.features.toolbar["inventory.state"])
end, "inventory.state")

-- modul opsional (boleh nil)
local getSharedTime = tryRequire(function()
    return require(game:GetService("StarterPlayer").StarterPlayerScripts.TS.systems.core.sharedTime).getSharedTime
end)
local PET_MUTATION_TIME = tryRequire(function() return require(TS.constants).PET_MUTATION_TIME end)
local PetMutations      = tryRequire(function() return require(TS.lists.game["pet-mutations"]).PetMutations end)
local BAITS_CONFIG      = tryRequire(function() return require(TS.lists.game.bait).Baits end)
local BAIT_MOD          = tryRequire(function() return require(TS.lists.game.bait) end)
local fishUtils         = tryRequire(function() return require(TS.utils["fish.utils"]) end)
local MAX_AGE           = petAgeUtils and petAgeUtils.MAX_AGE

local CHRISTMAS_BITMASK = 8388608
pcall(function()
    local bits = require(TS.lists.game["mutation-bits"]).MUTATION_BITS
    if bits and bits.Christmas then CHRISTMAS_BITMASK = 2 ^ bits.Christmas end
end)

-- remo container + semua remote
local Container = RS:WaitForChild("rbxts_include"):WaitForChild("node_modules")
    :WaitForChild("@rbxts"):WaitForChild("remo"):WaitForChild("src"):WaitForChild("container")

local function getRemote(name)
    local ok, r = pcall(function() return Container:WaitForChild(name, 10) end)
    return ok and r or nil
end

local R = {
    -- wajib
    placeBuilding = Container:WaitForChild("ponds.placeBuilding"),
    selectCraft   = Container:WaitForChild("crafting.selectCraftingItem"),
    submitCraft   = Container:WaitForChild("crafting.submitItems"),
    startCraft    = Container:WaitForChild("crafting.startCraft"),
    collectCraft  = Container:WaitForChild("crafting.collectCraft"),
    goldenBuy     = Container:WaitForChild("merchant.purchaseItem"),
    -- event
    xmCollectFish = Container:FindFirstChild("bait.collectFish"),
    xmFeedSanta   = Container:FindFirstChild("christmas.feedSantaAll"),
    xmDialogue    = Container:FindFirstChild("npc.dialogueCompleted"),
    xmOpenGift    = Container:FindFirstChild("christmas.openGift"),
    xmClaimPickup = Container:FindFirstChild("pickup.claimPickup"),
    -- opsional
    useTimeWatch      = getRemote("gear.useTimeWatch"),
    equipTool         = getRemote("tools.equipTool"),
    placePet          = getRemote("pets.placePetFromInventory"),
    requestPosition   = getRemote("pets.requestPosition"),
    pickUpPet         = getRemote("pets.pickUpPet"),
    switchLoadout     = getRemote("pets.switchPetLoadout"),
    startMutation     = getRemote("pets.startMutation"),
    collectMutation   = getRemote("pets.collectMutation"),
    choosePetMutation = getRemote("pets.choosePetMutation"),
    usePetGear        = getRemote("pets.usePetGearOnPet"),
    -- shop (remo functions)
    buyGear = remotes.shop.purchaseGear,
    buyBait = remotes.shop.purchaseBait,
    buyEgg  = remotes.shop.purchaseEgg,
}

local function safeFire(remote, ...)
    if not remote then return false end
    local args = { ... }
    return (pcall(function() remote:FireServer(table.unpack(args)) end))
end

local function safeInvoke(remote, ...)
    if not remote then return false, "remote nil" end
    local args = { ... }
    return pcall(function() return remote:InvokeServer(table.unpack(args)) end)
end

--==============================================================
-- 3. CONFIG & STATE
--==============================================================
local CFG = {
    -- Time Jumper mutation loop
    TargetAge = 50, HelperMinAge = 100,
    MaxJumperPerWave = 30,
    MaxJumperTotal   = 0,
    JumperInterval = 3, JumperCooldown = 1.5, JumperBeforeSwitch = 3, JumperSwitchDelay = 1.5,
    WaitAfterPlace = 0.5, MutationCooldown = 2, SpeedupPlaceCount = 10, MaxCyclesBeforeStop = 999,
    -- loadout slot
    MainLoadout = 0, ResetLoadout = 1, WaitingLoadout = 1, CollectLoadout = 4, LoadoutSwitchDelay = 1.5,
    -- anti afk
    AntiAfkInterval = 60,
    -- shop
    Interval = 5, BuyAll = true, BaitWL = {}, BaitBL = {}, BuyDelay = 0.25, StockTTL = 1.5,
    GoldenInterval = 3, GoldenIdleInterval = 10, GoldenBuyDelay = 0.25, GoldenBulkLoopDelay = 0.4, GoldenMaxPass = 8,
    -- food tray
    FoodOn = false, FoodInt = 30, FoodCat = "booster",
    FoodList = { "SupremeFoodTray", "AdvancedFoodTray", "BasicFoodTray" },
    FoodPos = Vector3.new(10.86, 0.5, -11),
    -- craft lama
    CraftOn = false, CraftItem = "TimeJumper", CraftCat = "gear",
    CraftMats = { { n = "TeleportWand", a = 10 }, { n = "MagnifyingGlass", a = 25 }, { n = "SupremeAutoFeeder", a = 1 } },
}

local ALL_MUTATIONS = { "Diamond", "Silver", "Radiant", "Huge", "Lightning", "Guardian", "Gold", "Tiny", "Aquatic", "Tamed" }
local GEAR_LIST = {
    "NetMover", "FoodScoop", "MagnifyingGlass", "TeleportWand", "StarLock", "TradingTicket",
    "BasicAutoFeeder", "AdvancedAutoFeeder", "SupremeAutoFeeder", "ExtremeAutoFeeder", "GodlyAutoFeeder",
    "BasicFoodTray", "AdvancedFoodTray", "SupremeFoodTray", "XpCookie", "PetToy", "PetWhistle",
    "GoldenCookie", "EggHatcher", "EggIncubator", "MutationBeacon", "StormHorn", "SizeDice", "LuckyWorm", "BabyBottle",
}
local EGG_WL = { "Starter", "Novice", "Forest", "Polar", "Tropical", "Exotic" }
local FEEDERS = { "BasicAutoFeeder", "AdvancedAutoFeeder", "SupremeAutoFeeder", "GoldenAutoFeeder", "ExtremeAutoFeeder", "GodlyAutoFeeder" }

local COOKIE_DIAMOND, COOKIE_XP, GEAR_PET_TOY = "DiamondCookie", "XpCookie", "PetToy"
local COOKIE_REFRESH_TIME, PET_TOY_REFRESH_TIME = 600, 300

local SPECIES_FILTER = {
    leveling = { "pegazeus", "darkphoenix" },
    speedup  = { "darkphoenix", "eviltrex" },
    collect  = { "darkphoenix", "werewolf" },
}
local DC_SPECIES_FILTER = {
    leveling = { "piñata", "darkphoenix" },
    speedup  = { "darkphoenix", "eviltrex" },
    collect  = { "darkphoenix", "werewolf" },
}

-- urutan kualitas mutasi (key = lowercase)
local TIER = {
    none = 0, tamed = 1, guardian = 2, tiny = 3, aquatic = 4,
    lightning = 5, radiant = 6, huge = 7, silver = 8, gold = 9, diamond = 10,
}

local CRAFT_TIME_FALLBACK = { DiamondCookie = 300, YolkBreaker = 600, TimeJumper = 600, ShieldLock = 1500, NetRetractor = 1500 }

-- State: Auto Mutation (Time Jumper)
local B = {
    isRunning = false, loopId = 0,
    wavePhase = "idle", currentWave = {},
    placedPets = {}, pickedUpPets = {},
    placedLeveling = {}, placedSpeedup = {},
    mutationInProgress = {}, processedMutation = {},
    selectedMutations = {},
    levelingPets = {}, speedupPets = {}, targetPets = {}, collectPets = {},
    currentLoadout = nil, lastLoadoutSwitch = 0, lastMutationAction = 0,
    totalBoosted = 0, totalMutated = 0, cycleCount = 0,
    jumperCounter = 0, lastJumperFire = 0, boostJumperCount = 0, boostLoadoutSwitching = false,
    waveJumperUsed = 0,
    waveSkipped = {},
    maxPlacePerWave = 0,
    useAutoPetToy = false, useAutoCookie = false,
    collectSetupDone = false,
    mutatingPetId = nil, unknownCount = 0,
    protectedPets = {},
}
local GRADUATED_PETS = {}
local PROTECT = { tj = false, dc = false }

-- State: scheduler / shop / event
local S = {
    gOn = false, bOn = false, eOn = false, gdOn = false, gdActive = false,
    nextGear = 0, nextBait = 0, nextEgg = 0, nextGolden = 0, nextFood = 0, nextCraftTry = 0,
    stockCache = {},
    xmasOn = false, xmasThread = nil,
}

-- UI hook (diisi saat GUI dibuat, supaya logic bisa kirim notifikasi)
local UI = { Notify = function() end }

--==============================================================
-- 4. HELPERS
--==============================================================
local function normalizeMutation(name)
    if not name or name == "" then return "none" end
    return (tostring(name):gsub("^%s*(.-)%s*$", "%1"):lower())
end

local function isLockedMutation(name)
    if not name or name == "" then return false end
    return normalizeMutation(name) == "diamond"
end

local function sysNotify(title, text)
    pcall(function()
        game:GetService("StarterGui"):SetCore("SendNotification", {
            Title = title, Text = text, Duration = 15,
        })
    end)
end

-- ---- pet data ----
local function getPetAge(pd)
    if not (petAgeUtils and pd) then return 0 end
    local ok, age = pcall(petAgeUtils.getPetAgeFromData, pd)
    return ok and (age or 0) or 0
end

local function getPetMutation(pd)
    if not pd then return "None" end
    local candidates = { pd.mutation, pd.mutations, pd.mutationType, pd.mutationName, pd.attributes and pd.attributes.mutation }
    for _, m in ipairs(candidates) do
        if m and m ~= "" and m ~= "None" then
            if type(m) == "table" then
                for _, v in pairs(m) do
                    if v and v ~= "" and v ~= "None" then return tostring(v) end
                end
            else
                return tostring(m)
            end
        end
    end
    return "None"
end

local function getPetType(pd, default)
    return pd.petType or pd.type or pd.species or pd.model or default or "Unknown"
end

local function getInvPets()
    local d = getData()
    return d and d.inventory and d.inventory.pets or nil
end

local function getGearAmount(name)
    local d = getData()
    local g = d and d.inventory and d.inventory.gears and d.inventory.gears[name]
    return g and (g.amount or 0) or 0
end

local function getFormattedPetWeight(pd)
    if not (petAgeUtils and petAgeUtils.calculatePetWeight) then return "0.0kg" end
    local ok, weight = pcall(petAgeUtils.calculatePetWeight, pd)
    if not ok or not weight then return "0.0kg" end
    if petAgeUtils.formatPetWeight then
        local ok2, formatted = pcall(petAgeUtils.formatPetWeight, weight)
        if ok2 and formatted then return formatted end
    end
    if weight >= 1000 then return string.format("%.2ft", weight / 1000) end
    return string.format("%.2fkg", weight)
end

local function buildNameMap()
    local map = {}
    if not invState then return map end
    local ok, stacked = pcall(function() return invState.inventoryStackedData() end)
    if not ok or not stacked then return map end
    for _, item in pairs(stacked) do
        if tostring(item.toolType):lower():find("pet") and item.items and item.items[1] then
            local pid = item.items[1].id
            if pid then map[pid] = item.displayName or item.itemName or tostring(pid) end
        end
    end
    return map
end

local function makePetEntry(id, pd, nameMap)
    local petType = getPetType(pd)
    local nick = pd.nickname or pd.name or pd.displayName or pd.petName
    local name = nameMap[id]
    if not name or name == "" or name == tostring(id) then
        if nick and nick ~= "" and tostring(nick):lower() ~= tostring(petType):lower() then
            name = string.format("%s (%s)", tostring(petType), tostring(nick))
        else
            name = tostring(petType)
        end
    end
    return { id = id, age = getPetAge(pd), mutation = getPetMutation(pd), displayName = tostring(name) }
end

local function gearPetLabel(p, idx)
    local mut = (p.mutation and p.mutation ~= "" and p.mutation ~= "None") and p.mutation or "No Mutation"
    return string.format("%s | %s | Age %.1f%s", p.displayName, mut, p.age or 0, idx and ("  #" .. idx) or "")
end

local function matchesSpecies(text, filter)
    local n = string.lower(tostring(text or ""))
    for _, key in ipairs(filter) do
        if n:find(key, 1, true) then return true end
    end
    return false
end

-- scan pet inventory.
-- opts: filter (list species), minAge, skipLocked
local function scanPets(opts)
    opts = opts or {}
    local pets = getInvPets()
    if not pets then return {} end
    local nameMap = buildNameMap()
    local list = {}
    for id, pd in pairs(pets) do
        local pass = not (opts.skipLocked and isLockedMutation(getPetMutation(pd)))
            and getPetAge(pd) >= (opts.minAge or 0)
        if pass then
            local entry = makePetEntry(id, pd, nameMap)
            if not opts.filter
                or matchesSpecies(getPetType(pd, ""), opts.filter)
                or matchesSpecies(entry.displayName, opts.filter) then
                list[#list + 1] = entry
            end
        end
    end
    table.sort(list, function(a, b)
        if a.displayName ~= b.displayName then return a.displayName < b.displayName end
        return a.age < b.age
    end)
    for i, p in ipairs(list) do p.label = gearPetLabel(p, i) end
    return list
end

-- ---- gear buff (cookie / pet toy) ----
local PetGear = {}

function PetGear.buffLeft(pd, name)
    local expire = pd and pd.activeGearBuffs and pd.activeGearBuffs[name]
    if type(expire) ~= "number" then return 0 end
    return math.max(0, expire - os.time())
end

function PetGear.needs(petId, gearName, minTime)
    local pets = getInvPets()
    local pd = pets and pets[petId]
    if not pd then return false end
    return PetGear.buffLeft(pd, gearName) <= minTime
end

-- equip gear lalu pakai ke pet
function PetGear.use(petId, gearName, delay)
    delay = delay or 0.5
    if getGearAmount(gearName) <= 0 then return false end
    safeFire(R.equipTool, gearName, "gear")
    task.wait(delay)
    local ok = safeFire(R.usePetGear, petId)
    task.wait(delay)
    return ok
end

-- ---- loadout ----
local function switchLoadout(idx)
    if B.currentLoadout == idx then return true end
    if not R.switchLoadout then return false end
    local elapsed = os.clock() - B.lastLoadoutSwitch
    if elapsed < CFG.LoadoutSwitchDelay then task.wait(CFG.LoadoutSwitchDelay - elapsed) end
    local ok = pcall(function() R.switchLoadout:InvokeServer(idx) end)
    if ok then
        B.currentLoadout = idx
        B.lastLoadoutSwitch = os.clock()
        task.wait(CFG.LoadoutSwitchDelay)
    end
    return ok
end

-- ---- mesin mutasi (label di workspace) ----
local function readMachineLabel()
    local labels = CollectionService:GetTagged("petMutationLabel")
    if #labels == 0 then return "Unknown" end
    local text = labels[1].Text
    if text == "MUTATION" or text == "" then return "Idle" end
    if text == "READY!" then return "Ready" end
    return "InProgress"
end

local function getMachineLabelState()
    if getSharedTime and PET_MUTATION_TIME then
        local d = getData()
        if d then
            local pm = d.petMutation
            if pm == nil then return "Idle" end
            local ok, now = pcall(getSharedTime)
            if not ok or not now then return "InProgress" end
            local total = PET_MUTATION_TIME / (pm.depletionRate or 1)
            return (now - pm.timeStarted) >= total and "Ready" or "InProgress"
        end
    end
    return readMachineLabel()
end

-- Prompt "ambil mutasi baru / tetap yang lama".
-- forceTake = true -> selalu ambil. return: ok, takeNew
local function resolveMutationPrompt(newMut, forceTake)
    if not R.choosePetMutation then return false, false end
    local data = getData()
    local pm = data and data.petMutation
    if not pm then return true, true end -- tidak ada prompt = mutasi langsung terpasang

    local oldMut = pm.petData and pm.petData.mutation
    newMut = newMut or pm.rolledMutation
    if not newMut then
        pcall(function() R.choosePetMutation:InvokeServer(true) end)
        return false, false
    end

    local oldTier = TIER[normalizeMutation(oldMut)] or 0
    local newTier = TIER[normalizeMutation(newMut)] or 0
    local takeNew = forceTake or newTier > oldTier

    local ok = pcall(function() R.choosePetMutation:InvokeServer(not takeNew) end)
    task.wait(1)
    return ok, takeNew
end
-- true = mutasi target wajib diambil. Dengan protect, target yang tier-nya lebih rendah dari mutasi lama ditolak.
local function shouldForceTake(newMut, isTarget, protect)
    local n = normalizeMutation(newMut)
    if n == "diamond" then return true end
    if not isTarget then return false end
    if protect then
        local d = getData()
        local pm = d and d.petMutation
        local old = pm and pm.petData and pm.petData.mutation
        if (TIER[n] or 0) < (TIER[normalizeMutation(old)] or 0) then return false end
    end
    return true
end

-- deteksi macet: tanda kemajuan tidak berubah selama STUCK_LIMIT detik
local STUCK_LIMIT = 300
local function newStuckWatch()
    local w = { sig = nil, t = os.clock() }
    function w.touch() w.t = os.clock() end
    function w.check(sig)
        if sig ~= w.sig then w.sig, w.t = sig, os.clock(); return false end
        return (os.clock() - w.t) >= STUCK_LIMIT
    end
    return w
end

--==============================================================
-- 5. WEBHOOK
--==============================================================
local WEBHOOK = {
    url = "", enabled = true, notifyJumperEmpty = true,
    username = "Farm A Fish - Mutation Log",
    lastJumperEmptyNotify = 0, lastCookieEmptyNotify = 0,
}
local FOOTER = { text = "Farm A fish | by SUKI" }

local function playerName() return player.DisplayName or player.Name or "Unknown" end
local function getJumperCount() return getGearAmount("TimeJumper") end

local function sendWebhook(payload)
    if not WEBHOOK.enabled or WEBHOOK.url == "" then return end
    task.spawn(pcall, function()
        local req = (syn and syn.request) or (http and http.request) or http_request or request
        if not req then return end
        req({
            Url = WEBHOOK.url, Method = "POST",
            Headers = { ["Content-Type"] = "application/json" },
            Body = HttpService:JSONEncode(payload),
        })
    end)
end

local function sendEmbed(embed)
    embed.footer = FOOTER
    embed.timestamp = DateTime.now():ToIsoDate()
    sendWebhook({ username = WEBHOOK.username, embeds = { embed } })
end

local function sendMutationEmbed(petName, petWeight, mutationName, remainLabel, remainValue)
    sendEmbed({
        title = "🧬 Mutation Result (Target Achieved)", color = 0x9B59B6,
        fields = {
            { name = "👤 Player", value = tostring(playerName()), inline = true },
            { name = "🐾 Pet", value = tostring(petName), inline = true },
            { name = "⚖️ Pet Weight", value = tostring(petWeight), inline = true },
            { name = "✨ Acquired Mutation", value = tostring(mutationName or "None"), inline = true },
            { name = remainLabel, value = tostring(remainValue), inline = true },
        },
    })
end

local function sendEmptyEmbed(title, itemName, icon, note)
    sendEmbed({
        title = title, color = 0xE74C3C,
        description = "You have run out of " .. itemName .. " in your inventory. "
            .. (note or "Auto-mutation will stop until you craft or restock them."),
        fields = {
            { name = "👤 Player", value = tostring(playerName()), inline = true },
            { name = (icon or "⏱️") .. " " .. itemName .. " Remnant", value = "0", inline = true },
        },
    })
end

local function notifyJumperEmpty()
    if not WEBHOOK.notifyJumperEmpty then return end
    if os.time() - WEBHOOK.lastJumperEmptyNotify <= 120 then return end
    WEBHOOK.lastJumperEmptyNotify = os.time()
    sendEmptyEmbed("⚠️ TIMEJUMPER SOLD!", "TimeJumpers")
end

local function notifyCookieEmpty()
    if not WEBHOOK.notifyJumperEmpty then return end
    if os.time() - WEBHOOK.lastCookieEmptyNotify <= 120 then return end
    WEBHOOK.lastCookieEmptyNotify = os.time()
    sendEmptyEmbed("⚠️ DIAMOND COOKIE SOLD!", "DiamondCookies", "🍪", "Cookie boosting is paused until you craft or restock them.")
end

local function sendStopEmbed(source, reason, color)
    sendEmbed({
        title = "⏹️ " .. source .. " Stopped", color = color or 0xF1C40F,
        description = tostring(reason),
        fields = {
            { name = "👤 Player", value = tostring(playerName()), inline = true },
            { name = "⏱️ TimeJumper", value = tostring(getJumperCount()), inline = true },
            { name = "🍪 DiamondCookie", value = tostring(getGearAmount("DiamondCookie")), inline = true },
        },
    })
end

--==============================================================
-- 6. ANTI-AFK
--==============================================================
local AntiAfk = { running = false }

local function fireAntiAfk()
    pcall(function() VIM:SendKeyEvent(true, Enum.KeyCode.Z, false, game) end)
    task.wait(0.05)
    pcall(function() VIM:SendKeyEvent(false, Enum.KeyCode.Z, false, game) end)
    pcall(function()
        VirtualUser:CaptureController()
        VirtualUser:ClickButton2(Vector2.new(0, 0))
    end)
end

local function startAntiAfk()
    if AntiAfk.running then return end
    AntiAfk.running = true
    task.spawn(function()
        task.wait(1)
        fireAntiAfk()
        while AntiAfk.running do
            task.wait(CFG.AntiAfkInterval)
            fireAntiAfk()
        end
    end)
end

local function stopAntiAfk() AntiAfk.running = false end
startAntiAfk()

--==============================================================
-- 7. SHOP / GOLDEN MERCHANT
--==============================================================
local function stockKey(shopType, itemType) return shopType .. "|" .. itemType end

local function getStock(shopType, itemType)
    local key, now = stockKey(shopType, itemType), os.clock()
    local cached = S.stockCache[key]
    if cached and (now - cached.t) < CFG.StockTTL then return cached.v end

    local val = 0
    local ok, rs, personal, data = pcall(function()
        return shopRestock(), personalRestockItems(), getPlayerData(player)
    end)
    if ok and rs and data then
        local pr = data.personalRestocks and data.personalRestocks[shopType]
        local active = pr and pr.endTime and os.time() < pr.endTime
        local avail
        if active then
            local uid = tostring(player.UserId)
            avail = personal[uid] and personal[uid][shopType] and personal[uid][shopType][itemType] or 0
        else
            avail = rs.availableItems and rs.availableItems[shopType] and rs.availableItems[shopType][itemType] or 0
        end
        local bought = 0
        local pur = data.shopPurchases and data.shopPurchases[shopType]
        if pur and pur.purchases then
            if active and pur.currentTimeSlot == pr.timeSlot then
                bought = pur.purchases[itemType] or 0
            elseif not active and pur.currentTimeSlot == rs.currentTimeSlot then
                bought = pur.purchases[itemType] or 0
            end
        end
        val = math.max(0, avail - bought)
    end
    S.stockCache[key] = { v = val, t = now }
    return val
end

-- daftar nama item yang tersedia di shop (dengan whitelist/blacklist opsional)
local function getAvailableNames(shopType, wl, bl)
    local names = {}
    local rs = shopRestock()
    local shop = rs and rs.availableItems and rs.availableItems[shopType]
    if not shop then return names end
    local wlSet, blSet
    if wl and #wl > 0 then wlSet = {} for _, v in ipairs(wl) do wlSet[v] = true end end
    if bl and #bl > 0 then blSet = {} for _, v in ipairs(bl) do blSet[v] = true end end
    for t in pairs(shop) do
        if (not wlSet or wlSet[t]) and not (blSet and blSet[t]) then names[#names + 1] = t end
    end
    return names
end

-- beli semua stok. flag = nama key di S (gOn / bOn / eOn) supaya bisa berhenti saat toggle off
local function bulkBuy(shopType, items, buyFn, flag)
    for _, itemType in ipairs(items) do
        if not S[flag] then return end
        local remaining = getStock(shopType, itemType)
        if remaining > 0 then
            local max = CFG.BuyAll and (remaining + 2) or 1
            for a = 1, max do
                if not S[flag] then return end
                if not pcall(buyFn, itemType) then break end
                S.stockCache[stockKey(shopType, itemType)] = nil
                if a < max then task.wait(CFG.BuyDelay) end
            end
        end
    end
end

local function bulkGear() bulkBuy(ShopType.Gear, GEAR_LIST, R.buyGear, "gOn") end
local function bulkBait() bulkBuy(ShopType.Bait, getAvailableNames(ShopType.Bait, CFG.BaitWL, CFG.BaitBL), R.buyBait, "bOn") end
local function bulkEgg()  bulkBuy(ShopType.Eggs, getAvailableNames(ShopType.Eggs, EGG_WL), R.buyEgg, "eOn") end

local function getGoldenStock()
    local m = travellingMerchants()
    local md = m and m.golden
    if not md or not md.isActive or not md.availableStock then return {}, false end
    local map = {}
    for k, v in pairs(md.availableStock) do map[k] = v end
    return map, true
end

local function goldenBulkBuy()
    local pass = 0
    while S.gdOn and pass < CFG.GoldenMaxPass do
        pass += 1
        local map, active = getGoldenStock()
        if not active then break end
        local targets = {}
        for name, stock in pairs(map) do
            if stock > 0 then targets[#targets + 1] = name end
        end
        if #targets == 0 then break end
        for _, name in ipairs(targets) do
            if not S.gdOn then break end
            pcall(function() R.goldenBuy:FireServer("golden", name) end)
            task.wait(CFG.GoldenBuyDelay)
        end
        task.wait(CFG.GoldenBulkLoopDelay)
    end
end

--==============================================================
-- 8. FOOD TRAY & CRAFTING (lama)
--==============================================================
local function doFood()
    for _, foodName in ipairs(CFG.FoodList) do
        if getGearAmount(foodName) > 0 then
            pcall(function() R.placeBuilding:InvokeServer(CFG.FoodCat, foodName, CFG.FoodPos) end)
            return
        end
    end
end

local function getCraftTime(id, cat)
    if craftingUtils and craftingUtils.getCraftingTime then
        local ok, r = pcall(craftingUtils.getCraftingTime, id, cat)
        if ok and type(r) == "number" and r > 0 then return r end
    end
    return CRAFT_TIME_FALLBACK[id] or 600
end

-- sisa waktu craft (detik) dari data crafting; nil kalau belum mulai
local function craftRemaining(cr, cat)
    if not cr or not cr.timeStarted then return nil end
    local acc = cr.accumulatedProgress or 0
    local last = cr.lastProgressUpdate or cr.timeStarted
    local rate = cr.depletionRate or 1
    return math.max(0, getCraftTime(cr.id, cat) - (acc + (os.time() - last) * rate))
end

local function getLegacyCraft()
    local data = getPlayerData(player)
    local c = data and data.crafting and data.crafting[CFG.CraftCat]
    return (c and c.id) and c or nil
end

local function doCraftOnce()
    local ok = pcall(function() R.selectCraft:FireServer(CFG.CraftItem, CFG.CraftCat) end)
    task.wait(0.3)
    if ok then
        local mats = {}
        for _, m in ipairs(CFG.CraftMats) do
            for _ = 1, m.a do mats[#mats + 1] = m.n end
        end
        ok = pcall(function() R.submitCraft:FireServer(mats, CFG.CraftCat) end)
        task.wait(0.3)
    end
    if ok then
        ok = pcall(function() R.startCraft:FireServer(CFG.CraftCat) end)
        task.wait(0.3)
    end
    return ok
end

local function collectCraft()
    return pcall(function() R.collectCraft:FireServer(CFG.CraftCat) end)
end

--==============================================================
-- 9. EVENT 
--==============================================================
local XMAS = {
    CollectDelay = 0.01, OpenGiftDelay = 0.01, PickupDelay = 0.03,
    DialogueRefresh = 10, CheckDelay = 1, StepWait = 0.5,
    FeedWait = 0.4,
    FeedMax = 40,         -- maksimal feed per siklus
    FeedNoChange = 2,     -- berhenti kalau 2x feed tidak ada perubahan
    PickupTries = 3,
    PickupIdle = 2,
    PickupMaxTime = 10,
    BagStall = 3,         -- siklus tanpa pengurangan ikan di tas sebelum jeda
    StallWait = 5,        -- lama jeda saat macet (detik)
}

local XMAS_NET_BASE = {
    ["10x10"] = 5, ["15x15"] = 6, ["20x20"] = 7, ["25x25"] = 8,
    ["30x30"] = 9, ["35x35"] = 10, ["40x40"] = 10, ["45x45"] = 11,
}
local xmasLearnedBonus = 0
local lastDialogue = 0

local function isChristmas(mut)
    if not mut then return false end
    if typeof(mut) == "number" then return math.floor(mut / CHRISTMAS_BITMASK) % 2 == 1 end
    if type(mut) == "table" then
        for _, v in pairs(mut) do
            if typeof(v) == "string" and v:lower() == "christmas" then return true end
        end
    end
    return false
end

local function xmasBaseCapacity(b)
    local bt = type(b.bait) == "table" and b.bait.baitType or nil
    local cfg = bt and BAITS_CONFIG and BAITS_CONFIG[bt]
    if not (cfg and cfg.netSize) then return 10 end
    if BAIT_MOD and BAIT_MOD.getNetCapacity then
        local ok, cap = pcall(BAIT_MOD.getNetCapacity, cfg.netSize)
        if ok and type(cap) == "number" and cap > 0 then return cap end
    end
    return XMAS_NET_BASE[cfg.netSize] or 10
end

local function xmasGetPond()
    local pd = getPlayerData(player)
    local pond = pd and pd.ponds and pd.currentPond and pd.ponds[pd.currentPond]
    if type(pond) == "table" and type(pond.baits) == "table" then return pond end
end

local function xmasFishes(bait)
    return type(bait.fishes) == "table" and bait.fishes or {}
end

local function xmasEvent()
    local pd = getPlayerData(player)
    return pd and pd.events and pd.events.Christmas
end

-- jumlah ikan Christmas di tas (inventory.fishes)
local function xmasBagCount()
    local d = getData()
    local fishes = d and d.inventory and d.inventory.fishes
    if type(fishes) ~= "table" then return 0 end
    local n = 0
    for _, fish in pairs(fishes) do
        if type(fish) == "table" and isChristmas(fish.mutations) then
            n += 1
        end
    end
    return n
end

local function xmasGiftCount()
    local ch = xmasEvent()
    return ch and type(ch.gifts) == "table" and #ch.gifts or 0
end

-- true kalau semua bait full dan semua ikan sudah Christmas
local function xmasReady()
    local pond = xmasGetPond()
    if not pond then return false end

    local d = getData()
    local lvl = d and d.rebirthShopPurchases and d.rebirthShopPurchases.rebirth_baitupgrade
    local bonus = math.max(xmasLearnedBonus, type(lvl) == "number" and lvl or 0)

    for _, b in pairs(pond.baits) do
        if type(b) == "table" then
            bonus = math.max(bonus, countKeys(xmasFishes(b)) - xmasBaseCapacity(b))
        end
    end
    xmasLearnedBonus = bonus

    local baits, fish = 0, 0
    for _, b in pairs(pond.baits) do
        if type(b) == "table" then
            local fishes = xmasFishes(b)
            local cnt = countKeys(fishes)
            if cnt < xmasBaseCapacity(b) + bonus then return false end
            for _, f in pairs(fishes) do
                if not (type(f) == "table" and isChristmas(f.mutations)) then return false end
            end
            baits += 1
            fish += cnt
        end
    end
    return baits > 0 and fish > 0
end

local function xmasCollect()
    if not R.xmCollectFish then return end
    local pond = xmasGetPond()
    if not pond then return end
    for baitId, bait in pairs(pond.baits) do
        if type(bait) == "table" then
            for fishId, fish in pairs(xmasFishes(bait)) do
                if not S.xmasOn then return end
                if type(fish) == "table" and isChristmas(fish.mutations) then
                    pcall(function() R.xmCollectFish:FireServer(baitId, fishId) end)
                    task.wait(XMAS.CollectDelay)
                end
            end
        end
    end
end

-- feed berulang sampai gift penuh / progress 100 / tidak ada perubahan lagi
local function xmasFeed()
    if not R.xmFeedSanta then return end
    local noChange, lastSig = 0, nil

    for _ = 1, XMAS.FeedMax do
        if not S.xmasOn then return end
        local ch = xmasEvent()
        if not ch then return end
        if #(ch.gifts or {}) >= 10 or (ch.feedingProgress or 0) >= 100 then return end

        if R.xmDialogue and (os.time() - lastDialogue) > XMAS.DialogueRefresh then
            pcall(function() R.xmDialogue:FireServer("Santa") end)
            lastDialogue = os.time()
            task.wait(0.3)
        end

        pcall(function() R.xmFeedSanta:FireServer() end)
        task.wait(XMAS.FeedWait)

        local ch2 = xmasEvent()
        local sig = ch2 and (#(ch2.gifts or {}) .. "|" .. tostring(ch2.feedingProgress or 0)) or "nil"
        if sig == lastSig then
            noChange += 1
            if noChange >= XMAS.FeedNoChange then return end
        else
            noChange = 0
        end
        lastSig = sig
    end
end

local function xmasOpenGift()
    if not R.xmOpenGift then return end
    local ch = xmasEvent()
    local gifts = ch and ch.gifts
    if type(gifts) ~= "table" or #gifts == 0 then return end
    local snapshot = table.clone(gifts)
    for _, giftId in ipairs(snapshot) do
        if not S.xmasOn then return end
        pcall(function() R.xmOpenGift:FireServer(tonumber(giftId) or giftId) end)
        task.wait(XMAS.OpenGiftDelay)
    end
end

local function xmasPickup()
    if not R.xmClaimPickup then return end
    local attempts = {}
    local startT = os.clock()
    local lastSeen = startT

    while S.xmasOn and (os.clock() - startT) < XMAS.PickupMaxTime do
        local pending = 0
        for _, obj in ipairs(workspace:GetDescendants()) do
            if not S.xmasOn then return end
            if obj.Parent and obj.Name:sub(1, 7) == "Pickup_" and (obj:IsA("BasePart") or obj:IsA("Model")) then
                local uuid = obj.Name:sub(8)
                local n = attempts[uuid] or 0
                if #uuid > 0 and n < XMAS.PickupTries then
                    pending += 1
                    attempts[uuid] = n + 1
                    pcall(function() R.xmClaimPickup:FireServer(uuid) end)
                    task.wait(XMAS.PickupDelay)
                end
            end
        end

        if pending > 0 then
            lastSeen = os.clock()
        elseif os.clock() - lastSeen >= XMAS.PickupIdle then
            break
        end
        task.wait(0.2)
    end
end

local function stopXmas()
    S.xmasOn = false
    if S.xmasThread then
        pcall(task.cancel, S.xmasThread)
        S.xmasThread = nil
    end
end

local function startXmas()
    stopXmas()
    S.xmasOn = true
    S.xmasThread = task.spawn(function()
        local lastBag, stall = math.huge, 0

        while S.xmasOn do
            -- 1. ambil ikan dari bait kalau sudah siap
            local okR, ready = pcall(xmasReady)
            if okR and ready then
                pcall(xmasCollect)
                task.wait(XMAS.StepWait)
                if not S.xmasOn then break end
            end

            -- 2. selama tas masih ada ikan Christmas (atau masih ada gift): feed -> open -> pickup
            local okB, bag = pcall(xmasBagCount)
            bag = okB and bag or 0

            if bag > 0 or xmasGiftCount() > 0 then
                pcall(xmasFeed)
                if not S.xmasOn then break end

                pcall(xmasOpenGift)
                if not S.xmasOn then break end

                pcall(xmasPickup)
                task.wait(XMAS.StepWait)

                -- deteksi macet: ikan di tas tidak berkurang
                local okB2, bag2 = pcall(xmasBagCount)
                bag2 = okB2 and bag2 or 0
                if bag2 > 0 and bag2 >= lastBag then
                    stall += 1
                    if stall >= XMAS.BagStall then
                        stall = 0
                        task.wait(XMAS.StallWait)
                    end
                else
                    stall = 0
                end
                lastBag = bag2
            else
                lastBag, stall = math.huge, 0
                task.wait(XMAS.CheckDelay)
            end
        end
    end)
end

--==============================================================
-- 10. AUTO MUTATION — TIME JUMPER
--==============================================================
local function hasSelected() return next(B.selectedMutations) ~= nil end

local function isDesired(m)
    local n = normalizeMutation(m)
    if n == "none" or not hasSelected() then return false end
    for t in pairs(B.selectedMutations) do
        if normalizeMutation(t) == n then return true end
    end
    return false
end

-- ---- scan pet per kategori ----
-- onlyIf(id, pd, age) -> boolean ; sort: "asc" / "desc" / nil
local function scanBy(onlyIf, sort)
    local pets = getInvPets()
    if not pets then return {} end
    local list = {}
    for id, pd in pairs(pets) do
        local age = getPetAge(pd)
        if onlyIf(id, pd, age) then list[#list + 1] = { id = id, age = age } end
    end
    if sort == "asc" then table.sort(list, function(a, b) return a.age < b.age end)
    elseif sort == "desc" then table.sort(list, function(a, b) return a.age > b.age end) end
    return list
end

local function isTargetCandidate(id, pd)
    if not B.targetPets[id] or GRADUATED_PETS[id] or B.protectedPets[id] then return false end
    local m = getPetMutation(pd)
    return not isLockedMutation(m) and not isDesired(m)
end

local function scanTargetLowAge()
    return scanBy(function(id, pd, age)
        return isTargetCandidate(id, pd) and not B.waveSkipped[id] and age < CFG.TargetAge
    end, "asc")
end

local function scanForMutation()
    return scanBy(function(id, pd, age)
        return isTargetCandidate(id, pd) and not B.processedMutation[id]
            and not B.mutationInProgress[id] and age >= CFG.TargetAge
    end, "desc")
end

local function scanLevelingPets()
    return scanBy(function(id, _, age) return B.levelingPets[id] and not B.placedLeveling[id] and age >= CFG.HelperMinAge end, "asc")
end

local function scanSpeedupPets()
    return scanBy(function(id, _, age) return B.speedupPets[id] and not B.placedSpeedup[id] and age >= CFG.HelperMinAge end)
end

local function allTargetsMaxed()
    local pets = getInvPets()
    if not pets then return false end
    local total, maxed = 0, 0
    for id, pd in pairs(pets) do
        if B.targetPets[id] and not B.waveSkipped[id] then
            local m = getPetMutation(pd)
            if not isLockedMutation(m) and not isDesired(m) and not B.protectedPets[id] then
                total += 1
                if getPetAge(pd) >= CFG.TargetAge then maxed += 1 end
            end
        end
    end
    return total > 0 and maxed >= total
end

local function allTargetAchieved()
    local pets = getInvPets()
    if not pets then return false end
    local total, ok = 0, 0
    for id, pd in pairs(pets) do
        if B.targetPets[id] then
            total += 1
            local m = getPetMutation(pd)
            if isLockedMutation(m) or isDesired(m) or B.protectedPets[id] then ok += 1 end
        end
    end
    return total > 0 and ok >= total
end

local function tjSignature()
    local pets = getInvPets()
    local sum = 0
    if pets then
        for id in pairs(B.targetPets) do
            local pd = pets[id]
            if pd then sum += getPetAge(pd) end
        end
    end
    return string.format("%.1f|%d|%d", sum, B.totalMutated, countKeys(B.protectedPets))
end

-- ---- place / pickup ----
local function placePet(id, force)
    if not force and B.placedPets[id] then return true end
    local pets = getInvPets()
    if not (pets and pets[id]) then
        B.placedPets[id] = true
        return true
    end
    safeFire(R.equipTool, id, "pet")
    task.wait(CFG.WaitAfterPlace)
    local ok = R.placePet and (safeInvoke(R.placePet, id)) or false
    task.wait(CFG.WaitAfterPlace)
    if ok and R.requestPosition then safeInvoke(R.requestPosition, id) end
    task.wait(0.3)
    if ok then
        B.placedPets[id] = true
        B.pickedUpPets[id] = nil
    end
    return ok
end

local function pickUp(id)
    if not R.pickUpPet then return false end
    local ok, res = safeInvoke(R.pickUpPet, id)
    if not ok or res == false then return false end
    B.pickedUpPets[id] = true
    B.placedPets[id] = nil
    return true
end

local function placeWithToy(id, force)
    local needToy = B.useAutoPetToy and PetGear.needs(id, GEAR_PET_TOY, PET_TOY_REFRESH_TIME)
    if not placePet(id, force) then return false end
    if needToy then
        task.wait(0.5)
        PetGear.use(id, GEAR_PET_TOY)
    end
    return true
end

local function refreshToys(set)
    if not B.useAutoPetToy then return end
    for id in pairs(set) do
        if PetGear.needs(id, GEAR_PET_TOY, PET_TOY_REFRESH_TIME) then PetGear.use(id, GEAR_PET_TOY) end
    end
end

local function pickUpSet(set)
    for id in pairs(set) do pickUp(id); task.wait(0.3) end
end

local function pickUpWave()
    for id in pairs(B.currentWave) do
        if pickUp(id) then B.totalBoosted += 1 end
        task.wait(0.3)
    end
    B.currentWave = {}
    B.wavePhase = "idle"
end

local function pickUpAllLeveling() pickUpSet(B.placedLeveling); B.placedLeveling = {} end
local function pickUpSpeedupPets() pickUpSet(B.placedSpeedup);  B.placedSpeedup = {} end

local function placeSpeedupPets()
    switchLoadout(CFG.MainLoadout)
    local placed = 0
    for _, p in ipairs(scanSpeedupPets()) do
        if placed >= CFG.SpeedupPlaceCount then break end
        if placeWithToy(p.id, true) then
            B.placedSpeedup[p.id] = true
            placed += 1
        end
        task.wait(0.2)
    end
    return placed
end

local function placeBoostWave()
    switchLoadout(CFG.MainLoadout)

    for _, p in ipairs(scanLevelingPets()) do
        if placeWithToy(p.id, true) then B.placedLeveling[p.id] = true end
        task.wait(0.2)
    end

    local cands = scanTargetLowAge()
    if #cands == 0 then B.wavePhase = "done"; return false end
    local limit = B.maxPlacePerWave > 0 and math.min(B.maxPlacePerWave, #cands) or #cands

    B.currentWave = {}
    B.wavePhase = "placing"
    local placedCount = 0
    for i = 1, limit do
        local id = cands[i].id
        local needDiamond = B.useAutoCookie and PetGear.needs(id, COOKIE_DIAMOND, COOKIE_REFRESH_TIME)
        local needXP      = B.useAutoCookie and PetGear.needs(id, COOKIE_XP, COOKIE_REFRESH_TIME)
        if placePet(id) then
            B.currentWave[id] = true
            placedCount += 1
            if needDiamond or needXP then
                task.wait(0.5)
                if needDiamond then PetGear.use(id, COOKIE_DIAMOND) end
                if needXP then PetGear.use(id, COOKIE_XP) end
            end
        end
        task.wait(0.2)
    end
    if placedCount == 0 then B.wavePhase = "done"; return false end
    B.waveJumperUsed = 0
    B.boostJumperCount = 0
    B.wavePhase = "boosting"
    return true
end

local function setupCollectLoadout()
    if B.collectSetupDone then return true end
    if next(B.collectPets) == nil then B.collectSetupDone = true; return true end
    if not switchLoadout(CFG.CollectLoadout) then return false end
    local placedAny = false
    local pets = getInvPets()
    for id in pairs(B.collectPets) do
        if pets and pets[id] and placeWithToy(id, true) then placedAny = true end
        task.wait(0.2)
    end
    task.wait(0.5)
    B.collectSetupDone = true
    switchLoadout(CFG.MainLoadout)
    return placedAny
end

-- ---- time jumper ----
local function fireJumper(force)
    if CFG.MaxJumperTotal > 0 and B.jumperCounter >= CFG.MaxJumperTotal then return "limit_total" end
    if CFG.MaxJumperPerWave > 0 and B.waveJumperUsed >= CFG.MaxJumperPerWave then return "limit_wave" end

    local now = os.clock()
    if not force and (now - B.lastJumperFire) < CFG.JumperCooldown then return "cooldown" end
    if B.currentLoadout ~= CFG.MainLoadout then switchLoadout(CFG.MainLoadout) end

    if getGearAmount("TimeJumper") <= 0 then
        notifyJumperEmpty()
        return "empty"
    end
    if not R.useTimeWatch then return "error" end
    if not safeFire(R.useTimeWatch, "TimeJumper") then return "error" end

    B.lastJumperFire = now
    B.jumperCounter += 1
    B.waveJumperUsed += 1
    B.boostJumperCount += 1
    if getGearAmount("TimeJumper") <= 0 then notifyJumperEmpty() end
    return "ok"
end

local function doLoadoutCycle()
    if B.boostLoadoutSwitching then return end
    B.boostLoadoutSwitching = true
    switchLoadout(CFG.ResetLoadout); task.wait(CFG.JumperSwitchDelay)
    switchLoadout(CFG.MainLoadout);  task.wait(CFG.JumperSwitchDelay)
    B.boostJumperCount = 0
    refreshToys(B.levelingPets)
    B.boostLoadoutSwitching = false
end

-- ---- mutasi ----
local function parseMutationResult(result)
    if result == nil or result == false then return nil end
    if type(result) == "string" then return result end
    if type(result) == "table" then return result.mutation or result.mutationType or result.name or result.type end
    return tostring(result)
end

local function insertPet(id)
    local pets = getInvPets()
    if not (pets and pets[id]) or isLockedMutation(getPetMutation(pets[id])) then return false end
    if not R.startMutation then return false end

    for attempt = 1, 3 do
        if not B.isRunning then return false end
        safeFire(R.equipTool, id, "pet")
        task.wait(0.5)
        local ok, res = safeInvoke(R.startMutation, id)
        if ok and res ~= false then
            B.mutationInProgress[id] = true
            B.processedMutation[id] = true
            B.mutatingPetId = id
            return true
        end
        if attempt < 3 then
            pickUp(id)
            task.wait(1)
        end
    end
    return false
end

local function isSelectedTarget(mutName)
    local n = normalizeMutation(mutName)
    for t in pairs(B.selectedMutations) do
        if normalizeMutation(t) == n then return true end
    end
    return false
end

local function handleMutationResult(newMut, petId)
    if not newMut then
        local d = getData()
        newMut = d and d.petMutation and d.petMutation.rolledMutation
    end
    local isDiamond = normalizeMutation(newMut) == "diamond"
    local isTarget  = isSelectedTarget(newMut)
    local force = shouldForceTake(newMut, isTarget, PROTECT.tj)

    local ok, takeNew = resolveMutationPrompt(newMut, force)
    if isTarget and not force and petId then
        B.protectedPets[petId] = true
        print("🛡️ [PROTECT] " .. tostring(newMut) .. " ditolak, mutasi lama dipertahankan.")
    end
    if not (ok and takeNew) then return end

    task.wait(1)
    local pd = petId and getInvPets() and getInvPets()[petId]
    local petName = pd and getPetType(pd) or "Unknown"
    local petWeight = pd and getFormattedPetWeight(pd) or "0.0kg"

    if isTarget then
        sendMutationEmbed(petName, petWeight, newMut, "⏱️ TimeJumper Remainder", getJumperCount())
        print("📨 [Webhook] " .. tostring(petName) .. " | " .. tostring(petWeight) .. " | " .. tostring(newMut))
    end
    if isDiamond and petId and B.targetPets[petId] then
        B.targetPets[petId] = nil
        GRADUATED_PETS[petId] = true
        print("🏆 [GRADUATION] Pet dapat Diamond, dikeluarkan dari target.")
    end
end

local function doMutation()
    if (os.clock() - B.lastMutationAction) < CFG.MutationCooldown then return end
    local state = getMachineLabelState()
    if state ~= "Unknown" then B.unknownCount = 0 end

    if state == "Ready" then
        if not switchLoadout(CFG.CollectLoadout) then return end
        refreshToys(B.collectPets)
        if not R.collectMutation then return end

        local pid = B.mutatingPetId
        if not pid then
            local d = getData()
            pid = d and d.petMutation and d.petMutation.petId or nil
        end

        local collected = {}
        for id in pairs(B.mutationInProgress) do collected[#collected + 1] = id end

        local got, ret = false, nil
        for attempt = 1, 5 do
            if not B.isRunning then return end
            local okc, r = pcall(function() return R.collectMutation:InvokeServer() end)
            if okc and r ~= nil and r ~= false then got, ret = true, r; break end
            if attempt < 5 then task.wait(2) end
        end

        if got then
            task.wait(0.5)
            handleMutationResult(parseMutationResult(ret), pid)
            task.wait(1.5)
            for _, id in ipairs(collected) do
                B.totalMutated += 1
                B.processedMutation[id] = nil
            end
            B.mutationInProgress = {}
            B.mutatingPetId = nil
            B.lastMutationAction = os.clock()
        end
        switchLoadout(CFG.MainLoadout)

    elseif state == "InProgress" then
        if not B.collectSetupDone then
            if setupCollectLoadout() then switchLoadout(CFG.WaitingLoadout) end
        elseif B.currentLoadout ~= CFG.WaitingLoadout then
            switchLoadout(CFG.WaitingLoadout)
        end

    elseif state == "Idle" then
        if next(B.mutationInProgress) ~= nil then B.mutationInProgress = {} end
        local cands = scanForMutation()
        if #cands == 0 or not switchLoadout(CFG.MainLoadout) then return end
        refreshToys(B.speedupPets)
        if insertPet(cands[1].id) then
            B.lastMutationAction = os.clock()
            task.wait(0.5)
            switchLoadout(CFG.WaitingLoadout)
        end

    elseif state == "Unknown" then
        B.unknownCount = (B.unknownCount or 0) + 1
        if B.unknownCount >= 10 then
            warn("[TimeJumper] status mesin tidak terbaca")
            UI.Notify("Auto Mutation", "Status mesin tidak terbaca, berhenti.")
            sysNotify("Time Jumper", "Status mesin tidak terbaca. Berhenti.")
            sendStopEmbed("Time Jumper", "Status mesin tidak terbaca.", 0xE74C3C)
            B.isRunning = false
        end
    end
end

local function stopBoost()
    B.wavePhase = "stopped"
    B.isRunning = false
end

local AGE_EPS = 0.05

local function totalLimitHit()
    return CFG.MaxJumperTotal > 0 and B.jumperCounter >= CFG.MaxJumperTotal
end

-- true kalau SEMUA pet di wave sudah cukup umur. Pet yang hilang dari inventory dibuang dari wave.
local function waveFinished()
    local pets = getInvPets()
    if not pets then return false end
    local total, done = 0, 0
    for id in pairs(B.currentWave) do
        local pd = pets[id]
        if not pd then
            B.currentWave[id] = nil
        else
            total += 1
            if getPetAge(pd) >= CFG.TargetAge - AGE_EPS then done += 1 end
        end
    end
    return total == 0 or done >= total
end

-- jumper habis / batas total: lanjut mutasi kalau ada, kalau tidak berhenti. return true = berhenti
local function leaveBoost(reason)
    pickUpWave()
    B.boostJumperCount = 0
    local st = getMachineLabelState()
    if #scanForMutation() > 0 or st == "Ready" or st == "InProgress" then
        pickUpAllLeveling()
        placeSpeedupPets()
        B.wavePhase = "mutating"
        return false
    end
    pickUpSpeedupPets(); pickUpAllLeveling()
    sendStopEmbed("Time Jumper", reason, 0xF1C40F)
    stopBoost()
    return true
end

-- batas jumper wave tercapai: pet yang belum 50 di-skip, ganti ke target lain
local function onWaveLimit()
    local pets = getInvPets()
    local n = 0
    for id in pairs(B.currentWave) do
        local pd = pets and pets[id]
        if pd and getPetAge(pd) < CFG.TargetAge - AGE_EPS then
            B.waveSkipped[id] = true
            n += 1
        end
    end
    pickUpWave()
    B.boostJumperCount = 0
end

local function boostLoop(myId)
    local stuck = newStuckWatch()
    switchLoadout(CFG.MainLoadout)
    while B.isRunning and B.loopId == myId do
        task.wait(CFG.JumperInterval)
        if not getData() then continue end

        if allTargetAchieved() or next(B.targetPets) == nil then
            pickUpWave(); pickUpSpeedupPets(); pickUpAllLeveling()
            sysNotify("🏆 SEMUA PET TARGET TERCAPAI!", "Time Jumper selesai.")
            sendStopEmbed("Time Jumper", "Semua pet target selesai ✅", 0x2ECC71)
            stopBoost(); break
        end
        
        if B.cycleCount >= CFG.MaxCyclesBeforeStop then stopBoost(); break end

        if getMachineLabelState() == "InProgress" then
            stuck.touch()
        elseif stuck.check(tjSignature()) then
            pickUpWave(); pickUpSpeedupPets(); pickUpAllLeveling()
            sysNotify("Time Jumper", "Tidak ada kemajuan, berhenti (macet).")
            sendStopEmbed("Time Jumper", "Tidak ada kemajuan selama " .. math.floor(STUCK_LIMIT / 60) .. " menit (macet).", 0xE74C3C)
            stopBoost(); break
        end

        local phase = B.wavePhase

        if phase == "mutating" then
            local st = getMachineLabelState()
            if #scanForMutation() > 0 or st == "Ready" or st == "InProgress" then
                doMutation()
            else
                if next(B.placedSpeedup) ~= nil then pickUpSpeedupPets() end
                B.wavePhase = "idle"
            end

        elseif phase == "idle" or phase == "done" then
            local hasLow = #scanTargetLowAge() > 0
            if hasLow and totalLimitHit() then
                if leaveBoost("batas total jumper tercapai (" .. B.jumperCounter .. ")") then break end
            elseif hasLow then
                placeBoostWave()
            elseif allTargetsMaxed() then
                pickUpWave(); pickUpAllLeveling()
                placeSpeedupPets()
                B.wavePhase = "mutating"
            elseif next(B.currentWave) ~= nil then
                local done, total = countWave()
                if total > 0 and done >= total then pickUpWave() end
            elseif next(B.waveSkipped) ~= nil then
                -- sisa target hanya pet yang kena batas
                local st = getMachineLabelState()
                if #scanForMutation() > 0 or st == "Ready" or st == "InProgress" then
                    pickUpAllLeveling(); placeSpeedupPets()
                    B.wavePhase = "mutating"
                else
                    pickUpSpeedupPets(); pickUpAllLeveling()
                    sendStopEmbed("Time Jumper", "Sisa target hanya pet yang kena batas jumper per wave.", 0xF1C40F)
                    stopBoost(); break
                end
            end

        elseif phase == "placing" then
            B.wavePhase = "boosting"

        elseif phase == "boosting" then
            if waveFinished() then
                -- semua pet wave sudah 50: baru pickup semua, lalu wave berikutnya
                pickUpWave()            -- ini juga set wavePhase = "idle"
                B.boostJumperCount = 0
            elseif B.boostJumperCount >= CFG.JumperBeforeSwitch and not B.boostLoadoutSwitching then
                doLoadoutCycle()
            else
                local r = fireJumper(false)
                if r == "empty" then
                    if leaveBoost("TimeJumper habis") then break end
                elseif r == "limit_wave" then
                    onWaveLimit()
                elseif r == "limit_total" then
                    if leaveBoost("batas total jumper tercapai (" .. B.jumperCounter .. ")") then break end
                end
            end
        end
    end
end

local function resetBoostState()
    B.currentWave = {}; B.wavePhase = "idle"
    B.placedPets = {}; B.pickedUpPets = {}
    B.placedLeveling = {}; B.placedSpeedup = {}
    B.mutationInProgress = {}; B.processedMutation = {}
    B.currentLoadout = nil; B.lastLoadoutSwitch = 0
    B.totalBoosted = 0; B.totalMutated = 0; B.cycleCount = 0
    B.jumperCounter = 0; B.lastJumperFire = 0; B.lastMutationAction = 0
    B.boostJumperCount = 0; B.boostLoadoutSwitching = false
    B.collectSetupDone = false
    B.waveJumperUsed = 0; B.waveSkipped = {}
    B.mutatingPetId = nil; B.unknownCount = 0
    B.protectedPets = {}
end

local function startBoost()
    resetBoostState()
    B.loopId += 1
    local myId = B.loopId
    task.spawn(function()
        local ok, err = pcall(boostLoop, myId)
        if not ok then warn("[TimeJumper] loop error:", err) end
        B.boostLoadoutSwitching = false
        if B.loopId == myId then B.isRunning = false end
    end)
end

--==============================================================
-- 11. AUTO MUTATION — DIAMOND COOKIE
--==============================================================
local DC = (function()
    local K = {
        GearName = "DiamondCookie", HelperMinAge = 100, CookieInterval = 0.5, PetToyRefresh = 300,
        Tick = 1, LoadoutMain = 0, LoadoutWait = 1, LoadoutCollect = 4, LoadoutDelay = 1,
        MutationCooldown = 1, SpeedupCount = 10, WaitAfterPlace = 0.5,
        DelayEquip = 0.25, DelayCollect = 1, DelayAfterCollect = 1,
    }

    local St = {
        Running = false, Phase = "idle", CurrentBatch = 0,
        MaxCookie = 30, TargetAge = MAX_AGE or 50, MaxPlace = 0, AutoPetToy = false,
        TargetMutations = {},
        Leveling = {}, Speedup = {}, Targets = {}, Collect = {},
        PetQueue = {}, PetQueueOrder = {},
        Wave = {}, PlacedLeveling = {}, PlacedSpeedup = {},
        MutationInProgress = {}, ProcessedMutation = {}, MutatingPetId = nil,
        CurrentLoadout = nil, LastLoadoutSwitch = 0, LastMutationAction = 0,
        CollectSetupDone = false,
        CookieUses = {}, LastCookieTry = 0, NoCookieWarned = false,
        CookieSkipped = {}, MaxCookieTotal = 0, CookieTotalUsed = 0, OutOfCookie = false,
        Protected = {},
        Stats = { Mutations = 0, CookieUsed = 0, Fails = 0, Aged = 0, History = {} },
    }
    local onStopped = function() end

    local stuck = newStuckWatch()
    local function dcSignature()
        local pets = getInvPets()
        local sum = 0
        if pets then
            for id in pairs(St.Targets) do
                local pd = pets[id]
                if pd then sum += getPetAge(pd) end
            end
        end
        return string.format("%.1f|%d|%d|%d", sum, St.Stats.Mutations, St.Stats.Aged, countKeys(St.Protected))
    end

    local function hasTargetMutations() return next(St.TargetMutations) ~= nil end
    local function isTargetName(m)
        return m and m ~= "" and hasTargetMutations() and St.TargetMutations[normalizeMutation(m)] == true
    end
    local function isDesiredMut(m)
        local n = normalizeMutation(m)
        return n ~= "none" and isTargetName(m)
    end

    local function petAgeById(id)
        local pets = getInvPets()
        local pd = pets and pets[id]
        return pd and getPetAge(pd) or nil
    end

    local function parseMutationResult(result)
        if result == nil or result == false then return nil end
        if type(result) == "string" then return result end
        if type(result) == "table" then return result.mutation or result.mutationType or result.name or result.type end
        return tostring(result)
    end

    local function petDone(id, pd)
        if St.Protected[id] then return true end
        local rec = St.PetQueue[id]
        if rec and rec.targetHit then return true end
        local m = getPetMutation(pd)
        if isLockedMutation(m) then return true end
        if isDesiredMut(m) then
            if rec then rec.targetHit = true; rec.lastMutation = rec.lastMutation or m end
            return true
        end
        return false
    end

    local function allTargetAchievedDC()
        local pets = getInvPets()
        if not pets then return false end
        local total, done = 0, 0
        for id in pairs(St.Targets) do
            local pd = pets[id]
            if pd then
                total += 1
                if petDone(id, pd) then done += 1 end
            end
        end
        return total > 0 and done >= total
    end

    local function scanDC(onlyIf, sort)
        local pets = getInvPets()
        if not pets then return {} end
        local list = {}
        for id, pd in pairs(pets) do
            if St.Targets[id] and not petDone(id, pd) then
                local age = getPetAge(pd)
                if onlyIf(id, age) then list[#list + 1] = { id = id, age = age } end
            end
        end
        table.sort(list, sort)
        return list
    end

    local function scanTargetLowAgeDC()
        return scanDC(function(id, age) return not St.Wave[id] and not St.CookieSkipped[id] and age < St.TargetAge end,
            function(a, b) return a.age < b.age end)
    end

    local function scanForMutationDC()
        return scanDC(function(id, age)
            return not St.ProcessedMutation[id] and not St.MutationInProgress[id] and age >= St.TargetAge
        end, function(a, b) return a.age > b.age end)
    end

    -- ---- mesin ----
    local function machineState()
        if getSharedTime and PET_MUTATION_TIME then
            local d = getData()
            if d then
                local pm = d.petMutation
                if pm == nil then return "Idle" end
                local ok, now = pcall(getSharedTime)
                if not ok or not now then return "InProgress" end
                local total = PET_MUTATION_TIME / (pm.depletionRate or 1)
                return (now - pm.timeStarted) >= total and "Ready" or "InProgress"
            end
        end
        return getMachineLabelState()
    end

    -- ---- aksi dasar ----
    local function pickUpDC(id) return (safeInvoke(R.pickUpPet, id)) end

    local function equipPetDC(id)
        safeFire(R.equipTool, id, "pet")
        task.wait(K.DelayEquip)
    end

    local function placePetDC(id)
        local pets = getInvPets()
        if not (pets and pets[id]) then return false end
        safeFire(R.equipTool, id, "pet")
        task.wait(K.WaitAfterPlace)
        local ok = safeInvoke(R.placePet, id)
        task.wait(K.WaitAfterPlace)
        if ok and R.requestPosition then safeInvoke(R.requestPosition, id) end
        task.wait(0.3)
        return ok
    end

    local function switchLoadoutDC(idx)
        if St.CurrentLoadout == idx then return true end
        if not R.switchLoadout then return false end
        local elapsed = os.clock() - St.LastLoadoutSwitch
        if elapsed < K.LoadoutDelay then task.wait(K.LoadoutDelay - elapsed) end
        if not (safeInvoke(R.switchLoadout, idx)) then return false end
        St.CurrentLoadout = idx
        St.LastLoadoutSwitch = os.clock()
        task.wait(K.LoadoutDelay)
        return true
    end

    local function toyIfNeeded(id)
        if St.AutoPetToy and PetGear.needs(id, GEAR_PET_TOY, K.PetToyRefresh) then
            PetGear.use(id, GEAR_PET_TOY, 0.2)
        end
    end

    local function refreshToysDC(set)
        if not St.AutoPetToy then return end
        for id in pairs(set) do toyIfNeeded(id) end
    end

    -- ---- place / pickup ----
    local function placeLevelingPets()
        for id in pairs(St.Leveling) do
            if not St.Running then return end
            if not St.PlacedLeveling[id] then
                if placePetDC(id) then
                    St.PlacedLeveling[id] = true
                    toyIfNeeded(id)
                end
                task.wait(0.2)
            end
        end
    end

    local function pickUpSetDC(set, delay)
        for id in pairs(set) do pickUpDC(id); task.wait(delay) end
    end

    local function pickUpAllLevelingDC() pickUpSetDC(St.PlacedLeveling, 0.3); St.PlacedLeveling = {} end
    local function pickUpSpeedupDC()     pickUpSetDC(St.PlacedSpeedup, 0.2);  St.PlacedSpeedup = {} end
    local function pickUpWaveAll()       pickUpSetDC(St.Wave, 0.2);           St.Wave = {} end

    local function placeSpeedupDC()
        local pets = getInvPets()
        if not pets then return 0 end
        local placed = 0
        for id in pairs(St.Speedup) do
            if placed >= K.SpeedupCount then break end
            if pets[id] and not St.PlacedSpeedup[id] then
                if placePetDC(id) then
                    St.PlacedSpeedup[id] = true
                    placed += 1
                    toyIfNeeded(id)
                end
                task.wait(0.2)
            end
        end
        return placed
    end

    local function setupCollectDC()
        if St.CollectSetupDone then return true end
        if next(St.Collect) == nil then St.CollectSetupDone = true; return true end
        if not switchLoadoutDC(K.LoadoutCollect) then return false end
        local placedAny = false
        local pets = getInvPets()
        for id in pairs(St.Collect) do
            if pets and pets[id] and placePetDC(id) then
                placedAny = true
                toyIfNeeded(id)
            end
            task.wait(0.2)
        end
        task.wait(0.5)
        St.CollectSetupDone = true
        switchLoadoutDC(K.LoadoutMain)
        return placedAny
    end

    -- ---- cookie ----
    local function ensureCookieAll()
        local now = os.clock()
        if now - St.LastCookieTry < K.CookieInterval then return end
        St.LastCookieTry = now

        for id in pairs(St.Wave) do
            if not St.Running then return end
            local age = petAgeById(id)
            local used = St.CookieUses[id] or 0
            local limited = St.MaxCookie > 0 and used >= St.MaxCookie
            if age and age < St.TargetAge and not limited then
                if St.MaxCookieTotal > 0 and St.CookieTotalUsed >= St.MaxCookieTotal then
                    St.OutOfCookie = true
                    return
                end
                if getGearAmount(K.GearName) <= 0 then
                    if not St.NoCookieWarned then
                        St.NoCookieWarned = true
                        notifyCookieEmpty()
                    end
                    St.OutOfCookie = true
                    return
                end
                St.NoCookieWarned = false
                if PetGear.use(id, K.GearName, 0.2) then
                    St.CookieUses[id] = used + 1
                    St.CookieTotalUsed += 1
                    St.Stats.CookieUsed += 1
                end
            end
        end
    end

    -- ---- boosting: rotasi target ----
    local function cookieLimited(id)
        return St.MaxCookie > 0 and (St.CookieUses[id] or 0) >= St.MaxCookie
    end

    local function boostTick()
        switchLoadoutDC(K.LoadoutMain)
        placeLevelingPets()

        -- 1. pickup yang sudah cukup umur, atau yang kena batas cookie
        for id in pairs(St.Wave) do
            if not St.Running then return false end
            local age = petAgeById(id)
            if age == nil then
                St.Wave[id] = nil
            elseif age >= St.TargetAge then
                if pickUpDC(id) then
                    St.Wave[id] = nil
                    St.Stats.Aged += 1
                    task.wait(0.3)
                end
            elseif cookieLimited(id) then
                if pickUpDC(id) then
                    St.Wave[id] = nil
                    St.CookieSkipped[id] = true
                    task.wait(0.3)
                end
            end
        end

        -- 2. isi slot kosong
        local limit = St.MaxPlace > 0 and St.MaxPlace or math.huge
        if countKeys(St.Wave) < limit then
            for _, c in ipairs(scanTargetLowAgeDC()) do
                if not St.Running or countKeys(St.Wave) >= limit then break end
                if placePetDC(c.id) then St.Wave[c.id] = true end
                task.wait(0.2)
            end
        end

        -- 3. cookie
        ensureCookieAll()
        if St.OutOfCookie then
            pickUpWaveAll()
            return true
        end
        return countKeys(St.Wave) == 0 and #scanTargetLowAgeDC() == 0
    end

    -- ---- mutasi ----
    local function collectPetDC()
        if not R.collectMutation then return false, "collectMut nil" end
        for attempt = 1, 5 do
            local ok, result = pcall(function() return R.collectMutation:InvokeServer() end)
            if ok and result ~= nil and result ~= false then return true, result end
            if attempt < 5 then task.wait(2) end
        end
        return false, "collect failed 5x"
    end

    local function recordMutation(petId, m, isTarget, tookNew)
        local rec = St.PetQueue[petId]
        St.Stats.Mutations += 1
        if rec then
            rec.mutations = (rec.mutations or 0) + 1
            rec.lastMutation = m
            if isTarget and tookNew then rec.targetHit = true end
        end
        local hit = isTarget and tookNew
        table.insert(St.Stats.History, {
            time = os.date("%H:%M:%S"), pet = rec and rec.displayName or "?",
            uuid = petId, mutation = m, isTarget = hit,
        })
        if not hit then return end

        local pets = getInvPets()
        local pd = pets and pets[petId]
        local name = pd and getPetType(pd) or (rec and rec.displayName) or "Unknown"
        local weight = pd and getFormattedPetWeight(pd) or "0.0kg"
        sendMutationEmbed(name, weight, m, "🍪 DiamondCookie Remainder", getGearAmount(K.GearName))
    end

    local function insertTargetPet(id)
        pickUpDC(id); task.wait(0.5)
        equipPetDC(id); task.wait(0.5)
        switchLoadoutDC(K.LoadoutMain); task.wait(1)
        for attempt = 1, 3 do
            if not St.Running then return false end
            local ok, result = safeInvoke(R.startMutation, id)
            if ok and result ~= nil and result ~= false then return true end
            if attempt < 3 then
                task.wait(1); pickUpDC(id)
                task.wait(1); equipPetDC(id)
                task.wait(1); switchLoadoutDC(K.LoadoutMain)
                task.wait(0.5)
            end
        end
        return false
    end

    local function doMutationDC()
        local now = os.clock()
        if now - St.LastMutationAction < K.MutationCooldown then return end
        local state = machineState()

        if state == "Ready" then
            if not switchLoadoutDC(K.LoadoutCollect) then return end
            refreshToysDC(St.Collect)
            task.wait(K.DelayCollect)
            if not St.Running then return end

            local pid = St.MutatingPetId
            if not pid then
                local d = getData()
                pid = d and d.petMutation and d.petMutation.petId or nil
            end

            local ok, result = collectPetDC()
            if ok then
                task.wait(0.5)
                local m = parseMutationResult(result)
                local isTarget = isTargetName(m)
                local force = shouldForceTake(m, isTarget, PROTECT.dc)
                local _, tookNew = resolveMutationPrompt(m, force)
                if isTarget and not force and pid then St.Protected[pid] = true end
                task.wait(1)
                if pid then recordMutation(pid, m, isTarget, tookNew) end
                St.MutationInProgress = {}
                St.ProcessedMutation[pid or ""] = nil
                St.MutatingPetId = nil
                St.LastMutationAction = os.clock()
                task.wait(K.DelayAfterCollect)
            else
                St.Stats.Fails += 1
            end
            switchLoadoutDC(K.LoadoutMain)

        elseif state == "InProgress" then
            if not St.CollectSetupDone then
                if setupCollectDC() then switchLoadoutDC(K.LoadoutWait) end
            elseif St.CurrentLoadout ~= K.LoadoutWait then
                switchLoadoutDC(K.LoadoutWait)
            end

        elseif state == "Idle" then
            if next(St.MutationInProgress) ~= nil then St.MutationInProgress = {} end
            local cands = scanForMutationDC()
            if #cands == 0 then return end
            local id = cands[1].id
            refreshToysDC(St.Speedup)
            St.ProcessedMutation[id] = true
            if insertTargetPet(id) then
                St.MutationInProgress[id] = true
                St.MutatingPetId = id
                St.LastMutationAction = now
                task.wait(0.5)
                switchLoadoutDC(K.LoadoutWait)
            else
                St.Stats.Fails += 1
            end
        end
    end

    -- ---- main loop ----
    local function finishAll()
        sendStopEmbed("Diamond Cookie", "Semua pet target selesai ✅", 0x2ECC71)
        pickUpWaveAll(); pickUpAllLevelingDC(); pickUpSpeedupDC()
        St.Phase = "idle"
        pcall(function()
            game:GetService("StarterGui"):SetCore("SendNotification", {
                Title = "🏆 SEMUA PET TARGET TERCAPAI!",
                Text = #St.PetQueueOrder .. " pet udah dapat mutasi target!",
                Duration = 15,
            })
        end)
    end

    local function loopTick()
        if allTargetAchievedDC() then finishAll(); return "stop" end

        if machineState() == "InProgress" then
            stuck.touch()
        elseif stuck.check(dcSignature()) then
            pickUpWaveAll(); pickUpAllLevelingDC(); pickUpSpeedupDC()
            sysNotify("Diamond Cookie", "Tidak ada kemajuan, berhenti (macet).")
            sendStopEmbed("Diamond Cookie", "Tidak ada kemajuan selama " .. math.floor(STUCK_LIMIT / 60) .. " menit (macet).", 0xE74C3C)
            return "stop"
        end

        if St.Phase == "mutating" then
            local st = machineState()
            if #scanForMutationDC() > 0 or st == "Ready" or st == "InProgress" then
                doMutationDC()
            else
                pickUpSpeedupDC()
                St.ProcessedMutation = {}
                St.Phase = "boosting"
                St.CookieUses = {}
                St.CookieSkipped = {}
                St.OutOfCookie = false
                St.NoCookieWarned = false
                St.CurrentBatch += 1
            end
            return
        end

        if boostTick() then
            pickUpAllLevelingDC()
            if #scanForMutationDC() > 0 then
                placeSpeedupDC()
                St.Phase = "mutating"
            else
                sysNotify("Diamond Cookie", St.OutOfCookie
                    and "Cookie habis / batas total tercapai. Berhenti."
                    or "Tidak ada pet yang bisa diproses lagi. Berhenti.")
                sendStopEmbed("Diamond Cookie", St.OutOfCookie
                    and "Cookie habis / batas total tercapai."
                    or "Tidak ada pet yang bisa diproses lagi.", 0xF1C40F)
                return "stop"
            end
        end
    end

    local api = { St = St, DEFAULT_FILTER = DC_SPECIES_FILTER }

    function api.setOnStopped(fn) onStopped = fn end
    function api.stop() St.Running = false end
    function api.hasTargetMutations() return hasTargetMutations() end

    function api.getMutationList()
        local list = {}
        if PetMutations then
            for key, data in pairs(PetMutations) do list[#list + 1] = data.name or key end
            table.sort(list)
        end
        return #list > 0 and list or ALL_MUTATIONS
    end

    -- sinkronkan PetQueue dengan daftar target di UI
    function api.updateTargets(targetList)
        local old = St.PetQueue
        St.PetQueue, St.PetQueueOrder = {}, {}
        for _, p in ipairs(targetList) do
            if St.Targets[p.id] then
                local rec = old[p.id] or { mutations = 0, targetHit = false }
                rec.id, rec.displayName = p.id, p.displayName
                St.PetQueue[p.id] = rec
                St.PetQueueOrder[#St.PetQueueOrder + 1] = p.id
            end
        end
    end

    function api.start()
        if St.Running then return end
        St.Running = true
        St.CurrentBatch = 1
        St.Wave, St.PlacedLeveling, St.PlacedSpeedup = {}, {}, {}
        St.MutationInProgress, St.ProcessedMutation, St.MutatingPetId = {}, {}, nil
        St.CurrentLoadout, St.LastLoadoutSwitch, St.LastMutationAction = nil, 0, 0
        St.CollectSetupDone = false
        St.CookieUses, St.NoCookieWarned = {}, false
        St.CookieSkipped, St.CookieTotalUsed, St.OutOfCookie = {}, 0, false
        St.Protected = {}
        stuck = newStuckWatch()
        St.Stats = { Mutations = 0, CookieUsed = 0, Fails = 0, Aged = 0, History = {} }
        for _, uuid in ipairs(St.PetQueueOrder) do
            local rec = St.PetQueue[uuid]
            if rec then rec.mutations, rec.targetHit, rec.lastMutation = 0, false, nil end
        end
        local st = machineState()
        St.Phase = (st == "Ready" or st == "InProgress") and "mutating" or "boosting"

        task.spawn(function()
            while St.Running do
                task.wait(K.Tick)
                if not St.Running then break end
                local ok, res = pcall(loopTick)
                if not ok then
                    St.Stats.Fails += 1
                    task.wait(3)
                elseif res == "stop" then
                    break
                end
            end
            St.Running = false
            St.Phase = "idle"
            onStopped()
        end)
    end

    return api
end)()

--==============================================================
-- 12. AUTO PETTOY
--==============================================================
local PetToy = (function()
    local KEY, GIVE_DELAY, CHECK_INTERVAL, NO_CD_TIMEOUT = "PetToy", 0.8, 2.0, 20

    local env = (getgenv and getgenv()) or _G
    env.AutoToyState = env.AutoToyState or {}
    local State = env.AutoToyState
    if type(State.selected) ~= "table" then State.selected = {} end
    if type(State.totalGiven) ~= "number" then State.totalGiven = 0 end
    State.cycle = {}
    State.autoOn = false
    State.loopId = (State.loopId or 0) + 1 -- loop lama otomatis berhenti
    local myId = State.loopId

    local function cdLeft(pd) return PetGear.buffLeft(pd, KEY) end

    local function petsInPond(data)
        local set = {}
        if type(data.equippedPets) == "table" then
            for _, pid in pairs(data.equippedPets) do
                if type(pid) == "string" then set[pid] = true end
            end
        end
        return set
    end

    local function scan()
        local data = getData()
        if not (data and data.inventory and data.inventory.pets) then return {} end
        local nameMap, inPond = buildNameMap(), petsInPond(data)
        local list = {}
        for id, pd in pairs(data.inventory.pets) do
            local e = makePetEntry(id, pd, nameMap)
            e.cdLeft = cdLeft(pd)
            e.inPond = inPond[id] == true
            list[#list + 1] = e
        end
        table.sort(list, function(a, b)
            if a.inPond ~= b.inPond then return a.inPond end
            if a.displayName ~= b.displayName then return a.displayName < b.displayName end
            return a.age < b.age
        end)
        return list
    end

    function State.resetCycle() State.cycle = {} end

    local function tick()
        if not State.autoOn then return end
        local data = getData()
        if not (data and data.inventory and data.inventory.pets) then return end
        local inPond = petsInPond(data)

        local toGive = {}
        for id in pairs(State.selected) do
            local pd = data.inventory.pets[id]
            if pd and inPond[id] then
                local cd = cdLeft(pd)
                local c = State.cycle[id]
                if c then
                    if cd > 0 then
                        c.sawCD = true
                    elseif c.sawCD or (os.clock() - c.t) > NO_CD_TIMEOUT then
                        State.cycle[id] = nil
                    end
                end
                if not State.cycle[id] and cd == 0 then toGive[#toGive + 1] = id end
            end
        end

        for _, id in ipairs(toGive) do
            if not State.autoOn or State.loopId ~= myId then break end
            if getGearAmount(KEY) <= 0 then
                State.lastError = "PetToy habis"
                State.autoOn = false
                break
            end
            State.cycle[id] = { t = os.clock(), sawCD = false } -- tandai dulu
            if PetGear.use(id, KEY, 0.4) then
                State.totalGiven += 1
                State.lastError = nil
            else
                State.lastError = "Gagal give"
            end
            task.wait(GIVE_DELAY)
        end
    end

    task.spawn(function()
        while State.loopId == myId do
            task.wait(CHECK_INTERVAL)
            local ok, err = pcall(tick)
            if not ok then State.lastError = tostring(err) end
        end
    end)

    return { State = State, scan = scan, amount = function() return getGearAmount(KEY) end }
end)()

--==============================================================
-- 13. ZEUS AUTO CRAFT
--==============================================================
local Zeus = (function()
    local MACHINE_TYPE = "GearAutoCrafter"
    local GEARS = {
        { name = "TimeJumper",    items = { { id = "TeleportWand", count = 10 }, { id = "MagnifyingGlass", count = 25 }, { id = "SupremeAutoFeeder", count = 1 } } },
        { name = "DiamondCookie", items = { { id = "XpCookie", count = 1 }, { id = "GoldenCookie", count = 1 }, { id = "PetToy", count = 1 } } },
        { name = "NetRetractor",  items = { { id = "NetMover", count = 25 }, { id = "ExtremeAutoFeeder", count = 5 } } },
        { name = "YolkBreaker",   items = { { id = "EggIncubator", count = 1 }, { id = "EggHatcher", count = 1 }, { id = "GoldenCookie", count = 1 } } },
        { name = "ShieldLock",    items = { { id = "StarLock", count = 10 }, { id = "TimeJumper", count = 1 }, { id = "ExtremeAutoFeeder", count = 1 } } },
    }

    local Z = {
        GEARS = GEARS, running = false, mode = nil, loopCount = 0,
        multiplier = 1, selectedGear = GEARS[1], uid = nil, thread = nil,
        onFail = function() end,
    }

    local function expand(spec, mult)
        local list = {}
        for _, e in ipairs(spec) do
            for _ = 1, e.count * mult do list[#list + 1] = e.id end
        end
        return list
    end

    function Z.describe()
        local parts, total = {}, 0
        for _, e in ipairs(Z.selectedGear.items) do
            local c = e.count * Z.multiplier
            total += c
            parts[#parts + 1] = c .. "x " .. e.id
        end
        return table.concat(parts, ", "), total
    end

    local function fire(name, ...)
        local r = Container:FindFirstChild(name)
        if r and r:IsA("RemoteEvent") then
            local args = { ... }
            pcall(function() r:FireServer(table.unpack(args)) end)
            return true
        end
        return false
    end

    local function findMachines()
        local found = {}
        local ok, data = pcall(getPlayerData, player)
        if not ok or not data or not data.ponds then return found end
        for pondKey, pond in pairs(data.ponds) do
            if type(pond) == "table" and type(pond.machines) == "table" then
                for uid, m in pairs(pond.machines) do
                    if type(m) == "table" and m.machineType == MACHINE_TYPE then
                        found[#found + 1] = { pondKey = pondKey, uid = uid }
                    end
                end
            end
        end
        return found
    end

    local function pickMachine()
        local list = findMachines()
        for _, e in ipairs(list) do
            if tostring(e.pondKey):lower() == "pond2" then return e end
        end
        return list[1]
    end

    local function getCrafting()
        local c = pickMachine()
        if not c then return nil end
        local ok, data = pcall(getPlayerData, player)
        local pond = ok and data and data.ponds and data.ponds[c.pondKey]
        local m = pond and pond.machines and pond.machines[c.uid]
        return m and m.crafting or nil
    end

    -- mode "cancel": start -> collect -> cancel (cepat)
    local function runCancel(gear, mult)
        local uid = Z.uid
        fire("autoCrafting.selectCraftingItem", uid, gear.name, mult); task.wait(0.2)
        fire("autoCrafting.submitItems", uid, expand(gear.items, mult)); task.wait(0.3)
        fire("autoCrafting.startCraft", uid); task.wait(1.5)
        fire("autoCrafting.collectCraft", uid); task.wait(0.1)
        fire("autoCrafting.cancelCraft", uid)
        return true
    end

    -- mode "wait": tunggu craft selesai tanpa cancel
    local function runWait(gear, mult)
        local uid = Z.uid
        local cr = getCrafting()
        if not cr then
            fire("autoCrafting.selectCraftingItem", uid, gear.name, mult); task.wait(0.3)
            fire("autoCrafting.submitItems", uid, expand(gear.items, mult)); task.wait(0.4)
            fire("autoCrafting.startCraft", uid); task.wait(1)
        elseif not cr.timeStarted then
            fire("autoCrafting.startCraft", uid); task.wait(1)
        end

        cr = getCrafting()
        if not (cr and cr.timeStarted) then return false end

        while Z.running do
            cr = getCrafting()
            local rem = cr and craftRemaining(cr, "gear")
            if not rem or rem <= 0 then break end
            task.wait(1)
        end
        if not Z.running then return true end

        for _ = 1, 20 do
            if not Z.running then return true end
            fire("autoCrafting.collectCraft", uid); task.wait(1.5)
            local c2 = getCrafting()
            if not c2 then return true end
            if c2.batchTotal and (c2.batchCollected or 0) >= c2.batchTotal then return true end
            task.wait(1.5)
        end
        return false
    end

    function Z.stop()
        Z.running, Z.mode = false, nil
        if Z.thread then pcall(task.cancel, Z.thread); Z.thread = nil end
    end

    function Z.start(mode)
        local machine = pickMachine()
        if not machine then
            return false
        end
        Z.uid, Z.running, Z.mode, Z.loopCount = machine.uid, true, mode, 0

        Z.thread = task.spawn(function()
            local fails = 0
            while Z.running and Z.mode == mode do
                if mode == "cancel" then
                    pcall(runCancel, Z.selectedGear, Z.multiplier)
                    Z.loopCount += 1
                    task.wait(0.5)
                else
                    local ok, res = pcall(runWait, Z.selectedGear, Z.multiplier)
                    if ok and res then
                        fails = 0
                        Z.loopCount += 1
                    else
                        fails += 1
                        if fails >= 3 then
                            Z.stop()
                            Z.onFail()
                            break
                        end
                    end
                    task.wait(1)
                end
                -- refresh UID tiap 5 siklus
                if Z.loopCount > 0 and Z.loopCount % 5 == 0 then
                    local c = pickMachine()
                    if c then Z.uid = c.uid end
                end
            end
        end)
        return true
    end

    return Z
end)()

--==============================================================
-- 14. FPS BOOST
--==============================================================
local FPS = (function()
    local Terrain = workspace:FindFirstChildOfClass("Terrain")
    local F = { boosted = false, fishHidden = false }
    local original, terrainOriginal = {}, {}
    local changed, materials, mutedSounds, hiddenFish = {}, {}, {}, {}

    local DISABLE_CLASSES = {
        ParticleEmitter = true, Trail = true, Beam = true, Fire = true, Smoke = true, Sparkles = true,
        PointLight = true, SpotLight = true, SurfaceLight = true, Explosion = true, Atmosphere = true, Sky = true,
    }

    local function getChildren(p)    local ok, c = pcall(function() return p:GetChildren() end) return ok and c or {} end
    local function getDescendants(p) local ok, c = pcall(function() return p:GetDescendants() end) return ok and c or {} end

    local function setProp(list, obj, prop, newVal)
        list[#list + 1] = { obj = obj, prop = prop, val = obj[prop] }
        obj[prop] = newVal
    end

    local function simplify(o, char)
        if not o or not o.Parent then return end
        if char and (o == char or o:IsDescendantOf(char)) then return end
        local cls = o.ClassName
        pcall(function()
            if DISABLE_CLASSES[cls] then
                if o.Enabled then setProp(changed, o, "Enabled", false) end
            elseif cls == "Decal" or cls == "Texture" then
                if o.Transparency < 1 then setProp(changed, o, "Transparency", 1) end
            elseif cls == "SurfaceAppearance" then
                if o.Enabled then setProp(changed, o, "Enabled", false) end
            elseif cls == "MeshPart" then
                if o.TextureID ~= "" then setProp(changed, o, "TextureID", "") end
                if o.Material ~= Enum.Material.SmoothPlastic then setProp(materials, o, "Material", Enum.Material.SmoothPlastic) end
            elseif o:IsA("BasePart") then
                if o.Material ~= Enum.Material.SmoothPlastic then setProp(materials, o, "Material", Enum.Material.SmoothPlastic) end
                if o.CastShadow then setProp(changed, o, "CastShadow", false) end
            end
        end)
    end

    function F.boost()
        if F.boosted then return false end
        local ok = pcall(function()
            original = {
                GlobalShadows = Lighting.GlobalShadows, ShadowSoftness = Lighting.ShadowSoftness,
                Brightness = Lighting.Brightness, Ambient = Lighting.Ambient,
                OutdoorAmbient = Lighting.OutdoorAmbient, FogEnd = Lighting.FogEnd,
                FogStart = Lighting.FogStart, FogColor = Lighting.FogColor,
                EnvironmentDiffuseScale = Lighting.EnvironmentDiffuseScale,
                EnvironmentSpecularScale = Lighting.EnvironmentSpecularScale,
                ExposureCompensation = Lighting.ExposureCompensation, ClockTime = Lighting.ClockTime,
                QualityLevel = UserSettings().GameSettings.SavedQualityLevel,
            }
            if Terrain then
                terrainOriginal = {
                    WaterWaveSize = Terrain.WaterWaveSize, WaterWaveSpeed = Terrain.WaterWaveSpeed,
                    WaterReflectance = Terrain.WaterReflectance, WaterTransparency = Terrain.WaterTransparency,
                    Decoration = Terrain.Decoration,
                }
            end
            F.boosted = true
            changed, materials, mutedSounds = {}, {}, {}

            Lighting.GlobalShadows = false
            Lighting.ShadowSoftness = 0
            Lighting.Brightness = 1
            Lighting.Ambient = Color3.fromRGB(255, 255, 255)
            Lighting.OutdoorAmbient = Color3.fromRGB(255, 255, 255)
            Lighting.FogEnd, Lighting.FogStart = 1e6, 1e6
            Lighting.EnvironmentDiffuseScale, Lighting.EnvironmentSpecularScale = 0, 0
            Lighting.ExposureCompensation = 0
            Lighting.ClockTime = 14

            for _, e in ipairs(getChildren(Lighting)) do
                pcall(function()
                    if (e:IsA("PostEffect") or e:IsA("Atmosphere") or e:IsA("Sky")) and e.Enabled ~= nil then
                        setProp(changed, e, "Enabled", false)
                    end
                end)
            end
            if Terrain then
                pcall(function()
                    Terrain.WaterWaveSize, Terrain.WaterWaveSpeed = 0, 0
                    Terrain.WaterReflectance, Terrain.WaterTransparency = 0, 1
                    Terrain.Decoration = false
                end)
            end
            pcall(function() UserSettings().GameSettings.SavedQualityLevel = Enum.SavedQualitySetting.QualityLevel1 end)

            local char = player.Character
            for _, o in ipairs(getDescendants(workspace)) do
                simplify(o, char)
                pcall(function()
                    if o:IsA("Sound") and o.Playing then
                        o.Playing = false
                        mutedSounds[#mutedSounds + 1] = o
                    end
                end)
            end
        end)
        if not ok then F.boosted = false end
        return ok
    end

    function F.unboost()
        if not F.boosted then return false end
        F.boosted = false
        pcall(function()
            local o = original
            Lighting.GlobalShadows = o.GlobalShadows ~= false
            Lighting.ShadowSoftness = o.ShadowSoftness or 0.2
            Lighting.Brightness = o.Brightness or 2
            Lighting.Ambient = o.Ambient or Color3.fromRGB(70, 70, 70)
            Lighting.OutdoorAmbient = o.OutdoorAmbient or Color3.fromRGB(128, 128, 128)
            Lighting.FogEnd, Lighting.FogStart = o.FogEnd or 100000, o.FogStart or 0
            Lighting.FogColor = o.FogColor or Color3.fromRGB(192, 192, 192)
            Lighting.EnvironmentDiffuseScale = o.EnvironmentDiffuseScale or 1
            Lighting.EnvironmentSpecularScale = o.EnvironmentSpecularScale or 1
            Lighting.ExposureCompensation = o.ExposureCompensation or 0
            Lighting.ClockTime = o.ClockTime or 14
            if Terrain then
                local t = terrainOriginal
                Terrain.WaterWaveSize = t.WaterWaveSize or 0.15
                Terrain.WaterWaveSpeed = t.WaterWaveSpeed or 10
                Terrain.WaterReflectance = t.WaterReflectance or 0.1
                Terrain.WaterTransparency = t.WaterTransparency or 0.3
                Terrain.Decoration = t.Decoration ~= false
            end
            for _, list in ipairs({ changed, materials }) do
                for _, e in ipairs(list) do
                    pcall(function() if e.obj and e.obj.Parent then e.obj[e.prop] = e.val end end)
                end
            end
            for _, s in ipairs(mutedSounds) do
                pcall(function() if s and s.Parent then s.Playing = true end end)
            end
            changed, materials, mutedSounds = {}, {}, {}
            pcall(function() UserSettings().GameSettings.SavedQualityLevel = o.QualityLevel or Enum.SavedQualitySetting.QualityLevel5 end)
        end)
        return true
    end

    function F.hideFish()
        if F.fishHidden then return end
        hiddenFish = {}
        local gameFolder = workspace:FindFirstChild("Game")
        if gameFolder then
            hiddenFish[#hiddenFish + 1] = { obj = gameFolder, parent = gameFolder.Parent }
            pcall(function() gameFolder.Parent = nil end)
        end
        for _, obj in ipairs(workspace:GetDescendants()) do
            if obj:IsA("Model") and obj.Parent and obj.Parent.Name:lower():find("pond") then
                local n = obj.Name:lower()
                if n == "sardine" or n == "cod" or n == "salmon" or n:find("_gold") or n:find("_silver") then
                    hiddenFish[#hiddenFish + 1] = { obj = obj, parent = obj.Parent }
                    pcall(function() obj.Parent = nil end)
                end
            end
        end
        F.fishHidden = true
    end

    function F.showFish()
        if not F.fishHidden then return end
        for _, e in ipairs(hiddenFish) do
            pcall(function() e.obj.Parent = e.parent or workspace end)
        end
        hiddenFish = {}
        F.fishHidden = false
    end

    return F
end)()

--==============================================================
-- 15. SCHEDULER (jalan tiap 1 detik dari GUI)
--==============================================================
local function tickScheduler()
    local now = os.clock()

    if S.gOn and now >= S.nextGear then S.nextGear = now + CFG.Interval; task.spawn(bulkGear) end
    if S.bOn and now >= S.nextBait then S.nextBait = now + CFG.Interval; task.spawn(bulkBait) end
    if S.eOn and now >= S.nextEgg  then S.nextEgg  = now + CFG.Interval; task.spawn(bulkEgg) end

    if S.gdOn and now >= S.nextGolden then
        S.nextGolden = now + (S.gdActive and CFG.GoldenInterval or CFG.GoldenIdleInterval)
        task.spawn(function()
            local _, active = getGoldenStock()
            S.gdActive = active
            if active then goldenBulkBuy() end
        end)
    end

    if CFG.FoodOn and now >= S.nextFood then
        S.nextFood = now + CFG.FoodInt
        task.spawn(function()
            local ok, err = pcall(doFood)
            if not ok then warn("[AutoFood]", err) end
        end)
    end

    if CFG.CraftOn then
        local cr = getLegacyCraft()
        if cr and cr.timeStarted then
            local rem = craftRemaining(cr, CFG.CraftCat)
            if rem and rem <= 0 then task.spawn(collectCraft) end
        elseif now >= S.nextCraftTry then
            S.nextCraftTry = now + 2
            task.spawn(doCraftOnce)
        end
    end
end

--==============================================================
-- 16. GUI
--==============================================================
local function BuildGUI()
    -- bersihkan GUI lama
    pcall(function()
        local holders = { game:GetService("CoreGui"), player:FindFirstChild("PlayerGui") }
        for _, holder in ipairs(holders) do
            for _, n in ipairs({ "CustomAutoMutasiUI", "CleanGUI" }) do
                local old = holder:FindFirstChild(n)
                if old then old:Destroy() end
            end
        end
    end)

    ----------------------------------------------------------------
    -- THEME & BUILDER HELPERS
    ----------------------------------------------------------------
    local C = {
        Bg = Color3.fromRGB(8, 8, 15),      Panel = Color3.fromRGB(17, 17, 30),   Element = Color3.fromRGB(28, 28, 48),
        Accent = Color3.fromRGB(168, 85, 247), Accent2 = Color3.fromRGB(34, 211, 238), Glow = Color3.fromRGB(192, 132, 252),
        Text = Color3.fromRGB(255, 255, 255),  Sub = Color3.fromRGB(176, 176, 210),    Stroke = Color3.fromRGB(62, 56, 100),
        Danger = Color3.fromRGB(251, 113, 133), Success = Color3.fromRGB(74, 222, 128), Warn = Color3.fromRGB(251, 191, 36),
    }
    local WHITE = Color3.new(1, 1, 1)
    local BLUE, GREEN, RED = Color3.fromRGB(60, 110, 200), Color3.fromRGB(0, 130, 90), Color3.fromRGB(160, 50, 50)

    local CloseHooks, Conns = {}, {}
    local function track(conn) Conns[#Conns + 1] = conn; return conn end

    local function New(class, props, parent)
        local o = Instance.new(class)
        for k, v in pairs(props or {}) do o[k] = v end
        o.Parent = parent
        return o
    end
    local function corner(o, r)
        return New("UICorner", { CornerRadius = r == "full" and UDim.new(1, 0) or UDim.new(0, r) }, o)
    end
    local function stroke(o, color, thickness, transparency, mode)
        return New("UIStroke", {
            Color = color or C.Stroke, Thickness = thickness or 1, Transparency = transparency or 0.5,
            ApplyStrokeMode = mode or Enum.ApplyStrokeMode.Contextual,
        }, o)
    end
    local function pad(o, l, r, t, b)
        return New("UIPadding", {
            PaddingLeft = UDim.new(0, l or 0), PaddingRight = UDim.new(0, r or 0),
            PaddingTop = UDim.new(0, t or 0), PaddingBottom = UDim.new(0, b or 0),
        }, o)
    end
    local function crisp(label, size, font)
        label.TextSize = size or 13
        label.Font = font or Enum.Font.GothamBold
        stroke(label, Color3.new(0, 0, 0), 1, 0.65)
        return label
    end
    local function tween(o, t, props, style, dir)
        TweenService:Create(o, TweenInfo.new(t, style or Enum.EasingStyle.Quad, dir or Enum.EasingDirection.Out), props):Play()
    end

    local orderCounter = setmetatable({}, { __mode = "k" })
    local function nextOrder(p)
        orderCounter[p] = (orderCounter[p] or 0) + 1
        return orderCounter[p]
    end

    ----------------------------------------------------------------
    -- ROOT / MAIN / TOPBAR
    ----------------------------------------------------------------
    local cam = workspace.CurrentCamera
    local vp = cam and cam.ViewportSize or Vector2.new(1280, 720)
    local FULL_W = math.clamp(vp.X - 24, 380, 660)
    local FULL_H = math.clamp(vp.Y - 24, 300, 460)
    local SIDE_W = FULL_W >= 560 and 176 or 120
    local MINI_W, MINI_H = 260, 56

    local ScreenGui = New("ScreenGui", {
        Name = "CleanGUI", ResetOnSpawn = false, ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
        IgnoreGuiInset = false, DisplayOrder = 999,
    }, player:WaitForChild("PlayerGui"))

    local Main = New("Frame", {
        Name = "Main", Size = UDim2.new(0, 0, 0, 0), Position = UDim2.new(0.5, 0, 0.5, 0),
        BackgroundColor3 = C.Bg, BackgroundTransparency = 0.02, BorderSizePixel = 0,
        ClipsDescendants = true, ZIndex = 5,
    }, ScreenGui)
    corner(Main, 16)

    local mainStroke = stroke(Main, WHITE, 2, 0.1, Enum.ApplyStrokeMode.Border)
    local mainStrokeGrad = New("UIGradient", {
        Color = ColorSequence.new({
            ColorSequenceKeypoint.new(0, C.Accent), ColorSequenceKeypoint.new(0.5, C.Accent2), ColorSequenceKeypoint.new(1, C.Accent),
        }),
    }, mainStroke)
    task.spawn(function()
        while ScreenGui.Parent do
            mainStrokeGrad.Rotation = (mainStrokeGrad.Rotation + 1.5) % 360
            task.wait(0.03)
        end
    end)
    New("UIGradient", { Color = ColorSequence.new(Color3.fromRGB(26, 20, 52), Color3.fromRGB(8, 8, 15)), Rotation = 120 }, Main)

    local TopBar = New("Frame", {
        Name = "TopBar", Size = UDim2.new(1, 0, 0, 56), BackgroundColor3 = C.Panel,
        BackgroundTransparency = 0.1, BorderSizePixel = 0, ZIndex = 10,
    }, Main)
    corner(TopBar, 16)
    New("UIGradient", { Color = ColorSequence.new(Color3.fromRGB(255, 255, 255), Color3.fromRGB(150, 140, 200)) }, TopBar)

    local sep = New("Frame", {
        Size = UDim2.new(1, -20, 0, 1), Position = UDim2.new(0, 10, 1, 0),
        BackgroundColor3 = C.Accent2, BackgroundTransparency = 0.2, BorderSizePixel = 0,
    }, TopBar)
    New("UIGradient", {
        Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.5, 0.2), NumberSequenceKeypoint.new(1, 1),
        }),
    }, sep)

    local AvatarFrame = New("Frame", {
        Size = UDim2.new(0, 34, 0, 34), Position = UDim2.new(0, 14, 0.5, -17),
        BackgroundColor3 = C.Element, BorderSizePixel = 0, ZIndex = 11,
    }, TopBar)
    corner(AvatarFrame, 10)
    stroke(AvatarFrame, C.Accent, 1.5, 0.5)
    local avatar = New("ImageLabel", {
        Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, ZIndex = 12,
        Image = "rbxthumb://type=AvatarHeadShot&id=" .. player.UserId .. "&w=150&h=150",
    }, AvatarFrame)
    corner(avatar, 10)

    local TitleGroup = New("Frame", {
        Size = UDim2.new(0, 190, 1, 0), Position = UDim2.new(0, 58, 0, 0), BackgroundTransparency = 1, ZIndex = 11,
    }, TopBar)
    local Title = New("TextLabel", {
        Size = UDim2.new(1, 0, 0, 24), Position = UDim2.new(0, 0, 0, 9), BackgroundTransparency = 1,
        Text = "FARM A FISH", TextColor3 = C.Text, TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 12,
    }, TitleGroup)
    crisp(Title, 16, Enum.Font.GothamBlack)
    New("UIGradient", { Color = ColorSequence.new(C.Accent, C.Accent2) }, Title)
    local Subtitle = New("TextLabel", {
        Size = UDim2.new(1, 0, 0, 14), Position = UDim2.new(0, 0, 0, 33), BackgroundTransparency = 1,
        Text = "👤 " .. player.Name .. "  •  by SUKI", TextColor3 = C.Sub,
        TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd, ZIndex = 12,
    }, TitleGroup)
    crisp(Subtitle, 11)

    local FpsLabel = New("TextLabel", {
        Size = UDim2.new(0, 62, 0, 24), Position = UDim2.new(1, -144, 0.5, -12),
        BackgroundColor3 = C.Element, BackgroundTransparency = 0.2, Text = "-- FPS", TextColor3 = C.Success,
        Font = Enum.Font.GothamBold, TextSize = 11, BorderSizePixel = 0, ZIndex = 11,
    }, TopBar)
    corner(FpsLabel, 6)
    stroke(FpsLabel, C.Accent2, 1, 0.5)

    local function makeCtrl(icon, posX, color, cb)
        local b = New("TextButton", {
            Size = UDim2.new(0, 32, 0, 32), Position = UDim2.new(1, posX, 0.5, -16),
            BackgroundColor3 = color, BackgroundTransparency = 0.88, Text = icon, TextColor3 = color,
            TextSize = 16, Font = Enum.Font.GothamBold, BorderSizePixel = 0, AutoButtonColor = false, ZIndex = 11,
        }, TopBar)
        corner(b, "full")
        b.MouseEnter:Connect(function()
            tween(b, 0.15, { BackgroundTransparency = 0.55, Size = UDim2.new(0, 34, 0, 34), Position = UDim2.new(1, posX - 1, 0.5, -17) })
        end)
        b.MouseLeave:Connect(function()
            tween(b, 0.15, { BackgroundTransparency = 0.88, Size = UDim2.new(0, 32, 0, 32), Position = UDim2.new(1, posX, 0.5, -16) })
        end)
        b.MouseButton1Click:Connect(cb)
        return b
    end

    ----------------------------------------------------------------
    -- BODY / SIDEBAR / CONTENT
    ----------------------------------------------------------------
    local Body = New("Frame", {
        Name = "Body", Size = UDim2.new(1, -16, 1, -76), Position = UDim2.new(0, 8, 0, 64),
        BackgroundTransparency = 1, ZIndex = 6,
    }, Main)

    local Sidebar = New("Frame", {
        Name = "Sidebar", Size = UDim2.new(0, SIDE_W, 1, 0), BackgroundColor3 = C.Panel,
        BackgroundTransparency = 0.15, BorderSizePixel = 0, ZIndex = 7,
    }, Body)
    corner(Sidebar, 12)
    stroke(Sidebar, C.Stroke, 1, 0.4)
    pad(Sidebar, 6, 6, 8, 8)

    local SideScroll = New("ScrollingFrame", {
        Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, BorderSizePixel = 0,
        ScrollBarThickness = 2, ScrollBarImageColor3 = C.Accent, ScrollBarImageTransparency = 0.5,
        CanvasSize = UDim2.new(0, 0, 0, 0), AutomaticCanvasSize = Enum.AutomaticSize.Y, ZIndex = 8,
    }, Sidebar)
    New("UIListLayout", { Padding = UDim.new(0, 3), SortOrder = Enum.SortOrder.LayoutOrder }, SideScroll)

    local Content = New("Frame", {
        Name = "Content", Size = UDim2.new(1, -(SIDE_W + 16), 1, 0), Position = UDim2.new(0, SIDE_W + 8, 0, 0),
        BackgroundColor3 = C.Panel, BackgroundTransparency = 0.15, BorderSizePixel = 0, ZIndex = 7,
    }, Body)
    corner(Content, 12)
    stroke(Content, C.Stroke, 1, 0.4)
    pad(Content, 14, 14, 12, 12)

    ----------------------------------------------------------------
    -- TAB SYSTEM
    ----------------------------------------------------------------
    local Tabs, ActiveTab, ALL_DROPDOWNS = {}, nil, {}

    local function SelectTab(name)
        if not Tabs[name] then return end
        for _, dd in ipairs(ALL_DROPDOWNS) do dd.Close() end
        for _, d in pairs(Tabs) do
            d.Content.Visible = false
            tween(d.Btn, 0.2, { BackgroundColor3 = C.Element, BackgroundTransparency = 1 })
            tween(d.Label, 0.2, { TextColor3 = C.Sub })
            tween(d.Icon, 0.2, { TextColor3 = C.Sub })
            tween(d.Indicator, 0.25, { Size = UDim2.new(0, 3, 0, 0) }, Enum.EasingStyle.Quart)
        end
        local d = Tabs[name]
        d.Content.Visible = true
        ActiveTab = name
        tween(d.Btn, 0.2, { BackgroundColor3 = C.Accent, BackgroundTransparency = 0.6 })
        tween(d.Label, 0.2, { TextColor3 = C.Text })
        tween(d.Icon, 0.2, { TextColor3 = C.Accent2 })
        tween(d.Indicator, 0.25, { Size = UDim2.new(0, 3, 0, 22) }, Enum.EasingStyle.Quart)
    end

    local function CreateTab(name, icon, layoutOrder)
        local Btn = New("TextButton", {
            Name = name .. "Btn", Size = UDim2.new(1, 0, 0, 38), BackgroundColor3 = C.Element, BackgroundTransparency = 1,
            Text = "", AutoButtonColor = false, BorderSizePixel = 0, ClipsDescendants = true, LayoutOrder = layoutOrder, ZIndex = 8,
        }, SideScroll)
        corner(Btn, 8)

        local Icon = New("TextLabel", {
            Size = UDim2.new(0, 22, 0, 22), Position = UDim2.new(0, 8, 0.5, -11), BackgroundTransparency = 1,
            Text = icon, TextColor3 = C.Sub, TextSize = 15, Font = Enum.Font.GothamBold, ZIndex = 9,
        }, Btn)
        local Label = New("TextLabel", {
            Size = UDim2.new(1, -38, 1, 0), Position = UDim2.new(0, 34, 0, 0), BackgroundTransparency = 1,
            Text = name, TextColor3 = C.Sub, TextXAlignment = Enum.TextXAlignment.Left, TextWrapped = true, ZIndex = 9,
        }, Btn)
        crisp(Label, SIDE_W >= 160 and 12 or 11)

        local Indicator = New("Frame", {
            Size = UDim2.new(0, 3, 0, 0), Position = UDim2.new(0, 0, 0.5, 0), AnchorPoint = Vector2.new(0, 0.5),
            BackgroundColor3 = C.Accent2, BorderSizePixel = 0, ZIndex = 10,
        }, Btn)
        corner(Indicator, "full")

        local TabScroll = New("ScrollingFrame", {
            Name = name .. "Content", Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, BorderSizePixel = 0,
            ScrollBarThickness = 3, ScrollBarImageColor3 = C.Accent, ScrollBarImageTransparency = 0.3,
            CanvasSize = UDim2.new(0, 0, 0, 0), AutomaticCanvasSize = Enum.AutomaticSize.Y,
            ScrollingDirection = Enum.ScrollingDirection.Y, Visible = false, ZIndex = 8,
        }, Content)
        New("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }, TabScroll)
        pad(TabScroll, 8, 8, 0, 8)

        Tabs[name] = { Btn = Btn, Content = TabScroll, Indicator = Indicator, Icon = Icon, Label = Label }

        Btn.MouseEnter:Connect(function()
            if ActiveTab ~= name then
                tween(Btn, 0.15, { BackgroundTransparency = 0.93 })
                tween(Label, 0.15, { TextColor3 = C.Text })
                tween(Icon, 0.15, { TextColor3 = C.Accent2 })
            end
        end)
        Btn.MouseLeave:Connect(function()
            if ActiveTab ~= name then
                tween(Btn, 0.15, { BackgroundTransparency = 1 })
                tween(Label, 0.15, { TextColor3 = C.Sub })
                tween(Icon, 0.15, { TextColor3 = C.Sub })
            end
        end)
        Btn.MouseButton1Click:Connect(function()
            local ripple = New("Frame", {
                Size = UDim2.new(0, 0, 0, 0), Position = UDim2.new(0.5, 0, 0.5, 0), AnchorPoint = Vector2.new(0.5, 0.5),
                BackgroundColor3 = C.Accent, BackgroundTransparency = 0.4, BorderSizePixel = 0, ZIndex = 11,
            }, Btn)
            corner(ripple, "full")
            tween(ripple, 0.5, { Size = UDim2.new(0, 200, 0, 200), BackgroundTransparency = 1 }, Enum.EasingStyle.Quart)
            task.delay(0.5, function() ripple:Destroy() end)
            SelectTab(name)
        end)
        return TabScroll
    end

    ----------------------------------------------------------------
    -- NOTIFICATION
    ----------------------------------------------------------------
    local function Notify(title, message, color)
        color = color or C.Accent
        local n = New("Frame", {
            Size = UDim2.new(0, 300, 0, 74), Position = UDim2.new(1, 0, 1, -100), BackgroundColor3 = C.Panel,
            BackgroundTransparency = 0.02, BorderSizePixel = 0, ZIndex = 100,
        }, ScreenGui)
        corner(n, 10)
        stroke(n, color, 1.5, 0.2)
        corner(New("Frame", { Size = UDim2.new(0, 4, 1, -16), Position = UDim2.new(0, 10, 0, 8), BackgroundColor3 = color, BorderSizePixel = 0 }, n), "full")

        crisp(New("TextLabel", {
            Size = UDim2.new(1, -34, 0, 26), Position = UDim2.new(0, 24, 0, 10), BackgroundTransparency = 1,
            Text = title, TextColor3 = C.Text, TextXAlignment = Enum.TextXAlignment.Left,
        }, n), 14, Enum.Font.GothamBlack)
        crisp(New("TextLabel", {
            Size = UDim2.new(1, -34, 0, 24), Position = UDim2.new(0, 24, 0, 36), BackgroundTransparency = 1,
            Text = message, TextColor3 = C.Sub, TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
        }, n), 12)

        tween(n, 0.35, { Position = UDim2.new(1, -320, 1, -100) }, Enum.EasingStyle.Back)
        task.delay(3, function()
            tween(n, 0.3, { Position = UDim2.new(1, 0, 1, -100) })
            task.delay(0.3, function() n:Destroy() end)
        end)
    end
    UI.Notify = Notify

    ----------------------------------------------------------------
    -- ANTI SALAH-KLIK SAAT SCROLL
    ----------------------------------------------------------------
    local scrollTrackers = setmetatable({}, { __mode = "k" })
    local function getTracker(sf)
        if not sf then return nil end
        if scrollTrackers[sf] then return scrollTrackers[sf] end
        local t = { lastMove = 0 }
        sf:GetPropertyChangedSignal("CanvasPosition"):Connect(function() t.lastMove = os.clock() end)
        scrollTrackers[sf] = t
        return t
    end

    local function isPress(i)
        return i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1
    end

    -- tap hanya dianggap klik kalau jari tidak bergeser / scroll
    local function bindTap(button, scrollFrame, onTap)
        local MOVE_TOL, MAX_TIME, INERTIA = 9, 0.4, 0.15
        local tracker = getTracker(scrollFrame)
        local startPos, startT, startCanvas

        button.InputBegan:Connect(function(i)
            if not isPress(i) then return end
            local now = os.clock()
            if tracker and (now - tracker.lastMove) < INERTIA then startPos = nil; return end
            startPos = Vector2.new(i.Position.X, i.Position.Y)
            startT = now
            startCanvas = scrollFrame and scrollFrame.CanvasPosition or nil
        end)

        button.InputChanged:Connect(function(i)
            if startPos and (i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseMovement) then
                if (Vector2.new(i.Position.X, i.Position.Y) - startPos).Magnitude > MOVE_TOL then startPos = nil end
            end
        end)

        button.InputEnded:Connect(function(i)
            if not isPress(i) or not startPos then startPos = nil; return end
            local ok = (Vector2.new(i.Position.X, i.Position.Y) - startPos).Magnitude <= MOVE_TOL
                and (os.clock() - startT) <= MAX_TIME
                and (not startCanvas or not scrollFrame or (scrollFrame.CanvasPosition - startCanvas).Magnitude < 6)
            startPos = nil
            if ok then onTap() end
        end)
    end

    local function scrollOf(parent) return parent:IsA("ScrollingFrame") and parent or nil end

    ----------------------------------------------------------------
    -- ELEMENT LIBRARY
    ----------------------------------------------------------------
    local function CreateSection(parent, text)
        local f = New("Frame", { Size = UDim2.new(1, 0, 0, 28), BackgroundTransparency = 1, LayoutOrder = nextOrder(parent) }, parent)
        local accent = New("Frame", {
            Size = UDim2.new(0, 3, 0, 16), Position = UDim2.new(0, 0, 0.5, -8), BackgroundColor3 = C.Accent, BorderSizePixel = 0,
        }, f)
        corner(accent, "full")
        New("UIGradient", { Rotation = 90, Color = ColorSequence.new(C.Accent2, C.Accent) }, accent)
        crisp(New("TextLabel", {
            Size = UDim2.new(1, -12, 1, 0), Position = UDim2.new(0, 12, 0, 0), BackgroundTransparency = 1,
            Text = text:upper(), TextColor3 = C.Sub, TextXAlignment = Enum.TextXAlignment.Left,
        }, f), 12, Enum.Font.GothamBlack)
    end

    local function CreateInfo(parent, text)
        local l = New("TextLabel", {
            Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundColor3 = C.Element,
            BackgroundTransparency = 0.45, BorderSizePixel = 0, Text = text, TextColor3 = C.Sub, Font = Enum.Font.Gotham,
            TextSize = 11, TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left, LayoutOrder = nextOrder(parent),
        }, parent)
        corner(l, 9)
        pad(l, 12, 12, 8, 8)
        return l
    end

    local function CreateStatus(parent, text)
        return New("TextLabel", {
            Visible = false, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1,
            Text = text, TextColor3 = C.Success, Font = Enum.Font.Gotham, TextSize = 11, TextWrapped = true,
            TextXAlignment = Enum.TextXAlignment.Left, LayoutOrder = nextOrder(parent),
        }, parent)
    end

    -- kartu baris standar (toggle / input / collapsible)
    local function CreateRow(parent, height)
        local f = New("Frame", {
            Size = UDim2.new(1, 0, 0, height or 44), BackgroundColor3 = C.Element, BackgroundTransparency = 0.25,
            BorderSizePixel = 0, LayoutOrder = nextOrder(parent),
        }, parent)
        corner(f, 9)
        return f, stroke(f, C.Stroke, 1, 0.5)
    end

    local function CreateToggle(parent, text, default, callback)
        local toggled = default and true or false
        local f, fs = CreateRow(parent, 44)

        crisp(New("TextLabel", {
            Size = UDim2.new(1, -76, 1, 0), Position = UDim2.new(0, 16, 0, 0), BackgroundTransparency = 1,
            Text = text, TextColor3 = C.Text, TextXAlignment = Enum.TextXAlignment.Left, TextWrapped = true,
        }, f), 12)

        local tb = New("TextButton", {
            Size = UDim2.new(0, 46, 0, 24), Position = UDim2.new(1, -60, 0.5, -12), BackgroundColor3 = C.Stroke,
            Text = "", BorderSizePixel = 0, AutoButtonColor = false,
        }, f)
        corner(tb, "full")
        local grad = New("UIGradient", { Color = ColorSequence.new(C.Accent, C.Accent2) }, tb)
        local circle = New("Frame", {
            Size = UDim2.new(0, 18, 0, 18), Position = UDim2.new(0, 3, 0.5, -9), BackgroundColor3 = WHITE, BorderSizePixel = 0,
        }, tb)
        corner(circle, "full")

        local function visual(animate)
            local pos = toggled and UDim2.new(1, -21, 0.5, -9) or UDim2.new(0, 3, 0.5, -9)
            local col = toggled and WHITE or C.Stroke
            local sCol, sTr = toggled and C.Accent or C.Stroke, toggled and 0.3 or 0.5
            grad.Enabled = toggled
            if animate then
                tween(circle, 0.25, { Position = pos }, Enum.EasingStyle.Back)
                tween(tb, 0.2, { BackgroundColor3 = col })
                tween(fs, 0.2, { Color = sCol, Transparency = sTr })
            else
                circle.Position, tb.BackgroundColor3, fs.Color, fs.Transparency = pos, col, sCol, sTr
            end
        end
        visual(false)

        bindTap(tb, scrollOf(parent), function()
            toggled = not toggled
            visual(true)
            if toggled then
                local glow = stroke(tb, C.Glow, 2, 0.5)
                tween(glow, 0.5, { Transparency = 1 })
                task.delay(0.5, function() glow:Destroy() end)
            end
            if callback then callback(toggled) end
        end)

        return {
            Set = function(v) toggled = v and true or false; visual(true) end,
            Get = function() return toggled end,
        }
    end

    local function CreateButton(parent, text, callback, color)
        local b = New("TextButton", {
            Size = UDim2.new(1, 0, 0, 40), BackgroundColor3 = color or C.Accent, BackgroundTransparency = 0.05,
            Text = text, TextColor3 = WHITE, BorderSizePixel = 0, AutoButtonColor = false, ClipsDescendants = true,
            LayoutOrder = nextOrder(parent),
        }, parent)
        corner(b, 9)
        crisp(b, 13)
        if not color then
            New("UIGradient", { Color = ColorSequence.new({ ColorSequenceKeypoint.new(0, C.Accent), ColorSequenceKeypoint.new(1, C.Accent2) }) }, b)
        end

        local shine = New("Frame", {
            Size = UDim2.new(0, 60, 1, 0), Position = UDim2.new(-0.3, 0, 0, 0), BackgroundColor3 = WHITE,
            BackgroundTransparency = 0.85, BorderSizePixel = 0, ZIndex = 2,
        }, b)
        New("UIGradient", {
            Rotation = 15,
            Transparency = NumberSequence.new({
                NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.5, 0.3), NumberSequenceKeypoint.new(1, 1),
            }),
        }, shine)

        b.MouseEnter:Connect(function()
            tween(b, 0.15, { BackgroundTransparency = 0 })
            tween(shine, 0.6, { Position = UDim2.new(1.1, 0, 0, 0) }, Enum.EasingStyle.Quart)
        end)
        b.MouseLeave:Connect(function()
            tween(b, 0.15, { BackgroundTransparency = 0.05 })
            shine.Position = UDim2.new(-0.3, 0, 0, 0)
        end)
        b.MouseButton1Click:Connect(function() if callback then callback() end end)
        return b
    end

    -- pos (opsional): kalau diisi, baris ditaruh manual (untuk di dalam dropdown)
    local function CreateButtonRow(parent, items, pos)
        local row = New("Frame", {
            Size = pos and UDim2.new(1, -12, 0, 28) or UDim2.new(1, 0, 0, 36),
            Position = pos or UDim2.new(0, 0, 0, 0),
            BackgroundTransparency = 1, LayoutOrder = nextOrder(parent),
        }, parent)
        New("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }, row)
        local n = #items
        for i, it in ipairs(items) do
            local b = New("TextButton", {
                Size = UDim2.new(1 / n, -6 * (n - 1) / n, 1, 0), BackgroundColor3 = it.color or C.Accent, BackgroundTransparency = 0.1,
                Text = it.text, TextColor3 = WHITE, Font = Enum.Font.GothamBold, TextSize = 11, BorderSizePixel = 0,
                AutoButtonColor = true, LayoutOrder = i,
            }, row)
            corner(b, 8)
            b.MouseButton1Click:Connect(function() if it.callback then it.callback() end end)
        end
        return row
    end

    local function focusStroke(box, st)
        box.Focused:Connect(function() tween(st, 0.2, { Color = C.Accent, Transparency = 0 }) end)
        box.FocusLost:Connect(function() tween(st, 0.2, { Color = C.Stroke, Transparency = 0.5 }) end)
    end

    local function CreateTextBox(parent, placeholder, callback, initialText)
        local b = New("TextBox", {
            Size = UDim2.new(1, 0, 0, 40), BackgroundColor3 = C.Element, BackgroundTransparency = 0.25,
            PlaceholderText = placeholder, PlaceholderColor3 = C.Sub, Text = initialText or "", TextColor3 = C.Text,
            TextSize = 12, Font = Enum.Font.GothamBold, BorderSizePixel = 0, ClearTextOnFocus = false,
            TextXAlignment = Enum.TextXAlignment.Left, ClipsDescendants = true, LayoutOrder = nextOrder(parent),
        }, parent)
        corner(b, 9)
        pad(b, 14, 14)
        focusStroke(b, stroke(b, C.Stroke, 1, 0.5, Enum.ApplyStrokeMode.Border))
        b.FocusLost:Connect(function() if callback then callback(b.Text) end end)
        return b
    end

    local function CreateInput(parent, text, default, callback)
        local f = CreateRow(parent, 44)
        crisp(New("TextLabel", {
            Size = UDim2.new(0.5, -16, 1, 0), Position = UDim2.new(0, 16, 0, 0), BackgroundTransparency = 1,
            Text = text, TextColor3 = C.Text, TextXAlignment = Enum.TextXAlignment.Left, TextWrapped = true,
        }, f), 12)
        local box = New("TextBox", {
            Size = UDim2.new(0.5, -16, 0, 28), Position = UDim2.new(0.5, 0, 0.5, -14), BackgroundColor3 = C.Bg,
            BackgroundTransparency = 0.2, Text = tostring(default), TextColor3 = C.Accent2, Font = Enum.Font.GothamBold,
            TextSize = 12, BorderSizePixel = 0, ClearTextOnFocus = false, ClipsDescendants = true,
        }, f)
        corner(box, 7)
        focusStroke(box, stroke(box, C.Stroke, 1, 0.5, Enum.ApplyStrokeMode.Border))
        box.FocusLost:Connect(function() if callback then callback(box.Text) end end)
        return box
    end

    local function CreateCollapsible(parent, title, bodyHeight)
        local Container = CreateRow(parent, 42)
        Container.ClipsDescendants = true

        local Header = New("TextButton", { Size = UDim2.new(1, 0, 0, 42), BackgroundTransparency = 1, Text = "", AutoButtonColor = false }, Container)
        crisp(New("TextLabel", {
            Size = UDim2.new(1, -50, 1, 0), Position = UDim2.new(0, 16, 0, 0), BackgroundTransparency = 1,
            Text = title, TextColor3 = C.Text, TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
        }, Header), 12)
        local Arrow = New("TextLabel", {
            Size = UDim2.new(0, 26, 1, 0), Position = UDim2.new(1, -32, 0, 0), BackgroundTransparency = 1,
            Text = "▼", TextColor3 = C.Accent2, Font = Enum.Font.GothamBold, TextSize = 12,
        }, Header)
        local BodyF = New("Frame", {
            Size = UDim2.new(1, 0, 0, bodyHeight), Position = UDim2.new(0, 0, 0, 42), BackgroundColor3 = C.Bg,
            BackgroundTransparency = 0.35, BorderSizePixel = 0, Visible = false,
        }, Container)

        local self = { Frame = Container, Body = BodyF, IsOpen = false }
        function self.Close()
            self.IsOpen = false
            BodyF.Visible = false
            Container.Size = UDim2.new(1, 0, 0, 42)
            Arrow.Text = "▼"
        end
        function self.Open()
            for _, dd in ipairs(ALL_DROPDOWNS) do if dd ~= self then dd.Close() end end
            self.IsOpen = true
            BodyF.Visible = true
            Container.Size = UDim2.new(1, 0, 0, 42 + bodyHeight)
            Arrow.Text = "▲"
        end
        ALL_DROPDOWNS[#ALL_DROPDOWNS + 1] = self

        bindTap(Header, scrollOf(parent), function()
            if self.IsOpen then self.Close() else self.Open() end
        end)
        return self
    end

    -- ScrollingFrame list standar untuk isi collapsible
    local function CreateListFrame(parent, size, pos, padding)
        local list = New("ScrollingFrame", {
            Size = size, Position = pos, BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 4,
            ScrollBarImageColor3 = C.Accent, ElasticBehavior = Enum.ElasticBehavior.Never,
            CanvasSize = UDim2.new(0, 0, 0, 0), AutomaticCanvasSize = Enum.AutomaticSize.Y,
            ScrollingDirection = Enum.ScrollingDirection.Y, ClipsDescendants = true,
        }, parent)
        New("UIListLayout", { Padding = UDim.new(0, padding or 3), SortOrder = Enum.SortOrder.LayoutOrder }, list)
        pad(list, 4, 6, 2, 2)
        return list
    end

    -- tombol kecil (Scan / Clear / kategori)
    local function smallBtn(text, color, size, pos, parent)
        local b = New("TextButton", {
            Size = size, Position = pos or UDim2.new(0, 0, 0, 0), BackgroundColor3 = color, BackgroundTransparency = 0.1,
            Text = text, TextColor3 = WHITE, Font = Enum.Font.GothamBold, TextSize = 10, BorderSizePixel = 0,
        }, parent)
        corner(b, 6)
        return b
    end

    local function CreateDropdown(parent, title, callback, showSelectAll)
        local LIST_HEIGHT = 160
        local TOP = showSelectAll and 38 or 6
        local box = CreateCollapsible(parent, title, TOP + LIST_HEIGHT + 8)
        local ListFrame = CreateListFrame(box.Body, UDim2.new(1, -8, 0, LIST_HEIGHT), UDim2.new(0, 4, 0, TOP), 4)

        local selected, currentItems = {}, {}

        local function fire()
            local sel = {}
            for k in pairs(selected) do sel[#sel + 1] = k end
            callback(sel)
        end

        local function paint(btn, item)
            local on = selected[item]
            tween(btn, 0.15, {
                BackgroundColor3 = on and C.Accent or C.Element, BackgroundTransparency = on and 0.5 or 0.3,
                TextColor3 = on and C.Text or C.Sub,
            })
            btn.Text = (on and "✔  " or "") .. item
        end

        local function repaintAll()
            for _, c in ipairs(ListFrame:GetChildren()) do
                if c:IsA("TextButton") then paint(c, c:GetAttribute("ItemKey")) end
            end
        end

        if showSelectAll then
            local row = New("Frame", { Size = UDim2.new(1, -12, 0, 26), Position = UDim2.new(0, 6, 0, 6), BackgroundTransparency = 1 }, box.Body)
            local all = smallBtn("✅ Select All", GREEN, UDim2.new(0.48, 0, 1, 0), nil, row)
            local none = smallBtn("✖ Clear", RED, UDim2.new(0.48, 0, 1, 0), UDim2.new(0.52, 0, 0, 0), row)
            bindTap(all, ListFrame, function()
                for _, item in ipairs(currentItems) do selected[item] = true end
                repaintAll(); fire()
            end)
            bindTap(none, ListFrame, function() selected = {}; repaintAll(); fire() end)
        end

        function box.Update(items)
            currentItems = items
            for _, c in ipairs(ListFrame:GetChildren()) do
                if c:IsA("TextButton") then c:Destroy() end
            end
            for order, item in ipairs(items) do
                local b = New("TextButton", {
                    Size = UDim2.new(1, 0, 0, 36), Text = item, TextXAlignment = Enum.TextXAlignment.Left,
                    Font = Enum.Font.GothamBold, TextSize = 12, BorderSizePixel = 0, AutoButtonColor = false, LayoutOrder = order,
                }, ListFrame)
                corner(b, 8)
                pad(b, 12)
                b:SetAttribute("ItemKey", item)
                paint(b, item)
                bindTap(b, ListFrame, function()
                    selected[item] = (not selected[item]) or nil
                    paint(b, item)
                    fire()
                end)
            end
        end
        return box
    end

    -- Pet picker 4 kategori (dipakai tab Time Jumper & Diamond Cookie)
    -- cfg: sets (4 tabel id->true, diubah in-place), filters, isBusy(), onChange(cat, cache)
    local function CreatePetPicker(parent, cfg)
        local LABELS = { leveling = "Leveling", speedup = "Boost", target = "Target", collect = "Collect" }
        local ORDER = { "leveling", "speedup", "target", "collect" }
        local cache = { leveling = {}, speedup = {}, target = {}, collect = {} }
        local active, scanning = "leveling", false

        local box = CreateCollapsible(parent, "🐾 Pet Selection", 300)
        local body = box.Body

        local list = CreateListFrame(body, UDim2.new(1, -8, 0, 224), UDim2.new(0, 4, 0, 70), 2)

        local function paintRow(b, pet, on)
            b.BackgroundColor3 = on and C.Accent or C.Element
            b.BackgroundTransparency = on and 0.45 or 0.3
            b.Text = (on and "  ✔ " or "  ") .. pet.label
        end

        local function render()
            for _, c in ipairs(list:GetChildren()) do
                if c:IsA("TextButton") then c:Destroy() end
            end
            local cat = active
            local set = cfg.sets[cat]
            for i, pet in ipairs(cache[cat]) do
                local b = New("TextButton", {
                    Size = UDim2.new(1, -6, 0, 34), TextColor3 = C.Text, TextXAlignment = Enum.TextXAlignment.Left,
                    Font = Enum.Font.GothamBold, TextSize = 11, TextTruncate = Enum.TextTruncate.AtEnd,
                    BorderSizePixel = 0, AutoButtonColor = false, LayoutOrder = i,
                }, list)
                corner(b, 8)
                paintRow(b, pet, set[pet.id])
                bindTap(b, list, function()
                    if cfg.isBusy() then Notify("Pet Selection", "STOP dulu sebelum ubah pilihan!", C.Warn); return end
                    set[pet.id] = (not set[pet.id]) or nil
                    paintRow(b, pet, set[pet.id])
                    cfg.onChange(cat, cache)
                end)
            end
        end

        local function prune(set, petList)
            local valid = {}
            for _, p in ipairs(petList) do valid[p.id] = true end
            for id in pairs(set) do if not valid[id] then set[id] = nil end end
        end

        local function scan()
            if scanning then return end
            if cfg.isBusy() then Notify("Scan", "STOP dulu sebelum scan!", C.Warn); return end
            scanning = true
            cache.target = scanPets({ skipLocked = true })
            for _, cat in ipairs({ "leveling", "speedup", "collect" }) do
                cache[cat] = scanPets({ filter = cfg.filters[cat], minAge = CFG.HelperMinAge })
            end
            for cat, set in pairs(cfg.sets) do prune(set, cache[cat]) end
            render()
            cfg.onChange("target", cache)
            task.wait(0.5)
            scanning = false
        end

        local actionRow = New("Frame", { Size = UDim2.new(1, -12, 0, 28), Position = UDim2.new(0, 6, 0, 6), BackgroundTransparency = 1 }, body)
        local scanBtn = smallBtn("🔄 Scan", GREEN, UDim2.new(0.32, -4, 1, 0), nil, actionRow)
        local selAllBtn = smallBtn("✅ Select All Target", Color3.fromRGB(50, 100, 200), UDim2.new(0.34, -4, 1, 0), UDim2.new(0.33, 2, 0, 0), actionRow)
        local clearBtn = smallBtn("🧹 Clear", RED, UDim2.new(0.32, -4, 1, 0), UDim2.new(0.68, 4, 0, 0), actionRow)

        scanBtn.MouseButton1Click:Connect(function() task.spawn(scan) end)
        selAllBtn.MouseButton1Click:Connect(function()
            if cfg.isBusy() or active ~= "target" then return end
            for _, p in ipairs(cache.target) do cfg.sets.target[p.id] = true end
            render(); cfg.onChange("target", cache)
        end)
        clearBtn.MouseButton1Click:Connect(function()
            if cfg.isBusy() then return end
            for _, set in pairs(cfg.sets) do
                for k in pairs(set) do set[k] = nil end
            end
            render(); cfg.onChange("target", cache)
        end)

        local tabRow = New("Frame", { Size = UDim2.new(1, -12, 0, 24), Position = UDim2.new(0, 6, 0, 40), BackgroundTransparency = 1 }, body)
        New("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder }, tabRow)
        local catBtns = {}
        for i, key in ipairs(ORDER) do
            local tb = smallBtn(LABELS[key], key == active and C.Accent or C.Element, UDim2.new(0.24, -2, 1, 0), nil, tabRow)
            tb.BackgroundTransparency = key == active and 0.1 or 0.3
            tb.LayoutOrder = i
            catBtns[key] = tb
            tb.MouseButton1Click:Connect(function()
                for k, btn in pairs(catBtns) do
                    btn.BackgroundColor3 = k == key and C.Accent or C.Element
                    btn.BackgroundTransparency = k == key and 0.1 or 0.3
                end
                active = key
                render()
            end)
        end

        task.delay(2, scan)
        return { Scan = scan, Box = box }
    end

    ----------------------------------------------------------------
    -- SIDEBAR
    ----------------------------------------------------------------
    local T_AUTO, T_DC, T_SHOP, T_CRAFT, T_EVENT, T_COLLECT, T_SCOOP, T_SETTING =
        "Auto Mutation Time Jumper", "Auto Mutasi Diamond Cookie", "Shop", "Craft & Food",
        "Event", "Auto Collect Fish", "Food Scoop", "Setting"

    local tabAuto    = CreateTab(T_AUTO,    "🧬", 1)
    local tabDC      = CreateTab(T_DC,      "🍪", 2)
    local tabShop    = CreateTab(T_SHOP,    "🛒", 3)
    local tabCraft   = CreateTab(T_CRAFT,   "⚒️", 4)
    local tabEvent   = CreateTab(T_EVENT,   "🎉", 5)
    local tabCollect = CreateTab(T_COLLECT, "🐟", 6)
    local tabScoop   = CreateTab(T_SCOOP,   "🍱", 7)
    local tabSetting = CreateTab(T_SETTING, "⚙️", 8)

    -- input angka "Max Place Target" (dipakai 2 tab)
    local function CreateMaxPlaceInput(tab, get, set)
        local box
        box = CreateInput(tab, "Max Place Target", get(), function(text)
            local n = tonumber(text)
            if n and n >= 0 then set(math.floor(n)) end
            box.Text = tostring(get())
        end)
        return box
    end

    ----------------------------------------------------------------
    -- TAB: AUTO MUTATION (TIME JUMPER)
    ----------------------------------------------------------------
    local startToggle
    do
        local tab = tabAuto
        CreateSection(tab, "Control")
        startToggle = CreateToggle(tab, "Start Auto Mutation Time Jumper", false, function(state)
            if not state then B.isRunning = false; return end
            if DC.St.Running then
                Notify("Auto Mutation", "Matikan Diamond Cookie dulu!", C.Danger)
                startToggle.Set(false); return
            end
            if next(B.targetPets) == nil or not hasSelected() then
                Notify("Auto Mutation", "Select Target!", C.Danger)
                startToggle.Set(false); return
            end
            B.isRunning = true
            startBoost()
        end)

        CreateDropdown(tab, "Mutation Target", function(sel)
            B.selectedMutations = {}
            for _, m in ipairs(sel) do B.selectedMutations[m] = true end
            end).Update(DC.getMutationList())

        CreateMaxPlaceInput(tab, function() return B.maxPlacePerWave end, function(n) B.maxPlacePerWave = n end)

        CreatePetPicker(tab, {
            sets = { leveling = B.levelingPets, speedup = B.speedupPets, target = B.targetPets, collect = B.collectPets },
            filters = SPECIES_FILTER,
            isBusy = function() return B.isRunning end,
            onChange = function() end,
        })

        CreateSection(tab, "option")
        CreateToggle(tab, "Auto PetToy", false, function(s) B.useAutoPetToy = s end)
        CreateToggle(tab, "Auto Diamond Cookie", false, function(s) B.useAutoCookie = s end)
        CreateToggle(tab, "Protect Beneficial Mutations (reject lower-level targets)", false, function(s) PROTECT.tj = s end)
    end

    ----------------------------------------------------------------
    -- TAB: AUTO MUTASI DIAMOND COOKIE
    ----------------------------------------------------------------
    do
        local tab, St = tabDC, DC.St
        CreateSection(tab, "Control")

        local dcToggle
        dcToggle = CreateToggle(tab, "Start Auto Mutation Diamond Cookie", false, function(state)
            if not state then DC.stop(); return end
            if B.isRunning then
                Notify("Diamond Cookie", "Matikan tab Auto Mutation dulu!", C.Danger)
                dcToggle.Set(false); return
            end
            if next(St.Targets) == nil or #St.PetQueueOrder == 0 then
                Notify("Diamond Cookie", "Pilih Pet Target dulu!", C.Danger)
                dcToggle.Set(false); return
            end
            if not DC.hasTargetMutations() then
                Notify("Diamond Cookie", "Pilih Target Mutation dulu!", C.Danger)
                dcToggle.Set(false); return
            end
            DC.start()
        end)
        DC.setOnStopped(function() dcToggle.Set(false) end)

        CreateDropdown(tab, "Mutation Target", function(sel)
            St.TargetMutations = {}
            for _, m in ipairs(sel) do St.TargetMutations[normalizeMutation(m)] = true end
        end).Update(DC.getMutationList())

        CreateMaxPlaceInput(tab, function() return St.MaxPlace end, function(n) St.MaxPlace = n end)

        local ckBox

        CreatePetPicker(tab, {
            sets = { leveling = St.Leveling, speedup = St.Speedup, target = St.Targets, collect = St.Collect },
            filters = DC_SPECIES_FILTER,
            isBusy = function() return St.Running end,
            onChange = function(cat, cache) if cat == "target" then DC.updateTargets(cache.target) end end,
        })

        CreateSection(tab, "option")
        CreateToggle(tab, "Auto PetToy", St.AutoPetToy, function(s) St.AutoPetToy = s end)
        CreateToggle(tab, "Protect Beneficial Mutations (reject lower-level targets)", false, function(s) PROTECT.dc = s end)

        table.insert(CloseHooks, DC.stop)
    end

    ----------------------------------------------------------------
    -- TAB: SHOP
    ----------------------------------------------------------------
    do
        local tab = tabShop
        CreateSection(tab, "Auto Buy")
        CreateToggle(tab, "Auto Buy All Stock Gear", false, function(s) S.gOn = s; S.nextGear = 0 end)
        CreateToggle(tab, "Auto Buy All stock Bait", false, function(s) S.bOn = s; S.nextBait = 0 end)
        CreateToggle(tab, "Auto Buy All Stock Egg", false, function(s) S.eOn = s; S.nextEgg = 0 end)
        CreateToggle(tab, "Auto Buy All Stock Golden Merchant", false, function(s) S.gdOn = s; S.nextGolden = 0 end)
    end

    ----------------------------------------------------------------
    -- TAB: CRAFT & FOOD
    ----------------------------------------------------------------
    do
        local tab = tabCraft

        -- ---- craft & food lama ----
        CreateSection(tab, "Crafting & Food")
        CreateToggle(tab, "Auto Craft (TimeJumper Only)", false, function(s)
            CFG.CraftOn = s
            S.nextCraftTry = 0
        end)
        CreateToggle(tab, "Auto Place FoodTray (Supreme/Advanced/Basic)", false, function(s)
            CFG.FoodOn = s
            S.nextFood = 0
        end)

        -- ---- zeus auto craft ----
        CreateSection(tab, "Zeus Machine Auto Craft")

        CreateDropdown(tab, "Select Gear Auto Craft", function(sel)
            local name = sel[#sel]
            for _, g in ipairs(Zeus.GEARS) do
                if g.name == name then Zeus.selectedGear = g; break end
            end
        end).Update((function()
            local names = {}
            for _, g in ipairs(Zeus.GEARS) do names[#names + 1] = g.name end
            return names
        end)())

        local multRow = New("Frame", { Size = UDim2.new(1, 0, 0, 34), BackgroundTransparency = 1, LayoutOrder = nextOrder(tab) }, tab)
        New("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }, multRow)
        local multBtns = {}
        local function paintMult()
            for m, b in pairs(multBtns) do
                b.BackgroundColor3 = (m == Zeus.multiplier) and Color3.fromRGB(60, 180, 100) or C.Element
                b.BackgroundTransparency = (m == Zeus.multiplier) and 0.1 or 0.3
            end
        end
        for i, m in ipairs({ 1, 5, 10 }) do
            local b = New("TextButton", {
                Size = UDim2.new(0.33, -4, 1, 0), BackgroundColor3 = C.Element, BackgroundTransparency = 0.3,
                Text = m .. "x", TextColor3 = WHITE, Font = Enum.Font.GothamBold, TextSize = 12, BorderSizePixel = 0, LayoutOrder = i,
            }, multRow)
            corner(b, 7)
            multBtns[m] = b
            b.MouseButton1Click:Connect(function()
                Zeus.multiplier = m
                paintMult()
            end)
        end
        paintMult()

        local zCancel, zWait
        local function zeusToggle(label, mode, getSelf)
            return CreateToggle(tab, label, false, function(state)
                if state then
                    if Zeus.running then
                        Notify("Auto Craft", "Matikan mode lain dulu!", C.Danger)
                        getSelf().Set(false); return
                    end
                    if not Zeus.start(mode) then getSelf().Set(false) end
                elseif Zeus.mode == mode then
                    Zeus.stop()
                end
            end)
        end
        zCancel = zeusToggle("Auto Craft (Use Molten Minotour)", "cancel", function() return zCancel end)
        zWait   = zeusToggle("Auto Craft (Use Cosmic Fox)", "wait", function() return zWait end)
        Zeus.onFail = function() zWait.Set(false) end
        table.insert(CloseHooks, Zeus.stop)

        -- ---- auto pettoy ----
        local TS_ = PetToy.State
        local allPets, rows, filterText = {}, {}, ""
        local refresh

        CreateSection(tab, "Auto PetToy")
        local toyStatus = CreateStatus(tab, "Loading...")
        toyStatus.TextColor3 = C.Sub

        local toyToggle = CreateToggle(tab, "Auto Re-Apply PetToy", false, function(s)
            TS_.autoOn = s
            TS_.resetCycle()
            if s then TS_.lastError = nil end
        end)

        local box = CreateCollapsible(tab, "Pet Selection", 340)
        local search = New("TextBox", {
            Size = UDim2.new(1, -12, 0, 30), Position = UDim2.new(0, 6, 0, 40), BackgroundColor3 = C.Element,
            BackgroundTransparency = 0.3, PlaceholderText = "🔍 Cari nama pet...", PlaceholderColor3 = C.Sub, Text = "",
            TextColor3 = C.Text, TextSize = 12, Font = Enum.Font.GothamBold, BorderSizePixel = 0, ClearTextOnFocus = false,
            TextXAlignment = Enum.TextXAlignment.Left,
        }, box.Body)
        corner(search, 7)
        pad(search, 10)
        local list = CreateListFrame(box.Body, UDim2.new(1, -8, 0, 258), UDim2.new(0, 4, 0, 76), 3)

        local function updateStatus()
            toyStatus.Text = ("Selected: %d | PetToy: %d | Given: %d%s"):format(
                countKeys(TS_.selected), PetToy.amount(), TS_.totalGiven or 0,
                TS_.lastError and (" | ⚠ " .. TS_.lastError) or "")
            toyStatus.TextColor3 = TS_.lastError and C.Warn or C.Sub
        end

        local function petText(p)
            local cd = p.cdLeft > 0 and string.format("CD %02d:%02d", math.floor(p.cdLeft / 60), p.cdLeft % 60) or "FREE"
            return string.format("%s | age %.1f | %s%s", p.displayName, p.age or 0, cd, p.inPond and " | POND" or "")
        end

        local function paintRow(btn, p)
            local on = TS_.selected[p.id]
            btn.BackgroundColor3 = on and C.Accent or C.Element
            btn.BackgroundTransparency = on and 0.45 or 0.3
            btn.Text = (on and "  ✔ " or "  ") .. petText(p)
            btn.TextColor3 = p.cdLeft > 0 and C.Warn or C.Text
        end

        local function visiblePets()
            local out, f = {}, filterText:lower()
            for _, p in ipairs(allPets) do
                if p.inPond and (f == "" or p.displayName:lower():find(f, 1, true)) then out[#out + 1] = p end
            end
            return out
        end

        refresh = function()
            local keepPos = list.CanvasPosition
            for _, r in ipairs(rows) do r:Destroy() end
            rows = {}
            for i, p in ipairs(visiblePets()) do
                local btn = New("TextButton", {
                    Size = UDim2.new(1, 0, 0, 30), TextXAlignment = Enum.TextXAlignment.Left, Font = Enum.Font.GothamBold,
                    TextSize = 11, TextTruncate = Enum.TextTruncate.AtEnd, BorderSizePixel = 0, AutoButtonColor = false, LayoutOrder = i,
                }, list)
                corner(btn, 7)
                paintRow(btn, p)
                bindTap(btn, list, function()
                    TS_.selected[p.id] = (not TS_.selected[p.id]) or nil
                    paintRow(btn, p)
                    updateStatus()
                end)
                rows[#rows + 1] = btn
            end
            list.CanvasPosition = keepPos
            updateStatus()
        end

        local function rescan()
            allPets = PetToy.scan()
            if box.IsOpen then refresh() else updateStatus() end
        end

        search:GetPropertyChangedSignal("Text"):Connect(function()
            filterText = search.Text
            refresh()
        end)

        CreateButtonRow(box.Body, {
            { text = "🔄 Refresh", color = BLUE, callback = rescan },
            { text = "✅ Select Shown", color = GREEN, callback = function()
                for _, p in ipairs(visiblePets()) do TS_.selected[p.id] = true end
                refresh()
            end },
            { text = "🧹 Clear", color = RED, callback = function()
                TS_.selected = {}
                TS_.resetCycle()
                refresh()
            end },
        }, UDim2.new(0, 6, 0, 6))

        task.spawn(function()
            local wasOpen = false
            while ScreenGui.Parent do
                task.wait(0.3)
                if box.IsOpen and not wasOpen then rescan() end
                wasOpen = box.IsOpen
            end
        end)

        task.spawn(function()
            while ScreenGui.Parent do
                task.wait(3)
                allPets = PetToy.scan()
                local tr = getTracker(list)
                if box.IsOpen and not search:IsFocused() and (os.clock() - tr.lastMove) > 1.5 then refresh() else updateStatus() end
                if toyToggle.Get() ~= TS_.autoOn then toyToggle.Set(TS_.autoOn) end
            end
        end)

        task.spawn(function() allPets = PetToy.scan(); updateStatus() end)
        table.insert(CloseHooks, function() TS_.autoOn = false end)
    end

    ----------------------------------------------------------------
    -- TAB: EVENT
    ----------------------------------------------------------------
    do
        CreateSection(tabEvent, "Christmas Event")
        CreateToggle(tabEvent, "Auto Christmas (All-in-One)", false, function(state)
            if state then startXmas() else stopXmas() end
        end)
    end

    ----------------------------------------------------------------
    -- TAB: AUTO COLLECT FISH
    ----------------------------------------------------------------
    do
        local tab = tabCollect
        local collectRemote = Container:FindFirstChild("bait.collectFish")
        local sellRemote = Container:FindFirstChild("sellFish.sellAllFish")

        local FC = { MaxWeightTon = 1000000, CheckInterval = 0, AutoOn = false, AutoSellOn = false, AutoSellInterval = 1 }
        local collectedCache, CACHE_EXPIRY = {}, 10

        local function formatTonText(ton)
            if not ton then return "0" end
            if ton >= 1e12 then return string.format("%.2fT", ton / 1e12) end
            if ton >= 1e9 then return string.format("%.2fM", ton / 1e9) end
            if ton >= 1e6 then return string.format("%.2fjt", ton / 1e6) end
            if ton >= 1e3 then return string.format("%.2frb", ton / 1e3) end
            return string.format("%d", ton)
        end

        local function parseWeightInput(str)
            if not str or str == "" then return nil end
            local num = tonumber((str:gsub("[%.,%s]", "")))
            return (num and num >= 0) and math.floor(num) or nil
        end

        local function getFishWeight(fish)
            if not (fishUtils and fishUtils.calculateFishWeight and type(fish) == "table") then return 0 end
            local ok, w = pcall(fishUtils.calculateFishWeight, fish)
            return (ok and type(w) == "number") and w or 0
        end

        local function recentlyCollected(fishId)
            local t = collectedCache[fishId]
            if not t then return false end
            if os.clock() - t > CACHE_EXPIRY then collectedCache[fishId] = nil; return false end
            return true
        end

        local function autoCollectBait()
            if not collectRemote then return 0 end
            local pd = getData()
            local pond = pd and pd.ponds and pd.currentPond and pd.ponds[pd.currentPond]
            if not (pond and pond.baits) then return 0 end

            local maxKg = FC.MaxWeightTon * 1000
            local queue = {}
            for baitId, bait in pairs(pond.baits) do
                if type(bait) == "table" and bait.fishes then
                    for fishId, fish in pairs(bait.fishes) do
                        if type(fish) == "table" and not recentlyCollected(fishId) and getFishWeight(fish) < maxKg then
                            queue[#queue + 1] = { baitId = baitId, fishId = fishId }
                        end
                    end
                end
            end

            local collected = 0
            for _, q in ipairs(queue) do
                if not FC.AutoOn then break end
                pcall(function() collectRemote:FireServer(q.baitId, q.fishId) end)
                collectedCache[q.fishId] = os.clock()
                collected += 1
                task.wait(0.01)
            end
            return collected
        end

        local function sellAll()
            if not sellRemote then return false end
            return pcall(function() sellRemote:FireServer() end)
        end

        CreateSection(tab, "Smart Collect")

        local status, weightBox
        weightBox = CreateInput(tab, "⭐ Max Weight >= (TON)", FC.MaxWeightTon, function(text)
            local parsed = parseWeightInput(text)
            if parsed then
                FC.MaxWeightTon = parsed
                status.Text = "Status: Collect < " .. formatTonText(parsed) .. " ton"
            end
            weightBox.Text = tostring(FC.MaxWeightTon)
        end)

        status = CreateStatus(tab, "Status: Idle")

        local sellIntBox
        sellIntBox = CreateInput(tab, "⏱️ Interval Auto Sell (s)", FC.AutoSellInterval, function(text)
            local n = tonumber(text)
            if n and n >= 0.3 then FC.AutoSellInterval = n end
            sellIntBox.Text = tostring(FC.AutoSellInterval)
        end)

        CreateToggle(tab, "🐟 Auto Collect", false, function(s) FC.AutoOn = s end)
        CreateToggle(tab, "💸 Auto Sell", false, function(s) FC.AutoSellOn = s end)
        CreateButton(tab, "💵 SELL NOW", function()
            task.spawn(function()
                status.Text = "Status: Selling..."
                status.Text = sellAll() and "Status: Sold all ✅" or "Status: Sell failed ❌"
            end)
        end, Color3.fromRGB(230, 140, 20))

        task.spawn(function()
            while ScreenGui.Parent do
                if FC.AutoOn then
                    pcall(function()
                        local n = autoCollectBait()
                        if n > 0 then status.Text = string.format("Status: Collected %d", n) end
                    end)
                end
                task.wait(FC.CheckInterval)
            end
        end)

        task.spawn(function()
            while ScreenGui.Parent do
                if FC.AutoSellOn then
                    pcall(function()
                        sellAll()
                        status.Text = "Status: Auto sold ✅"
                    end)
                end
                task.wait(FC.AutoSellInterval)
            end
        end)

        task.spawn(function()
            while ScreenGui.Parent do
                task.wait(30)
                table.clear(collectedCache)
            end
        end)

        -- ---- auto feeder ----
        local feederCounts, feederInterval, feederThread, feederRunning = {}, 300, nil, false

        CreateSection(tab, "Auto Feeder")
        CreateInput(tab, "Interval Feeder (s)", feederInterval, function(text)
            local n = tonumber(text)
            if n then feederInterval = n end
        end)

        local feederBox = CreateCollapsible(tab, "⚙️ Setting Feeder", 232)
        local feederList = CreateListFrame(feederBox.Body, UDim2.new(1, -8, 0, 220), UDim2.new(0, 4, 0, 6), 4)
        for i, fName in ipairs(FEEDERS) do
            feederCounts[fName] = 0
            local row = New("Frame", {
                Size = UDim2.new(1, 0, 0, 32), BackgroundColor3 = C.Element,
                BackgroundTransparency = (i % 2 == 0) and 0.3 or 0.5, BorderSizePixel = 0, LayoutOrder = i,
            }, feederList)
            corner(row, 7)
            New("TextLabel", {
                Size = UDim2.new(1, -70, 1, 0), Position = UDim2.new(0, 10, 0, 0), BackgroundTransparency = 1, Text = fName,
                TextColor3 = C.Text, Font = Enum.Font.GothamBold, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Left,
                TextTruncate = Enum.TextTruncate.AtEnd,
            }, row)
            local cnt = New("TextBox", {
                Size = UDim2.new(0, 50, 0, 22), Position = UDim2.new(1, -58, 0.5, -11), BackgroundColor3 = C.Bg,
                BackgroundTransparency = 0.2, BorderSizePixel = 0, Text = "0", TextColor3 = C.Accent2, Font = Enum.Font.Code,
                TextSize = 12, ClearTextOnFocus = false,
            }, row)
            corner(cnt, 5)
            cnt.FocusLost:Connect(function()
                local n = math.max(0, math.floor(tonumber(cnt.Text) or 0))
                feederCounts[fName] = n
                cnt.Text = tostring(n)
            end)
        end

        local function feederLoop()
            while feederRunning do
                local total = 0
                for _, fName in ipairs(FEEDERS) do total += feederCounts[fName] or 0 end

                if total > 0 then
                    pcall(function() R.switchLoadout:InvokeServer(1) end)
                    task.wait(0.5)
                    for _, fName in ipairs(FEEDERS) do
                        for _ = 1, feederCounts[fName] or 0 do
                            if not feederRunning then break end
                            pcall(function() R.placeBuilding:InvokeServer("booster", fName, Vector3.new(24.86, -0.01, -23)) end)
                            task.wait(0.05)
                        end
                    end
                    pcall(function() R.switchLoadout:InvokeServer(0) end)
                end

                local waited = 0
                while waited < feederInterval and feederRunning do
                    task.wait(1)
                    waited += 1
                end
            end
        end

        local function stopFeeder()
            feederRunning = false
            if feederThread then pcall(task.cancel, feederThread); feederThread = nil end
        end

        CreateToggle(tab, "Auto Place Feeders", false, function(state)
            if state then
                feederRunning = true
                feederThread = task.spawn(feederLoop)
            else
                stopFeeder()
            end
        end)

        table.insert(CloseHooks, function()
            FC.AutoOn, FC.AutoSellOn = false, false
            stopFeeder()
        end)
    end

    ----------------------------------------------------------------
    -- TAB: FOOD SCOOP (bait scanner)
    ----------------------------------------------------------------
    do
        local tab = tabScoop
        local gearUseFishFeeder = Container:FindFirstChild("gear.useFishFeeder")
        local DEFAULT_DELAY, DEFAULT_CAPACITY = 0.1, 10
        local NET_SIZE_BASE = {
            ["10x10"] = 5, ["15x15"] = 6, ["20x20"] = 7, ["25x25"] = 8,
            ["30x30"] = 9, ["35x35"] = 10, ["40x40"] = 10, ["45x45"] = 11,
        }

        local scanned, queue, active, threads, rowCache = {}, {}, {}, {}, {}
        local skipped = 0
        local autoScan, query, delay = true, "", DEFAULT_DELAY
        local scanThread
        local isScoopRunning = false
        local selectedScoop = "GoldenFoodScoop"

        local SC = {
            alt = C.Element, accent = C.Accent2, text = C.Text, dim = C.Sub, ok = C.Success,
            sel = Color3.fromRGB(180, 130, 240), full = Color3.fromRGB(255, 180, 80),
        }

        local function baitName(b)
            if type(b) ~= "table" then return "?" end
            if type(b.bait) == "table" and type(b.bait.baitType) == "string" then return b.bait.baitType end
            for _, k in ipairs({ "baitType", "type", "baitId", "id", "name" }) do
                if type(b[k]) == "string" then return b[k] end
            end
            return "?"
        end

        local function getCurrentAmount(b)
            if type(b) ~= "table" then return 0 end
            if type(b.fishes) == "table" then return countKeys(b.fishes) end
            if type(b.bait) == "table" and type(b.bait.amount) == "number" then return b.bait.amount end
            return 0
        end

        local function pondOf(plr)
            local ok, d = pcall(playerDataMod.getPlayerDataById, tostring(plr.UserId))
            if ok and d and d.ponds then return d.ponds[d.currentPond], d end
        end

        -- kapasitas dasar dari fungsi resmi game
        local function getBaseCapacity(b)
            if type(b) ~= "table" then return DEFAULT_CAPACITY end
            local bt = type(b.bait) == "table" and b.bait.baitType or nil
            local cfg = bt and BAITS_CONFIG and BAITS_CONFIG[bt]
            if not (cfg and cfg.netSize) then return DEFAULT_CAPACITY end
            if BAIT_MOD and BAIT_MOD.getNetCapacity then
                local ok, cap = pcall(BAIT_MOD.getNetCapacity, cfg.netSize)
                if ok and type(cap) == "number" and cap > 0 then return cap end
            end
            return NET_SIZE_BASE[cfg.netSize] or DEFAULT_CAPACITY
        end

        -- bonus dari Rebirth Shop (bait upgrade) milik pemain
        local function rebirthBonus(plr)
            local ok, d = pcall(playerDataMod.getPlayerDataById, tostring(plr.UserId))
            local rs = ok and d and d.rebirthShopPurchases
            local lvl = rs and rs.rebirth_baitupgrade
            return type(lvl) == "number" and lvl or 0
        end

        -- bonus per pemilik: utamakan data rebirth, fallback dari jumlah ikan yang melebihi dasar
        local bonusByUser = {}
        local function inferBonus(plr)
            local learned = math.max(bonusByUser[plr.UserId] or 0, rebirthBonus(plr))
            local pond = pondOf(plr)
            if pond and pond.baits then
                for _, b in pairs(pond.baits) do
                    local bt = type(b.bait) == "table" and b.bait.baitType
                    local cfg = bt and BAITS_CONFIG and BAITS_CONFIG[bt]
                    if cfg and cfg.netSize then
                        local diff = getCurrentAmount(b) - getBaseCapacity(b)
                        if diff > learned then learned = diff end
                    end
                end
            end
            bonusByUser[plr.UserId] = learned
            return learned
        end

        local function isBaitFull(b, bonus)
            return getCurrentAmount(b) >= getBaseCapacity(b) + (bonus or 0)
        end

        local function scan()
            local out = {}
            for _, p in ipairs(Players:GetPlayers()) do
                local pond, d = pondOf(p)
                if pond and pond.baits then
                    local bonus = inferBonus(p)
                    local baits = {}
                    for uid, b in pairs(pond.baits) do
                        local cur = getCurrentAmount(b)
                        local max = getBaseCapacity(b) + bonus
                        baits[#baits + 1] = {
                            uid = tostring(uid), type = baitName(b), amount = cur, maxAmount = max,
                            isFull = cur >= max, owner = p.Name, pond = tostring(d.currentPond),
                        }
                    end
                    out[p.Name] = { pond = tostring(d.currentPond), baits = baits }
                end
            end
            return out
        end

        local function isBaitFullLive(uid)
            for _, p in ipairs(Players:GetPlayers()) do
                local pond = pondOf(p)
                if pond and pond.baits and pond.baits[uid] then
                    return isBaitFull(pond.baits[uid], bonusByUser[p.UserId])
                end
            end
            return false
        end

        local status, list, listBox
        local startUID, stopUID, stopAll, render, updateRowState

        CreateSection(tab, "Bait Scoop")

        local scoopToggle
        scoopToggle = CreateToggle(tab, "Start Bait Scoop", false, function(state)
            if not state then
                isScoopRunning = false
                stopAll()
                status.Text = "Auto Scoop: STOPPED"
                return
            end
            if countKeys(queue) == 0 then
                status.Text = "⚠️ Queue kosong! Pilih bait dulu di list."
                scoopToggle.Set(false)
                return
            end
            isScoopRunning = true
            for uid in pairs(queue) do startUID(uid) end
            status.Text = "Auto Scoop: STARTED"
        end)

        CreateDropdown(tab, "Scoop Type", function(sel)
            if #sel > 0 then selectedScoop = sel[#sel] end
        end).Update({ "GoldenFoodScoop", "FoodScoop" })

        local boxDelay
        boxDelay = CreateInput(tab, "Delay (s)", "0.1", function(text)
            local n = tonumber(text)
            if n and n >= 0 then delay = n else boxDelay.Text = tostring(delay) end
        end)

        local function startScanLoop()
            if scanThread then return end
            scanThread = task.spawn(function()
                while autoScan do
                    scanned = scan()
                    render()
                    task.wait(1)
                end
                scanThread = nil
            end)
        end
        local function stopScanLoop()
            if scanThread then pcall(task.cancel, scanThread); scanThread = nil end
        end

        CreateToggle(tab, "⚡ Auto Scan", false, function(state)
            autoScan = state
            if state then startScanLoop() else stopScanLoop() end
        end)

        status = CreateStatus(tab, "Status: Ready.")
        status.TextColor3 = C.Sub

        listBox = CreateCollapsible(tab, "📋 List Bait", 350)
        CreateButtonRow(listBox.Body, {
            { text = "🔄 Scan Manual", color = BLUE, callback = function()
                scanned = scan(); render()
                status.Text = "Scan manual done."
            end },
            { text = "🧹 Clear Queue", color = Color3.fromRGB(180, 60, 70), callback = function()
                stopAll()
                table.clear(queue)
                render()
                status.Text = "Queue dibersihkan."
            end },
        }, UDim2.new(0, 6, 0, 6))

        local search = New("TextBox", {
            Size = UDim2.new(1, -12, 0, 30), Position = UDim2.new(0, 6, 0, 40), BackgroundColor3 = C.Element,
            BackgroundTransparency = 0.3, PlaceholderText = "🔎 Search for Verse / Player...", PlaceholderColor3 = C.Sub,
            Text = "", TextColor3 = C.Text, TextSize = 12, Font = Enum.Font.GothamBold, BorderSizePixel = 0,
            ClearTextOnFocus = false, TextXAlignment = Enum.TextXAlignment.Left,
        }, listBox.Body)
        corner(search, 7)
        pad(search, 10)
        search:GetPropertyChangedSignal("Text"):Connect(function()
            query = search.Text
            render()
        end)

        list = CreateListFrame(listBox.Body, UDim2.new(1, -16, 0, 262), UDim2.new(0, 8, 0, 76), 2)

        stopUID = function(uid)
            active[uid] = nil
            if threads[uid] then pcall(task.cancel, threads[uid]); threads[uid] = nil end
        end

        startUID = function(uid)
            if active[uid] or not queue[uid] then return end
            active[uid] = true
            threads[uid] = task.spawn(function()
                while active[uid] and queue[uid] and isScoopRunning and listBox.Frame.Parent do
                    if isBaitFullLive(uid) then
                        skipped += 1
                        status.Text = "⏭ SKIP (FULL): " .. queue[uid].owner .. " " .. uid:sub(1, 6)
                        task.wait(0)
                    else
                        if gearUseFishFeeder and pcall(function() gearUseFishFeeder:FireServer(selectedScoop, uid, 1) end) then
                            status.Text = "✔ Mengambil: " .. queue[uid].owner .. " " .. uid:sub(1, 6)
                        end
                        task.wait(delay)
                    end
                end
                active[uid], threads[uid] = nil, nil
            end)
        end

        stopAll = function()
            for uid in pairs(active) do stopUID(uid) end
        end

        local function rowLabel(parent, x, w, text, color, font, size, align)
            return New("TextLabel", {
                Size = UDim2.new(0, w, 1, 0), Position = UDim2.new(0, x, 0, 0), BackgroundTransparency = 1, Text = text,
                TextColor3 = color, Font = font, TextSize = size, TextXAlignment = align or Enum.TextXAlignment.Left,
                TextTruncate = Enum.TextTruncate.AtEnd, ZIndex = 2,
            }, parent)
        end

        local function createRow(order, name, b)
            local row = New("Frame", {
                Size = UDim2.new(1, 0, 0, 28), BackgroundColor3 = SC.alt, BackgroundTransparency = 0.3,
                BorderSizePixel = 0, LayoutOrder = order, Active = true,
            }, list)
            corner(row, 7)
            local ind = New("Frame", { Size = UDim2.new(0, 3, 1, 0), BackgroundColor3 = SC.accent, BorderSizePixel = 0, Visible = false, ZIndex = 2 }, row)
            corner(ind, 3)

            rowLabel(row, 8, 90, name, SC.accent, Enum.Font.GothamBold, 10)
            rowLabel(row, 100, 100, b.type, SC.text, Enum.Font.GothamMedium, 10)
            rowLabel(row, 202, 80, (tostring(b.pond):gsub("pond", "P")) .. " " .. b.uid:sub(1, 5), SC.dim, Enum.Font.Code, 9)
            local n4 = New("TextLabel", {
                Size = UDim2.new(0, 50, 1, 0), Position = UDim2.new(1, -90, 0, 0), BackgroundTransparency = 1, Text = "",
                TextColor3 = SC.dim, Font = Enum.Font.Code, TextSize = 9, TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 2,
            }, row)
            local st = New("TextLabel", {
                Size = UDim2.new(0, 40, 1, 0), Position = UDim2.new(1, -40, 0, 0), BackgroundTransparency = 1, Text = "",
                Font = Enum.Font.GothamBold, TextSize = 11, TextXAlignment = Enum.TextXAlignment.Right, ZIndex = 2,
            }, row)

            local btn = New("TextButton", { Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, Text = "", ZIndex = 5, AutoButtonColor = false }, row)
            bindTap(btn, list, function()
                if queue[b.uid] then
                    stopUID(b.uid)
                    queue[b.uid] = nil
                else
                    queue[b.uid] = { uid = b.uid, owner = name }
                    if isScoopRunning then startUID(b.uid) end
                end
                updateRowState(b.uid)
            end)
            return { row = row, ind = ind, n4 = n4, st = st }
        end

        local function findBait(uid)
            for _, info in pairs(scanned) do
                for _, bait in ipairs(info.baits) do
                    if bait.uid == uid then return bait end
                end
            end
        end

        local function paintRow(cache, color, mark, size)
            cache.row.BackgroundColor3 = color:Lerp(SC.alt, 0.75)
            cache.ind.BackgroundColor3 = color
            cache.ind.Visible = true
            cache.st.Text, cache.st.TextColor3, cache.st.TextSize = mark, color, size
        end

        updateRowState = function(uid)
            local cache = rowCache[uid]
            if not cache then return end
            cache.row.BackgroundColor3, cache.row.BackgroundTransparency = SC.alt, 0.3
            cache.ind.Visible = false
            cache.st.Text, cache.st.TextSize = "", 11

            local b = findBait(uid)
            if not b then return end
            cache.n4.Text = b.amount .. "/" .. b.maxAmount
            cache.n4.TextColor3 = b.isFull and SC.full or SC.dim

            if b.isFull then paintRow(cache, SC.full, "FULL", 9) end
            if active[uid] then paintRow(cache, SC.ok, "▶", 11)
            elseif queue[uid] then paintRow(cache, SC.sel, "✓", 11) end
        end

        render = function()
            local q = string.lower(query)
            local order, total, players = 0, 0, 0
            local seen, names = {}, {}
            for n in pairs(scanned) do names[#names + 1] = n end
            table.sort(names)

            for _, name in ipairs(names) do
                local shown = 0
                for _, b in ipairs(scanned[name].baits) do
                    local match = q == "" or string.find(name:lower(), q, 1, true)
                        or string.find(b.type:lower(), q, 1, true) or string.find(b.uid:lower(), q, 1, true)
                    if match then
                        shown += 1; order += 1; total += 1
                        seen[b.uid] = true
                        if not rowCache[b.uid] then rowCache[b.uid] = createRow(order, name, b) end
                        rowCache[b.uid].row.LayoutOrder = order
                        updateRowState(b.uid)
                    end
                end
                if shown > 0 then players += 1 end
            end
            for uid, cache in pairs(rowCache) do
                if not seen[uid] then cache.row:Destroy(); rowCache[uid] = nil end
            end
            status.Text = string.format("Total: %d Bait | Player: %d | Queue: %d | Skipped: %d", total, players, countKeys(queue), skipped)
        end

        table.insert(CloseHooks, function()
            isScoopRunning, autoScan = false, false
            stopAll()
            stopScanLoop()
        end)

        scanned = scan()
        render()
    end

    ----------------------------------------------------------------
    -- TAB: SETTING (performance & webhook)
    ----------------------------------------------------------------
    do
        local tab = tabSetting
        CreateSection(tab, "Performance")
        CreateToggle(tab, "Super FPS Boost", false, function(v)
            task.spawn(function()
                if v and not FPS.boosted then FPS.boost() elseif not v and FPS.boosted then FPS.unboost() end
            end)
        end)
        CreateToggle(tab, "Hide Fish", false, function(v)
            task.spawn(function()
                if v and not FPS.fishHidden then FPS.hideFish() elseif not v and FPS.fishHidden then FPS.showFish() end
            end)
        end)

        CreateSection(tab, "Discord Webhook")
        local webhookInput = CreateTextBox(tab, "https://discord.com/api/webhooks/...", nil, WEBHOOK.url)
        webhookInput.FocusLost:Connect(function()
            WEBHOOK.url = webhookInput.Text
            if WEBHOOK.url:find("https://discord.com/api/webhooks/") then
                Notify("Webhook", "URL valid disimpan.", C.Success)
            else
                Notify("Webhook", "URL tidak valid!", C.Danger)
            end
        end)

        CreateToggle(tab, "Enable Webhook", true, function(v) WEBHOOK.enabled = v end)
        CreateToggle(tab, "Item Empty Notification (TimeJumper / Cookie)", true, function(v) WEBHOOK.notifyJumperEmpty = v end)

        CreateButton(tab, "🧪 Test Webhook", function()
            WEBHOOK.url = webhookInput.Text
            if WEBHOOK.url == "" then
                Notify("Webhook", "URL is empty. Please paste the link first..", C.Danger)
                return
            end
            sendEmbed({
                title = "🧪 Webhook Test Successful", color = 0x00FF00,
                description = "The connection from Farm A fish is working well!",
                fields = {
                    { name = "👤 Player", value = tostring(playerName()), inline = true },
                    { name = "⏱️ TimeJumper Remainder", value = tostring(getJumperCount()), inline = true },
                },
            })
            Notify("Webhook", "Test sent.", C.Accent)
        end)
    end

    ----------------------------------------------------------------
    -- MINIMIZE / CLOSE / DRAG
    ----------------------------------------------------------------
    local origSize = UDim2.new(0, FULL_W, 0, FULL_H)
    local minimized = false
    local lastPos = UDim2.new(0.5, -FULL_W / 2, 0.5, -FULL_H / 2)
    local fpsConn

    local function setMinimized(v)
        minimized = v
        Body.Visible, FpsLabel.Visible = not v, not v
        if v then lastPos = Main.Position end
        tween(Main, 0.4, {
            Size = v and UDim2.new(0, MINI_W, 0, MINI_H) or origSize,
            Position = v and UDim2.new(0, 16, 0, 16) or lastPos,
        }, Enum.EasingStyle.Quart)
    end

    makeCtrl("-", -76, C.Sub, function() setMinimized(not minimized) end)

    makeCtrl("X", -38, C.Danger, function()
        S.gOn, S.bOn, S.eOn, S.gdOn = false, false, false, false
        CFG.FoodOn, CFG.CraftOn = false, false
        B.isRunning = false
        stopAntiAfk()
        stopXmas()
        pcall(FPS.unboost)
        pcall(FPS.showFish)
        local env = (getgenv and getgenv()) or _G
        env.FarmAFishLoaded = nil
        for _, h in ipairs(CloseHooks) do pcall(h) end
        for _, c in ipairs(Conns) do pcall(function() c:Disconnect() end) end
        if fpsConn then pcall(function() fpsConn:Disconnect() end) end
        tween(Main, 0.3, { Size = UDim2.new(0, 0, 0, 0), Position = UDim2.new(0.5, 0, 0.5, 0) }, Enum.EasingStyle.Back, Enum.EasingDirection.In)
        task.delay(0.3, function() ScreenGui:Destroy() end)
    end)

    -- drag
    local dragging, dragStart, startPos
    TopBar.InputBegan:Connect(function(i)
        if isPress(i) and not minimized then
            dragging, dragStart, startPos = true, i.Position, Main.Position
        end
    end)
    track(UserInputService.InputChanged:Connect(function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
            local d = i.Position - dragStart
            Main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
        end
    end))
    track(UserInputService.InputEnded:Connect(function(i) if isPress(i) then dragging = false end end))

    -- fps counter
    local frames, accum, lastUpdate = 0, 0, os.clock()
    fpsConn = RunService.RenderStepped:Connect(function(dt)
        frames += 1
        accum += dt
        local now = os.clock()
        if now - lastUpdate < 0.5 then return end
        local fps = math.floor(frames / accum + 0.5)
        pcall(function()
            FpsLabel.Text = fps .. " FPS"
            FpsLabel.TextColor3 = fps >= 50 and Color3.fromRGB(120, 255, 120)
                or fps >= 30 and Color3.fromRGB(255, 220, 100) or Color3.fromRGB(255, 100, 100)
        end)
        frames, accum, lastUpdate = 0, 0, now
    end)

    -- scheduler 1 detik
    task.spawn(function()
        while ScreenGui.Parent do
            task.wait(1)
            local ok, err = pcall(tickScheduler)
            if not ok then warn("[Scheduler]", err) end
            if startToggle.Get() and not B.isRunning then startToggle.Set(false) end
        end
    end)

    -- intro
    tween(Main, 0.5, {
        Size = origSize, Position = UDim2.new(0.5, -FULL_W / 2, 0.5, -FULL_H / 2),
    }, Enum.EasingStyle.Back)
    SelectTab(T_AUTO)
    task.delay(0.6, function() Notify("Welcome!", "Farm A Fish loaded ✨", C.Success) end)
end

BuildGUI()
