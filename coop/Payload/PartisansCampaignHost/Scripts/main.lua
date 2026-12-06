local helpers = require("UEHelpers")
local prefix = "[PartisansCampaignHost] "
-- The host always opens missions as a listen server, whether it is a new game, a loaded save or the
-- next campaign map. F2 is kept only so old instructions still work.
local armed = true

local function log(message)
    print(prefix .. message .. "\n")
end

RegisterKeyBind(Key.F2, function()
    ExecuteInGameThread(function()
        local world = helpers.GetWorld()
        if not world or not world:IsValid()
            or not world:GetFullName():find("/Game/GameMap/Menu/MenuLvl", 1, true) then
            log("F2 is available in the main menu.")
            return
        end
        armed = true
        log("Armed for New Game with the stock Steam net driver")
    end)
end)

RegisterKeyBind(Key.F3, function()
    ExecuteInGameThread(function()
        local world = helpers.GetWorld()
        log("World=" .. (world and world:IsValid() and world:GetFullName() or "<none>"))
        for _, driverClass in ipairs({ "SteamNetDriver", "IpNetDriver" }) do
            for _, driver in ipairs(FindAllOf(driverClass) or {}) do
                if driver:IsValid() then
                    log("Driver=" .. driver:GetFullName())
                end
            end
        end
    end)
end)

RegisterHook("/Script/Engine.GameplayStatics:OpenLevel",
    function(_, contextParam, mapParam, _, optionsParam)
        if not armed then
            return
        end
        local ok, err = pcall(function()
            local context = contextParam:get()
            local source = context and context:IsValid() and context:GetFullName() or "<none>"
            local map = mapParam:get():ToString()
            local options = optionsParam:get():ToString()
            log("OpenLevel " .. map .. " options='" .. options .. "' from " .. source)
            if map:find("MenuLvl", 1, true) then
                return
            end
            local separator = options == "" and "" or "?"
            if not options:find("listen", 1, true) then
                optionsParam:set(options .. separator .. "listen")
            end
            log("Added listen for Steam host on " .. map)
        end)
        if not ok then
            log(tostring(err))
        end
    end)

log("Loaded. Steam host: every mission opens for the friend (new game, loaded save, next map); F3 reports map and drivers.")
