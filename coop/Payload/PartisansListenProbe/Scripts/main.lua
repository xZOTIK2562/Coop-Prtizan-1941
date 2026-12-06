local helpers = require("UEHelpers")
local address = "__STEAM_CONNECT_ADDRESS__"
-- "off" in the mode where each player runs their own game of the same mission: nobody enters the host's game.
local autoJoin = "__AUTO_JOIN__" ~= "off"
local prefix = "[PartisansListenProbe] "

local function log(message)
    print(prefix .. message .. "\n")
end

local function onGameThread(key, callback)
    RegisterKeyBind(key, function()
        ExecuteInGameThread(function()
            local ok, err = pcall(callback)
            if not ok then
                log(tostring(err))
            end
        end)
    end)
end

local attempted = false
local menuTicks = 0

local function menuController()
    local world = helpers.GetWorld()
    local controller = helpers.GetPlayerController()
    if not world or not world:IsValid()
        or not world:GetFullName():find("/Game/GameMap/Menu/MenuLvl", 1, true)
        or not controller or not controller:IsValid() then
        return nil
    end
    return controller
end

local function connect(controller, source)
    attempted = true
    log("ClientTravel requested for Steam P2P (" .. source .. ")")
    controller:ClientTravel(address, 0, false, { A = 0, B = 0, C = 0, D = 0 })
end

onGameThread(Key.F4, function()
    local controller = menuController()
    if not controller then error("Return to the main menu before joining") end
    connect(controller, "manual")
end)

-- The host usually loads the mission after the client reaches the menu, so keep retrying while the menu is open.
local retryTicks = 20
local maxAutoAttempts = 9
local autoAttempts = 0
local autoJoinTimer
autoJoinTimer = autoJoin and LoopInGameThreadWithDelay(1000, function()
    local controller = menuController()
    if not controller then
        -- In a mission or loading. A failed join returns to the menu, where the retries continue.
        menuTicks = 0
        return
    end
    menuTicks = menuTicks + 1
    local due = autoAttempts == 0 and menuTicks >= 5 or menuTicks >= retryTicks
    if due then
        if autoAttempts >= maxAutoAttempts then
            log("Automatic join stopped after " .. autoAttempts .. " attempts. Press F4 after the host mission loads.")
            CancelDelayedAction(autoJoinTimer)
            return
        end
        autoAttempts = autoAttempts + 1
        menuTicks = 0
        local ok, err = pcall(connect, controller, "automatic " .. autoAttempts)
        if not ok then log(tostring(err)) end
    end
end)

onGameThread(Key.F3, function()
    local world = helpers.GetWorld()
    log("World=" .. (world and world:IsValid() and world:GetFullName() or "<none>"))
    for _, driverClass in ipairs({ "SteamNetDriver", "IpNetDriver" }) do
        local drivers = FindAllOf(driverClass) or {}
        for _, driver in ipairs(drivers) do
            if driver:IsValid() then
                log("Driver=" .. driver:GetFullName())
            end
        end
    end
end)

for _, event in ipairs({ "HandleNetworkError", "HandleTravelError" }) do
    local ok, err = pcall(RegisterHook, "/Script/Engine.GameInstance:" .. event, function(_, failureType)
        local read, value = pcall(function() return failureType:get() end)
        log(event .. " code=" .. (read and tostring(value) or "<unavailable>"))
    end)
    if not ok then
        log("Unable to observe " .. event .. ": " .. tostring(err))
    end
end

log(autoJoin and "Loaded. Steam client: auto-join from the menu every 20 s (up to 9 tries); F4 retries, F3 reports map and drivers."
    or "Loaded. Own-squad mode: no automatic join (F4 still enters the host's game by hand), F3 reports map and drivers.")
