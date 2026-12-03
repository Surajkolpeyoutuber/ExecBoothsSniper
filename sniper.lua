--============================================================================--
--  PS99 Headless Booths Sniper v1.2 (Instant Boot | Live Broadcast Hook)
--============================================================================--

if _G.__PS99_BOOTH_SNIPER_RUNNING then
    warn("[BoothSniper] Already running in this session.")
    return
end
_G.__PS99_BOOTH_SNIPER_RUNNING = true

--------------------------------------------------------------------------------
-- 1. SCRIPT META & RUNTIME CONTROLS
--------------------------------------------------------------------------------
local ScriptMeta = {
    Version            = "1.2.0",
    Debug              = true,   -- F9 console logs
    DryRun             = false,  -- FALSE = LIVE BUYING ENABLED
    LoaderURL          = "https://raw.githubusercontent.com/Surajkolpeyoutuber/ExecBoothsSniper/main/sniper.lua",

    -- Fast Pacing & Safety
    ScanLoopInterval   = 0.4,
    PurchaseCooldown   = 0.15,
    FailedUIDCooldown  = 10,
    BoughtUIDCooldown  = 90,
    RAPRefreshInterval = 180,
    ServerHopDelay     = 45,
    VisitedTTL         = 1200,
    VisitedCacheFile   = "ps99_sniper_visited_servers.json",
}

--------------------------------------------------------------------------------
-- 2. SERVICES & EXECUTOR CAPABILITY DETECTION (NO getsenv)
--------------------------------------------------------------------------------
local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService       = game:GetService("HttpService")
local TeleportService   = game:GetService("TeleportService")
local VirtualUser       = game:GetService("VirtualUser")

local httpRequest = (syn and syn.request)
    or (http and http.request)
    or http_request
    or request
    or (fluxus and fluxus.request)

local queueTeleport = queue_on_teleport
    or (syn and syn.queue_on_teleport)
    or (fluxus and fluxus.queue_on_teleport)

local hasFileAPI = (typeof(readfile) == "function" and typeof(writefile) == "function")

--------------------------------------------------------------------------------
-- 3. CONFIG DEFAULTS & DEEP MERGE
--------------------------------------------------------------------------------
local DefaultSettings = {
    MinimumGems = 0,
    Items = {},
    Extras = {
        ["GargantuanPet"] = {},
        ["TitanicPet"]    = {},
        ["HugePet"]       = {},
        ["ExclusivePet"]  = {},
        ["AnyItem"]       = {},
    },
    CustomExtras = {},
    ServerHop = {
        Enabled = false,
        Type    = "Both",
    },
    Webhook = {
        Enabled    = false,
        WebhookURL = "",
    },
}

local function deepMerge(defaults, user)
    if typeof(user) ~= "table" then user = {} end
    for k, v in pairs(defaults) do
        if user[k] == nil then
            user[k] = (typeof(v) == "table") and deepMerge(v, {}) or v
        elseif typeof(v) == "table" and typeof(user[k]) == "table" then
            if #v == 0 and #user[k] == 0 then
                deepMerge(v, user[k])
            end
        end
    end
    return user
end

_G.ZapHubBoothsSniperSettings = deepMerge(DefaultSettings, _G.ZapHubBoothsSniperSettings)
local Settings = _G.ZapHubBoothsSniperSettings

--------------------------------------------------------------------------------
-- 4. UTILITIES
--------------------------------------------------------------------------------
local Utils = {}

function Utils.log(tag, ...)
    if ScriptMeta.Debug then
        print(string.format("[BoothSniper][%s]", tag), ...)
    end
end

function Utils.warn(tag, ...)
    warn(string.format("[BoothSniper][%s]", tag), ...)
end

function Utils.formatNumber(n)
    n = tonumber(n) or 0
    local absN = math.abs(n)
    if absN >= 1e12 then return string.format("%.2fT", n / 1e12)
    elseif absN >= 1e9 then return string.format("%.2fB", n / 1e9)
    elseif absN >= 1e6 then return string.format("%.2fM", n / 1e6)
    elseif absN >= 1e3 then return string.format("%.2fK", n / 1e3) end
    return tostring(math.floor(n))
end

function Utils.safeHttpRequest(reqTable)
    if not httpRequest then return false, "No HTTP function" end
    local ok, res = pcall(httpRequest, reqTable)
    if not ok then return false, res end
    return true, res
end

function Utils.serializeLua(val, indent)
    indent = indent or ""
    local t = typeof(val)
    if t == "nil" then return "nil"
    elseif t == "boolean" or t == "number" then return tostring(val)
    elseif t == "string" then return string.format("%q", val)
    elseif t == "table" then
        local parts = {}
        local nextIndent = indent .. "    "
        if #val > 0 then
            for i = 1, #val do
                table.insert(parts, nextIndent .. Utils.serializeLua(val[i], nextIndent))
            end
        else
            for k, v in pairs(val) do
                local keyStr = (typeof(k) == "string" and k:match("^[%a_][%w_]*$"))
                    and k or ("[" .. Utils.serializeLua(k, nextIndent) .. "]")
                table.insert(parts, nextIndent .. keyStr .. " = " .. Utils.serializeLua(v, nextIndent))
            end
        end
        if #parts == 0 then return "{}" end
        return "{\n" .. table.concat(parts, ",\n") .. "\n" .. indent .. "}"
    end
    return "nil"
end

function Utils.toLowerSet(list)
    local set = {}
    if typeof(list) == "table" then
        for _, v in ipairs(list) do
            if typeof(v) == "string" then
                set[string.lower(v)] = true
            end
        end
    end
    return set
end

--------------------------------------------------------------------------------
-- 5. CENTRALIZED PS99 GAME ADAPTER (INSTANT DIRECT NETWORK + LIVE STREAM)
--------------------------------------------------------------------------------
local GameAdapter = {
    PlaceIds = {
        NormalPlaza = 15502339080,
        ProPlaza    = 15588442388,
    },

    Remotes = {
        BoothPurchase  = "Booths_RequestPurchase",
        BoothUpdateEvt = "Booths_Broadcast",
        TerminalSearch = "TradingTerminal_Search",
        StarterPetPick = "SelectStarterPet",
    },

    NetworkFolder = nil,
    LibraryRef    = nil,
    Modules       = {},
    LazyTried     = {},
    LiveBooths    = {}, -- Populated from Booths_Broadcast & BoothCmds
    DiagPrinted   = false,
}

local function requireSafe(root, pathList)
    local cur = root
    for _, name in ipairs(pathList) do
        cur = cur and cur:FindFirstChild(name)
    end
    if cur and cur:IsA("ModuleScript") then
        local ok, mod = pcall(require, cur)
        if ok then return mod end
    end
    return nil
end

-- Instant non-blocking init: grabs ReplicatedStorage.Network directly
function GameAdapter.InitFast()
    GameAdapter.NetworkFolder = ReplicatedStorage:FindFirstChild("Network")
    GameAdapter.LibraryRef    = ReplicatedStorage:FindFirstChild("Library")
    return GameAdapter.NetworkFolder ~= nil
end

function GameAdapter.GetLazyModule(key, pathList)
    if GameAdapter.Modules[key] then return GameAdapter.Modules[key] end
    if GameAdapter.LazyTried[key] then return nil end
    if not GameAdapter.LibraryRef then
        GameAdapter.LibraryRef = ReplicatedStorage:FindFirstChild("Library")
    end
    if not GameAdapter.LibraryRef then return nil end
    GameAdapter.LazyTried[key] = true
    local mod = requireSafe(GameAdapter.LibraryRef, pathList)
    GameAdapter.Modules[key] = mod
    return mod
end

function GameAdapter.GetSaveModule()    return GameAdapter.GetLazyModule("Save", {"Client", "Save"}) end
function GameAdapter.GetBoothCmds()     return GameAdapter.GetLazyModule("BoothCmds", {"Client", "BoothCmds"}) end
function GameAdapter.GetRAPCmds()       return GameAdapter.GetLazyModule("RAPCmds", {"Client", "RAPCmds"}) end
function GameAdapter.GetItemsModule()   return GameAdapter.GetLazyModule("Items", {"Items"}) end
function GameAdapter.GetDirectory()     return GameAdapter.GetLazyModule("Directory", {"Directory"}) end

function GameAdapter.GetRemote(name)
    local net = GameAdapter.NetworkFolder or ReplicatedStorage:FindFirstChild("Network")
    return net and net:FindFirstChild(name) or nil
end

function GameAdapter.InvokeDirect(name, ...)
    local remote = GameAdapter.GetRemote(name)
    if remote and remote:IsA("RemoteFunction") then
        return pcall(remote.InvokeServer, remote, ...)
    end
    return false, "RemoteFunction not found: " .. tostring(name)
end

function GameAdapter.IsInNormalPlaza() return game.PlaceId == GameAdapter.PlaceIds.NormalPlaza end
function GameAdapter.IsInProPlaza()    return game.PlaceId == GameAdapter.PlaceIds.ProPlaza end
function GameAdapter.IsInAnyPlaza()    return GameAdapter.IsInNormalPlaza() or GameAdapter.IsInProPlaza() end

function GameAdapter.GetCurrentPlazaLabel()
    if GameAdapter.IsInProPlaza() then return "Pro Plaza" end
    if GameAdapter.IsInNormalPlaza() then return "Normal Plaza" end
    return "Main World"
end

function GameAdapter.GetSaveData()
    local Save = GameAdapter.GetSaveModule()
    if Save and typeof(Save.Get) == "function" then
        local ok, data = pcall(Save.Get)
        if ok and typeof(data) == "table" then
            return data
        end
    end
    return nil
end

function GameAdapter.GetDiamonds()
    local save = GameAdapter.GetSaveData()
    if not save or not save.Inventory then return 0 end
    local currency = save.Inventory.Currency
    if typeof(currency) == "table" then
        for _, item in pairs(currency) do
            if typeof(item) == "table" and item.id == "Diamonds" then
                return tonumber(item._am) or 1
            end
        end
    end
    return 0
end

function GameAdapter.GetOwnedCount(className, itemId, targetTier, targetShiny)
    local save = GameAdapter.GetSaveData()
    if not save or not save.Inventory then return 0 end

    local total = 0
    local classBucket = save.Inventory[className]
    if typeof(classBucket) ~= "table" then
        local lowClass = string.lower(className)
        for k, v in pairs(save.Inventory) do
            if string.lower(tostring(k)) == lowClass and typeof(v) == "table" then
                classBucket = v
                break
            end
        end
    end
    if typeof(classBucket) ~= "table" then return 0 end

    local lowId = string.lower(itemId)
    local isPetClass = (string.lower(className) == "pet")

    for _, stack in pairs(classBucket) do
        if typeof(stack) == "table" and stack.id and string.lower(tostring(stack.id)) == lowId then
            local stackTier  = isPetClass and (stack.pt or 0) or (stack.tn or stack.pt or 0)
            local stackShiny = (stack.sh == true)
            if ((targetTier == nil) or (stackTier == targetTier))
                and ((targetShiny == nil) or (stackShiny == targetShiny)) then
                total += (tonumber(stack._am) or 1)
            end
        end
    end
    return total
end

function GameAdapter.HandleStarterPetIfNeeded()
    task.spawn(function()
        local save = GameAdapter.GetSaveData()
        if not save then return end
        local pets = save.Inventory and save.Inventory.Pet
        if typeof(pets) == "table" and next(pets) ~= nil then return end
        Utils.log("Loader", "Fresh alt detected. Selecting starter pet...")
        GameAdapter.InvokeDirect(GameAdapter.Remotes.StarterPetPick, "Cat")
    end)
end

function GameAdapter.GetDirectoryEntry(className, itemId)
    local Dir = GameAdapter.GetDirectory()
    if typeof(Dir) ~= "table" then return nil end

    local pluralMap = {
        Pet = "Pets", Potion = "Potions", Enchant = "Enchants",
        Egg = "Eggs", Lootbox = "Lootboxes", Misc = "MiscItems",
        Charm = "Charms", Fruit = "Fruits", Hoverboard = "Hoverboards",
        Booth = "Booths", Ultimate = "Ultimates", Seed = "Seeds",
        Flag = "Flags", Box = "Boxes", Currency = "Currency",
    }
    local dirKey = pluralMap[className] or className
    local bucket = Dir[dirKey] or Dir[className .. "s"] or Dir[className]
    return (typeof(bucket) == "table") and bucket[itemId] or nil
end

function GameAdapter.GetPetExtraCategory(className, itemId)
    if string.lower(tostring(className)) ~= "pet" then return nil end
    local lowerId = string.lower(tostring(itemId))
    if lowerId:sub(1, 10) == "gargantuan" then return "GargantuanPet" end
    if lowerId:sub(1, 7) == "titanic" then return "TitanicPet" end
    if lowerId:sub(1, 4) == "huge" then return "HugePet" end

    local entry = GameAdapter.GetDirectoryEntry("Pet", itemId)
    if typeof(entry) == "table" then
        if entry.gargantuan then return "GargantuanPet" end
        if entry.titanic then return "TitanicPet" end
        if entry.huge then return "HugePet" end
        if entry.exclusiveLevel ~= nil then return "ExclusivePet" end
    end
    return nil
end

-- Universal PS99 Listing Normalizer (handles Item objects, raw tables & ItemData)
function GameAdapter.NormalizeListing(sellerId, listingUID, rawListing)
    if typeof(rawListing) ~= "table" then return nil end

    local itemObj  = rawListing.Item
    local itemData = rawListing.ItemData
    local className, itemId, pt, tn, sh, qty

    if typeof(itemObj) == "table" then
        if typeof(itemObj.Class) == "table" and itemObj.Class.Name then
            className = tostring(itemObj.Class.Name)
        elseif typeof(itemObj._class) == "string" then
            className = itemObj._class
        elseif typeof(itemObj.ClassName) == "string" then
            className = itemObj.ClassName
        elseif typeof(itemObj.GetClass) == "function" then
            local okC, cObj = pcall(itemObj.GetClass, itemObj)
            if okC and cObj then className = tostring(cObj.Name or cObj) end
        end

        local dataTbl = itemObj._data or itemObj
        if typeof(dataTbl) == "table" then
            itemId = dataTbl.id
            pt     = dataTbl.pt
            tn     = dataTbl.tn
            sh     = dataTbl.sh
            qty    = dataTbl._am
        end
        if not itemId and typeof(itemObj.GetId) == "function" then
            local okId, resId = pcall(itemObj.GetId, itemObj)
            if okId then itemId = resId end
        end
    end

    if typeof(itemData) == "table" then
        className = className or itemData.class or itemData.Class
        local inner = itemData.data or itemData
        itemId = itemId or inner.id or itemData.id
        pt     = pt or inner.pt or itemData.pt
        tn     = tn or inner.tn or itemData.tn
        sh     = (sh ~= nil) and sh or (inner.sh ~= nil and inner.sh or itemData.sh)
        qty    = qty or inner._am or itemData._am
    end

    -- Fallback if rawListing itself is flat
    itemId    = itemId or rawListing.id or rawListing.ItemId
    className = className or rawListing.class or rawListing.Class

    if not className or not itemId then return nil end

    qty = tonumber(rawListing.Amount or qty) or 1
    if qty < 1 then qty = 1 end

    local unitPrice = tonumber(rawListing.DiamondCost or rawListing.Price or rawListing.Cost or rawListing.Gems)
    if not unitPrice or unitPrice <= 0 then return nil end

    local isPet = (string.lower(tostring(className)) == "pet")
    local tier  = isPet and (tonumber(pt) or 0) or (tonumber(tn) or tonumber(pt) or 0)
    local shiny = (sh == true)
    local readyTime = tonumber(rawListing.ReadyTimestamp or rawListing.PurchaseTimestamp or rawListing.Timestamp) or 0

    return {
        listingUID = tostring(listingUID),
        sellerId   = tonumber(sellerId) or 0,
        class      = tostring(className),
        id         = tostring(itemId),
        pt         = tonumber(pt) or 0,
        tn         = tonumber(tn),
        tier       = tier,
        shiny      = shiny,
        quantity   = qty,
        unitPrice  = unitPrice,
        totalCost  = unitPrice * qty,
        readyTime  = readyTime,
        rawItem    = itemObj or itemData,
    }
end

-- Extract booths from BoothCmds (tries all PS99 method names) + LiveBooths stream
function GameAdapter.CollectBoothSources()
    local merged = {}

    -- Source A: LiveBooths captured via Booths_Broadcast
    for ownerId, booth in pairs(GameAdapter.LiveBooths) do
        merged[ownerId] = booth
    end

    -- Source B: BoothCmds module
    local BoothCmds = GameAdapter.GetBoothCmds()
    if typeof(BoothCmds) == "table" then
        local candidateTable = nil
        for _, fnName in ipairs({"GetAll", "GetState", "All"}) do
            if typeof(BoothCmds[fnName]) == "function" then
                local ok, data = pcall(BoothCmds[fnName])
                if ok and typeof(data) == "table" and next(data) ~= nil then
                    candidateTable = data
                    break
                end
            end
        end
        if not candidateTable and typeof(BoothCmds.State) == "table" then
            candidateTable = BoothCmds.State
        end

        if typeof(candidateTable) == "table" then
            for key, booth in pairs(candidateTable) do
                if typeof(booth) == "table" then
                    local ownerId = tonumber(booth.PlayerID or booth.Owner or booth.UserId or key) or 0
                    if ownerId ~= 0 then
                        merged[ownerId] = booth
                    end
                end
            end
        end
    end

    return merged
end

function GameAdapter.GetAllBoothListings()
    local results = {}
    local localUserId = Players.LocalPlayer and Players.LocalPlayer.UserId or 0
    local boothsTable = GameAdapter.CollectBoothSources()

    local boothCount = 0
    for ownerId, booth in pairs(boothsTable) do
        boothCount += 1
        if ownerId ~= 0 and ownerId ~= localUserId and typeof(booth) == "table" then
            local listings = booth.Listings or booth.Items or booth
            if typeof(listings) == "table" then
                for listingUID, rawListing in pairs(listings) do
                    local norm = GameAdapter.NormalizeListing(ownerId, listingUID, rawListing)
                    if norm then
                        table.insert(results, norm)
                    end
                end
            end
        end
    end

    -- One-time diagnostic summary in F9 console so you immediately see what's detected
    if not GameAdapter.DiagPrinted then
        GameAdapter.DiagPrinted = true
        Utils.log("Diag", string.format("Detected %d booths | %d active listings", boothCount, #results))
        for i = 1, math.min(3, #results) do
            local s = results[i]
            Utils.log("DiagSample", string.format("#%d: %dx %s (%s) @ %s gems", i, s.quantity, s.id, s.class, Utils.formatNumber(s.unitPrice)))
        end
    end

    return results
end

-- Hook Booths_Broadcast directly via RemoteEvent.OnClientEvent (no Client.Network required)
function GameAdapter.SubscribeBoothUpdates(onUpdateCallback)
    local evt = GameAdapter.GetRemote(GameAdapter.Remotes.BoothUpdateEvt)
    if evt and evt:IsA("RemoteEvent") then
        return evt.OnClientEvent:Connect(function(payload, ...)
            -- Update LiveBooths cache if payload contains booth state
            if typeof(payload) == "table" then
                for key, booth in pairs(payload) do
                    if typeof(booth) == "table" then
                        local ownerId = tonumber(booth.PlayerID or booth.Owner or booth.UserId or key) or 0
                        if ownerId ~= 0 then
                            if booth.Listings == nil and next(booth) == nil then
                                GameAdapter.LiveBooths[ownerId] = nil
                            else
                                GameAdapter.LiveBooths[ownerId] = booth
                            end
                        end
                    end
                end
            end
            task.spawn(onUpdateCallback)
        end)
    end
    Utils.warn("GameAdapter", "Booths_Broadcast RemoteEvent not found in ReplicatedStorage.Network")
    return nil
end

-- Purchase Listing (supports both PS99 remote signatures)
function GameAdapter.PurchaseListing(listing, buyQty)
    buyQty = math.clamp(tonumber(buyQty) or listing.quantity, 1, listing.quantity)

    -- Signature 1: InvokeServer(sellerUserId, { [listingUID] = buyQty })
    local ok1, res1, err1 = GameAdapter.InvokeDirect(
        GameAdapter.Remotes.BoothPurchase,
        listing.sellerId,
        { [listing.listingUID] = buyQty }
    )
    if ok1 and res1 == true then
        return true, nil
    end

    -- Signature 2: InvokeServer(sellerUserId, listingUID)
    local ok2, res2, err2 = GameAdapter.InvokeDirect(
        GameAdapter.Remotes.BoothPurchase,
        listing.sellerId,
        listing.listingUID
    )
    if ok2 and res2 == true then
        return true, nil
    end

    return false, tostring(err1 or res1 or err2 or res2 or "Purchase rejected")
end

function GameAdapter.SearchTradingTerminal(className, itemId, pt, shiny, tier)
    local payload = {
        id = itemId,
        pt = (pt and pt > 0) and pt or nil,
        sh = shiny and true or nil,
        tn = tier,
    }
    local ok, result = GameAdapter.InvokeDirect(
        GameAdapter.Remotes.TerminalSearch,
        className,
        HttpService:JSONEncode(payload),
        nil,
        true
    )
    if ok and typeof(result) == "table" and result.job_id then
        return result.place_id, result.job_id
    end
    return nil, nil
end

--------------------------------------------------------------------------------
-- 6. LAZY DYNAMIC RAP RESOLVER
--------------------------------------------------------------------------------
local RAPService = {
    Cache = {},
    LastFlush = 0,
}

local function makeRAPKey(className, itemId, pt, shiny, tn)
    return string.format("%s|%s|%d|%s|%s", tostring(className), tostring(itemId), tonumber(pt) or 0, shiny and "1" or "0", tostring(tn or ""))
end

function RAPService.GetRAP(listing)
    local now = os.clock()
    if (now - RAPService.LastFlush) >= ScriptMeta.RAPRefreshInterval then
        table.clear(RAPService.Cache)
        RAPService.LastFlush = now
    end

    local key = makeRAPKey(listing.class, listing.id, listing.pt, listing.shiny, listing.tn)
    if RAPService.Cache[key] ~= nil then
        return RAPService.Cache[key]
    end

    local rapValue = 0
    local RAPCmds = GameAdapter.GetRAPCmds()

    if RAPCmds and typeof(RAPCmds.Get) == "function" then
        if typeof(listing.rawItem) == "table" then
            local ok, val = pcall(RAPCmds.Get, listing.rawItem)
            if ok and typeof(val) == "number" and val > 0 then
                rapValue = val
            end
        end

        if rapValue <= 0 then
            local ItemsMod = GameAdapter.GetItemsModule()
            local classCtor = ItemsMod and ItemsMod[listing.class]
            if typeof(classCtor) == "function" then
                local okItem, tempItem = pcall(function()
                    local obj = classCtor(listing.id)
                    if listing.pt == 1 and obj.Golden then obj:Golden() end
                    if listing.pt == 2 and obj.Rainbow then obj:Rainbow() end
                    if listing.shiny and obj.Shiny then obj:Shiny() end
                    if listing.tn and obj.Tier then obj:Tier(listing.tn) end
                    return obj
                end)
                if okItem and tempItem then
                    local okVal, val = pcall(RAPCmds.Get, tempItem)
                    if okVal and typeof(val) == "number" and val > 0 then
                        rapValue = val
                    end
                end
            end
        end
    end

    RAPService.Cache[key] = (typeof(rapValue) == "number" and rapValue > 0) and rapValue or 0
    return RAPService.Cache[key]
end

--------------------------------------------------------------------------------
-- 7. O(1) PRE-COMPILED RULE MATCHER (STRICT Tier=0 & Shiny=false CHECKS)
--------------------------------------------------------------------------------
local Matcher = {
    ItemsByClassAndId = {},
    ItemsByIdOnly     = {},
    ExtrasCompiled    = {},
    CustomCompiled    = {},
    HasPetExtras      = false,
    HasAnyItemExtras  = false,
    HasCustomExtras   = false,
}

local function compileRuleEntry(rule)
    return {
        raw              = rule,
        Tier             = rule.Tier,
        Shiny            = rule.Shiny,
        MaxPrice         = tonumber(rule.MaxPrice) or 0,
        PercentageProfit = tonumber(rule.PercentageProfit) or 0,
        MaxInInventory   = tonumber(rule.MaxInInventory) or 0,
        BlackListSet     = Utils.toLowerSet(rule.BlackList),
    }
end

function Matcher.CompileSettings()
    table.clear(Matcher.ItemsByClassAndId)
    table.clear(Matcher.ItemsByIdOnly)
    table.clear(Matcher.ExtrasCompiled)
    table.clear(Matcher.CustomCompiled)
    Matcher.HasPetExtras     = false
    Matcher.HasAnyItemExtras = false
    Matcher.HasCustomExtras  = false

    if typeof(Settings.Items) == "table" then
        for _, rule in ipairs(Settings.Items) do
            if typeof(rule) == "table" and rule.Item then
                local compiled = compileRuleEntry(rule)
                local lowId = string.lower(tostring(rule.Item))
                if rule.Class and tostring(rule.Class) ~= "" then
                    local key = string.lower(tostring(rule.Class)) .. "|" .. lowId
                    Matcher.ItemsByClassAndId[key] = Matcher.ItemsByClassAndId[key] or {}
                    table.insert(Matcher.ItemsByClassAndId[key], compiled)
                else
                    Matcher.ItemsByIdOnly[lowId] = Matcher.ItemsByIdOnly[lowId] or {}
                    table.insert(Matcher.ItemsByIdOnly[lowId], compiled)
                end
            end
        end
    end

    if typeof(Settings.Extras) == "table" then
        for cat, list in pairs(Settings.Extras) do
            if typeof(list) == "table" then
                local active = {}
                for _, rule in ipairs(list) do
                    if typeof(rule) == "table" and rule.Enabled == true then
                        table.insert(active, compileRuleEntry(rule))
                    end
                end
                if #active > 0 then
                    Matcher.ExtrasCompiled[cat] = active
                    if cat == "AnyItem" then
                        Matcher.HasAnyItemExtras = true
                    else
                        Matcher.HasPetExtras = true
                    end
                end
            end
        end
    end

    if typeof(Settings.CustomExtras) == "table" then
        for className, list in pairs(Settings.CustomExtras) do
            if typeof(list) == "table" then
                local active = {}
                for _, rule in ipairs(list) do
                    if typeof(rule) == "table" and rule.Enabled == true then
                        table.insert(active, compileRuleEntry(rule))
                    end
                end
                if #active > 0 then
                    Matcher.CustomCompiled[string.lower(tostring(className))] = active
                    Matcher.HasCustomExtras = true
                end
            end
        end
    end
end

local function checkTierAndShiny(rule, listing)
    if rule.Tier ~= nil and listing.tier ~= rule.Tier then
        return false
    end
    if rule.Shiny ~= nil and listing.shiny ~= rule.Shiny then
        return false
    end
    return true
end

local function evaluatePriceLazy(rule, listing)
    local unitPrice = listing.unitPrice

    if rule.MaxPrice > 0 and unitPrice <= rule.MaxPrice then
        return true, "MaxPrice", 0, 0
    end

    if rule.PercentageProfit > 0 then
        local rap = RAPService.GetRAP(listing)
        if rap > 0 then
            local maxAllowed = rap * (1 - (rule.PercentageProfit / 100))
            if unitPrice <= maxAllowed then
                local profitPct = ((rap - unitPrice) / rap) * 100
                return true, "PercentageProfit", rap, profitPct
            end
        end
    end

    return false, nil, 0, 0
end

function Matcher.Evaluate(listing, currentGems)
    local minGems  = tonumber(Settings.MinimumGems) or 0
    local lowClass = string.lower(listing.class)
    local lowId    = string.lower(listing.id)

    local function finalize(rule, source, reason, rap, profitPct, desiredQty)
        local qty  = math.clamp(desiredQty, 1, listing.quantity)
        local cost = listing.unitPrice * qty

        if currentGems > 0 and (currentGems < cost or (currentGems - cost) < minGems) then
            local spendable = currentGems - minGems
            if spendable >= listing.unitPrice and qty > 1 then
                local affordQty = math.floor(spendable / listing.unitPrice)
                if affordQty >= 1 then
                    qty  = math.min(qty, affordQty)
                    cost = listing.unitPrice * qty
                else
                    return nil
                end
            else
                return nil
            end
        end

        return {
            rule      = rule.raw,
            source    = source,
            reason    = reason,
            rap       = rap,
            profitPct = profitPct,
            buyQty    = qty,
            totalCost = cost,
        }
    end

    -- PRIORITY 1: Specific `Items`
    local itemRules = Matcher.ItemsByClassAndId[lowClass .. "|" .. lowId] or Matcher.ItemsByIdOnly[lowId]
    if itemRules then
        for _, rule in ipairs(itemRules) do
            if checkTierAndShiny(rule, listing) then
                local okPrice, reason, rap, profitPct = evaluatePriceLazy(rule, listing)
                if okPrice then
                    local desiredQty = listing.quantity
                    if rule.MaxInInventory > 0 then
                        local owned = GameAdapter.GetOwnedCount(listing.class, listing.id, rule.Tier, rule.Shiny)
                        if owned >= rule.MaxInInventory then continue end
                        desiredQty = math.min(listing.quantity, rule.MaxInInventory - owned)
                    end
                    local res = finalize(rule, "Items", reason, rap, profitPct, desiredQty)
                    if res then return res end
                end
            end
        end
    end

    local function evalRuleList(ruleList, sourceName)
        if not ruleList then return nil end
        for _, rule in ipairs(ruleList) do
            if not rule.BlackListSet[lowId] and checkTierAndShiny(rule, listing) then
                local okPrice, reason, rap, profitPct = evaluatePriceLazy(rule, listing)
                if okPrice then
                    local res = finalize(rule, sourceName, reason, rap, profitPct, listing.quantity)
                    if res then return res end
                end
            end
        end
        return nil
    end

    -- PRIORITY 2: Pet `Extras`
    if Matcher.HasPetExtras and lowClass == "pet" then
        local petCat = GameAdapter.GetPetExtraCategory(listing.class, listing.id)
        if petCat and Matcher.ExtrasCompiled[petCat] then
            local res = evalRuleList(Matcher.ExtrasCompiled[petCat], "Extras." .. petCat)
            if res then return res end
        end
    end

    -- PRIORITY 3: `CustomExtras[Class]`
    if Matcher.HasCustomExtras and Matcher.CustomCompiled[lowClass] then
        local res = evalRuleList(Matcher.CustomCompiled[lowClass], "CustomExtras." .. listing.class)
        if res then return res end
    end

    -- PRIORITY 4: `Extras["AnyItem"]`
    if Matcher.HasAnyItemExtras and Matcher.ExtrasCompiled["AnyItem"] then
        local res = evalRuleList(Matcher.ExtrasCompiled["AnyItem"], "Extras.AnyItem")
        if res then return res end
    end

    return nil
end

--------------------------------------------------------------------------------
-- 8. ASYNC DISCORD WEBHOOK REPORTER
--------------------------------------------------------------------------------
local WebhookService = {
    ThumbnailCache = {},
}

local RarityColors = {
    Gargantuan = 0xFF0055,
    Titanic    = 0x00E5FF,
    Huge       = 0xFFAA00,
    Exclusive  = 0xA855F7,
    Superior   = 0x38BDF8,
    Mythical   = 0xF97316,
    Legendary  = 0xFACC15,
    Epic       = 0xC084FC,
    Rare       = 0x3B82F6,
    Basic      = 0x22C55E,
}

local function extractAssetId(str)
    return (typeof(str) == "string") and str:match("(%d+)") or nil
end

function WebhookService.ResolveThumbnail(listing)
    local cacheKey = listing.class .. "|" .. listing.id .. "|" .. tostring(listing.pt)
    if WebhookService.ThumbnailCache[cacheKey] then
        return WebhookService.ThumbnailCache[cacheKey]
    end

    local entry = GameAdapter.GetDirectoryEntry(listing.class, listing.id)
    local rawIcon = nil
    if typeof(entry) == "table" then
        if listing.pt == 1 and entry.goldenThumbnail then
            rawIcon = entry.goldenThumbnail
        elseif entry.thumbnail then
            rawIcon = entry.thumbnail
        elseif entry.icon then
            rawIcon = entry.icon
        elseif typeof(entry.Icon) == "function" then
            local ok, res = pcall(entry.Icon, listing.tier)
            if ok then rawIcon = res end
        end
    end

    local assetId = extractAssetId(rawIcon)
    if not assetId then return nil end

    local apiUrl = string.format(
        "https://thumbnails.roblox.com/v1/assets?assetIds=%s&size=250x250&format=Png&isCircular=false",
        assetId
    )
    local ok, res = Utils.safeHttpRequest({ Url = apiUrl, Method = "GET" })
    if ok and res and res.Body then
        local okJson, decoded = pcall(HttpService.JSONDecode, HttpService, res.Body)
        if okJson and decoded and decoded.data and decoded.data[1] and decoded.data[1].imageUrl then
            local url = decoded.data[1].imageUrl
            WebhookService.ThumbnailCache[cacheKey] = url
            return url
        end
    end
    return nil
end

function WebhookService.ResolveColor(listing)
    local petCat = GameAdapter.GetPetExtraCategory(listing.class, listing.id)
    if petCat == "GargantuanPet" then return RarityColors.Gargantuan end
    if petCat == "TitanicPet" then return RarityColors.Titanic end
    if petCat == "HugePet" then return RarityColors.Huge end
    if petCat == "ExclusivePet" then return RarityColors.Exclusive end

    local entry = GameAdapter.GetDirectoryEntry(listing.class, listing.id)
    if typeof(entry) == "table" and entry.rarity then
        local rName = typeof(entry.rarity) == "table" and entry.rarity.DisplayName or tostring(entry.rarity)
        if RarityColors[rName] then return RarityColors[rName] end
    end
    return RarityColors.Basic
end

function WebhookService.FormatVariant(listing)
    local parts = {}
    if string.lower(listing.class) == "pet" then
        if listing.tier == 1 then table.insert(parts, "Golden")
        elseif listing.tier == 2 then table.insert(parts, "Rainbow")
        else table.insert(parts, "Normal") end
    else
        table.insert(parts, "Tier " .. tostring(listing.tier))
    end
    if listing.shiny then table.insert(parts, "Shiny") end
    return table.concat(parts, " | ")
end

function WebhookService.SendSnipeNotification(listing, matchInfo, remainingGems)
    if not Settings.Webhook or not Settings.Webhook.Enabled then return end
    local url = Settings.Webhook.WebhookURL
    if typeof(url) ~= "string" or not url:match("^https?://") then return end

    task.spawn(function()
        pcall(function()
            local rap       = (matchInfo.rap > 0) and matchInfo.rap or RAPService.GetRAP(listing)
            local rapTotal  = rap * matchInfo.buyQty
            local gemsSaved = (rapTotal > 0) and (rapTotal - matchInfo.totalCost) or 0
            local profitPct = (rap > 0) and (((rap - listing.unitPrice) / rap) * 100) or 0
            local profitText = (rap > 0)
                and string.format("%.1f%% (%s gems)", profitPct, Utils.formatNumber(gemsSaved))
                or "N/A (Fixed MaxPrice)"

            local thumbUrl = WebhookService.ResolveThumbnail(listing)
            local color    = WebhookService.ResolveColor(listing)

            local embed = {
                title = (ScriptMeta.DryRun and "[DRY RUN] " or "") .. "Booth Snipe Confirmed!",
                color = color,
                fields = {
                    { name = "Item",           value = string.format("**%s** (`%s`)", listing.id, listing.class), inline = true },
                    { name = "Variant / Tier", value = WebhookService.FormatVariant(listing), inline = true },
                    { name = "Quantity",       value = tostring(matchInfo.buyQty), inline = true },
                    { name = "Price Paid",     value = string.format("%s/ea (Total: %s)", Utils.formatNumber(listing.unitPrice), Utils.formatNumber(matchInfo.totalCost)), inline = true },
                    { name = "Current RAP",    value = (rap > 0) and Utils.formatNumber(rap) or "Unknown", inline = true },
                    { name = "Est. Profit",    value = profitText, inline = true },
                    { name = "Remaining Gems", value = Utils.formatNumber(remainingGems), inline = true },
                    { name = "Plaza",          value = GameAdapter.GetCurrentPlazaLabel(), inline = true },
                    { name = "Rule Matched",   value = string.format("%s (%s)", matchInfo.source, matchInfo.reason), inline = true },
                },
                footer = { text = "PS99 Booths Sniper v" .. ScriptMeta.Version },
                timestamp = DateTime.now():ToIsoDate(),
            }

            if thumbUrl then embed.thumbnail = { url = thumbUrl } end

            Utils.safeHttpRequest({
                Url     = url,
                Method  = "POST",
                Headers = { ["Content-Type"] = "application/json" },
                Body    = HttpService:JSONEncode({ embeds = { embed } }),
            })
        end)
    end)
end

--------------------------------------------------------------------------------
-- 9. SMART SERVER HOPPER & TRADING PLAZA NAVIGATION
--------------------------------------------------------------------------------
local ServerHopper = {
    IsTeleporting = false,
    Visited       = {},
    TerminalIndex = 0,
}

function ServerHopper.LoadVisitedAsync()
    local now = os.time()
    if game.JobId and game.JobId ~= "" then
        ServerHopper.Visited[game.JobId] = now
    end
    if not hasFileAPI then return end

    task.spawn(function()
        if isfile and isfile(ScriptMeta.VisitedCacheFile) then
            local ok, content = pcall(readfile, ScriptMeta.VisitedCacheFile)
            if ok and content then
                local okJson, decoded = pcall(HttpService.JSONDecode, HttpService, content)
                if okJson and typeof(decoded) == "table" then
                    for jobId, ts in pairs(decoded) do
                        if (now - (tonumber(ts) or 0)) < ScriptMeta.VisitedTTL then
                            ServerHopper.Visited[jobId] = ts
                        end
                    end
                end
            end
        end
    end)
end

function ServerHopper.SaveVisitedAsync()
    local now = os.time()
    local pruned = {}
    for jobId, ts in pairs(ServerHopper.Visited) do
        if (now - (tonumber(ts) or 0)) < ScriptMeta.VisitedTTL then
            pruned[jobId] = ts
        end
    end
    ServerHopper.Visited = pruned

    if hasFileAPI then
        task.spawn(function()
            pcall(writefile, ScriptMeta.VisitedCacheFile, HttpService:JSONEncode(pruned))
        end)
    end
end

function ServerHopper.QueueReinject()
    if not queueTeleport then return end
    if typeof(ScriptMeta.LoaderURL) ~= "string" or ScriptMeta.LoaderURL == "" then return end

    local payload = "_G.ZapHubBoothsSniperSettings = "
        .. Utils.serializeLua(Settings)
        .. "\nloadstring(game:HttpGet("
        .. string.format("%q", ScriptMeta.LoaderURL)
        .. "))()\n"

    pcall(queueTeleport, payload)
end

function ServerHopper.PickTargetPlaceIds()
    local hopType = string.lower(tostring(Settings.ServerHop.Type or "Both"))
    if hopType == "normal" then return { GameAdapter.PlaceIds.NormalPlaza }
    elseif hopType == "pro" then return { GameAdapter.PlaceIds.ProPlaza } end
    if GameAdapter.IsInProPlaza() then
        return { GameAdapter.PlaceIds.NormalPlaza, GameAdapter.PlaceIds.ProPlaza }
    end
    return { GameAdapter.PlaceIds.ProPlaza, GameAdapter.PlaceIds.NormalPlaza }
end

function ServerHopper.FetchBestServer(placeId)
    local cursor = ""
    local candidates = {}

    for _ = 1, 2 do
        local url = string.format(
            "https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Desc&limit=100%s",
            placeId,
            cursor ~= "" and ("&cursor=" .. cursor) or ""
        )
        local ok, res = Utils.safeHttpRequest({ Url = url, Method = "GET" })
        if not ok or not res or not res.Body then break end

        local okJson, body = pcall(HttpService.JSONDecode, HttpService, res.Body)
        if not okJson or typeof(body) ~= "table" or typeof(body.data) ~= "table" then break end

        for _, srv in ipairs(body.data) do
            local jobId   = srv.id
            local playing = tonumber(srv.playing) or 0
            local maxP    = tonumber(srv.maxPlayers) or 0
            if jobId and jobId ~= game.JobId and not ServerHopper.Visited[jobId] and playing >= 5 and playing <= (maxP - 2) then
                table.insert(candidates, { id = jobId, playing = playing })
            end
        end

        if #candidates >= 5 or not body.nextPageCursor then break end
        cursor = body.nextPageCursor
        task.wait(0.15)
    end

    table.sort(candidates, function(a, b) return a.playing > b.playing end)
    return candidates[1] and candidates[1].id or nil
end

function ServerHopper.SafeTeleport(placeId, jobId)
    if ServerHopper.IsTeleporting then return false end
    ServerHopper.IsTeleporting = true
    if jobId then ServerHopper.Visited[jobId] = os.time() end
    ServerHopper.SaveVisitedAsync()
    ServerHopper.QueueReinject()

    local ok, err
    if jobId then
        Utils.log("ServerHop", "Teleporting to Plaza:", placeId, "JobId:", jobId)
        ok, err = pcall(function()
            TeleportService:TeleportToPlaceInstance(placeId, jobId, Players.LocalPlayer)
        end)
    else
        Utils.log("ServerHop", "Teleporting to Plaza PlaceId:", placeId)
        ok, err = pcall(function()
            TeleportService:Teleport(placeId, Players.LocalPlayer)
        end)
    end

    if not ok then
        Utils.warn("ServerHop", "Teleport failed:", err)
        ServerHopper.IsTeleporting = false
        return false
    end

    task.delay(15, function() ServerHopper.IsTeleporting = false end)
    return true
end

function ServerHopper.TryTradingTerminalHop()
    if typeof(Settings.Items) ~= "table" or #Settings.Items == 0 then return false end

    local count = #Settings.Items
    for _ = 1, count do
        ServerHopper.TerminalIndex = (ServerHopper.TerminalIndex % count) + 1
        local rule = Settings.Items[ServerHopper.TerminalIndex]
        if typeof(rule) == "table" and rule.Class and rule.Item then
            local maxInv = tonumber(rule.MaxInInventory)
            if maxInv and maxInv > 0 then
                local owned = GameAdapter.GetOwnedCount(rule.Class, rule.Item, rule.Tier, rule.Shiny)
                if owned >= maxInv then continue end
            end

            local pt = (string.lower(tostring(rule.Class)) == "pet") and rule.Tier or nil
            local tn = (string.lower(tostring(rule.Class)) ~= "pet") and rule.Tier or nil
            local pId, jId = GameAdapter.SearchTradingTerminal(rule.Class, rule.Item, pt, rule.Shiny, tn)
            if pId and jId and jId ~= game.JobId and not ServerHopper.Visited[jId] then
                Utils.log("ServerHop", "Trading Terminal found server for:", rule.Item)
                return ServerHopper.SafeTeleport(pId, jId)
            end
            task.wait(0.2)
        end
    end
    return false
end

function ServerHopper.HopNow()
    if ServerHopper.IsTeleporting then return end
    if GameAdapter.IsInAnyPlaza() and ServerHopper.TryTradingTerminalHop() then return end

    local placeIds = ServerHopper.PickTargetPlaceIds()
    for _, placeId in ipairs(placeIds) do
        local bestJobId = ServerHopper.FetchBestServer(placeId)
        if bestJobId and ServerHopper.SafeTeleport(placeId, bestJobId) then return end
    end
    ServerHopper.SafeTeleport(placeIds[1], nil)
end

TeleportService.TeleportInitFailed:Connect(function(player, result, errMsg)
    if player == Players.LocalPlayer then
        Utils.warn("ServerHop", "TeleportInitFailed:", tostring(result), tostring(errMsg))
        ServerHopper.IsTeleporting = false
    end
end)

--------------------------------------------------------------------------------
-- 10. FAST BOOTH SCANNER & PURCHASE ENGINE
--------------------------------------------------------------------------------
local Sniper = {
    DebounceUIDs  = {},
    ScheduledUIDs = {},
    LastBuyTime   = 0,
    LastActivity  = os.clock(),
    IsScanning    = false,
    CachedGems    = 0,
    LastGemSync   = 0,
}

function Sniper.GetFastGems()
    local now = os.clock()
    if (now - Sniper.LastGemSync) >= 1.0 then
        Sniper.CachedGems = GameAdapter.GetDiamonds()
        Sniper.LastGemSync = now
    end
    return Sniper.CachedGems
end

function Sniper.IsDebounced(uid)
    local exp = Sniper.DebounceUIDs[uid]
    return exp ~= nil and os.clock() < exp
end

function Sniper.SetDebounce(uid, duration)
    Sniper.DebounceUIDs[uid] = os.clock() + duration
end

function Sniper.ProcessListing(listing)
    if not listing or Sniper.IsDebounced(listing.listingUID) then return end

    local serverNow = workspace:GetServerTimeNow()
    if listing.readyTime > 0 and listing.readyTime > serverNow then
        local waitLeft = listing.readyTime - serverNow
        if waitLeft <= 15 and not Sniper.ScheduledUIDs[listing.listingUID] then
            Sniper.ScheduledUIDs[listing.listingUID] = true
            task.delay(waitLeft + 0.1, function()
                Sniper.ScheduledUIDs[listing.listingUID] = nil
                Sniper.ProcessListing(listing)
            end)
        end
        return
    end

    local currentGems = Sniper.GetFastGems()
    local matchInfo = Matcher.Evaluate(listing, currentGems)
    if not matchInfo then return end

    local liveGems = GameAdapter.GetDiamonds()
    if liveGems > 0 then
        currentGems = liveGems
        Sniper.CachedGems = liveGems
        Sniper.LastGemSync = os.clock()
        if currentGems < matchInfo.totalCost or (currentGems - matchInfo.totalCost) < (tonumber(Settings.MinimumGems) or 0) then
            Utils.log("SkipGems", listing.id, "Need:", matchInfo.totalCost, "Have:", currentGems)
            return
        end
    end

    local sinceLastBuy = os.clock() - Sniper.LastBuyTime
    if sinceLastBuy < ScriptMeta.PurchaseCooldown then
        task.wait(ScriptMeta.PurchaseCooldown - sinceLastBuy)
    end

    if ScriptMeta.DryRun then
        Sniper.SetDebounce(listing.listingUID, ScriptMeta.BoughtUIDCooldown)
        Sniper.LastActivity = os.clock()
        Utils.log("DRY-RUN MATCH", string.format("%dx %s @ %s gems", matchInfo.buyQty, listing.id, Utils.formatNumber(listing.unitPrice)))
        WebhookService.SendSnipeNotification(listing, matchInfo, currentGems)
        return
    end

    Sniper.SetDebounce(listing.listingUID, ScriptMeta.FailedUIDCooldown)
    Sniper.LastBuyTime = os.clock()
    Utils.log("Buying", string.format("%dx %s from Seller %d @ %s/ea...", matchInfo.buyQty, listing.id, listing.sellerId, Utils.formatNumber(listing.unitPrice)))

    task.spawn(function()
        local bought, err = GameAdapter.PurchaseListing(listing, matchInfo.buyQty)
        if bought then
            Sniper.SetDebounce(listing.listingUID, ScriptMeta.BoughtUIDCooldown)
            Sniper.LastActivity = os.clock()
            local gemsAfter = math.max(0, currentGems - matchInfo.totalCost)
            Sniper.CachedGems = gemsAfter
            Sniper.LastGemSync = os.clock()

            Utils.log("BOUGHT", string.format("%dx %s for %s gems!", matchInfo.buyQty, listing.id, Utils.formatNumber(matchInfo.totalCost)))
            WebhookService.SendSnipeNotification(listing, matchInfo, gemsAfter)
        else
            Utils.warn("BuyFailed", listing.id, "Reason:", tostring(err))
        end
    end)
end

function Sniper.ScanAllBooths()
    if Sniper.IsScanning or ServerHopper.IsTeleporting then return end
    Sniper.IsScanning = true

    local ok, listings = pcall(GameAdapter.GetAllBoothListings)
    if ok and typeof(listings) == "table" then
        for _, listing in ipairs(listings) do
            if ServerHopper.IsTeleporting then break end
            Sniper.ProcessListing(listing)
        end
    end

    Sniper.IsScanning = false
end

--------------------------------------------------------------------------------
-- 11. LIGHTWEIGHT ANTI-AFK
--------------------------------------------------------------------------------
local function initAntiAFK()
    local lp = Players.LocalPlayer
    if not lp then return end
    lp.Idled:Connect(function()
        pcall(function()
            VirtualUser:CaptureController()
            VirtualUser:ClickButton2(Vector2.new())
        end)
    end)
end

--------------------------------------------------------------------------------
-- 12. INSTANT BOOTSTRAP (ZERO BLOCKING REQUIRES)
--------------------------------------------------------------------------------
local function bootstrap()
    local t0 = os.clock()
    Matcher.CompileSettings()

    if not game:IsLoaded() then
        game.Loaded:Wait()
    end

    while not Players.LocalPlayer do
        task.wait(0.05)
    end

    while not GameAdapter.InitFast() do
        task.wait(0.05)
    end

    initAntiAFK()
    GameAdapter.HandleStarterPetIfNeeded()
    ServerHopper.LoadVisitedAsync()

    if not GameAdapter.IsInAnyPlaza() then
        Utils.log("Loader", "Not in Trading Plaza (" .. tostring(game.PlaceId) .. "). Traveling now...")
        ServerHopper.HopNow()
        return
    end

    Sniper.CachedGems = GameAdapter.GetDiamonds()
    Sniper.LastGemSync = os.clock()

    Utils.log(
        "Loader",
        string.format(
            "Ready in %s (booted in %.2fs) | LIVE=%s | Gems: %s",
            GameAdapter.GetCurrentPlazaLabel(),
            os.clock() - t0,
            tostring(not ScriptMeta.DryRun),
            Utils.formatNumber(Sniper.CachedGems)
        )
    )

    -- Subscribe to live booth stream FIRST, then run immediate scan
    GameAdapter.SubscribeBoothUpdates(function()
        Sniper.ScanAllBooths()
    end)

    Sniper.ScanAllBooths()

    -- Background warmup of optional modules
    task.defer(function()
        GameAdapter.GetRAPCmds()
        GameAdapter.GetItemsModule()
        GameAdapter.GetDirectory()
    end)

    task.spawn(function()
        while _G.__PS99_BOOTH_SNIPER_RUNNING do
            task.wait(ScriptMeta.ScanLoopInterval)
            if not ServerHopper.IsTeleporting then
                Sniper.ScanAllBooths()
                if Settings.ServerHop and Settings.ServerHop.Enabled then
                    if (os.clock() - Sniper.LastActivity) >= ScriptMeta.ServerHopDelay then
                        Utils.log("ServerHop", "Idle threshold reached. Hopping...")
                        ServerHopper.HopNow()
                    end
                end
            end
        end
    end)
end

task.spawn(function()
    local ok, err = pcall(bootstrap)
    if not ok then
        Utils.warn("Fatal", err)
        _G.__PS99_BOOTH_SNIPER_RUNNING = false
    end
end)
