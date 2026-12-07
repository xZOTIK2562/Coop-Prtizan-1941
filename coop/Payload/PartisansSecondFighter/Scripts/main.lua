-- Partisans 1941 co-op. Mirror mode (default): each player runs the same mission with their own squad, the host's
-- enemies drive player 2's, and each squad is shown in the other game as copies (see the world section).
-- Join mode: the host hands fighters over to player 2, player 2 gives them orders; every order is executed on the
-- host through the fighter's own AddNewAction / ClearActionQueue, and the host sends the positions back.
local helpers = require("UEHelpers")
local role = "__CONTROL_ROLE__"
local mailbox = "__CONTROL_DIRECTORY__"
local maxSlots = 6
local stepLength = 500
local steps = { N = { 0, -stepLength }, S = { 0, stepLength }, W = { -stepLength, 0 }, E = { stepLength, 0 } }
local moveLocation = "Location_6_561909B34832DD558DB389AC6602BA9A"
local doubleClick = "WasDoubleClick_13_E72EEE144E1DEBEE7660B5A08D858B67"
local paths = {
    incoming = mailbox .. "/incoming.txt",
    outgoing = mailbox .. "/outgoing.txt",
    state = mailbox .. "/state.txt",
    receipt = mailbox .. "/receipt.txt",
    peerState = mailbox .. "/peer-state.txt",
    presence = mailbox .. "/presence.txt",
    world = mailbox .. "/world.txt",
    peerWorld = mailbox .. "/peer-world.txt",
}

local function log(message)
    print("[PartisansSecondFighter] " .. message .. "\n")
end
local showEvent -- the HUD's event line, set in the HUD section (used earlier by the world code)

-- Controls. Change the keys here if they clash with something. Each entry: key name and optional
-- modifiers ("SHIFT", "CONTROL", "ALT"). Key names: https://docs.ue4ss.com/lua-api/table-definitions/key.html
local controls = {
    -- host, join mode (in mirror mode only with share.squad below)
    handOver   = { "F5" },                         -- hand the selected fighters to player 2
    takeBack   = { "F6" },                         -- take back the selected fighters (nothing selected: all)
    -- player 2
    move       = { "RIGHT_MOUSE_BUTTON" },         -- go to the point under the cursor
    addToRoute = { "RIGHT_MOUSE_BUTTON", "SHIFT" },-- add the point to the route
    stop       = { "DEL" },                        -- stop and clear the route
    pickAll    = { "ZERO" },                       -- orders go to all handed-over fighters
    pick       = { "ONE", "TWO", "THREE", "FOUR", "FIVE", "SIX" }, -- pick or unpick fighter 1..6
    -- both
    hud        = { "F8" },                         -- show or hide the co-op panel
    scan       = { "F7" },                         -- write the enemy/objective scan file
    -- Not F9: that is the game's quick load (1.7.2 used it, and pressing it reloaded the mission for both players).
    -- F5 is also the game's quick save. In mirror mode it is left to the game (since 1.8.1, see share.squad).
    skipIntro  = { "SPACE", "RETURN", "ESCAPE", "LEFT_MOUSE_BUTTON" }, -- each of these skips the logos at start
}

-- What the two games share in mirror mode besides positions and deaths. Set a line to false if it causes trouble.
local share = {
    enemyDamage = true,   -- damage to enemies, both ways (a hit in one game hits the same enemy in the other)
    alert       = true,   -- an alert in the host's game starts in player 2's game too
    articy      = true,   -- Articy global variables (dialogue, quest and tutorial flags): kept equal, host first
    questLog    = true,   -- log the quest keepers' state changes (read only; to sync quests in the next step)
    restart     = true,   -- when the host restarts the mission, player 2's game restarts it too
    stance      = true,   -- a copy of the other player's fighter crouches, takes cover and hides like the real one
    -- The story (1.8.2, see the story section): replayed in the other game only once the two worlds are paired.
    quests      = true,   -- a quest stage finished in one game is finished in the other (ForceFinishQuest)
    failure     = true,   -- a lost mission (death screen) in one game brings up the death screen in the other
    triggers    = true,   -- save points and dialogue triggers one player set off are set off in the other game
    cutscenes   = true,   -- a cutscene started in one game starts in the other; while it runs, no copies there
    cutsceneSkip = true,  -- a cutscene one player skips is skipped in the other game too
    warn        = true,   -- player 2 is warned when an enemy in the host's game notices one of their fighters
    -- 1.8.3:
    fog         = true,   -- the other player's fighters (their copies here) clear the fog of war here too
    look        = true,   -- player 2's copies of the host's enemies look where the host's enemies look (their cone)
    -- 1.9.0:
    doors       = true,   -- a door opened in one game opens in the other
    pause       = true,   -- the tactical pause is shared: a pause set or lifted in one game is set or lifted in the other
    health      = true,   -- a copy of the other player's fighter has that fighter's health
    -- 1.9.1 (players, 7 December: "not each their own squad"): one squad, the host's. Once the two games are paired
    -- in a mission, every fighter of the host's squad in the mission is player 2's too, without a key: both players
    -- order any of them (player 2's orders run in the host's game, the last order wins), and player 2's own fighters
    -- follow the host's. Off: each player leads their own squad, as in 1.8.1-1.9.0.
    commonSquad = true,
    -- F5 hands the host's selected fighters to player 2 (one shared squad, the host's). Off since 1.8.1: each player
    -- leads their own squad, and F5 is only the game's quick save. The join mode always hands fighters over.
    squad       = false,
}

-- "mirror" (each player runs the mission, see the world section) or "join"; Launch.ps1 fills it in.
local coopMode = "__COOP_MODE__"
if coopMode ~= "join" then coopMode = "mirror" end
-- Shared squad (mirror mode only). Until the host hands fighters over, each player leads their own squad. Once
-- the host presses F5, there is one squad until the mission is restarted: the host's. Player 2's own fighters
-- follow the host's (puppets), and player 2's orders for the handed-over fighters run in the host's game through
-- AddNewAction. The host announces it in world.txt ("Y shared <assignment>", "O <slot> <fighter>").
local shared = { on = false, owners = {}, generation = nil, logged = {} }
-- F5/F6 hand fighters over in the join mode, and in mirror mode only with share.squad.
function shared.handsOver() return coopMode == "join" or share.squad end
-- One squad in mirror mode: by a key (share.squad, 1.8.0) or by itself (share.commonSquad, 1.9.1).
function shared.allowed() return share.squad or share.commonSquad end
-- Sync checks (see the sync check section): filled in there, asked for earlier (alert, death, handover).
local checks = { number = 0, lastSecond = 0, wanted = nil, wantedAt = 0, described = false, health = {}, speed = nil }

local function bind(key, callback, shift)
    if key == nil then return end
    local modifiers = {}
    if type(shift) == "table" then modifiers = shift elseif shift then modifiers = { ModifierKey.SHIFT } end
    local register = #modifiers == 0 and function(k, _, cb) return RegisterKeyBind(k, cb) end or RegisterKeyBind
    local ok, err = pcall(register, key, modifiers, function()
        ExecuteInGameThread(function()
            local done, failure = pcall(callback)
            if not done then log(tostring(failure)) end
        end)
    end)
    if not ok then log("Key bind failed: " .. tostring(err)) end
end

local function read(path)
    local file = io.open(path, "rb")
    local value = file and file:read(256)
    if file then file:close() end
    return value
end

local function write(path, value, replace)
    local temporary = path .. ".tmp"
    local file = assert(io.open(temporary, "wb"))
    assert(file:write(value))
    assert(file:close())
    if replace then os.remove(path) end
    local ok = os.rename(temporary, path)
    if not ok then os.remove(temporary) end
    return ok
end

local function partisanController()
    local world = helpers.GetWorld()
    local controller = helpers.GetPlayerController()
    if not world or not world:IsValid() or not controller or not controller:IsValid()
        or not controller:GetFullName():find("BP_PartisanController_C", 1, true) then
        return nil, world
    end
    return controller, world
end

local function parseSlots(text)
    if text == "*" then return nil end
    local list = {}
    for slot in text:gmatch("%d") do list[#list + 1] = tonumber(slot) end
    return list
end

-- ---------------------------------------------------------------- host --
local assignment = { generation = 0, fighters = {}, world = nil }

local function assignedCount()
    local count = 0
    for _ in pairs(assignment.fighters) do count = count + 1 end
    return count
end

local function validateAssignment()
    if assignedCount() == 0 then return end
    local world = helpers.GetWorld()
    if not world or not world:IsValid() or world:GetAddress() ~= assignment.world then
        assignment.fighters = {}
        assignment.generation = assignment.generation + 1
        log("Fighters released after map change.")
        return
    end
    for slot, fighter in pairs(assignment.fighters) do
        if not fighter.actor:IsValid() then
            assignment.fighters[slot] = nil
            log("Fighter " .. slot .. " (" .. fighter.name .. ") is no longer available.")
        end
    end
end

local function handOverSelected()
    local controller, world = partisanController()
    if not controller then error("Open a mission and select the fighters to hand over") end
    local selection = controller.SelectedPartisans
    if #selection == 0 then error("Select one or more fighters first") end
    validateAssignment()
    if assignedCount() == 0 then assignment.world = world:GetAddress() end
    local added = 0
    for index = 1, #selection do
        local actor = selection[index]
        if actor and actor:IsValid() then
            local name = actor:GetFullName()
            local known = false
            for _, fighter in pairs(assignment.fighters) do
                if fighter.name == name then known = true end
            end
            if not known then
                local free
                for slot = 1, maxSlots do
                    if not free and not assignment.fighters[slot] then free = slot end
                end
                if not free then
                    log("Player 2 already has " .. maxSlots .. " fighters.")
                    break
                end
                assignment.fighters[free] = { actor = actor, name = name }
                added = added + 1
                log("Fighter " .. free .. " handed to player 2: " .. name)
            end
        end
    end
    if added > 0 then assignment.generation = assignment.generation + 1 end
    log("Player 2 now controls " .. assignedCount() .. " fighter(s), assignment " .. assignment.generation)
    if added > 0 then checks.want("handover") end
    if added > 0 and coopMode == "mirror" and not shared.on then
        shared.on = true
        log("Shared squad: from now until the mission restarts both games show the host's squad; player 2's own fighters follow it")
    end
end

local function releaseFighters()
    local controller = partisanController()
    local selection = controller and controller.SelectedPartisans or {}
    local released = 0
    -- With handed-over fighters selected, take back only those; otherwise take back everyone.
    for index = 1, #selection do
        local actor = selection[index]
        local name = actor and actor:IsValid() and actor:GetFullName()
        for slot, fighter in pairs(assignment.fighters) do
            if fighter.name == name then
                assignment.fighters[slot] = nil
                released = released + 1
            end
        end
    end
    if released == 0 then
        released = assignedCount()
        assignment.fighters = {}
    end
    if released > 0 then assignment.generation = assignment.generation + 1; checks.want("handover") end
    log("Took back " .. released .. " fighter(s). Player 2 keeps " .. assignedCount() .. ".")
end

local function moveTo(actor, queued, x, y, z)
    actor:AddNewAction(queued, 1, { [moveLocation] = { X = x, Y = y, Z = z }, [doubleClick] = false }, false, 0)
end

-- Every order of player 2 goes through these stages, each logged with the order number from the bridge:
-- received -> accepted or rejected (stale assignment, fighter not handed over, bad command) -> passed to the
-- game (AddNewAction / ClearActionQueue) -> moving -> reached the point, stopped short, or never started.
local orderBook = { watch = {}, tick = 0.15 } -- slot -> { serial, name, target, queue, ticks, moved, still, last }
function orderBook.short(actor)
    local ok, name = pcall(function() return actor:GetClass():GetFName():ToString() end)
    if not ok or type(name) ~= "string" then
        ok, name = pcall(function() return actor:GetFullName():match("^(%S+)") end)
    end
    name = ok and type(name) == "string" and name or "?"
    return (name:gsub("^BP_Partisan_", ""):gsub("_C$", ""))
end

function orderBook.track(slot, actor, serial, queued, x, y, z)
    local point = { X = x, Y = y, Z = z, serial = serial }
    local current = orderBook.watch[slot]
    if queued and current then
        current.queue[#current.queue + 1] = point
        return
    end
    orderBook.watch[slot] = { serial = serial, name = orderBook.short(actor), target = point, queue = {}, ticks = 0,
        moved = false, still = 0, last = actor:K2_GetActorLocation() }
end

function orderBook.check()
    for slot, watch in pairs(orderBook.watch) do
        local fighter = assignment.fighters[slot]
        if not fighter or not fighter.actor:IsValid() then
            log(string.format("Order %d: %s is no longer handed over or is gone, the order is over", watch.serial, watch.name))
            orderBook.watch[slot] = nil
        else
            local position = fighter.actor:K2_GetActorLocation()
            watch.ticks = watch.ticks + 1
            local step = (position.X - watch.last.X) ^ 2 + (position.Y - watch.last.Y) ^ 2
            watch.last = position
            if step > 5 * 5 then
                if not watch.moved then log(string.format("Order %d: %s is moving", watch.serial, watch.name)) end
                watch.moved, watch.still = true, 0
            else
                watch.still = watch.still + 1
            end
            local target = watch.target
            local distance = math.sqrt((position.X - target.X) ^ 2 + (position.Y - target.Y) ^ 2)
            local seconds = watch.ticks * orderBook.tick
            local finished
            if distance <= 150 then
                log(string.format("Order %d: %s reached the point in %.1f s", target.serial, watch.name, seconds))
                finished = true
            elseif not watch.moved and watch.ticks == 20 then
                log(string.format("Order %d: %s did not start moving in 3 s (%d away from the point)", target.serial, watch.name, math.floor(distance)))
            elseif watch.moved and watch.still >= 34 then
                log(string.format("Order %d: %s stopped %d away from the point after %.1f s", target.serial, watch.name, math.floor(distance), seconds))
                finished = true
            elseif watch.ticks >= 600 then
                log(string.format("Order %d: %s did not reach the point in 90 s (%d away)", target.serial, watch.name, math.floor(distance)))
                finished = true
            end
            if finished then
                local nextPoint = table.remove(watch.queue, 1)
                if nextPoint then
                    watch.target, watch.ticks, watch.moved, watch.still = nextPoint, 0, false, 0
                else
                    orderBook.watch[slot] = nil
                end
            end
        end
    end
end

local function apply(target, command, serial)
    serial = tonumber(serial) or 0
    validateAssignment()
    if assignedCount() == 0 then return "unassigned" end
    if target ~= tostring(assignment.generation) then return "stale" end
    local kind, slotText, rest = command:match("^(%u+):([%d,%*]+):?(.*)$")
    if not kind then return "error" end
    local slots = parseSlots(slotText)
    local actors, actorSlots = {}, {}
    for slot = 1, maxSlots do
        local wanted = slots == nil
        for _, value in ipairs(slots or {}) do if value == slot then wanted = true end end
        if wanted and assignment.fighters[slot] then
            actors[#actors + 1] = assignment.fighters[slot].actor
            actorSlots[#actorSlots + 1] = slot
        end
    end
    if #actors == 0 then return "unassigned" end
    local names = {}
    for index, actor in ipairs(actors) do names[index] = orderBook.short(actor) end
    if kind == "X" then
        for index, actor in ipairs(actors) do
            actor:ClearActionQueue()
            orderBook.watch[actorSlots[index]] = nil
        end
        log(string.format("Order %d: passed to the game: route cleared for %s", serial, table.concat(names, ", ")))
    elseif kind == "M" or kind == "MQ" then
        local x, y, z = rest:match("^(%-?%d+):(%-?%d+):(%-?%d+)$")
        if not x then return "error" end
        x, y, z = tonumber(x), tonumber(y), tonumber(z)
        -- Spread a group around the point so the fighters do not all stand in one spot.
        for index, actor in ipairs(actors) do
            local ring = index == 1 and 0 or 120
            local angle = (index - 2) * (2 * math.pi / math.max(#actors - 1, 1))
            local px, py = x + ring * math.cos(angle), y + ring * math.sin(angle)
            moveTo(actor, kind == "MQ", px, py, z)
            orderBook.track(actorSlots[index], actor, serial, kind == "MQ", px, py, z)
        end
        log(string.format("Order %d: passed to the game: %s %s to %d,%d", serial, table.concat(names, ", "),
            kind == "MQ" and "adds a route point" or "goes", x, y))
    else
        local queued = #kind == 2 and kind:sub(1, 1) == "Q"
        local delta = steps[kind:sub(-1)]
        if not delta then return "error" end
        for index, actor in ipairs(actors) do
            local location = actor:K2_GetActorLocation()
            moveTo(actor, queued, location.X + delta[1], location.Y + delta[2], location.Z)
            orderBook.track(actorSlots[index], actor, serial, queued, location.X + delta[1], location.Y + delta[2], location.Z)
        end
        log(string.format("Order %d: passed to the game: %s step %s", serial, table.concat(names, ", "), kind))
    end
    return "submitted"
end

local function hostTick()
    validateAssignment()
    pcall(orderBook.check)
    local state = "-"
    if assignedCount() > 0 then
        local parts = { tostring(assignment.generation) }
        for slot = 1, maxSlots do
            local fighter = assignment.fighters[slot]
            if fighter then
                local position = fighter.actor:K2_GetActorLocation()
                parts[#parts + 1] = string.format("%d:%d:%d:%d", slot,
                    math.floor(position.X + 0.5), math.floor(position.Y + 0.5), math.floor(position.Z + 0.5))
            end
        end
        state = table.concat(parts, " ")
    end
    if state ~= orderBook.lastState and write(paths.state, state, true) then orderBook.lastState = state end

    if orderBook.pendingReceipt then
        if write(paths.receipt, orderBook.pendingReceipt, false) then orderBook.pendingReceipt = nil end
        return
    end
    local claimed = paths.incoming .. ".reading"
    if not os.rename(paths.incoming, claimed) then return end
    local message = read(claimed)
    os.remove(claimed)
    if not message then return end
    local client, serial, target, command = message:match("^(%x+) (%d+) (%d+) (%S+)$")
    if not client then return end
    log(string.format("Order %s received: %s (assignment %s, current %d)", serial, command, target, assignment.generation))
    local ok, result = pcall(apply, target, command, serial)
    if not ok then log(tostring(result)); result = "error" end
    orderBook.pendingReceipt = client .. " " .. serial .. " " .. result
    if write(paths.receipt, orderBook.pendingReceipt, false) then orderBook.pendingReceipt = nil end
    local verdicts = { submitted = "accepted", stale = "rejected: it was given for an older handover",
        unassigned = "rejected: these fighters are not handed over", error = "rejected: the command is broken" }
    log(string.format("Order %s %s", serial, verdicts[result] or result))
end

-- One fighter, two players: a handed-over fighter obeys the newest order, whoever gave it. The host's own right
-- click on such a fighter is noted (log and a hint), and the order of player 2 that it replaced stops being watched.
function orderBook.hostOrder()
    if assignedCount() == 0 then return end
    local controller = partisanController()
    if not controller then return end
    local selection = controller.SelectedPartisans
    local names, replaced = {}, 0
    for index = 1, #selection do
        local actor = selection[index]
        local full = actor and actor:IsValid() and actor:GetFullName()
        for slot, fighter in pairs(assignment.fighters) do
            if full and fighter.name == full then
                names[#names + 1] = orderBook.short(actor)
                local watch = orderBook.watch[slot]
                if watch then
                    replaced = replaced + 1
                    log(string.format("Order %d: replaced by the host's own order", watch.target.serial))
                    orderBook.watch[slot] = nil
                end
            end
        end
    end
    -- In the common squad (1.9.1) every fighter is player 2's too: only an order of player 2 still running is news.
    if #names > 0 and (shared.handsOver() or replaced > 0) then
        log("Conflict: the host gave its own order to handed-over " .. table.concat(names, ", ") .. "; the newest order wins")
        if showEvent then
            showEvent(shared.handsOver() and "Этот боец у друга: твой приказ заменил его приказ (выполняется последний)"
                or "Твой приказ заменил приказ друга (выполняется последний)")
        end
    end
end

-- -------------------------------------------------------------- client --
local chosen = {}   -- slots player 2 is ordering right now; empty = all handed-over fighters

-- The bridge replaces peer-state.txt twice a second; a read at that very moment fails on Windows. In a joined
-- game in 1.3 that made the panel say "the host took all fighters" for half a second and a click in that moment
-- was lost ("Waiting for the host to hand over fighters"). A failed read keeps the last state for 3 seconds.
local lastHostState = { state = nil, at = 0 }
local function hostState()
    local text = read(paths.peerState)
    if not text then
        if lastHostState.state and os.time() - lastHostState.at <= 3 then return lastHostState.state end
        return nil
    end
    local hostId, generation, rest = text:match("^Host state (%x+) (%d+) ?(.*)$")
    if not hostId then lastHostState.state = nil; return nil end
    local fighters, count = {}, 0
    for slot, x, y, z in rest:gmatch("([1-6]):(%-?%d+):(%-?%d+):(%-?%d+)") do
        fighters[tonumber(slot)] = { X = tonumber(x), Y = tonumber(y), Z = tonumber(z) }
        count = count + 1
    end
    lastHostState.state, lastHostState.at = { host = hostId, generation = generation, fighters = fighters, count = count }, os.time()
    return lastHostState.state
end

local function slotText()
    local list = {}
    for slot = 1, maxSlots do
        if chosen[slot] then list[#list + 1] = tostring(slot) end
    end
    return #list == 0 and "*" or table.concat(list, ",")
end

local function inMission()
    local world = helpers.GetWorld()
    return world and world:IsValid() and not world:GetFullName():find("/Game/GameMap/Menu/MenuLvl", 1, true)
end

-- Orders wait here until the bridge has taken the previous one (it takes the next only after the host's answer),
-- so quick Shift+right clicks are not lost. A new move or stop for the same fighters makes their older waiting
-- orders pointless: those are dropped. Orders waiting for more than 10 s or given for an older handover too.
local outbox = { pending = {}, number = 0 }
function outbox.covers(new, old) -- does an order for the slots `new` replace one for the slots `old`?
    if new == "*" then return true end
    if old == "*" then return false end
    for slot in old:gmatch("%d") do
        if not new:find(slot, 1, true) then return false end
    end
    return true
end
function outbox.flush()
    while #outbox.pending > 0 do
        if read(paths.outgoing) then return end -- the bridge has not taken the previous order yet
        local state = hostState()
        if not state then return end
        local order = table.remove(outbox.pending, 1)
        if order.generation ~= state.generation then
            log(string.format("Order #%d %s dropped: the host changed the handed-over fighters", order.number, order.command))
        elseif os.time() - order.at > 10 then
            log(string.format("Order #%d %s dropped: the bridge did not take it in 10 s", order.number, order.command))
        else
            write(paths.outgoing, state.host .. " " .. state.generation .. " " .. order.command, true)
            log(string.format("Order #%d handed to the bridge: %s (handover %s)", order.number, order.command, state.generation))
            return
        end
    end
end

local function send(command)
    if not inMission() then error("Join the mission before giving orders") end
    local state = hostState()
    if not state then error("Waiting for the host to hand over fighters") end
    outbox.number = outbox.number + 1
    local kind, slots = command:match("^(%u+):([^:]+)")
    if kind == "M" or kind == "X" then
        local keep = {}
        for _, order in ipairs(outbox.pending) do
            if outbox.covers(slots, order.slots) then
                log(string.format("Order #%d %s dropped: order #%d replaces it", order.number, order.command, outbox.number))
            else
                keep[#keep + 1] = order
            end
        end
        outbox.pending = keep
    end
    if #outbox.pending >= 16 then
        local order = table.remove(outbox.pending, 1)
        log(string.format("Order #%d %s dropped: too many orders waiting", order.number, order.command))
    end
    outbox.pending[#outbox.pending + 1] = { number = outbox.number, command = command, slots = slots or "*",
        generation = state.generation, at = os.time() }
    log(string.format("Order #%d given: %s", outbox.number, command))
    outbox.flush()
end

local function cursorPoint()
    local controller = helpers.GetPlayerController()
    if not controller or not controller:IsValid() then error("No player controller") end
    local hit = {}
    controller:GetHitResultUnderCursorByChannel(0, false, hit)
    local point = hit.ImpactPoint or hit.Location
    if point then
        local x, y, z = point.X, point.Y, point.Z
        if x and (x ~= 0 or y ~= 0 or z ~= 0) then return x, y, z end
    end
    return nil
end

local quietAt = {}
local function quiet(key, message) -- the same hint at most once per 10 s
    if os.time() - (quietAt[key] or 0) >= 10 then quietAt[key] = os.time(); log(message) end
end

-- Which handed-over fighters an order is for. In a shared squad: the fighters player 2 selected in the game
-- (each one is the host's fighter it follows); otherwise the ones picked with 1..6 (none picked: all).
-- outbox.selected is set in the world section: it returns the slots and how many selected fighters stay the host's.
local function orderSlots()
    if shared.on and outbox.selected then
        local slots, hostOnly = outbox.selected()
        if #slots > 0 then return table.concat(slots, ",") end
        if hostOnly > 0 then
            quiet("hostOnly", "Order ignored: the selected fighters are the host's, not handed over")
            if showEvent then
                showEvent(share.commonSquad and not shared.handsOver() and "Этих бойцов нет в общем отряде: хост держит их в лагере"
                    or "Эти бойцы у хоста. Попроси передать их (F5) или выбери своих")
            end
            return nil
        end
    end
    return slotText()
end

local function moveToCursor(queued)
    -- Right click also works in menus and before the host hands over fighters: stay silent there.
    if not inMission() then return end
    -- In mirror mode player 2 leads its own squad with the game's own clicks: no hint for every click.
    if not hostState() then
        if coopMode == "mirror" then return end
        return quiet("wait", "Right click ignored: the host has not handed over fighters yet")
    end
    local slots = orderSlots()
    if not slots then return end
    local x, y, z = cursorPoint()
    if not x then return quiet("cursor", "Right click ignored: nothing under the cursor") end
    send(string.format("%s:%s:%d:%d:%d", queued and "MQ" or "M", slots,
        math.floor(x + 0.5), math.floor(y + 0.5), math.floor(z + 0.5)))
end

local function toggle(slot)
    chosen[slot] = not chosen[slot] or nil
    log("Player 2 orders fighters: " .. slotText())
end


local function inMissionWorld()
    local world = helpers.GetWorld()
    return world and world:IsValid() and not world:GetFullName():find("/Game/GameMap/Menu/MenuLvl", 1, true)
end

-- ---------------------------------------------------------------- world --
-- Two ways to play together (chosen in the launcher):
--  * "mirror" (default): each player runs their own game of the same mission, with their own living squad,
--    quests and hints. The host is the authority over enemies: player 2's enemies follow the host's (AI off,
--    same positions, killed when the host's die), and a kill made by player 2 is sent to the host. Each
--    player's squad is shown in the other game as a copy, so both Zorins are visible to both players.
--  * "join": player 2 joins the host's game through the engine. The host's world is copied to player 2.
-- Every ~300 ms each side writes world.txt; the bridge streams it, the other side reads peer-world.txt.
-- Lines: "M <map>", "C <class> <class path>", "<kind> <name> x y z yaw alive hp <class>" with kind
-- P = partisan, E = enemy, N = anyone else, and "K <name>" = player 2 killed this enemy of the host.
-- "B <n> <function>": the host pressed a button on its death screen (n counts the presses, the function is the
-- button's event in the death screen widget); player 2's game presses the same button on its own death screen.
local ROLE_AUTHORITY = 3
local lifeProbe = {}      -- class name -> { name = property, kind = "dead" | "alive" | "health" } or false
local classChains = {}    -- class name -> { [ancestor class name] = true }
local lifeCandidates = {
    { "bIsDead", "dead" }, { "IsDead", "dead" }, { "bDead", "dead" }, { "Dead", "dead" }, { "isDead", "dead" },
    { "bIsAlive", "alive" }, { "IsAlive", "alive" }, { "Alive", "alive" }, { "bAlive", "alive" },
    { "Health", "health" }, { "CurrentHealth", "health" }, { "HP", "health" }, { "HitPoints", "health" },
}

local function className(actor)
    local ok, name = pcall(function() return actor:GetClass():GetFName():ToString() end)
    return ok and name or "?"
end

local function chainOf(actor)
    local name = className(actor)
    local chain = classChains[name]
    if not chain then
        chain = {}
        pcall(function()
            local class = actor:GetClass()
            while class and class:IsValid() do
                chain[class:GetFName():ToString()] = true
                class = class:GetSuperStruct()
            end
        end)
        classChains[name] = chain
    end
    return chain
end
local function isPartisan(actor) return chainOf(actor).BP_Partisan_C == true end
local function isEnemy(actor) return chainOf(actor).BP_Enemy_C == true end
local function kindOf(actor) return isPartisan(actor) and "P" or isEnemy(actor) and "E" or "N" end
local function ignoredClass(name) return name:find("Cinematic", 1, true) or name:find("Render_Character", 1, true) end

-- Death: the game's own Death function (hooked), a known property, or a fall (ragdoll with movement off).
local function ragdolled(actor)
    local ok, value = pcall(function() return actor.Mesh:IsSimulatingPhysics(FName("None")) end)
    if ok and type(value) == "boolean" then return value end
    ok, value = pcall(function() return actor.Mesh:IsSimulatingPhysics() end)
    return ok and value == true
end

local function fallen(actor)
    local ok, mode = pcall(function() return actor.CharacterMovement.MovementMode end)
    return ok and tonumber(mode) == 0 and ragdolled(actor)
end

local function fname(actor)
    local ok, name = pcall(function() return actor:GetFName():ToString() end)
    return ok and name or nil
end

local deaths = {}         -- local actor name -> true once the game ran Death for it
local onPartisanDamage   -- set by the world section: (actor, damage)
local onEnemyDamage      -- set by the world section: (actor, damage)
local onAlert            -- set by the world section: (game state, first parameter)
local function rare(key, seconds, message) -- the same diagnostic line at most once per `seconds`
    key = "rare:" .. key -- kept with quiet's times (the main chunk has no room for another local, see fog)
    if os.time() - (quietAt[key] or 0) >= seconds then quietAt[key] = os.time(); log(message) end
end
local gameHooks = { tries = 0, done = {} }
local hookList = {
    { "/Game/BluePrints/CoreClasses/Core_Character.Core_Character_C:Death", "death" },
    { "/Game/BluePrints/CoreClasses/Character/BP_Enemy.BP_Enemy_C:Death", "death" },
    { "/Game/BluePrints/CoreClasses/Character/BP_Partisan.BP_Partisan_C:Death", "death" },
    { "/Game/BluePrints/CoreClasses/Character/BP_Partisan.BP_Partisan_C:ReceivePointDamage", "damage" },
    { "/Game/BluePrints/CoreClasses/Character/BP_Enemy.BP_Enemy_C:ReceivePointDamage", "enemyDamage" },
    { "/Game/BluePrints/GameModes/Partisans/GameStates/Partisans_GameState.Partisans_GameState_C:CallAlertStarted", "alert" },
    -- 1.9.0: the tactical pause (SetPause(IsSet, IsForce)), see story.onPause.
    { "/Game/BluePrints/CoreClasses/NewController/BP_PartisanController.BP_PartisanController_C:SetPause", "pause" },
}
local function hookGame()
    if gameHooks.tries >= 5 then return end
    gameHooks.tries = gameHooks.tries + 1
    local hooked = 0
    for _, item in ipairs(hookList) do
        local path, kind = item[1], item[2]
        if not gameHooks.done[path] then
            local function handler(context, first, second)
                local ok, actor = pcall(function() return context:get() end)
                if not ok or not actor then return end
                if kind == "death" then
                    local name = fname(actor)
                    if name and not deaths[name] then
                        deaths[name] = true
                        log("Death: " .. name)
                        checks.want("death")
                    end
                elseif kind == "damage" then
                    local got, damage = pcall(function() return first:get() end)
                    if got and type(damage) == "number" and onPartisanDamage then onPartisanDamage(actor, damage) end
                elseif kind == "enemyDamage" then
                    local got, damage = pcall(function() return first:get() end)
                    if got and type(damage) == "number" and onEnemyDamage then onEnemyDamage(actor, damage) end
                elseif kind == "alert" then
                    -- Its parameter is not read: reading parameters of game functions of unknown shape crashed
                    -- UE4SS in 1.6.0 (quest functions). Player 2's game starts its alert without one.
                    rare("alert", 5, "Alert started in this game (" .. role .. ")")
                    if onAlert then onAlert(actor, nil) end
                elseif kind == "pause" then
                    -- Its shape is known (the scan: BoolProperty IsSet, BoolProperty IsForce).
                    local gotSet, isSet = pcall(function() return first:get() end)
                    local gotForce, isForce = pcall(function() return second:get() end)
                    if gotSet and gameHooks.onPause then gameHooks.onPause(isSet == true, gotForce and isForce == true) end
                end
            end
            gameHooks.done[path] = pcall(RegisterHook, path, handler)
            if not gameHooks.done[path] and kind == "pause" then
                -- The controller's blueprint may sit elsewhere in this build: its path as the running game names it.
                local controller = partisanController()
                local full
                if controller then pcall(function() full = controller:GetClass():GetFullName() end) end
                local real = full and full:match("^%S+ (/%S+)$")
                if real and real .. ":SetPause" ~= path then
                    gameHooks.done[path] = pcall(RegisterHook, real .. ":SetPause", handler)
                    if gameHooks.done[path] then log("Pause hook: " .. real .. ":SetPause") end
                end
            end
        end
        if gameHooks.done[path] then hooked = hooked + 1 end
    end
    if hooked == #hookList then gameHooks.tries = 5 end
    log("Game hooks: " .. hooked .. " of " .. #hookList)
end

local function lifeOf(actor, name)
    if deaths[name] then return 0, 0 end
    local class = className(actor)
    local probe = lifeProbe[class]
    if probe == nil then
        probe = false
        for _, candidate in ipairs(lifeCandidates) do
            local ok, value = pcall(function() return actor[candidate[1]] end)
            if ok and (type(value) == "boolean" or type(value) == "number") then
                probe = { name = candidate[1], kind = candidate[2] }
                break
            end
        end
        lifeProbe[class] = probe
        log("Life state of " .. class .. ": " .. (probe and (probe.name .. " (" .. probe.kind .. ")") or "Death hook or fall"))
    end
    if not probe then return fallen(actor) and 0 or 1, -1 end
    local ok, value = pcall(function() return actor[probe.name] end)
    if not ok then return 1, -1 end
    if probe.kind == "dead" then return value and 0 or 1, -1 end
    if probe.kind == "alive" then return value and 1 or 0, -1 end
    return (value or 0) > 0 and 1 or 0, math.floor(value or 0)
end

local classPaths = {}     -- class name -> "/Game/....BP_X_C", so the other side can create a copy
local function classPath(actor)
    local name = className(actor)
    if classPaths[name] == nil then
        local ok, full = pcall(function() return actor:GetClass():GetFullName() end)
        classPaths[name] = ok and full and full:match("%s(/%S+)$") or false
    end
    return name, classPaths[name]
end

local function mapPath()
    local ok, full = pcall(function() return helpers.GetWorld():GetFullName() end)
    return ok and full and full:match("(/%S+)$") or "?"
end
-- The same mission loaded again (restart after death, a save) is a new world with new characters that reuse
-- the old names: everything bound to the old one must be forgotten.
local function worldKey(map)
    local ok, address = pcall(function() return helpers.GetWorld():GetAddress() end)
    return map .. "#" .. (ok and tostring(address) or "?")
end
local function shortMap(path) return path and (path:match("([^/.]+)$") or path) or "?" end

local function gameplayStatics()
    return helpers.GetGameplayStatics and helpers.GetGameplayStatics() or StaticFindObject("/Script/Engine.Default__GameplayStatics")
end

local function stopLocalAi(actor)
    pcall(function()
        local controller = actor.Controller
        if controller and controller:IsValid() then
            pcall(function() controller:StopMovement() end)
            pcall(function() controller.BrainComponent:StopLogic("PartisansCoop") end)
        end
    end)
end

local function setHidden(actor, hidden)
    pcall(function() actor:SetActorHiddenInGame(hidden) end)
    pcall(function() actor:SetActorEnableCollision(not hidden) end)
end

-- Pose of a fighter, sent next to its position ("T <name> <values>") so that its copy in the other game shows the
-- same thing to that game's enemies. In 1.8.0 player 2's Zorin hid behind a crate, while its copy in the host's
-- game stood upright on the other side of the crate: the host's enemies spotted the copy, and the alert failed the
-- mission for both. Values in this order: the engine's crouch, the game's TypeState and HideoutPointState (cover),
-- PartisanActivityState and IsBattle (sent and logged only), hidden. "-" when the fighter has no such field.
local pose = {
    fields = { "bIsCrouched", "TypeState", "HideoutPointState", "PartisanActivityState", "IsBattle", "bHidden" },
    labels = { "crouched", "TypeState", "HideoutPointState", "PartisanActivityState", "IsBattle", "hidden" },
    failed = {},
}
function pose.of(actor)
    local values = {}
    for index, field in ipairs(pose.fields) do
        local ok, value = pcall(function() return actor[field] end)
        if ok and type(value) == "boolean" then values[index] = value and "1" or "0"
        elseif ok and math.type(value) then values[index] = tostring(math.floor(value))
        else values[index] = "-" end
    end
    -- 1.8.2: the walking speed goes with it (not logged as a pose change). The copy walked at its own speed while
    -- the real fighter sneaked, ran to catch up and stopped, and the host's enemies noticed it again and again.
    local speed = "-"
    pcall(function() speed = tostring(math.floor(actor.CharacterMovement.MaxWalkSpeed + 0.5)) end)
    values[#pose.fields + 1] = speed
    -- 1.9.0: the health (see checks.healthOf; "-" while no health number is known), for the copy to take it.
    local health = -1
    if share.health then pcall(function() health = checks.healthOf(actor) end) end
    values[#pose.fields + 2] = health >= 0 and tostring(health) or "-"
    return values
end
-- Six values from 1.8.1, seven (with the speed) from 1.8.2, eight (with the health) from 1.9.0.
function pose.parse(text)
    local values = {}
    for value in text:gmatch("%S+") do values[#values + 1] = value end
    return #values >= #pose.fields and values or nil
end
-- "crouched 0 -> 1, HideoutPointState 0 -> 2"
function pose.changes(before, after)
    local list = {}
    for index, label in ipairs(pose.labels) do
        if before[index] ~= after[index] then list[#list + 1] = label .. " " .. before[index] .. " -> " .. after[index] end
    end
    return table.concat(list, ", ")
end
-- The copy takes the pose the other game sent: crouch through the engine, TypeState and HideoutPointState set as
-- they are, hidden through the engine (collision stays, or the copy would fall through the floor). Returns what
-- was done; nothing when the copy already has that pose.
function pose.apply(entry, wanted)
    local actor, done = entry.actor, {}
    local have = pose.of(actor)
    if wanted[1] ~= "-" and have[1] ~= "-" and wanted[1] ~= have[1] then
        local ok = pcall(function() if wanted[1] == "1" then actor:Crouch(false) else actor:UnCrouch(false) end end)
        done[#done + 1] = (wanted[1] == "1" and "crouch" or "stand up") .. (ok and "" or " (failed)")
    end
    for index = 2, 3 do
        local field = pose.fields[index]
        if wanted[index] ~= "-" and have[index] ~= "-" and wanted[index] ~= have[index] and not pose.failed[field] then
            local ok, err = pcall(function() actor[field] = tonumber(wanted[index]) end)
            if not ok then pose.failed[field] = true; log("Copies cannot take " .. field .. " from the other game: " .. tostring(err)) end
            done[#done + 1] = field .. " " .. wanted[index] .. (ok and "" or " (failed)")
        end
    end
    local hide = wanted[6] == "1"
    if hide ~= (entry.poseHidden == true) then
        pcall(function() actor:SetActorHiddenInGame(hide) end)
        entry.poseHidden = hide or nil
        done[#done + 1] = hide and "hidden" or "shown"
    end
    -- The real fighter's speed and a tenth more, so that the copy catches up without running.
    local speed = tonumber(wanted[#pose.fields + 1] or "")
    local current = tonumber(have[#pose.fields + 1] or "")
    if speed and current and speed > 0 and not pose.failed.speed then
        local target = math.floor(speed * 1.1 + 0.5)
        if math.abs(target - current) > 5 then
            local ok, err = pcall(function() actor.CharacterMovement.MaxWalkSpeed = target end)
            if not ok then pose.failed.speed = true; log("Copies cannot take the walking speed: " .. tostring(err)) end
            done[#done + 1] = "speed " .. target .. (ok and "" or " (failed)")
        end
    end
    -- 1.9.0: the real fighter's health. Not in `done` (a pose change is logged, a hit is not); a death goes its own way.
    local health = tonumber(wanted[#pose.fields + 2] or "")
    local mine = tonumber(have[#pose.fields + 2] or "")
    local held = entry.healthHoldUntil and os.time() < entry.healthHoldUntil
    if share.health and health and mine and health > 0 and math.abs(health - mine) >= 1 and not pose.failed.health and not held then
        local ok, err = checks.setHealth(actor, health)
        if ok then
            rare("copyhealth:" .. tostring(entry.localName), 10, string.format("Copy %s takes the health of the other player's fighter: %d -> %d",
                tostring(entry.localName), mine, health))
        else
            entry.healthFails = (entry.healthFails or 0) + 1
            if entry.healthFails >= 3 then
                pose.failed.health = true
                log("Copies cannot take the health of the other player's fighters: " .. tostring(err))
            end
        end
    end
    return done
end

-- Where an enemy looks (1.8.3). The host's guard had turned away from the host's fighter, while player 2's copy of
-- the same guard looked the other way, its cone of vision straight at that fighter (with no alert: player 2's copies
-- do not see, the host's game decides). 1.8.3 pointed the copy's AI controller where the host's guard's controller
-- pointed. Not enough (players, 7 December, 1.9.0: a guard of player 2 "froze and would not turn away", the cones of
-- the same guards pointed different ways): the game's header dump shows that the cone is a component of its own,
-- BP_Enemy_C.ViewCone (UViewConeComponent), which the game turns by itself (IsViewConeRotBySensor,
-- RotateViewConeBySensorRot, and BP_Enemy_C.RotateConeFake while a guard looks around), and the copy's controller
-- can be gone (see holdPuppet). So the host sends where the cone itself points (yaw and pitch, the last values of
-- an "E" line), and the copy's cone stops turning by itself and is turned the same way; its controller too.
function pose.coneOf(actor, name)
    local yaw, pitch, coneYaw, controllerYaw, active
    pcall(function()
        local cone = actor.ViewCone
        if cone and cone:IsValid() then
            active = cone.IsViewConeActivated ~= false
            local rotation = cone:K2_GetComponentRotation()
            coneYaw, pitch = rotation.Yaw, rotation.Pitch
        end
    end)
    pcall(function()
        local controller = actor.Controller
        if controller and controller:IsValid() then controllerYaw = controller:GetControlRotation().Yaw end
    end)
    -- A cone the game has switched off is not turned: it reads 0 (pitch 0). The host's game on 7 December, 1.9.1:
    -- 20 of 29 guards sent "0 0" while their controllers and bodies looked elsewhere. Their controller is sent then.
    if coneYaw and controllerYaw and (active == false or (coneYaw == 0 and (pitch or 0) == 0
        and math.abs(((controllerYaw - coneYaw) + 180) % 360 - 180) > 15)) then
        pose.conesOff = (pose.conesOff or 0) + 1
        rare("cone-off", 300, string.format("Enemy %s: its cone reads %d (pitch %d) and is %s; its controller's %d is sent instead (%d such reads so far)",
            tostring(name), math.floor(coneYaw + 0.5), math.floor((pitch or 0) + 0.5), active == false and "switched off" or "not turned yet",
            math.floor(controllerYaw + 0.5), pose.conesOff))
        coneYaw = nil
    end
    yaw = coneYaw or controllerYaw
    if coneYaw == nil then pitch = nil end
    -- What turns the cone in this game, for the log: an enemy whose cone and controller look different ways.
    if coneYaw and controllerYaw and (pose.coneLogs or 0) < 30 then
        local apart = math.abs(((coneYaw - controllerYaw) + 180) % 360 - 180)
        if apart > 15 then
            local bySensor = "?"
            pcall(function() bySensor = tostring(actor.ViewCone.IsViewConeRotBySensor) end)
            pose.coneLogs = (pose.coneLogs or 0) + 1
            rare("cone:" .. tostring(name), 60, string.format("Enemy %s: its cone looks at %d (pitch %d), its controller at %d, its body at %d (cone turned by sensor: %s)",
                tostring(name), math.floor(coneYaw + 0.5), math.floor((pitch or 0) + 0.5), math.floor(controllerYaw + 0.5),
                math.floor((actor:K2_GetActorRotation().Yaw or 0) + 0.5), bySensor))
        end
    end
    return yaw, pitch
end
function pose.look(entry, look, pitch)
    entry.lookTicks = (entry.lookTicks or 0) + 1
    if entry.lookSet == look and entry.lookPitchSet == pitch and entry.lookTicks < 20 then return end
    local again = entry.lookSet == look and entry.lookPitchSet == pitch
    entry.lookTicks = 0
    local actor = entry.actor
    local cone
    pcall(function() cone = actor.ViewCone end)
    if cone and cone:IsValid() then
        if not entry.coneHeld then
            entry.coneHeld = true
            pcall(function() cone.IsViewConeRotBySensor = false end)
        elseif again and (entry.coneTurnedBack or 0) < 3 then
            -- Set a second ago and turned away since: something here turns it (logged, at most three times a copy).
            local now
            pcall(function() now = cone:K2_GetComponentRotation().Yaw end)
            if now and math.abs(((now - look) + 180) % 360 - 180) > 20 then
                entry.coneTurnedBack = (entry.coneTurnedBack or 0) + 1
                log(string.format("Copy %s: its cone turned to %d here after it was set to %d: something here turns it",
                    tostring(entry.localName), math.floor(now + 0.5), look))
            end
        end
        local ok, err = pcall(function() cone:K2_SetWorldRotation({ Pitch = pitch or 0, Yaw = look, Roll = 0 }, false, {}, true) end)
        if not ok and not pose.failed.cone then
            pose.failed.cone = true
            log("Copies of the host's enemies cannot turn their cone of vision: " .. tostring(err))
        end
    end
    local controller
    pcall(function() controller = actor.Controller end)
    if controller and controller:IsValid() then
        local ok, err = pcall(function() controller:SetControlRotation({ Pitch = 0, Yaw = look, Roll = 0 }) end)
        if not ok and not pose.failed.look then
            pose.failed.look = true
            log("Copies of the host's enemies cannot look where the host's enemies look: " .. tostring(err))
        end
    end
    entry.lookSet, entry.lookPitchSet = look, pitch
end

-- Last resort when the game's own death did not happen: let the body fall, or hide it.
local function dropBody(actor)
    stopLocalAi(actor)
    local fell = pcall(function()
        actor.CapsuleComponent:SetCollisionEnabled(0)
        actor.Mesh:SetCollisionProfileName(FName("Ragdoll"), true)
        actor.Mesh:SetSimulatePhysics(true)
    end)
    if not fell then setHidden(actor, true) end
end

-- Kill through the game's damage, so its own death (animation, loot, quest counters) runs.
local function killActor(actor)
    stopLocalAi(actor)
    local statics = gameplayStatics()
    local ok = pcall(function() statics:ApplyPointDamage(actor, 100000, { X = 0, Y = 0, Z = -1 }, {}, nil, nil, nil) end)
    if not ok then ok = pcall(function() statics:ApplyDamage(actor, 100000, nil, nil, nil) end) end
    return ok
end

local function roleOf(actor)
    local ok, role = pcall(function() return actor.Role end)
    return ok and tonumber(role) or nil
end

local function findClass(path)
    local class
    pcall(function() class = StaticFindObject(path) end)
    if (not class or not class:IsValid()) and LoadAsset then
        pcall(function() LoadAsset(path:gsub("%.[^./]*$", "")) end)
        pcall(function() class = StaticFindObject(path) end)
    end
    return class and class:IsValid() and class or nil
end

local function spawnCopy(classPathText, x, y, z, yaw)
    local class = findClass(classPathText)
    if not class then return nil end
    local statics = gameplayStatics()
    local radians = math.rad(yaw or 0) / 2
    local transform = {
        Rotation = { X = 0, Y = 0, Z = math.sin(radians), W = math.cos(radians) },
        Translation = { X = x, Y = y, Z = z + 20 },
        Scale3D = { X = 1, Y = 1, Z = 1 },
    }
    local actor = statics:BeginDeferredActorSpawnFromClass(helpers.GetWorld(), class, transform, 1, nil)
    if not actor or not actor:IsValid() then return nil end
    statics:FinishSpawningActor(actor, transform)
    -- A copy needs an AI controller like the real fighter: to walk (MoveToLocation) and to belong to a team that
    -- the enemies treat as hostile. If the class did not get one by itself, ask for the default one.
    local controlled = false
    pcall(function() controlled = actor.Controller ~= nil and actor.Controller:IsValid() end)
    if not controlled then pcall(function() actor:SpawnDefaultController() end) end
    stopLocalAi(actor)
    return actor
end

local view
local worldSerial = 0 -- counts the worlds this game entered; the other side sees a restart as a new number
-- Every copy this game ever created, by name. Spawned actors get names from one counter that never repeats in a
-- run of the game, so a character with such a name is always a copy, even after the view that made it was reset
-- and forgot it. Such a copy must never be sent to the other side as our own fighter: the other side would make a
-- copy of the copy, and after a few restarts both games fill up with clones.
local copyNames = {}
local MAX_SQUAD_COPIES = 10 -- more fighters than this from the other player means something went wrong
local killingCopy = false -- set while a copy is killed because its owner reported it dead: no damage goes back
-- sameWorld: match everything again in the world we are in (no new world, no new serial for the other side).
local function resetView(map, sameWorld)
    if view then
        for _, entry in pairs(view.entries) do
            if entry.copy and entry.actor:IsValid() then pcall(function() entry.actor:K2_DestroyActor() end) end
        end
        if sameWorld then
            for _, actor in pairs(view.hiddenByUs) do
                if actor:IsValid() then setHidden(actor, false) end
            end
        elseif map and view.map == map then
            log("Mission " .. tostring(map:match("([^/.]+)$")) .. " loaded again: matching starts over")
        end
    end
    if map and not sameWorld then worldSerial = worldSerial + 1 end
    if not sameWorld and shared.on and view and view.map then -- a mission was running: this is a new one
        log("Shared squad ends with this world: each player leads their own squad again until "
            .. (share.commonSquad and "the two games are paired in the next one" or "the host presses F5"))
        shared.on, shared.owners, shared.generation = false, {}, nil
    end
    local old = view
    view = { map = map, worldKey = map and worldKey(map), entries = {}, holdHidden = {}, damages = {}, lastDamage = 0, alertSeen = nil, copies = {}, bound = {}, hiddenByUs = {}, failedClass = {}, index = {}, indexedAt = -100,
        tick = 0, lastText = nil, peerMap = nil, kills = {}, killsDone = {}, statsLoggedAt = 0,
        hits = {}, lastHit = 0, pendingKills = {}, copySource = {}, blinded = 0, targets = {}, targetLogs = 0,
        stats = { total = 0, synced = 0, engine = 0, missing = 0, hidden = 0, dead = 0, spawned = 0, squad = 0 } }
    -- The other game's hit and damage numbers keep counting across our reloads: keep the last ones seen, or
    -- its last few seconds of hits would land again on the fresh enemies.
    if old then view.peerSession, view.lastHit, view.lastDamage = old.peerSession, old.lastHit, old.lastDamage end
    view.startedAt = sameWorld and old and old.startedAt or os.time()
    if not sameWorld then deaths = {} end
end
resetView(nil)
local FRESH_WORLD_SECONDS = 30 -- a mission this young was just restarted here: the host's restart is not repeated

-- An entry whose character is gone (killed and removed, or the level reloaded): forget its local name too,
-- otherwise a new character with the same name is taken for an already matched one.
local function dropEntry(key, entry)
    view.entries[key] = nil
    local name = entry.localName
    if name then
        if view.bound[name] == key then view.bound[name] = nil end
        if entry.copy then view.copies[name] = nil end
        view.copySource[name] = nil
    end
end

-- Player 2's copies of the host's enemies must not see or fight on their own: the host's game decides who is
-- spotted and who is shot. Their own senses (target detector, detection, AI perception) are switched off.
local senseComponents = { "Comp_EnemyTargetDetector", "BP_AbsoluteDetectionComponent" }
local controllerSenses = { "PerceptionComponent", "HearingSensor", "AIPerception", "PawnSensing" }
local senseClassPaths = { "/Script/AIModule.AISense_Sight", "/Script/AIModule.AISense_Hearing", "/Script/AIModule.AISense_Damage",
    "/Script/AIModule.AISense_Team", "/Script/AIModule.AISense_Touch", "/Script/AIModule.AISense_Prediction" }
local senseClasses = {}
local function blindActor(actor)
    local done = 0
    for _, name in ipairs(senseComponents) do
        pcall(function()
            local component = actor[name]
            if component and component:IsValid() then
                pcall(function() component:SetComponentTickEnabled(false) end)
                pcall(function() component:Deactivate() end)
                done = done + 1
            end
        end)
    end
    -- The AI controller's senses: the perception component (AIC_Enemy has one called HearingSensor) loses every
    -- sense, a pawn-sensing component stops updating.
    local controller
    pcall(function() controller = actor.Controller end)
    if controller and controller:IsValid() then
        for _, name in ipairs(controllerSenses) do
            pcall(function()
                local sensor = controller[name]
                if not sensor or not sensor:IsValid() then return end
                for _, path in ipairs(senseClassPaths) do
                    pcall(function()
                        local class = senseClasses[path]
                        if class == nil then class = StaticFindObject(path) or false; senseClasses[path] = class end
                        if class and class:IsValid() then sensor:SetSenseEnabled(class, false) end
                    end)
                end
                pcall(function() sensor:SetSensingUpdatesEnabled(false) end)
                pcall(function() sensor:SetComponentTickEnabled(false) end)
                pcall(function() sensor:Deactivate() end)
                done = done + 1
            end)
        end
    end
    return done
end

-- Puppets: characters this game shows for the other player (player 2's copies of the host's enemies, both
-- players' copies of the other squad, extras hidden on player 2) must never think for themselves. Their AI
-- controller can appear seconds after the character, and the game restarts behaviour trees, so this is
-- checked twice a second, not once. An enemy also forgets whom it was after.
local puppetKeys = { "TargetActor", "SuspiciousTarget", "StimuliSource", "AbsoluteDetectionTarget", "SubTargetActor" }
local puppetKeyNames
local function holdPuppet(actor, state, enemy)
    if state.released then return end
    local controller
    pcall(function() controller = actor.Controller end)
    if not controller or not controller:IsValid() then return end
    local okAddress, address = pcall(function() return controller:GetAddress() end)
    if not okAddress then address = tostring(controller) end
    state.checks = (state.checks or 0) + 1
    local running = false
    pcall(function() running = controller.BrainComponent:IsRunning() == true end)
    if state.controller ~= address or running or state.checks % 10 == 0 then
        if state.controller == address and running then
            state.restarts = (state.restarts or 0) + 1
            rare("restart", 10, "AI of " .. tostring(fname(actor)) .. " started again here, stopped (" .. state.restarts .. ")")
        end
        state.controller = address
        pcall(function() controller.BrainComponent:StopLogic("PartisansCoop") end)
        pcall(function() controller:SetActorTickEnabled(false) end)
        blindActor(actor)
    end
    if enemy then
        if not puppetKeyNames then
            puppetKeyNames = {}
            for index, key in ipairs(puppetKeys) do puppetKeyNames[index] = FName(key) end
        end
        pcall(function()
            local blackboard = controller.Blackboard
            if not blackboard or not blackboard:IsValid() then return end
            for _, key in ipairs(puppetKeyNames) do pcall(function() blackboard:ClearValue(key) end) end
        end)
        -- 1.8.3: and whatever it was looking at (a focus turns the controller, see pose.look).
        if share.look then pcall(function() controller:K2_ClearFocus() end) end
    end
    if (state.restarts or 0) >= 3 and not state.keep then
        -- The game keeps waking it up: take its controller away for good (it then slides instead of walking).
        state.released = true
        pcall(function() controller:UnPossess() end)
        pcall(function() controller:K2_DestroyActor() end)
        log("AI of " .. tostring(fname(actor)) .. " kept starting again: its controller was removed")
    end
end

local function holdPuppets()
    local mirror = coopMode == "mirror"
    if not mirror then return end
    local count = 0
    for _, entry in pairs(view.entries) do
        local puppet = not entry.own and not entry.engine and not entry.killed and (role ~= "Host" or (entry.squad and entry.copy))
        if puppet and entry.actor:IsValid() then
            holdPuppet(entry.actor, entry.hold, entry.kind == "E")
            count = count + 1
        end
    end
    for name, actor in pairs(view.hiddenByUs) do
        if actor:IsValid() then
            view.holdHidden[name] = view.holdHidden[name] or {}
            holdPuppet(actor, view.holdHidden[name], true)
        end
    end
    view.held = count
end

-- Damage to a copy of the other player's fighter (the host's enemies shooting player 2's Zorin in the host's
-- game) is sent to the other side and applied to the real fighter there. Lines: "H <number> <name> <damage>".
local hitNumber = 0
onPartisanDamage = function(actor, damage)
    if killingCopy then return end -- its owner already reported it dead: nothing to send back
    local name = fname(actor)
    local source = name and view.copySource[name]
    if not source and name and damage > 0 then
        rare("hurt:" .. name, 4, string.format("Own fighter %s took %.1f damage here", name, damage))
    end
    if not source or damage <= 0 then return end
    -- 1.9.1: the copy keeps the health it has left for three seconds, until the real fighter has taken the same hit
    -- there (1.9.0 logs, 7 December: "takes the health of the other player's fighter: 25 -> 70" right after the hit).
    pcall(function() view.entries[view.bound[name]].healthHoldUntil = os.time() + 3 end)
    hitNumber = hitNumber + 1
    view.hits[#view.hits + 1] = { number = hitNumber, name = source, damage = damage, at = os.time() }
    log(string.format("Copy of the other player's %s took %.1f damage here, sending it", source, damage))
end

-- ------------------------------------------------------------- targets --
-- Who each enemy is after: Core_Character.CurrentTarget, the AI controller's focus (where it aims) and the
-- object keys of its behaviour tree blackboard. A change is logged, so a test shows whether the host's
-- enemies ever pick player 2's fighters (their copies here) and whether player 2's copies of enemies pick anyone.
local function objectName(item)
    if item == nil then return "none" end
    local text
    pcall(function()
        if item.IsValid and not item:IsValid() then text = "none" else text = item:GetFName():ToString() end
    end)
    return text or "?"
end

local blackboardKeySets = {} -- blackboard asset address -> { { name, kind }, ... }
local function blackboardKeys(blackboard)
    local asset = blackboard.BlackboardAsset
    if not asset or not asset:IsValid() then return {} end
    local address = asset:GetAddress()
    if blackboardKeySets[address] then return blackboardKeySets[address] end
    local assetName = asset:GetFullName()
    local keys, guard = {}, 0
    while asset and asset:IsValid() and guard < 4 do
        guard = guard + 1
        pcall(function()
            asset.Keys:ForEach(function(_, element)
                local entry = element:get()
                local kind = "?"
                pcall(function() kind = (entry.KeyType:GetClass():GetFName():ToString():gsub("^BlackboardKeyType_", "")) end)
                keys[#keys + 1] = { name = entry.EntryName:ToString(), kind = kind }
            end)
        end)
        local okParent, parent = pcall(function() return asset.Parent end)
        asset = okParent and parent or nil
    end
    blackboardKeySets[address] = keys
    log("Blackboard " .. assetName:match("[^./]+$") .. ": " .. #keys .. " keys")
    return keys
end

local function blackboardValue(blackboard, key)
    local ok, value = pcall(function()
        local id = FName(key.name)
        if key.kind == "Object" or key.kind == "Class" then return objectName(blackboard:GetValueAsObject(id)) end
        if key.kind == "Bool" then return tostring(blackboard:GetValueAsBool(id)) end
        if key.kind == "Int" then return tostring(blackboard:GetValueAsInt(id)) end
        if key.kind == "Float" then return string.format("%.1f", blackboard:GetValueAsFloat(id)) end
        if key.kind == "Enum" or key.kind == "NativeEnum" then return tostring(blackboard:GetValueAsEnum(id)) end
        if key.kind == "Name" then return blackboard:GetValueAsName(id):ToString() end
        if key.kind == "Vector" then
            local v = blackboard:GetValueAsVector(id)
            return string.format("%d,%d,%d", math.floor(v.X), math.floor(v.Y), math.floor(v.Z))
        end
        return key.kind
    end)
    return ok and value or "?"
end

-- "target=X focus=Y Key=Z": CurrentTarget, focus and up to four object keys of the blackboard.
local function targetText(actor, allKeys)
    local parts = {}
    local current = "?"
    pcall(function() current = objectName(actor.CurrentTarget) end)
    parts[#parts + 1] = "target=" .. current
    pcall(function()
        local controller = actor.Controller
        if not controller or not controller:IsValid() then parts[#parts + 1] = "controller=none"; return end
        pcall(function() parts[#parts + 1] = "focus=" .. objectName(controller:GetFocusActor()) end)
        local blackboard = controller.Blackboard
        if not blackboard or not blackboard:IsValid() then return end
        local shown = 0
        for _, key in ipairs(blackboardKeys(blackboard)) do
            if allKeys or key.kind == "Object" then
                parts[#parts + 1] = key.name .. "=" .. blackboardValue(blackboard, key)
                shown = shown + 1
                if not allKeys and shown >= 4 then break end
            end
        end
    end)
    return table.concat(parts, " ")
end

local function whoseName(name)
    local source = view.copySource[name]
    return source and (name .. " (copy of the other player's " .. source .. ")") or name
end

local function watchTargets()
    local limit = 200 -- Target lines per map
    if (view.targetLogs or 0) >= limit then return end
    view.targets = view.targets or {}
    for name, actor in pairs(view.index) do
        if actor:IsValid() and isEnemy(actor) and not view.hiddenByUs[name] then
            local text = targetText(actor, false)
            local before = view.targets[name]
            if before ~= text then
                view.targets[name] = text
                local idle = true
                for value in text:gmatch("=(%S+)") do
                    if value ~= "none" and value ~= "?" then idle = false end
                end
                if before or not idle then
                    view.targetLogs = (view.targetLogs or 0) + 1
                    local marked = text:gsub("=([%w_]+)", function(value)
                        return view.copySource[value] and ("=" .. whoseName(value)) or nil
                    end)
                    log("Target: " .. name .. " " .. marked)
                    -- An enemy here watches a copy of the other player's fighter: where the copy stands and how,
                    -- next to where and how the real fighter is in the other game.
                    for value in text:gmatch("=([%w_]+)") do
                        local key = view.copySource[value] and view.bound[value]
                        local entry = key and view.entries[key]
                        if entry and entry.actor:IsValid() then
                            local gap = "?"
                            pcall(function()
                                local here, there = entry.actor:K2_GetActorLocation(), entry.target
                                gap = tostring(math.floor(math.sqrt((here.X - there.X) ^ 2 + (here.Y - there.Y) ^ 2) + 0.5))
                            end)
                            rare("copytarget:" .. value, 5, string.format("Target: copy %s stands %s units from the other player's fighter; pose here %s, there %s (%s)",
                                value, gap, table.concat(pose.of(entry.actor), " "), entry.wantedPose or "?", table.concat(pose.labels, " ") .. " speed health"))
                        end
                    end
                    if view.targetLogs >= limit then log("Target log limit reached on this map") end
                end
            end
        end
    end
end

-- -------------------------------------------------------------- shared --
-- Mirror mode beyond positions: damage to enemies both ways, the host's alert, Articy variables (dialogue, quest
-- and tutorial flags) and a log of the quest keepers. Each part can be switched off in the `share` table above.
local sessionId = tostring(os.time()) -- tells the other side that this game (and its numbering) started anew
local applyingRemote = false          -- damage we apply for the other game must not be sent back to it
local damageNumber = 0
onEnemyDamage = function(actor, damage)
    if applyingRemote or not share.enemyDamage or coopMode ~= "mirror" or damage <= 0 then return end
    local name = fname(actor)
    if not name then return end
    local target
    if role == "Host" then
        if view.copies[name] or copyNames[name] then return end
        target = name
    else
        local key = view.bound[name] -- the host's name of the enemy this puppet shows
        if not key or key:find("^peer:") then return end
        target = key
    end
    damageNumber = damageNumber + 1
    view.damages[#view.damages + 1] = { number = damageNumber, name = target, damage = damage, at = os.time() }
end

local function applyRemoteDamage(actor, damage)
    applyingRemote = true
    local ok = pcall(function()
        gameplayStatics():ApplyPointDamage(actor, damage, { X = 0, Y = 0, Z = -1 }, {}, nil, nil, nil)
    end)
    applyingRemote = false
    return ok
end

local function gameState()
    local state
    pcall(function() state = FindFirstOf("Partisans_GameState_C") end)
    if state and state:IsValid() then return state end
end

-- The host's alert: counted per world, so player 2 starts each one once.
local alert = { count = 0, argument = "-" }
-- The host's death screen buttons (see "B" above), counted so that player 2 presses each one once.
local deathButton = { count = 0, fn = nil }
onAlert = function(_, argument)
    alert.count = alert.count + 1
    checks.want("alert")
    local kind = type(argument)
    if kind == "number" or kind == "boolean" then alert.argument = "n:" .. tostring(argument)
    elseif argument ~= nil and fname(argument) then alert.argument = "o:" .. fname(argument)
    else alert.argument = "-" end
end

local function hostAlertLine()
    local state = gameState()
    local active = false
    pcall(function() active = state.IsAlertInProgress == true end)
    return string.format("A %d %d %s", alert.count, active and 1 or 0, alert.argument)
end

local function startAlertHere(argument)
    local state = gameState()
    if not state then return end
    local active = false
    pcall(function() active = state.IsAlertInProgress == true end)
    if active then return end
    local value
    local kind, text = (argument or "-"):match("^(%a):(.+)$")
    if kind == "n" then value = tonumber(text) or (text == "true")
    elseif kind == "o" then
        local entry = view.entries[text] or view.entries["peer:" .. text]
        value = entry and entry.actor or view.index[text]
    end
    local ok, err = pcall(function() state:CallAlertStarted(value) end)
    if not ok then ok, err = pcall(function() state:CallAlertStarted() end) end
    log("The host's alert started here too" .. (ok and "" or (": " .. tostring(err))))
    if showEvent then showEvent("Тревога у хоста: враги подняты и у тебя") end
end

-- ------------------------------------------------------------- articy --
-- Articy global variables hold the dialogue state and, in many games, quest and tutorial flags. Both games read
-- theirs once a second; a change made here is sent with a number, and the host also sends all its values in
-- turn, so player 2 ends up with the host's state even after loading a different save.
local gv = { vars = nil, names = nil, base = {}, outbox = {}, number = 0, lastIn = 0, pending = {}, cursor = 0,
    quietUntil = 0, setter = nil, worldKey = nil, missing = 0 }

local function validObject(value) return value ~= nil and type(value) ~= "boolean" and value.IsValid and value:IsValid() and value or nil end

-- 1.7.1 found no ArticyGlobalVariables object in either game: the game may create it only when asked. The
-- player controller's ArticyFlowPlayer knows it (GetGVs, OverrideGV), and the class can make the default one.
local function askForGlobals()
    local found, how
    pcall(function()
        local player = validObject(helpers.GetPlayerController().ArticyFlowPlayer)
        if not player then return end
        for _, way in ipairs({ { "flow player GetGVs", function() return player:GetGVs() end },
            { "flow player OverrideGV", function() return player.OverrideGV end } }) do
            local ok, value = pcall(way[2])
            if ok and validObject(value) then found, how = value, way[1]; return end
        end
    end)
    if not found then
        pcall(function()
            local default = StaticFindObject("/Script/ArticyRuntime.Default__ArticyGlobalVariables")
            local value = validObject(default) and default:GetDefault(helpers.GetWorld())
            if validObject(value) then found, how = value, "ArticyGlobalVariables.GetDefault" end
        end)
    end
    return found, how
end

local function findGlobals()
    local best
    for _, object in ipairs(FindAllOf("ArticyGlobalVariables") or {}) do
        local ok, full = pcall(function() return object:GetFullName() end)
        if ok and full and not full:find("Default__", 1, true) then
            if not best or full:find("Transient", 1, true) then best = object end
        end
    end
    if best then return best end
    local asked, how = askForGlobals()
    if asked then rare("articy-way", 600, "Articy global variables found through " .. how) end
    return asked
end

local articyKinds = { ArticyBool = "b", ArticyInt = "i", ArticyString = "s" }
local function loadVariables(globals)
    local vars, names = {}, {}
    pcall(function()
        globals:GetClass():ForEachProperty(function(nsProperty)
            local namespace = nsProperty:GetFName():ToString()
            local okNs, ns = pcall(function() return globals[namespace] end)
            if not okNs or not ns or not ns.IsValid or not ns:IsValid() then return end
            pcall(function()
                ns:GetClass():ForEachProperty(function(varProperty)
                    local variable = varProperty:GetFName():ToString()
                    local okVar, object = pcall(function() return ns[variable] end)
                    if okVar and object and object.IsValid and object:IsValid() then
                        local kind = articyKinds[object:GetClass():GetFName():ToString()]
                        if kind then
                            local full = namespace .. "." .. variable
                            vars[full] = { object = object, kind = kind, namespace = namespace, name = variable }
                            names[#names + 1] = full
                        end
                    end
                end)
            end)
        end)
    end)
    table.sort(names)
    return vars, names
end

local function readVariable(entry)
    local ok, value = pcall(function() return entry.object.Value end)
    if not ok or value == nil then return nil end
    if entry.kind == "b" then return value and "1" or "0" end
    if entry.kind == "i" then return tostring(math.floor(tonumber(value) or 0)) end
    if type(value) ~= "string" then pcall(function() value = value:ToString() end) end
    return (tostring(value):gsub("[\r\n]", " "))
end

local function typed(entry, text)
    if entry.kind == "b" then return text == "1" end
    if entry.kind == "i" then return math.floor(tonumber(text) or 0) end
    return text
end

-- Set through the game's own setter (it tells the listeners), falling back to the value itself.
local function setVariable(full, entry, text)
    local globals = gv.globals
    local value = typed(entry, text)
    local setter = entry.kind == "b" and "SetBoolVariable" or entry.kind == "i" and "SetIntVariable" or "SetStringVariable"
    local ways = {
        function() globals[setter](globals, { FullName = FName(full), Namespace = FName(entry.namespace), Variable = FName(entry.name) }, value) end,
        function() globals[setter](globals, { FullName = FName(full), VariableNamespace = FName(entry.namespace), VariableName = FName(entry.name) }, value) end,
        function() globals[setter](globals, { FullName = FName(full) }, value) end,
        function() entry.object.Value = value end,
    }
    local order = gv.setter and { gv.setter, 1, 2, 3, 4 } or { 1, 2, 3, 4 }
    for _, index in ipairs(order) do
        if pcall(ways[index]) and readVariable(entry) == text then
            if gv.setter ~= index then gv.setter = index; log("Articy variables are set by way " .. index) end
            return true
        end
    end
    return false
end

local function syncArticy(sameWorld)
    if not share.articy or coopMode ~= "mirror" then return end
    if not gv.globals or not gv.globals:IsValid() then
        gv.globals, gv.vars = findGlobals(), nil
        if not gv.globals then
            gv.missing = gv.missing + 1
            if gv.missing == 30 then log("Articy global variables not found: dialogue and quest flags are not shared") end
            return
        end
    end
    if not gv.vars then
        gv.vars, gv.names = loadVariables(gv.globals)
        gv.base = {}
        for full, entry in pairs(gv.vars) do gv.base[full] = readVariable(entry) end
        log("Articy global variables: " .. #gv.names .. " in " .. gv.globals:GetFullName())
        return
    end
    -- A freshly loaded world (new game, save, next map) sets many variables at once: that is not news for the
    -- other game. The first seconds only update what we know.
    if gv.worldKey ~= view.worldKey then gv.worldKey, gv.quietUntil = view.worldKey, os.time() + 10 end
    local quiet = os.time() < gv.quietUntil or not sameWorld
    for _, full in ipairs(gv.names) do
        local value = readVariable(gv.vars[full])
        if value ~= nil and value ~= gv.base[full] then
            gv.base[full] = value
            if not quiet then
                gv.number = gv.number + 1
                gv.outbox[#gv.outbox + 1] = { number = gv.number, name = full, value = value, at = os.time() }
                gv.pending[full] = os.time()
                rare("gv:" .. full, 5, "Articy " .. full .. " = " .. value .. " here, sending it")
            end
        end
    end
end

-- Lines for world.txt: our recent changes, and on the host a slice of all values in turn.
local function articyLines(lines)
    if not share.articy or not gv.names then return end
    local keep = {}
    for _, change in ipairs(gv.outbox) do
        if os.time() - change.at <= 4 then
            keep[#keep + 1] = change
            lines[#lines + 1] = string.format("G %d %s %s", change.number, change.name, change.value)
        end
    end
    gv.outbox = keep
    if role == "Host" and #gv.names > 0 then
        for _ = 1, math.min(30, #gv.names) do
            gv.cursor = gv.cursor % #gv.names + 1
            local full = gv.names[gv.cursor]
            if gv.base[full] then lines[#lines + 1] = string.format("G 0 %s %s", full, gv.base[full]) end
        end
    end
end

local function applyArticy(changes)
    if not share.articy or not gv.vars then return end
    local applied = 0
    for _, change in ipairs(changes) do
        local number, full, value = change[1], change[2], change[3]
        local entry = gv.vars[full]
        local fresh = number > gv.lastIn
        if number > gv.lastIn then gv.lastIn = number end
        -- A state line (number 0) must not undo our own change that the host has not applied yet.
        local mine = number == 0 and gv.pending[full] and os.time() - gv.pending[full] < 6
        if entry and (fresh or number == 0) and not mine and gv.base[full] ~= value then
            if setVariable(full, entry, value) then
                gv.base[full] = value
                applied = applied + 1
                if number > 0 then rare("gvin:" .. full, 5, "Articy " .. full .. " = " .. value .. " from the other game") end
            else
                rare("gvfail", 30, "Could not set Articy " .. full)
            end
        end
    end
    if applied > 0 then view.articyApplied = (view.articyApplied or 0) + applied end
end

-- ------------------------------------------------------------- quests --
-- What the quest keepers do: their plain fields (flags, counters, states, texts) are read every two seconds and
-- each change is logged, to learn what to replay in the other game. Read only, no hooks: 1.6.0 hooked every quest
-- function and logged its first parameter, and reading such a parameter crashed the game inside UE4SS.
local questWatch = { world = nil, keepers = {}, logged = 0, list = nil }
local plainKinds = { BoolProperty = true, IntProperty = true, Int64Property = true, FloatProperty = true,
    ByteProperty = true, EnumProperty = true, NameProperty = true, StrProperty = true, TextProperty = true }
local function plainFields(object, options)
    options = options or {}
    local fields, count = {}, 0
    local ok, class = pcall(function() return object:GetClass() end)
    while ok and class and class:IsValid() and count < 200 do
        local native = true
        pcall(function() native = class:GetFullName():find("/Script/", 1, true) ~= nil end)
        if native then break end
        pcall(function()
            class:ForEachProperty(function(property)
                local kind
                pcall(function() kind = property:GetClass():GetFName():ToString() end)
                local array = options.arrays and kind == "ArrayProperty"
                if not plainKinds[kind] and not array then return end
                local name = property:GetFName():ToString()
                if options.only and not options.only(name:lower()) then return end
                if array then
                    local got, size = pcall(function() return object[name]:GetArrayNum() end)
                    if got and fields[name .. "#"] == nil then fields[name .. "#"] = tostring(size); count = count + 1 end
                    return
                end
                local got, value = pcall(function() return object[name] end)
                if not got or value == nil then return end
                if type(value) == "userdata" or type(value) == "table" then -- FName, FString, FText
                    local text
                    pcall(function() text = value:ToString() end)
                    value = text
                end
                if value ~= nil and fields[name] == nil then
                    if type(value) == "number" and value ~= math.floor(value) then value = string.format("%.2f", value) end
                    fields[name] = (tostring(value):gsub("[\r\n]", " ")):sub(1, 80)
                    count = count + 1
                end
            end)
        end)
        ok, class = pcall(function() return class:GetSuperStruct() end)
    end
    return fields
end

local function questLine(message)
    if questWatch.logged >= 400 then return end
    questWatch.logged = questWatch.logged + 1
    log(message)
    if questWatch.logged == 400 then log("Quest log: 400 lines in this mission, the rest is not logged") end
end

local function watchQuests()
    if not share.questLog then return end
    if questWatch.world ~= view.worldKey then
        questWatch.world, questWatch.keepers, questWatch.logged, questWatch.list = view.worldKey, {}, 0, nil
    end
    local state = gameState()
    if not state then return end
    local keepers = {}
    pcall(function()
        state.QuestKeepers:ForEach(function(_, element)
            local keeper = element:get()
            if keeper and keeper:IsValid() then keepers[#keepers + 1] = keeper end
        end)
    end)
    local names = {}
    for _, keeper in ipairs(keepers) do
        local name = fname(keeper) or "?"
        names[#names + 1] = name
        local fields = plainFields(keeper)
        local known = questWatch.keepers[name]
        if not known then
            questWatch.keepers[name] = fields
            local parts = {}
            for field, value in pairs(fields) do parts[#parts + 1] = field .. "=" .. value end
            table.sort(parts)
            questLine("Quest keeper " .. name .. ": " .. table.concat(parts, ", "):sub(1, 1500))
        else
            local changes = {}
            for field, value in pairs(fields) do
                if known[field] ~= value then
                    changes[#changes + 1] = field .. " " .. tostring(known[field]) .. " -> " .. value
                    known[field] = value
                end
            end
            table.sort(changes)
            if #changes > 0 then questLine("Quest state: " .. name .. ": " .. table.concat(changes, ", "):sub(1, 1500)) end
        end
    end
    local list = table.concat(names, ", ")
    if list ~= questWatch.list then
        if questWatch.list or #names > 0 then questLine("Quest keepers here: " .. #names .. " (" .. list:sub(1, 1500) .. ")") end
        questWatch.list = list
    end
end

local functionLines -- set in the scan section, used by the world reconnaissance

-- -------------------------------------------------------- world objects --
-- Reconnaissance for the next step (doors, looting, picked-up weapons, mission triggers): which interactive objects
-- a mission has, their fields and functions, and which fields change while playing. Read only, like the quest log.
-- Objects placed in the level keep the same name in both games, so the next version can match them by name.
local worldWatch = { world = nil, watched = {}, order = {}, cursor = 0, logged = 0, scans = 0, nextScan = 0,
    classes = {}, ticks = 0 }
local worldWords = { "door", "gate", "hatch", "loot", "chest", "crate", "box", "stash", "cache", "container", "pickup",
    "item", "weapon", "ammo", "medkit", "bandage", "trigger", "interact", "usable", "lever", "switch", "checkpoint",
    "save", "zone", "quest", "objective", "corpse", "body", "barrel", "cart", "hint" }
local worldSkip = { "volume", "light", "camera", "audio", "sound", "decal", "foliage", "landscape", "nav", "spline",
    "reflection", "fog", "sky", "postprocess", "playerstart", "hud", "controller", "gamestate", "gamemode", "widget" }
local partWords = { "inventory", "loot", "item", "container", "interact", "door", "ammo", "weapon", "pickup" }
local function hasWord(text, words)
    for _, word in ipairs(words) do if text:find(word, 1, true) then return true end end
    return false
end
local function lootField(name) return hasWord(name, { "loot", "inventory", "item", "weapon", "ammo", "search", "empty" }) end
-- Fields that change all the time by themselves (the bobbing hint markers, mouse hover, timelines): in 1.7.0 the
-- hint markers alone used up the whole world log of a mission.
local function noisyField(name) return hasWord(name:lower(), { "hintheight", "growthdirection", "cursorishover", "timeline_" }) end

local function worldLine(message)
    if worldWatch.logged >= 600 then return end
    worldWatch.logged = worldWatch.logged + 1
    log(message)
    if worldWatch.logged == 600 then log("World log: 600 lines in this mission, the rest is not logged") end
end

local function actorPlace(actor)
    local place = "?"
    pcall(function()
        local at = actor:K2_GetActorLocation()
        place = string.format("%d,%d,%d", math.floor(at.X), math.floor(at.Y), math.floor(at.Z))
    end)
    return place
end

-- Parts of an object that hold its state: inventory, loot or interaction components.
local componentClass
local function stateParts(actor)
    local parts = {}
    componentClass = componentClass or StaticFindObject("/Script/Engine.ActorComponent")
    pcall(function()
        actor:K2_GetComponentsByClass(componentClass):ForEach(function(_, element)
            local part = element:get()
            if part and part:IsValid() then
                local kind = (part:GetClass():GetFName():ToString()):lower()
                if hasWord(kind, partWords) then parts[#parts + 1] = part end
            end
        end)
    end)
    return parts
end

local function readState(item)
    local state = plainFields(item.actor, { arrays = true, only = item.character and lootField or nil })
    for _, part in ipairs(item.parts) do
        if part:IsValid() then
            local partName = fname(part) or "part"
            for field, value in pairs(plainFields(part, { arrays = true })) do state[partName .. "." .. field] = value end
        end
    end
    for field in pairs(state) do
        if noisyField(field) then state[field] = nil end
    end
    return state
end

local function describeClass(item, className)
    if worldWatch.classes[className] then return end
    worldWatch.classes[className] = true
    local fields = {}
    for field, value in pairs(item.state) do fields[#fields + 1] = field .. "=" .. value end
    table.sort(fields)
    local functions = {}
    for _, line in ipairs(functionLines(item.actor, 40)) do functions[#functions + 1] = (line:gsub("^%s*fn ", "")) end
    local parts = {}
    for _, part in ipairs(item.parts) do parts[#parts + 1] = (part:GetClass():GetFName():ToString()) end
    worldLine("World class " .. className .. " (e.g. " .. item.name .. " at " .. actorPlace(item.actor) .. "): fields "
        .. table.concat(fields, ", "):sub(1, 1200) .. " | parts " .. table.concat(parts, ", ") .. " | functions "
        .. table.concat(functions, ", "):sub(1, 1200))
end

local function scanWorldObjects(reason)
    worldWatch.scans = worldWatch.scans + 1
    local found, counts, added = 0, {}, 0
    for _, actor in ipairs(FindAllOf("Actor") or {}) do
        local ok, className = pcall(function() return actor:GetClass():GetFName():ToString() end)
        if ok and className then
            local lower = className:lower()
            local character = lower:find("enemy", 1, true) ~= nil
            if (character or hasWord(lower, worldWords)) and not hasWord(lower, worldSkip) then
                local name = fname(actor)
                if name and actor:IsValid() then
                    found = found + 1
                    counts[className] = (counts[className] or 0) + 1
                    local item = worldWatch.watched[name]
                    if not item or not item.actor:IsValid() then
                        item = { name = name, actor = actor, class = className, character = character, parts = stateParts(actor) }
                        item.state = readState(item)
                        if worldWatch.scans > 1 and not character then
                            worldLine("World object new: " .. name .. " (" .. className .. ") at " .. actorPlace(actor))
                        end
                        worldWatch.watched[name] = item
                        worldWatch.order[#worldWatch.order + 1] = name
                        added = added + 1
                        if not character then describeClass(item, className) end
                    end
                end
            end
        end
    end
    local list = {}
    for className, count in pairs(counts) do list[#list + 1] = className .. "x" .. count end
    table.sort(list)
    worldLine(string.format("World objects (%s): %d watched, %d new: %s", reason, found, added, table.concat(list, ", "):sub(1, 1500)))
end

local function watchWorldObjects()
    if not share.questLog or not inMissionWorld() then return end
    if worldWatch.world ~= view.worldKey then
        worldWatch.world, worldWatch.watched, worldWatch.order, worldWatch.cursor = view.worldKey, {}, {}, 0
        worldWatch.logged, worldWatch.scans, worldWatch.classes, worldWatch.ticks = 0, 0, {}, 0
        worldWatch.nextScan = 40 -- about 8 s after the mission appears: let it spawn its objects first
    end
    worldWatch.ticks = worldWatch.ticks + 1
    if worldWatch.ticks >= worldWatch.nextScan then
        scanWorldObjects(worldWatch.scans == 0 and "mission start" or "rescan")
        worldWatch.nextScan = worldWatch.ticks + (worldWatch.scans < 3 and 300 or 1200) -- 1 min, then every 4 min
        return
    end
    -- A few objects per call: their fields are read and every change is logged.
    local count = #worldWatch.order
    for _ = 1, math.min(12, count) do
        worldWatch.cursor = worldWatch.cursor % count + 1
        local name = worldWatch.order[worldWatch.cursor]
        local item = worldWatch.watched[name]
        if item and not item.gone then
            if not item.actor:IsValid() then
                item.gone = true
                if not item.character then worldLine("World object gone: " .. name .. " (" .. item.class .. ")") end
            else
                local state = readState(item)
                local changes = {}
                for field, value in pairs(state) do
                    if item.state[field] ~= nil and item.state[field] ~= value then
                        changes[#changes + 1] = field .. " " .. item.state[field] .. " -> " .. value
                    end
                end
                item.state = state
                table.sort(changes)
                if #changes > 0 then
                    worldLine("World state: " .. name .. " at " .. actorPlace(item.actor) .. ": " .. table.concat(changes, ", "):sub(1, 1200))
                end
            end
        end
    end
end

-- --------------------------------------------------------------- story --
-- The story in mirror mode (1.8.2). Each game writes what happened in it; the other one replays it, but only once
-- the two worlds are paired (view.settledAt, see readPeerWorld): right after a load the other game may still show
-- its old world, and in 1.8.1 that old world killed a guard in the fresh one and failed the mission again and again.
-- Lines in world.txt:
--   Q <keeper> <active> <completed>   each quest keeper (a quest stage); a stage finished there is finished here
--   F <count>                          death screens shown in this game: a mission lost there is lost here too
--   R <trigger>                        save points and dialogue triggers set off in this game
--   V <sequence> / X <sequence>        cutscenes playing in this game / skipped in it a moment ago
--   Z <count> <kind>                   saves made in this game (logged on the other side)
--   W <fighter> <enemy> <s|t>          host: its enemy is suspicious of (s) or after (t) a copy of player 2's fighter
--   J <door> <opens>                   1.9.0: how often each placed door opened in this game (see story.watchDoors)
--   U <changes> <0|1>                  1.9.0: tactical pauses set or lifted in this game, and whether it is paused now
-- Replayed only what changed after the pairing: what the other game did before it is its own (logged, not replayed).
local story = { settle = 10, copyDelay = 20, spawnsPerSnapshot = 8, deathScreens = 0, saves = 0, saveKind = "-", saveNames = nil, world = nil,
    sequences = {}, skips = {}, played = {}, fired = {}, triggerActors = {}, tries = {}, spotted = {}, keyNames = nil,
    kinds = { ["Q "] = true, ["F "] = true, ["R "] = true, ["V "] = true, ["X "] = true, ["Z "] = true, ["W "] = true,
        ["J "] = true, ["U "] = true },
    doors = {}, doorWorld = nil, doorTicks = 0, paused = false, pauseCount = 0, pauseLogs = 0,
    triggerClasses = { BP_SaveTriggerBox_C = { "WasSave" }, BP_DialogueTrigger_C = { "WasPlay", "WasPlayedSeq" } } }

-- A name that ends in a long number was given while playing (a spawned actor): it differs between the two games.
function story.placed(name) return not name:find("_%d%d%d%d%d%d+$") end

-- The quest keepers of the game state: keys in the order of the game's list, and key -> keeper.
function story.keepers()
    local keys, byKey, list = {}, {}, {}
    local state = gameState()
    if not state then return keys, byKey end
    pcall(function()
        state.QuestKeepers:ForEach(function(_, element)
            local keeper = element:get()
            if keeper and keeper:IsValid() then list[#list + 1] = keeper end
        end)
    end)
    for _, keeper in ipairs(list) do
        local name = fname(keeper)
        if name then
            local key = name
            if not story.placed(name) then
                local id = "?"
                pcall(function() id = tostring(math.floor(keeper.Quest.QuestID)) end)
                key = className(keeper) .. "#" .. id
            end
            if not byKey[key] then
                local active, completed = false, false
                pcall(function() active = keeper.IsActive == true end)
                pcall(function() completed = keeper.IsCompleted == true end)
                byKey[key] = { actor = keeper, name = name, active = active, completed = completed }
                keys[#keys + 1] = key
            end
        end
    end
    return keys, byKey
end

-- Our own fighter that is in the mission: the one a replayed trigger is set off with.
function story.ownFighter()
    for _, actor in ipairs(FindAllOf("Character") or {}) do
        local name = actor:IsValid() and fname(actor)
        if name and not copyNames[name] and not view.copies[name] and isPartisan(actor) then
            local activity
            pcall(function() activity = actor.PartisanActivityState end)
            if activity == nil or activity == 0 then return actor end
        end
    end
end

-- Save points and dialogue triggers placed in the level: which of them this game set off.
function story.scanTriggers()
    local fired, actors = {}, {}
    for class, fields in pairs(story.triggerClasses) do
        for _, actor in ipairs(FindAllOf(class) or {}) do
            local name = actor:IsValid() and fname(actor)
            if name and story.placed(name) then
                actors[name] = { actor = actor, class = class, fields = fields }
                for _, field in ipairs(fields) do
                    local ok, value = pcall(function() return actor[field] end)
                    if ok and value == true then fired[name] = true end
                end
            end
        end
    end
    return fired, actors
end

-- Seconds played and the length of a cutscene, if the engine tells (4.24 has both the old float functions and
-- the frame-time ones); nil when it does not.
function story.sequenceTime(player)
    local function seconds(frameTime)
        return frameTime.Time.FrameNumber.Value * frameTime.Rate.Denominator / frameTime.Rate.Numerator
    end
    local position, length
    pcall(function() position = player:GetPlaybackPosition() end)
    if type(position) ~= "number" then position = nil; pcall(function() position = seconds(player:GetCurrentTime()) end) end
    pcall(function() length = player:GetLength() end)
    if type(length) ~= "number" then length = nil; pcall(function() length = seconds(player:GetDuration()) end) end
    return type(position) == "number" and position or nil, type(length) == "number" and length or nil
end

function story.sequencePlayer(actor)
    local player
    pcall(function() player = validObject(actor.SequencePlayer) end)
    return player
end

-- Cutscenes (level sequences): each start and end is logged; an end well before the cutscene's length is a skip.
function story.watchSequences(now)
    story.sequenceActors = {}
    for _, actor in ipairs(FindAllOf("LevelSequenceActor") or {}) do
        local name = actor:IsValid() and fname(actor)
        local player = name and story.sequencePlayer(actor)
        if player then
            story.sequenceActors[name] = actor
            local playing = false
            pcall(function() playing = player:IsPlaying() == true end)
            local known = story.sequences[name]
            if playing then
                local position, length = story.sequenceTime(player)
                if not known or not known.playing then
                    story.sequences[name] = { playing = true, since = now, position = position, length = length }
                    story.played[name] = true
                    log(string.format("Cutscene %s started here%s", name, length and string.format(" (%.1f s long)", length) or " (length unknown)"))
                else
                    known.position, known.length = position or known.position, length or known.length
                end
            elseif known and known.playing then
                known.playing = false
                local skipped = known.length and known.position and known.position < known.length - 2
                if skipped then story.skips[name] = now end
                log(string.format("Cutscene %s ended here after %d s%s", name, now - known.since,
                    skipped and string.format(" (skipped at %.1f of %.1f s)", known.position, known.length) or ""))
            end
        end
    end
end

-- Cutscenes sent as playing: a looping one (a train, a flag) would hide the copies for good, so each is sent for
-- its length and 5 s more, or for a minute when the length is unknown.
function story.playingNow(now)
    local list = {}
    for name, known in pairs(story.sequences) do
        if known.playing and now - known.since <= (known.length and known.length + 5 or 60) then list[#list + 1] = name end
    end
    return list
end

-- Saves: the game instance names its current autosave and quick save; a change within a world is a save.
function story.watchSaves()
    local instance = validObject(FindFirstOf("Partisans_GameInstance_C"))
    if not instance then return end
    local names = {}
    for _, field in ipairs({ "CurrentAutoSaveName", "CurrentQuickSaveName" }) do
        local value = "-"
        pcall(function() value = instance[field]:ToString() end)
        names[#names + 1] = value ~= "" and value or "-"
    end
    local text = table.concat(names, " ")
    if story.saveNames and story.saveNames ~= text then
        story.saves = story.saves + 1
        local before = {}
        for value in story.saveNames:gmatch("%S+") do before[#before + 1] = value end
        story.saveKind = before[2] ~= names[2] and "quick" or "auto"
        log(string.format("Saved here (%s save %d): %s -> %s", story.saveKind, story.saves, story.saveNames, text))
    end
    story.saveNames = text
end

-- Host: its enemies that are suspicious of, or after, a copy of player 2's fighter. Player 2's own enemies are
-- puppets without senses, so player 2 never sees them notice anyone: this tells it in time (1.8.1: the host's
-- guard noticed player 2's sneaking Zorin five times, each time 2 s before the alert).
function story.watchSpotted()
    local now = os.time()
    story.keyNames = story.keyNames or { { FName("TargetActor"), "t" }, { FName("SuspiciousTarget"), "s" } }
    for name, actor in pairs(view.index) do
        if actor:IsValid() and not view.hiddenByUs[name] and not copyNames[name] and isEnemy(actor) then
            pcall(function()
                local blackboard = validObject(actor.Controller.Blackboard)
                if not blackboard then return end
                for _, key in ipairs(story.keyNames) do
                    local target = objectName(blackboard:GetValueAsObject(key[1]))
                    local source = view.copySource[target]
                    if source then
                        rare("spotted:" .. source .. name, 10, string.format("Enemy %s is %s player 2's %s (its copy here): warning player 2",
                            name, key[2] == "t" and "after" or "suspicious of", source))
                        story.spotted[source .. " " .. name] = { fighter = source, enemy = name, kind = key[2], at = now }
                        return
                    end
                end
            end)
        end
    end
end

-- Once a second: cutscenes, saves, triggers this game set off, and the replayed triggers checked.
function story.watch()
    if coopMode ~= "mirror" then return end
    local now = os.time()
    if story.world ~= view.worldKey then
        story.world, story.sequences, story.skips, story.played, story.fired, story.tries = view.worldKey, {}, {}, {}, {}, {}
        story.saveNames, story.spotted, story.firstScan = nil, {}, true
        story.paused, story.pauseCount, story.pauseSeen, story.expectPause = false, 0, nil, nil
    end
    pcall(story.watchSequences, now)
    pcall(story.watchSaves)
    story.ticks = (story.ticks or 0) + 1
    local pending = false
    for _, try in pairs(story.tries) do pending = pending or not try.checked end
    if story.ticks % 2 == 1 and not pending then return end -- triggers every 2 s (FindAllOf is not cheap)
    local fired, actors = story.scanTriggers()
    story.triggerActors = actors
    for name in pairs(fired) do
        if not story.fired[name] then
            story.fired[name] = true
            if not story.firstScan then log("Trigger set off here: " .. name .. " (" .. actors[name].class .. ")") end
        end
    end
    story.firstScan = false
    -- A trigger set off here like in the other game: did it take?
    for name, try in pairs(story.tries) do
        if not try.checked and now - try.at >= 3 then
            try.checked = true
            log(string.format("Trigger %s (%s) set off like in the other game: %s", name, try.class,
                fired[name] and "it took" or "no effect (its flag did not change)"))
        end
    end
end

function story.write(lines)
    if coopMode ~= "mirror" then return end
    local now = os.time()
    if share.quests then
        local keys, byKey = story.keepers()
        for _, key in ipairs(keys) do
            lines[#lines + 1] = string.format("Q %s %d %d", key, byKey[key].active and 1 or 0, byKey[key].completed and 1 or 0)
        end
    end
    if share.failure then lines[#lines + 1] = "F " .. story.deathScreens end
    if share.triggers then for name in pairs(story.fired) do lines[#lines + 1] = "R " .. name end end
    for _, name in ipairs(story.playingNow(now)) do lines[#lines + 1] = "V " .. name end
    for name, at in pairs(story.skips) do if now - at <= 5 then lines[#lines + 1] = "X " .. name end end
    lines[#lines + 1] = "Z " .. story.saves .. " " .. story.saveKind
    if share.doors and story.doorWorld == view.worldKey then
        for name, door in pairs(story.doors) do
            if door.opens > 0 then lines[#lines + 1] = "J " .. name .. " " .. door.opens end
        end
    end
    if share.pause then lines[#lines + 1] = "U " .. story.pauseCount .. " " .. (story.paused and 1 or 0) end
    if role == "Host" and share.warn then
        for key, spot in pairs(story.spotted) do
            if now - spot.at <= 2 then lines[#lines + 1] = string.format("W %s %s %s", spot.fighter, spot.enemy, spot.kind)
            else story.spotted[key] = nil end
        end
    end
end

-- One line of the other game's world.txt; false if it is not a story line.
function story.parse(line, peer)
    local first = line:sub(1, 2)
    if not story.kinds[first] then return false end
    if first == "Q " then
        local key, active, completed = line:match("^Q (%S+) ([01]) ([01])")
        if key then peer.quests[key] = { active = active == "1", completed = completed == "1" } end
    elseif first == "F " then peer.fails = tonumber(line:match("^F (%d+)"))
    elseif first == "R " then local name = line:match("^R (%S+)"); if name then peer.triggers[name] = true end
    elseif first == "V " then local name = line:match("^V (%S+)"); if name then peer.sequences[name] = true end
    elseif first == "X " then local name = line:match("^X (%S+)"); if name then peer.skips[name] = true end
    elseif first == "Z " then
        local count, kind = line:match("^Z (%d+) (%S+)")
        peer.saves, peer.saveKind = tonumber(count), kind
    elseif first == "W " then
        local fighter, enemy, kind = line:match("^W (%S+) (%S+) ([st])")
        if fighter then peer.spotted[#peer.spotted + 1] = { fighter = fighter, enemy = enemy, kind = kind } end
    elseif first == "J " then
        local name, opens = line:match("^J (%S+) (%d+)")
        if name then peer.doors[name] = tonumber(opens) end
    elseif first == "U " then
        local count, paused = line:match("^U (%d+) ([01])")
        if count then peer.pauseCount, peer.paused = tonumber(count), paused == "1" end
    end
    return true
end
-- Why no copy of the other player's fighter is shown for now (nil: show it). A fighter that is not in the mission
-- there (PartisanActivityState 1: Fetisov and Sanek wait at the camp) would be one here: the host's enemies looked
-- at such copies in 1.8.1.
function story.holdCopy(wantedPose, peerCutscene, paired)
    local activity = wantedPose and wantedPose[4]
    if activity and activity ~= "0" and activity ~= "-" then return "inactive", "not in the mission there (PartisanActivityState " .. activity .. ")" end
    if peerCutscene then return "cutscene", "a cutscene plays there" end
    if paired < story.copyDelay then return "young", "its world was seen here " .. paired .. " s ago (mission intro), copies come after " .. story.copyDelay .. " s" end
end
function story.newPeer() return { quests = {}, triggers = {}, sequences = {}, skips = {}, spotted = {}, doors = {} } end

function story.deadScreenHere()
    local screen
    pcall(function() screen = validObject(gameState().CurrentDeadScreen) end)
    return screen
end

-- The other game lost the mission: bring up the death screen here, the way a failed quest does it.
-- One call only: a second one could stack a second death screen if the first comes up a moment later.
function story.showDeathScreen()
    local keys, byKey = story.keepers()
    local keeper = keys[1] and byKey[keys[1]]
    if keeper and pcall(function() keeper.actor:CreateDeadScreen() end) then
        return "the quest keeper's CreateDeadScreen" .. (story.deadScreenHere() and "" or " (not seen yet)")
    end
    local ok, err = pcall(function() gameState():CreateDeadScreenWidget() end)
    if ok then return "the game state's CreateDeadScreenWidget" .. (story.deadScreenHere() and "" or " (not seen yet)") end
    return nil, tostring(err)
end

-- What the other game did since the pairing, replayed here. `settled`: the two worlds are paired.
function story.read(peer, settled)
    if coopMode ~= "mirror" then return end
    local now = os.time()
    -- Player 2: the host's enemy noticed our fighter (copy there).
    if role ~= "Host" and share.warn then
        for _, spot in ipairs(peer.spotted) do
            local who = (spot.fighter:match("^BP_Partisan_([%a]+)_C") or spot.fighter)
            rare("warned:" .. spot.fighter .. spot.enemy, 6, string.format("The host's %s is %s our %s: warned", spot.enemy,
                spot.kind == "t" and "after" or "suspicious of", spot.fighter))
            if (story.warnedAt or 0) + 4 <= now and showEvent then
                story.warnedAt = now
                showEvent(spot.kind == "t" and ("Враг хоста атакует твоего бойца: " .. who)
                    or ("Тебя замечают у хоста: " .. who .. " — уйди из поля зрения врага"))
            end
        end
    end
    if not settled then return end
    local base = view.story
    if not base then
        -- Paired just now: what the other game did before is its own; only differences are logged.
        base = { quests = {}, triggers = {}, sequences = {}, skips = {}, fails = peer.fails or 0, saves = peer.saves or 0,
            doors = {}, pauseCount = peer.pauseCount or 0 }
        for name, opens in pairs(peer.doors) do base.doors[name] = opens end
        local keys, byKey = story.keepers()
        local differ = {}
        for key, quest in pairs(peer.quests) do
            base.quests[key] = quest.completed
            local here = byKey[key]
            if not here then differ[#differ + 1] = key .. " (not here)"
            elseif here.completed ~= quest.completed then differ[#differ + 1] = key .. (quest.completed and " (done there)" or " (done here)") end
        end
        for name in pairs(peer.triggers) do base.triggers[name] = true end
        for name in pairs(peer.sequences) do base.sequences[name] = true end
        for name in pairs(peer.skips) do base.skips[name] = true end
        view.story = base
        table.sort(differ)
        log(string.format("Story paired: %d quest stages here, %d there%s", #keys, (function() local n = 0 for _ in pairs(peer.quests) do n = n + 1 end return n end)(),
            #differ > 0 and ("; not the same: " .. table.concat(differ, ", "):sub(1, 1200)) or ", the same"))
        return
    end
    -- Quest stages finished there since the pairing: finished here too.
    if share.quests then
        local byKey
        for key, quest in pairs(peer.quests) do
            if quest.completed and not base.quests[key] then
                base.quests[key] = true
                if not byKey then _, byKey = story.keepers() end
                local here = byKey[key]
                if not here then
                    log("Quest stage " .. key .. " was finished in the other game; there is no such stage here")
                elseif here.completed then
                    log("Quest stage " .. key .. " was finished in the other game and here")
                else
                    local ok, err = pcall(function() here.actor:ForceFinishQuest() end)
                    log("Quest stage " .. key .. " was finished in the other game: " .. (ok and "finished here too" or ("finishing it here failed: " .. tostring(err))))
                    if ok and showEvent then showEvent("Напарник выполнил этап задания: он засчитан и тебе") end
                end
            elseif not quest.completed and base.quests[key] then
                base.quests[key] = false
            end
        end
    end
    -- A death screen there: the mission is lost for both. Given a second and a half to come up here by itself
    -- (the same alert or a quest stage above may bring it).
    if share.failure and peer.fails and peer.fails > base.fails then
        base.failSince = base.failSince or now
        if story.deadScreenHere() then
            base.fails, base.failSince = peer.fails, nil
        elseif now - base.failSince >= 2 then
            base.fails, base.failSince = peer.fails, nil
            local how, err = story.showDeathScreen()
            log("The other game lost the mission (death screen there): " .. (how and ("death screen here too, through " .. how) or ("no death screen here: " .. tostring(err))))
            if how and showEvent then showEvent("Миссия провалена у напарника: она провалена и у тебя") end
        end
    end
    -- Save points and dialogue triggers set off there: set off here with our own fighter.
    if share.triggers then
        for name in pairs(peer.triggers) do
            if not base.triggers[name] then
                base.triggers[name] = true
                local here = story.triggerActors[name]
                if not here or not here.actor:IsValid() then
                    log("Trigger " .. name .. " was set off in the other game; there is no such trigger here")
                elseif story.fired[name] then
                    log("Trigger " .. name .. " was set off in the other game and here")
                else
                    local fighter = story.ownFighter()
                    local ok, err = false, "no own fighter in the mission"
                    if fighter then ok, err = pcall(function() here.actor:ReceiveActorBeginOverlap(fighter) end) end
                    story.tries[name] = { at = now, class = here.class }
                    log(string.format("Trigger %s (%s) was set off in the other game: %s", name, here.class,
                        ok and ("set off here with " .. tostring(fname(fighter))) or ("cannot set it off here: " .. tostring(err))))
                end
            end
        end
    end
    -- Cutscenes: one that starts there starts here (if it did not play here yet); one skipped there is skipped here.
    for name in pairs(peer.sequences) do
        if not base.sequences[name] then
            base.sequences[name] = true
            local actor = story.sequenceActors and story.sequenceActors[name]
            local player = actor and actor:IsValid() and story.sequencePlayer(actor)
            local playing = false
            if player then pcall(function() playing = player:IsPlaying() == true end) end
            if not share.cutscenes then
                log("Cutscene " .. name .. " started in the other game (not replayed: share.cutscenes is off)")
            elseif not player then
                log("Cutscene " .. name .. " started in the other game; there is no such cutscene here")
            elseif story.played[name] or playing then
                story.played[name] = true
                log("Cutscene " .. name .. " started in the other game; it " .. (playing and "plays" or "played") .. " here already")
            else
                local ok, err = pcall(function() player:Play() end)
                story.played[name] = ok or nil
                log("Cutscene " .. name .. " started in the other game: " .. (ok and "started here too" or ("starting it here failed: " .. tostring(err))))
            end
        end
    end
    for name in pairs(base.sequences) do
        if not peer.sequences[name] then base.sequences[name] = nil end
    end
    for name in pairs(peer.skips) do
        if not base.skips[name] then
            base.skips[name] = true
            local known = story.sequences[name]
            if share.cutsceneSkip and known and known.playing then
                local actor = story.sequenceActors and story.sequenceActors[name]
                local player = actor and actor:IsValid() and story.sequencePlayer(actor)
                local ok = player and (pcall(function() player:GoToEndAndStop() end) or pcall(function() player:Stop() end))
                log("Cutscene " .. name .. " was skipped in the other game: " .. (ok and "skipped here too" or "skipping it here failed"))
                if ok and showEvent then showEvent("Напарник пропустил катсцену: она пропущена и у тебя") end
            else
                log("Cutscene " .. name .. " was skipped in the other game" .. (known and known.playing and " (not here: share.cutsceneSkip is off)" or ""))
            end
        end
    end
    -- Doors opened there since the pairing: opened here (see story.openDoor).
    if share.doors then
        for name, opens in pairs(peer.doors) do
            if opens > (base.doors[name] or 0) and story.openDoor(name, now) then base.doors[name] = opens end
        end
    end
    -- The tactical pause, set or lifted there: the same here.
    if share.pause and peer.pauseCount and peer.pauseCount > base.pauseCount then
        base.pauseCount = peer.pauseCount
        if peer.paused ~= story.paused then
            local ok, err = story.setPause(peer.paused)
            log("The other game " .. (peer.paused and "set" or "lifted") .. " the tactical pause: "
                .. (ok and ((peer.paused and "paused here too" or "lifted here too") .. (err and (" (" .. err .. ")") or ""))
                    or ("failed here: " .. tostring(err))))
            if ok and showEvent then showEvent(peer.paused and "Напарник поставил паузу" or "Напарник снял паузу") end
        end
    end
    -- Saves made there: logged, a save point is replayed above as a trigger.
    if peer.saves and peer.saves > base.saves then
        base.saves = peer.saves
        log(string.format("The other game saved (%s save %d)%s", tostring(peer.saveKind), peer.saves,
            peer.saveKind == "quick" and ": a quick save is not repeated here (no way known yet)" or ""))
    end
end

-- Doors (1.9.0). Each game counts how often each of its placed doors opened (DoorState 1 -> 0; the game's
-- EDoors_State_Enum: Open=0, Close=1, and a door closes by itself after its CloseTime, 4 s) and writes
-- "J <door> <opens>". A door that opened there since the pairing opens here: Open(), then ForceOpenDoor() if it is
-- still shut two seconds later. An opening replayed here is not counted (for three seconds after it), or the two
-- games would open the door back and forth.
function story.doorState(actor)
    local ok, state = pcall(function() return actor.DoorState end)
    return ok and tonumber(state) or nil
end
function story.findDoors()
    local list = {}
    for _, actor in ipairs(FindAllOf("Core_Gate_C") or {}) do
        local name = actor:IsValid() and fname(actor)
        if name then list[name] = actor end
    end
    if next(list) == nil then -- the world watch's objects with a DoorState (see watchWorldObjects)
        for name, item in pairs(worldWatch.watched) do
            if item.state and item.state.DoorState ~= nil and item.actor:IsValid() then list[name] = item.actor end
        end
    end
    local added = {}
    for name, actor in pairs(list) do
        local door = story.doors[name]
        if story.placed(name) and (not door or not door.actor:IsValid()) then
            story.doors[name] = { actor = actor, opens = door and door.opens or 0, state = story.doorState(actor) }
            added[#added + 1] = name
        end
    end
    if #added > 0 then
        table.sort(added)
        log(string.format("Doors watched: %d new (%s)", #added, table.concat(added, ", "):sub(1, 800)))
    end
end
function story.watchDoors()
    if coopMode ~= "mirror" or not share.doors then return end
    local now = os.time()
    if story.doorWorld ~= view.worldKey then story.doorWorld, story.doors, story.doorTicks = view.worldKey, {}, 0 end
    story.doorTicks = story.doorTicks + 1
    if story.doorTicks % 20 == 1 then story.findDoors() end -- every 10 s
    for name, door in pairs(story.doors) do
        if door.actor:IsValid() then
            local state = story.doorState(door.actor)
            if door.state == 1 and state == 0 and not (door.remoteUntil and now <= door.remoteUntil) then
                door.opens = door.opens + 1
                log("Door " .. name .. " opened here (" .. door.opens .. ")")
            end
            if state ~= nil then door.state = state end
            if door.forceAt and now >= door.forceAt then
                door.forceAt = nil
                if story.doorState(door.actor) == 1 then
                    door.remoteUntil = now + 3
                    local ok, err = pcall(function() door.actor:ForceOpenDoor() end)
                    log("Door " .. name .. " stayed shut after Open(): ForceOpenDoor()" .. (ok and "" or (" failed: " .. tostring(err))))
                end
            end
        end
    end
end
-- Returns false while this game may not have found the door yet (the first 20 s of its world): tried again later.
function story.openDoor(name, now)
    local door = story.doors[name]
    if not door or not door.actor:IsValid() then
        if story.doorTicks < 40 then return false end
        log("Door " .. name .. " was opened in the other game; there is no such door here")
        return true
    end
    if story.doorState(door.actor) == 0 then
        log("Door " .. name .. " was opened in the other game; it is open here already")
        return true
    end
    door.remoteUntil = now + 3
    local ok, err = pcall(function() door.actor:Open() end)
    if ok then door.forceAt = now + 2
    else ok = pcall(function() door.actor:ForceOpenDoor() end) end
    log("Door " .. name .. " was opened in the other game: " .. (ok and "opened here too" or ("opening it here failed: " .. tostring(err))))
    return true
end

-- The tactical pause (1.9.0). The controller (BP_PartisanController_C, see the header dump) keeps it in IsPause and
-- sets it with SetPause(IsSet, IsForce); IsForce, IsForcePaused and IsPauseSetByMenu are the game's own pauses (a
-- menu, a dialogue), which each game keeps to itself. IsPause is read four times a second: a pause set or lifted by
-- the player is counted and written as "U <changes> <0|1>", and a newer change there is made here through the same
-- SetPause. Such a change is expected for two seconds and not counted, or the two games would bounce it.
function story.onPause(isSet, isForce)
    if isForce then story.forceAt = os.time() end
    if story.pauseLogs < 200 then
        story.pauseLogs = story.pauseLogs + 1
        log(string.format("Pause here: SetPause(IsSet=%s, IsForce=%s)%s", tostring(isSet), tostring(isForce),
            story.applyingPause and " (from the other game)" or ""))
    end
end
function story.watchPause()
    if coopMode ~= "mirror" or not share.pause or story.applyingPause then return end
    local controller = partisanController()
    if not controller then return end
    local now = os.time()
    local paused, forced = nil, false
    pcall(function() paused = controller.IsPause == true end)
    pcall(function() forced = controller.IsForcePaused == true or controller.IsPauseSetByMenu == true end)
    if paused == nil or paused == story.pauseSeen then return end
    local first = story.pauseSeen == nil
    story.pauseSeen = paused
    local expected = story.expectPause
    if expected and expected.state == paused and now <= expected.untilAt then
        story.paused, story.expectPause = paused, nil
        return
    end
    if first or forced or (story.forceAt and now - story.forceAt <= 1) or paused == story.paused then
        if not first then log("Pause here " .. (paused and "set" or "lifted") .. " by the game itself (not shared)") end
        return
    end
    story.paused, story.pauseCount = paused, story.pauseCount + 1
    log("Pause here " .. (paused and "set" or "lifted") .. " by the player (" .. story.pauseCount .. ")")
end
function story.setPause(state)
    local controller = partisanController()
    if not controller then return false, "no player controller" end
    story.expectPause, story.applyingPause = { state = state, untilAt = os.time() + 2 }, true
    local ok, err = pcall(function() controller:SetPause(state, false) end)
    story.applyingPause = nil
    local now
    pcall(function() now = controller.IsPause end)
    if ok and now ~= nil and now ~= state then return true, "IsPause stays " .. tostring(now) .. " for now" end
    return ok, err
end
gameHooks.onPause = story.onPause

-- ------------------------------------------------------------ snapshot --
-- The bridge carries ASCII only: bytes outside it (a Cyrillic letter in a class name) travel as %XX.
local function escape(text) return (text:gsub("[\128-\255%%]", function(c) return string.format("%%%02X", c:byte()) end)) end
local function unescape(text) return (text:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)) end
local lastWorld
local function writeWorld()
    if role ~= "Host" and coopMode == "join" then return end -- in a joined game player 2 has no world of its own
    local map = mapPath()
    if view.worldKey ~= worldKey(map) then resetView(map) end
    local lines, classes = { "M " .. map, "S " .. sessionId .. " " .. worldSerial }, {}
    local withOthers = role == "Host"
    for _, actor in ipairs(FindAllOf("Character") or {}) do
        local name = actor:IsValid() and fname(actor)
        if name and not name:find("%s") and not view.copies[name] and not copyNames[name] then
            local kind = kindOf(actor)
            local class, path = classPath(actor)
            -- In a shared squad player 2's fighters only follow the host's: they are not sent as a squad of its own.
            local followsHost = kind == "P" and role ~= "Host" and shared.on
            if (kind == "P" or withOthers) and not followsHost and not ignoredClass(class) then
                local position = actor:K2_GetActorLocation()
                local rotation = actor:K2_GetActorRotation()
                local alive, health = lifeOf(actor, name)
                if path and not classes[class] then classes[class] = true; lines[#lines + 1] = "C " .. class .. " " .. path end
                -- 1.8.3: an enemy's line ends with where it looks, see pose.look. 1.9.1: its cone of vision (yaw and
                -- pitch), the controller's rotation only if it has no cone.
                local look = ""
                if kind == "E" and share.look then
                    local yaw, pitch = pose.coneOf(actor, name)
                    if yaw then look = " " .. math.floor(yaw + 0.5) .. (pitch and (" " .. math.floor(pitch + 0.5)) or "") end
                end
                lines[#lines + 1] = string.format("%s %s %d %d %d %d %d %d %s%s", kind, name,
                    math.floor(position.X + 0.5), math.floor(position.Y + 0.5), math.floor(position.Z + 0.5),
                    math.floor((rotation.Yaw or 0) + 0.5), alive, health, class, look)
                if kind == "P" then
                    -- Our fighter's pose, for its copy in the other game; each change is logged, so the log shows
                    -- what hiding (crate, wall, bushes, a house) changes on a fighter.
                    local values = pose.of(actor)
                    lines[#lines + 1] = "T " .. name .. " " .. table.concat(values, " ")
                    view.poses = view.poses or {}
                    local before = view.poses[name]
                    if before and (view.poseLogs or 0) < 300 then
                        local changes = pose.changes(before, values)
                        if changes ~= "" then
                            view.poseLogs = (view.poseLogs or 0) + 1
                            log("Own fighter " .. name .. " pose: " .. changes)
                        end
                    end
                    view.poses[name] = values
                end
            end
        end
        if #lines >= 450 then break end
    end
    for name in pairs(view.kills) do lines[#lines + 1] = "K " .. name end
    local keep = {}
    for _, hit in ipairs(view.hits) do
        if os.time() - hit.at <= 3 then
            keep[#keep + 1] = hit
            lines[#lines + 1] = string.format("H %d %s %.1f", hit.number, hit.name, hit.damage)
        end
    end
    view.hits = keep
    keep = {}
    for _, damage in ipairs(view.damages) do
        if os.time() - damage.at <= 3 then
            keep[#keep + 1] = damage
            lines[#lines + 1] = string.format("D %d %s %.1f", damage.number, damage.name, damage.damage)
        end
    end
    view.damages = keep
    if role == "Host" and share.alert then lines[#lines + 1] = hostAlertLine() end
    if role == "Host" and share.restart and deathButton.fn then
        lines[#lines + 1] = "B " .. deathButton.count .. " " .. deathButton.fn
    end
    -- 1.9.1: player 2's game says it follows the host's squad; only then does the host share it (an older player 2
    -- would keep its own squad, and the host would stop showing it).
    if role ~= "Host" and coopMode == "mirror" and share.commonSquad then lines[#lines + 1] = "Y follow" end
    if role == "Host" and coopMode == "mirror" and shared.on then
        lines[#lines + 1] = "Y shared " .. assignment.generation
        for slot = 1, maxSlots do
            local fighter = assignment.fighters[slot]
            local name = fighter and fighter.actor:IsValid() and fname(fighter.actor)
            if name then lines[#lines + 1] = "O " .. slot .. " " .. name end
        end
    end
    story.write(lines)
    articyLines(lines)
    local text = escape(table.concat(lines, "\n"))
    if text ~= lastWorld and write(paths.world, text, true) then lastWorld = text end
end

-- ---------------------------------------------------------------- apply --
local function reindex()
    view.index = {}
    for _, actor in ipairs(FindAllOf("Character") or {}) do
        local name = actor:IsValid() and fname(actor)
        if name then view.index[name] = actor end
    end
    view.indexedAt = view.tick
end

-- A copy that no entry owns any more (its view was reset, removing it failed) would stand next to the real
-- fighter as a clone: hide it at once and remove it.
local function sweepLeftoverCopies()
    local owned = {}
    for _, entry in pairs(view.entries) do
        if entry.copy and entry.localName then owned[entry.localName] = true end
    end
    for name, actor in pairs(view.index) do
        if copyNames[name] and not owned[name] and actor:IsValid() then
            view.copies[name], view.bound[name], view.copySource[name] = nil, nil, nil
            stopLocalAi(actor)
            setHidden(actor, true)
            local removed = pcall(function() actor:K2_DestroyActor() end)
            view.index[name] = nil
            view.leftovers = (view.leftovers or 0) + 1
            rare("leftover:" .. name, 600, "Removed a leftover copy " .. name .. (removed and "" or " (hidden, removal failed)"))
        end
    end
end

-- The nearest local character of the same class that is not bound to one of the other side yet.
local function nearestFree(class, x, y, radius)
    radius = radius or 2500
    local best, bestName, bestDistance = nil, nil, radius * radius
    for name, actor in pairs(view.index) do
        if not view.bound[name] and not view.copies[name] and not copyNames[name] and actor:IsValid() and className(actor) == class then
            local position = actor:K2_GetActorLocation()
            local distance = (position.X - x) ^ 2 + (position.Y - y) ^ 2
            if distance < bestDistance then best, bestName, bestDistance = actor, name, distance end
        end
    end
    return best, bestName
end

local function makeCopy(key, path, class, x, y, z, yaw)
    if not path or view.failedClass[path] then return nil end
    local ok, copy = pcall(spawnCopy, path, x, y, z, yaw)
    if ok and copy then
        local name = fname(copy)
        if name then copyNames[name] = true end
        view.copies[name or key] = true
        local controller = "none"
        pcall(function()
            local c = copy.Controller
            if c and c:IsValid() then controller = c:GetClass():GetFName():ToString() end
        end)
        rare("copy:" .. tostring(class), 600, "Copy of " .. tostring(class) .. " created, controller: " .. controller)
        return copy
    end
    view.failedClass[path] = true
    log("Cannot create a copy of " .. tostring(class) .. ": " .. tostring(copy))
end

local function readPeerWorld()
    local text
    local file = io.open(paths.peerWorld, "rb")
    if file then text = file:read("*a"); file:close() end
    if not text then return end
    local map = mapPath()
    if view.worldKey ~= worldKey(map) then resetView(map) end
    -- Parsed on every read (4 times a second), changed or not: deaths and extras are checked against it.
    text = unescape(text)
    view.tick = view.tick + 1
    if view.tick - view.indexedAt >= 8 then reindex(); sweepLeftoverCopies() end
    local classes, entries, killed, hits, damages, articy, poses = {}, {}, {}, {}, {}, {}, {}
    local peerSession, peerSerial, hostAlert, peerShared, hostButton, peerFollows
    local owners, peer = {}, story.newPeer()
    view.peerMap = nil
    for line in text:gmatch("[^\r\n]+") do
        local first = line:sub(1, 2)
        if first == "M " then view.peerMap = line:sub(3)
        elseif first == "C " then
            local class, path = line:match("^C (%S+) (%S+)")
            if class then classes[class] = path end
        elseif first == "K " then killed[#killed + 1] = line:match("^K (%S+)")
        elseif first == "H " then
            local number, name, damage = line:match("^H (%d+) (%S+) ([%d%.]+)")
            if number then hits[#hits + 1] = { tonumber(number), name, tonumber(damage) } end
        elseif first == "D " then
            local number, name, damage = line:match("^D (%d+) (%S+) ([%d%.]+)")
            if number then damages[#damages + 1] = { tonumber(number), name, tonumber(damage) } end
        elseif first == "G " then
            local number, name, value = line:match("^G (%d+) (%S+) (.*)$")
            if number then articy[#articy + 1] = { tonumber(number), name, value } end
        elseif first == "S " then
            local session, serial = line:match("^S (%S+) (%d+)")
            peerSession, peerSerial = session, tonumber(serial)
        elseif first == "Y " then
            peerShared = tonumber(line:match("^Y shared (%d+)")) or peerShared
            peerFollows = peerFollows or line == "Y follow"
        elseif first == "O " then
            local slot, name = line:match("^O ([1-6]) (%S+)")
            if slot then owners[name] = tonumber(slot) end
        elseif first == "A " then
            local count, active, argument = line:match("^A (%d+) ([01]) (%S+)")
            if count then hostAlert = { count = tonumber(count), active = active == "1", argument = argument } end
        elseif first == "B " then
            local count, fn = line:match("^B (%d+) ([%w_]+)")
            if count then hostButton = { count = tonumber(count), fn = fn } end
        elseif first == "T " then
            local name, values = line:match("^T (%S+) (.+)$")
            if name then poses[name] = pose.parse(values) end
        elseif story.parse(line, peer) then -- quest stages, death screens, triggers, cutscenes, saves, warnings
        else
            local entry = { line:match("^([PEN]) (%S+) (%-?%d+) (%-?%d+) (%-?%d+) (%-?%d+) ([01]) (%-?%d+) ?(%S*) ?(%-?%d*) ?(%-?%d*)") }
            if entry[1] then entries[#entries + 1] = entry end
        end
    end
    local sameMap = view.peerMap == nil or view.peerMap == map
    local mirrorMode = coopMode == "mirror"
    -- The other game started anew (its numbering too): forget the numbers seen from the old one.
    if peerSession and peerSession ~= view.peerSession then
        if view.peerSession then view.lastHit, view.lastDamage, gv.lastIn = 0, 0, 0 end
        view.peerSession, view.hostSerial = peerSession, nil
    end
    -- Pairing (1.8.2): right after a load, ours or the other game's, the other side may still show its old world.
    -- For `story.settle` seconds after this view first saw the other game's world (or saw it enter a new one) no
    -- kill, hit or damage goes either way and no story step is replayed; copies of its fighters wait a bit longer
    -- (`story.copyDelay`), the mission intro moves the fighters around (1.8.1: the host's enemies spotted player 2's
    -- copies at the intro's spot right after a load).
    if mirrorMode and peerSerial and (peerSerial ~= view.peerSerialSeen or peerSession ~= view.peerSessionSeen) then
        if view.peerSerialSeen then
            log(string.format("The other game entered a new world (%s/%d): pairing again", tostring(peerSession), peerSerial))
        end
        view.peerSerialSeen, view.peerSessionSeen, view.peerWorldSince = peerSerial, peerSession, os.time()
        view.settledAt, view.story = nil, nil
    end
    local paired = os.time() - (view.peerWorldSince or 0)
    local settled = not mirrorMode or paired >= story.settle
    if mirrorMode and settled and not view.settledAt and view.peerWorldSince then
        view.settledAt = os.time()
        log(string.format("Paired with the other game's world for %d s: kills, hits and story steps are synced from now on", paired))
    end
    -- The host handed fighters over: from now on this game shows the host's squad with player 2's own fighters.
    -- Off in 1.8.1-1.9.0 (share.squad): each player kept their own squad, whatever an older host sent. On again
    -- since 1.9.1 by itself (share.commonSquad).
    -- The common squad waits for the pairing too: right after a restart the host's game may still send its old world.
    if role ~= "Host" and mirrorMode and shared.allowed() and sameMap and peerShared and not shared.on
        and (share.squad or view.settledAt) then
        shared.on = true
        log("The host made the squad shared (handover " .. peerShared .. "): own fighters now follow the host's fighters")
        if showEvent then
            showEvent(share.commonSquad and "Отряд общий: командуй любым бойцом, приказ выполнит игра хоста"
                or "Отряд общий: твои бойцы повторяют бойцов хоста, приказы переданным бойцам идут через хоста")
        end
        for key, entry in pairs(view.entries) do
            if entry.squad and entry.copy then -- a copy of the host's fighter gives way to our own fighter
                pcall(function() entry.actor:K2_DestroyActor() end)
                dropEntry(key, entry)
            end
        end
    end
    if role ~= "Host" then shared.owners, shared.generation = owners, peerShared end
    view.peerFollows = peerFollows
    -- The host pressed a button on its death screen ("Last save", "Restart", ...): the same button is pressed on
    -- player 2's death screen, so each game loads its own last save point the way the game does it. Presses made
    -- before this world was seen here are not repeated.
    if role ~= "Host" and mirrorMode and share.restart and view.peerMap == map then
        if view.buttonSeen == nil then
            view.buttonSeen = hostButton and hostButton.count or 0
        elseif hostButton and hostButton.count > view.buttonSeen then
            view.buttonSeen = hostButton.count
            local screen
            pcall(function() screen = validObject(gameState().CurrentDeadScreen) end)
            if screen then
                local ok, err = pcall(function() return screen[hostButton.fn](screen) end)
                if ok then
                    log("The host pressed " .. hostButton.fn .. " on its death screen: pressed it here too")
                    if showEvent then showEvent("Хост нажал кнопку на экране смерти: у тебя нажата та же") end
                    -- The load that follows is this game's own: the host's restart is not repeated on top of it.
                    if not hostButton.fn:find("LoadMenu", 1, true) then
                        view.pressedLikeHost = os.time()
                        -- Until the host's game enters its new world, what it sends is the old one: nothing of it
                        -- is matched here (1.8.1: this game loaded first, matched the old world and killed a guard).
                        deathButton.awaitSerial, deathButton.awaitSince = view.hostSerial or peerSerial or 0, os.time()
                    end
                else
                    log("The host pressed " .. hostButton.fn .. " on its death screen; pressing it here failed: " .. tostring(err))
                end
            else
                log("The host pressed " .. hostButton.fn .. " on its death screen; there is none here: the host's restart is followed as before")
            end
        end
    end
    -- The host restarted the mission (death screen, "restart"): player 2 restarts it too.
    if role ~= "Host" and mirrorMode and peerSerial then
        if not view.hostSerial then view.hostSerial = peerSerial
        elseif peerSerial > view.hostSerial then
            view.hostSerial = peerSerial
            local age = os.time() - (view.startedAt or 0)
            local pressed = view.pressedLikeHost and os.time() - view.pressedLikeHost < 20
            if share.restart and view.peerMap == map and not view.restarting and pressed then
                -- Player 2's death screen got the host's button a moment ago and this game is loading by itself.
                log(string.format("The host restarted %s; this game pressed the same death screen button %d s ago: no restart on top of it", shortMap(map), os.time() - view.pressedLikeHost))
            elseif share.restart and view.peerMap == map and not view.restarting and age < FRESH_WORLD_SECONDS then
                -- Both death screens were answered: this game is already fresh, a second restart would only
                -- throw the player back once more. Match the host's fresh world again instead.
                log(string.format("The host restarted %s; this game restarted it %d s ago too: matching again without a second restart", shortMap(map), age))
                local serial = view.hostSerial
                resetView(map, true)
                view.hostSerial = serial
                return
            elseif share.restart and view.peerMap == map and not view.restarting then
                view.restarting = true
                local level = shortMap(map)
                log("The host restarted " .. level .. ": restarting it here too")
                if showEvent then showEvent("Хост перезапустил миссию: она перезапускается и у тебя") end
                local ok, err = pcall(function() gameplayStatics():OpenLevel(helpers.GetWorld(), FName(level), true, "") end)
                if not ok then log("Restart failed: " .. tostring(err)); view.restarting = false end
            end
        end
    end
    if role ~= "Host" and deathButton.awaitSerial then
        if (peerSerial and peerSerial > deathButton.awaitSerial) or os.time() - deathButton.awaitSince > 60 then
            log("The host's game " .. ((peerSerial and peerSerial > deathButton.awaitSerial) and "entered its new world" or "sent no new world for a minute") .. ": matching it")
            deathButton.awaitSerial = nil
        else
            rare("await-host", 5, "Waiting for the host's game to enter its new world: its old one is not matched here")
            return
        end
    end
    -- The host's alert: start each one here once (player 2's own enemies never raise one, they are puppets).
    if role ~= "Host" and mirrorMode and share.alert and hostAlert and sameMap then
        if view.alertSeen == nil then view.alertSeen = hostAlert.active and hostAlert.count - 1 or hostAlert.count end
        -- Each new alert of the host counts, whether or not its IsAlertInProgress is set: in 1.7.x the game never
        -- set it when CallAlertStarted ran, so no host alert ever reached player 2 (no such line in any log).
        if hostAlert.count > view.alertSeen then
            log(string.format("The host's alert %d (in progress there: %s): starting it here", hostAlert.count, hostAlert.active and "yes" or "no"))
            view.alertSeen = hostAlert.count
            startAlertHere(hostAlert.argument)
        end
        view.hostAlertActive = hostAlert.active
    end
    -- Damage to enemies in the other game, applied to the same enemy here.
    if mirrorMode and share.enemyDamage and sameMap then
        for _, damage in ipairs(damages) do
            local number, name, amount = damage[1], damage[2], damage[3]
            if number > view.lastDamage and not settled then
                view.lastDamage = number
                rare("settle-damage", 5, "Damage from the other game dropped: the two worlds are not paired yet")
            elseif number > view.lastDamage then
                view.lastDamage = number
                local actor
                if role == "Host" then actor = view.index[name]
                else
                    local entry = view.entries[name]
                    actor = entry and not entry.killed and entry.actor
                end
                local localName = actor and fname(actor)
                if actor and actor:IsValid() and localName and not deaths[localName] then
                    local ok = applyRemoteDamage(actor, amount)
                    rare("dmg:" .. name, 3, string.format("%s took %.1f damage in the other game%s", name, amount, ok and "" or " (damage failed)"))
                end
            end
        end
    end
    if mirrorMode and sameMap then applyArticy(articy) end
    if mirrorMode and sameMap then story.read(peer, settled) end
    local peerCutscene = share.cutscenes and next(peer.sequences) ~= nil
    local stats = { total = 0, synced = 0, engine = 0, missing = 0, hidden = 0, dead = 0, spawned = 0, squad = 0, waiting = 0 }
    local seen, spawns = {}, 0
    local mirror = coopMode == "mirror"

    -- Host, mirror: enemies player 2 killed in its game.
    if role == "Host" and #killed > 0 and not settled then
        rare("settle-kills", 5, "Kills from player 2 wait: the two worlds are not paired yet")
    end
    if role == "Host" then
        for _, name in ipairs(settled and killed or {}) do
            if not view.killsDone[name] then
                view.killsDone[name] = true
                local actor = view.index[name]
                if actor and actor:IsValid() and not deaths[name] then
                    applyingRemote = true -- player 2 reported it: its damage is not sent back
                    local done = killActor(actor)
                    applyingRemote = false
                    log("Player 2 killed " .. name .. (done and "" or " (damage failed)"))
                    view.pendingKills[name] = { actor = actor, tick = view.tick }
                elseif not actor then
                    log("Player 2 killed " .. name .. ", but there is no such character here")
                end
            end
        end
        -- Did the game's damage really kill it? If not, let the body fall so both games agree.
        for name, pending in pairs(view.pendingKills) do
            if not pending.actor:IsValid() or deaths[name] or fallen(pending.actor) then
                log("Kill check: " .. name .. " is dead here too")
                view.pendingKills[name] = nil
            elseif view.tick - pending.tick >= 6 then
                log("Kill check: " .. name .. " did not die from the damage, dropping the body")
                dropBody(pending.actor)
                deaths[name] = true
                view.pendingKills[name] = nil
            end
        end
    end
    -- Hits on our fighters' copies in the other game: apply them to the real fighters here.
    for _, hit in ipairs(hits) do
        local number, name, damage = hit[1], hit[2], hit[3]
        if number > view.lastHit and not settled then
            view.lastHit = number
            rare("settle-hit", 5, "A hit from the other game dropped: the two worlds are not paired yet")
        elseif number > view.lastHit then
            view.lastHit = number
            local actor = view.index[name]
            if actor and actor:IsValid() and not deaths[name] then
                local statics = gameplayStatics()
                local ok = pcall(function() statics:ApplyPointDamage(actor, damage, { X = 0, Y = 0, Z = -1 }, {}, nil, nil, nil) end)
                log(string.format("%s was hit for %.1f in the other game%s", name, damage, ok and "" or " (damage failed)"))
            end
        end
    end

    for _, parsed in ipairs(entries) do
        local kind, name, x, y, z, yaw, alive, _, class, look, lookPitch = table.unpack(parsed)
        x, y, z, yaw, look, lookPitch = tonumber(x), tonumber(y), tonumber(z), tonumber(yaw), tonumber(look), tonumber(lookPitch)
        local hostDead = alive == "0"
        local path = class ~= "" and classes[class]
        -- Which entries this side mirrors: the other squad (as a copy) always in mirror mode; on player 2 the
        -- host's enemies (mirror) or everyone (join). The host only shows player 2's squad.
        local squad = mirror and kind == "P" and not (role == "Host" and shared.on)
        local wanted = sameMap and (squad or (role ~= "Host" and (not mirror or kind == "E")))
        local holdCode, holdText
        if wanted and squad and not shared.on then holdCode, holdText = story.holdCopy(poses[name], peerCutscene, paired) end
        if holdCode then
            -- Counted, so that the cleanup below runs and removes a copy made before.
            stats.total, stats.waiting, wanted = stats.total + 1, stats.waiting + 1, false
            rare("hold:" .. name .. holdCode, 60, "No copy of the other player's " .. name .. " for now: " .. holdText)
        end
        if wanted then
            stats.total = stats.total + 1
            local key = (squad and "peer:" or "") .. name
            seen[key] = true
            local entry = view.entries[key]
            if entry and not entry.actor:IsValid() then dropEntry(key, entry); entry = nil end
            if not entry then
                local actor, localName, copy, follower
                if not squad then
                    actor, localName = view.index[name], name
                    if actor and (not actor:IsValid() or view.bound[name] or view.copies[name]) then actor = nil end
                    if not actor and mirror then actor, localName = nearestFree(class, x, y) end
                elseif shared.on and role ~= "Host" then
                    -- Shared squad: our own fighter of the same class follows the host's one.
                    actor, localName = nearestFree(class, x, y, math.huge)
                    follower = actor ~= nil
                    if follower then log("Own " .. tostring(localName) .. " now follows the host's " .. name) end
                end
                local tooMany = false
                if squad and not actor then
                    local count = 0
                    for _, other in pairs(view.entries) do if other.squad and other.copy then count = count + 1 end end
                    tooMany = count >= MAX_SQUAD_COPIES
                    if tooMany then rare("too-many-squad", 60, "The other player sends more than " .. MAX_SQUAD_COPIES .. " fighters: no more copies are made") end
                end
                if not actor and not hostDead and not tooMany and spawns < story.spawnsPerSnapshot then
                    spawns = spawns + 1
                    actor = makeCopy(key, path, class, x, y, z, yaw)
                    localName, copy = actor and fname(actor), actor ~= nil
                end
                if actor then
                    -- In a joined game the engine may already replicate it; partisans there are player 2's own.
                    local own = not mirror and kind == "P"
                    pcall(function() own = own or (not copy and actor:IsPlayerControlled()) end)
                    entry = { actor = actor, localName = localName, copy = copy, own = own, squad = squad, kind = kind,
                        engine = not copy and roleOf(actor) ~= ROLE_AUTHORITY, hold = { keep = follower }, follower = follower }
                    view.entries[key] = entry
                    if localName then view.bound[localName] = key end
                    if view.hiddenByUs[localName] then view.hiddenByUs[localName] = nil; setHidden(actor, false) end
                    if not entry.own and not entry.engine then stopLocalAi(actor) end
                    if squad and copy and localName then view.copySource[localName] = name end
                    if mirror and role ~= "Host" and not squad and kind == "E" then
                        view.blinded = view.blinded + 1
                        if blindActor(actor) == 0 then rare("blind", 30, "No senses found to switch off on " .. tostring(localName)) end
                    end
                end
            end
            if not entry then
                stats.missing = stats.missing + 1
            elseif entry.engine then
                stats.engine = stats.engine + 1
            else
                entry.target = { X = x, Y = y, Z = z, Yaw = yaw, Look = look, LookPitch = lookPitch }
                entry.moveSent = false
                local localDead = deaths[entry.localName] or fallen(entry.actor)
                if hostDead and not entry.own and not entry.killed and settled then
                    entry.killed, entry.killTick = true, view.tick
                    -- The other game reported it dead: neither a hit on a copy nor damage to an enemy goes back.
                    -- 1.8.1 sent the damage back as an enemy hit; after a load it killed a fresh guard there.
                    killingCopy, applyingRemote = entry.copy == true, true
                    local killed = localDead or killActor(entry.actor)
                    killingCopy, applyingRemote = false, false
                    if not killed then dropBody(entry.actor) end
                elseif entry.killed and not localDead and entry.killTick and view.tick - entry.killTick >= 4 then
                    entry.killTick = nil
                    dropBody(entry.actor) -- the game's damage did not kill it
                elseif mirror and not hostDead and localDead and not entry.killed and not entry.squad then
                    -- A death before the two worlds were paired is this game's own (the mission's script killed a
                    -- guard at the start in 1.8.1): the host's game decides that one.
                    if not settled then entry.diedUnpaired = true end
                    if entry.diedUnpaired then
                        rare("unpaired:" .. name, 600, "Our " .. tostring(entry.localName) .. " died before the worlds were paired: not telling the host")
                    else
                        if not view.kills[name] then log("Killed the host's " .. name .. " here (local " .. tostring(entry.localName) .. "), telling the host") end
                        view.kills[name] = true -- player 2 killed it: tell the host
                    end
                end
                if hostDead then view.kills[name] = nil; stats.dead = stats.dead + 1 end
                if entry.copy then stats.spawned = stats.spawned + 1 end
                if entry.squad then stats.squad = stats.squad + 1 end
                stats.synced = stats.synced + 1
            end
        end
    end

    -- The other player's fighters crouch, take cover and hide here as they do there (see pose). 1.9.1: so do player
    -- 2's own fighters that follow the host's in the common squad, and take their health.
    if mirror and share.stance and sameMap then
        for name, wanted in pairs(poses) do
            local entry = view.entries["peer:" .. name]
            if entry and (entry.copy or entry.follower) and not entry.killed and entry.actor:IsValid() then
                local done = pose.apply(entry, wanted)
                local text = table.concat(wanted, " ", 1, math.min(#wanted, #pose.fields + 1)) -- not the health
                if entry.wantedPose ~= text and (entry.wantedPose or #done > 0) and (view.copyPoseLogs or 0) < 300 then
                    view.copyPoseLogs = (view.copyPoseLogs or 0) + 1
                    local changes = entry.wantedPose and pose.changes(pose.parse(entry.wantedPose), wanted) or table.concat(wanted, " ")
                    if changes == "" then changes = "speed " .. tostring(wanted[#pose.fields + 1]) end
                    log(string.format("Copy %s of the other player's %s takes its pose: %s%s", tostring(entry.localName), name,
                        changes, #done > 0 and (" (here: " .. table.concat(done, ", ") .. ")") or ""))
                end
                entry.wantedPose = text
            end
        end
    end

    -- Gone from the other side: copies are removed, matched local characters hidden.
    if stats.total > 0 or not sameMap or (role == "Host" and shared.on) then
        for key, entry in pairs(view.entries) do
            if not seen[key] then
                if entry.copy then
                    pcall(function() entry.actor:K2_DestroyActor() end)
                    if entry.localName then view.copies[entry.localName] = nil end
                elseif entry.actor:IsValid() and not entry.own and not entry.engine then
                    setHidden(entry.actor, true)
                    stopLocalAi(entry.actor)
                    if entry.localName then view.hiddenByUs[entry.localName] = entry.actor end
                end
                if entry.localName then view.bound[entry.localName] = nil end
                view.entries[key] = nil
            end
        end
    end
    -- Mirror, player 2: its own enemies that match none of the host's are extra: hide them (no duplicates).
    if mirror and role ~= "Host" and sameMap and stats.total > 0 and view.tick >= 8 then
        for name, actor in pairs(view.index) do
            if not view.bound[name] and not view.copies[name] and actor:IsValid() and isEnemy(actor) then
                if not view.hiddenByUs[name] then
                    setHidden(actor, true)
                    stopLocalAi(actor)
                    blindActor(actor)
                    view.hiddenByUs[name] = actor
                end
                stats.hidden = stats.hidden + 1
            end
        end
    end
    view.stats = stats
    if view.tick - view.statsLoggedAt >= 40 then
        view.statsLoggedAt = view.tick
        log(string.format("World (%s) from %s on %s: %d characters, %d synced (%d created here, %d squad), %d by the engine, %d missing, %d dead, %d hidden, %d held, %d copies waiting%s",
            coopMode, role == "Host" and "player 2" or "host", shortMap(view.peerMap), stats.total, stats.synced, stats.spawned, stats.squad,
            stats.engine, stats.missing, stats.dead, stats.hidden, view.held or 0, stats.waiting, settled and "" or " (not paired yet)"))
    end
end

-- Shared squad, player 2: the slots of the selected fighters that the host handed over, and how many selected
-- fighters follow host fighters that stay the host's. Selection is read from the game's own controller.
function outbox.selected()
    local slots, hostOnly, seen = {}, 0, {}
    local controller = helpers.GetPlayerController()
    local selection
    pcall(function() selection = controller.SelectedPartisans end)
    local count = 0
    pcall(function() count = #selection end)
    for index = 1, count do
        local actor
        pcall(function() actor = selection[index] end)
        local name = actor and actor:IsValid() and fname(actor)
        local key = name and view.bound[name]
        local hostName = key and key:match("^peer:(.+)$")
        local slot = hostName and shared.owners[hostName]
        if slot and not seen[slot] then
            seen[slot] = true
            slots[#slots + 1] = slot
        elseif hostName and not slot then
            hostOnly = hostOnly + 1
        end
    end
    table.sort(slots)
    return slots, hostOnly
end

-- ----------------------------------------------------------------- fog --
-- The fog of war (1.8.3). A fighter of the squad clears the fog around it: the game starts a timer on it
-- (BP_Partisan.FogTimerHandle) that checks every CheckFogTIme (0.2 s) which actors are inside the fighter's
-- FogOfWarRadiusCollision sphere (PrevFogActors, CurrFogActors). The 1.8.1 scan showed the host's Zorin with a
-- running timer and 14 actors in CurrFogActors, and every copy of player 2's fighters with no timer and an empty
-- list: the game starts the timer only for its own squad (its fighters still waiting at the start of the mission had
-- none either). So the host never saw player 2's fighters clear the fog. A copy now gets the same check: the fighter
-- class's own fog function, found by its name, is started once (a "start" kind: the game then runs its own timer)
-- or run here every 0.2 s (a "check" kind). Only functions that take no values are called; what was found and what
-- it did is logged, and the scan lists every fog function and object.
local fog = { classes = {}, ticks = 0,
    skip = { "off", "disable", "stop", "clear", "remove", "hide", "end", "finish", "toggle", "delegate", "ubergraph" },
    start = { "start", "init", "enable", "activate", "begin", "settimer" },
    check = { "check", "update", "tick", "refresh", "calc", "process", "reveal", "overlap" },
    -- The compiler's own values of a blueprint function (after its parameters): not parameters.
    locals = { "CallFunc_", "K2Node_", "Temp_", "Local_" } }
function fog.kindOf(lower)
    if not lower:find("fog", 1, true) then return nil end
    for _, word in ipairs(fog.skip) do if lower:find(word, 1, true) then return nil end end
    for _, word in ipairs(fog.start) do if lower:find(word, 1, true) then return "start" end end
    for _, word in ipairs(fog.check) do if lower:find(word, 1, true) then return "check" end end
end
-- The parameters of a game function: its first values, up to the first local one. "ReturnValue" is no input.
function fog.parameters(fn)
    local names, done = {}, false
    pcall(function()
        fn:ForEachProperty(function(property)
            if done then return true end
            local name = property:GetFName():ToString()
            for _, prefix in ipairs(fog.locals) do
                if name:sub(1, #prefix) == prefix then done = true; return true end
            end
            if name ~= "ReturnValue" then names[#names + 1] = name end
        end)
    end)
    return names
end
-- Fog functions of an object's class and its parents (blueprints only), once per class.
function fog.functionsOf(object)
    local className = "?"
    pcall(function() className = object:GetClass():GetFName():ToString() end)
    local known = fog.classes[className]
    if known then return known end
    known = { list = {} }
    fog.classes[className] = known
    local ok, class = pcall(function() return object:GetClass() end)
    while ok and class and class:IsValid() do
        local owner = class:GetFName():ToString()
        pcall(function()
            class:ForEachFunction(function(fn)
                local name = fn:GetFName():ToString()
                local lower = name:lower()
                if lower:find("fog", 1, true) then
                    local parameters = fog.parameters(fn)
                    known.list[#known.list + 1] = owner .. ":" .. name .. "(" .. table.concat(parameters, ", ") .. ")"
                    local kind = fog.kindOf(lower)
                    if kind and #parameters == 0 and not known[kind] then known[kind] = name end
                end
            end)
        end)
        local nextOk, super = pcall(function() return class:GetSuperStruct() end)
        if not nextOk or not super or not super:IsValid() or super:GetFullName():find("/Script/", 1, true) then break end
        class = super
    end
    log(string.format("Fog functions of %s: %s%s", className, #known.list > 0 and table.concat(known.list, ", ") or "none",
        (known.start or known.check) and (" (start: " .. tostring(known.start) .. ", check: " .. tostring(known.check) .. ")") or ""))
    return known
end
function fog.timer(actor)
    local handle
    pcall(function() handle = actor.FogTimerHandle.Handle end)
    return tonumber(handle)
end
function fog.count(actor)
    local count
    pcall(function() count = actor.CurrFogActors:GetArrayNum() end)
    return count
end
-- A new copy: does it clear the fog already, and if not, how to make it.
function fog.begin(entry, state)
    local actor, label = entry.actor, tostring(entry.localName) .. " (" .. tostring(view.copySource[entry.localName or ""] or "?") .. ")"
    local timer = fog.timer(actor)
    if timer and timer ~= 0 then
        state.done = true
        log("Copy " .. label .. " clears the fog of war by itself (its fog timer runs)")
        return
    end
    local found = fog.functionsOf(actor)
    if found.start then
        local ok, err = pcall(function() actor[found.start](actor) end)
        state.started, state.verifyAt = found.start, fog.ticks + 5 -- checked a second later
        log("Copy " .. label .. ": started the fog of war with " .. found.start .. (ok and "" or (" (failed: " .. tostring(err) .. ")")))
    elseif found.check then
        state.check = found.check
        log("Copy " .. label .. " has no fog timer: " .. found.check .. " runs here every 0.2 s, as the game's timer does for its own fighters")
    else
        state.done = true
        rare("fog-none", 600, "Copy " .. label .. " has no fog timer and no fog function was found to start one: it cannot clear the fog of war here yet")
    end
end
-- Every 0.2 s (4 ticks of 50 ms).
function fog.tick()
    if not share.fog or coopMode ~= "mirror" then return end
    fog.ticks = fog.ticks + 1
    for _, entry in pairs(view.entries) do
        local actor = entry.actor
        if entry.squad and entry.copy and not entry.killed and actor:IsValid() then
            local state = entry.fog
            if not state then
                state = {}
                entry.fog = state
                fog.begin(entry, state)
            elseif state.verifyAt and fog.ticks >= state.verifyAt then
                state.verifyAt = nil
                local timer = fog.timer(actor)
                local found = fog.functionsOf(actor)
                if timer and timer ~= 0 then
                    state.done = true
                    log(string.format("Copy %s: %s took, its fog timer runs (%s actors in its fog radius)", tostring(entry.localName), state.started, tostring(fog.count(actor))))
                elseif found.check then
                    state.check = found.check
                    log("Copy " .. tostring(entry.localName) .. ": " .. state.started .. " started no fog timer: " .. found.check .. " runs here every 0.2 s")
                else
                    state.done = true
                    log("Copy " .. tostring(entry.localName) .. ": " .. state.started .. " started no fog timer, and there is no fog check to run here")
                end
            end
            if state.check then
                local ok, err = pcall(function() actor[state.check](actor) end)
                if ok then
                    state.runs = (state.runs or 0) + 1
                    if state.runs == 25 then -- 5 s later: did it see anything?
                        log(string.format("Copy %s: %s ran 25 times, %s actors in its fog radius", tostring(entry.localName), state.check, tostring(fog.count(actor))))
                    end
                else
                    state.failures = (state.failures or 0) + 1
                    if state.failures >= 5 then
                        log("Copy " .. tostring(entry.localName) .. ": " .. state.check .. " keeps failing, stopped: " .. tostring(err))
                        state.check, state.done = nil, true
                    end
                end
            end
        end
    end
end

-- Movement: a copy walks to the target with its own controller (MoveToLocation), so it animates.
-- Far behind (teleports, loading, no navigation) it is placed directly; standing still it turns.
-- A copy whose walk ends short of the target (1.8.0: the real fighter hid behind a crate, the copy's path ended
-- on the other side of it, in the enemies' view) slides the rest of the way: the real fighter stands there, so the
-- spot is free in this game too.
local function smoothWorld()
    view.smoothTicks = (view.smoothTicks or 0) + 1
    local smoothTicks = view.smoothTicks
    for key, entry in pairs(view.entries) do
        local actor, target = entry.actor, entry.target
        if not actor:IsValid() then
            dropEntry(key, entry)
        elseif target and not entry.killed and not entry.engine then
            local position = actor:K2_GetActorLocation()
            local dx, dy, dz = target.X - position.X, target.Y - position.Y, target.Z - position.Z
            local distance = dx * dx + dy * dy
            if distance > 1500 * 1500 then
                entry.sliding, entry.stillFrom = nil, nil
                pcall(function()
                    actor:K2_SetActorLocationAndRotation({ X = target.X, Y = target.Y, Z = target.Z + 20 },
                        { Pitch = 0, Yaw = target.Yaw, Roll = 0 }, false, {}, true)
                end)
            elseif distance > 60 * 60 then
                -- The real fighter walked on (200 units from where the slide was aimed): walk after it again.
                if entry.sliding and (target.X - entry.sliding.X) ^ 2 + (target.Y - entry.sliding.Y) ^ 2 > 200 * 200 then
                    entry.sliding, entry.stillFrom, entry.moveSent = nil, nil, false
                end
                -- Stuck: the copy moved less than 15 units in a second (20 ticks of 50 ms) while it should walk.
                if not entry.sliding and entry.walks then
                    if not entry.stillFrom then
                        entry.stillFrom, entry.stillTick = { X = position.X, Y = position.Y }, smoothTicks
                    elseif smoothTicks - entry.stillTick >= 20 then
                        local mx, my = position.X - entry.stillFrom.X, position.Y - entry.stillFrom.Y
                        if mx * mx + my * my < 15 * 15 then
                            entry.sliding = { X = target.X, Y = target.Y }
                            pcall(function() actor.Controller:StopMovement() end)
                            rare("stuck:" .. key, 10, string.format("Copy %s (%s) stopped %d units short of the other game's position (%d,%d): sliding it there",
                                tostring(entry.localName), key, math.floor(math.sqrt(distance) + 0.5), math.floor(target.X + 0.5), math.floor(target.Y + 0.5)))
                        end
                        entry.stillFrom, entry.stillTick = { X = position.X, Y = position.Y }, smoothTicks
                    end
                end
                if not entry.moveSent and not entry.sliding then
                    entry.moveSent = true
                    entry.walks = pcall(function()
                        actor.Controller:MoveToLocation({ X = target.X, Y = target.Y, Z = target.Z }, 30, false, true, true, false, nil, true)
                    end)
                end
                if entry.sliding then
                    -- Height from the target only for a real step (stairs, a floor): a crouched fighter stands lower.
                    local z = math.abs(dz) > 120 and position.Z + dz * 0.35 or position.Z
                    pcall(function()
                        actor:K2_SetActorLocationAndRotation({ X = position.X + dx * 0.35, Y = position.Y + dy * 0.35, Z = z },
                            { Pitch = 0, Yaw = target.Yaw, Roll = 0 }, false, {}, true)
                    end)
                elseif not entry.walks then
                    pcall(function()
                        actor:K2_SetActorLocationAndRotation(
                            { X = position.X + dx * 0.35, Y = position.Y + dy * 0.35, Z = position.Z + dz * 0.35 },
                            { Pitch = 0, Yaw = target.Yaw, Roll = 0 }, false, {}, true)
                    end)
                end
            else
                entry.sliding, entry.stillFrom = nil, nil
                local rotation = actor:K2_GetActorRotation()
                local turn = ((target.Yaw - (rotation.Yaw or 0)) + 180) % 360 - 180
                if math.abs(turn) > 5 then
                    pcall(function() actor:K2_SetActorRotation({ Pitch = 0, Yaw = (rotation.Yaw or 0) + turn * 0.3, Roll = 0 }, true) end)
                end
                -- 1.8.3: a body that stays turned away from the other game's one for 2 s (40 ticks) is logged: then
                -- something here keeps turning it back.
                if math.abs(turn) > 30 then
                    entry.turnTicks = (entry.turnTicks or 0) + 1
                    if entry.turnTicks == 40 then
                        rare("turn:" .. key, 120, string.format("%s faces %d here and %d in the other game (looks %s there) for 2 s: something here turns it back",
                            tostring(entry.localName), math.floor((rotation.Yaw or 0) + 0.5), target.Yaw, tostring(target.Look)))
                    end
                else
                    entry.turnTicks = 0
                end
            end
            if target.Look and share.look and entry.kind == "E" and not entry.own then pose.look(entry, target.Look, target.LookPitch) end
        end
    end
end

-- -------------------------------------------------------------- intro --
-- The logos and the disclaimer at start. Launch.ps1 makes the game's startup movies skippable in Game.ini; a movie
-- the game plays with a media player is skipped here by any key of controls.skipIntro. The first ten minutes also
-- log what the media players play, to see how the game shows its intro.
local intro = { seen = {}, started = os.time(), skipped = {} }
local function mediaPlayers()
    local list = {}
    pcall(function() list = FindAllOf("MediaPlayer") or {} end)
    return list
end
local function playingUrl(player)
    local url
    pcall(function() if player:IsValid() and player:IsPlaying() then url = player:GetUrl():ToString() end end)
    return url
end
local function isIntro(url) return url:find("Tech_", 1, true) ~= nil or url:find("TechIntro", 1, true) ~= nil end
local function skipIntro()
    for _, player in ipairs(mediaPlayers()) do
        local url = playingUrl(player)
        if url and isIntro(url) then
            local ok, err = pcall(function() player:Seek(player:GetDuration()) end)
            if not ok then ok, err = pcall(function() player:Close() end) end
            local short = url:match("([^/\\]+)$") or url
            if not intro.skipped[short] then
                intro.skipped[short] = true
                log("Intro skipped: " .. short .. (ok and "" or (" (" .. tostring(err) .. ")")))
            end
        end
    end
end
local function watchMedia()
    if os.time() - intro.started > 600 then return true end -- stop looking after ten minutes
    for _, player in ipairs(mediaPlayers()) do
        local url = playingUrl(player)
        if url and not intro.seen[url] then
            intro.seen[url] = true
            log("Media playing: " .. url)
        end
    end
    return false
end

-- ------------------------------------------------------- restart recon --
-- After a death or an alert both players should come back at the last save point, not at the start of the
-- mission. For that the mod must load the checkpoint the way the game's death screen does, and 1.7.1 did not see
-- how: the restarts went past OpenLevel. This only watches and writes to UE4SS.log: save and load slots, console
-- commands, RestartLevel, the death screen's and the game instance's fields and functions.
local watchRestart
do
    local restartWatch = { screens = {}, instanceLogged = false, lastScreen = nil, lines = 0, hooked = {}, events = {},
        eventOrder = {}, lastWorld = nil }
    local function restartLine(message)
        if restartWatch.lines >= 300 then return end
        restartWatch.lines = restartWatch.lines + 1
        if restartWatch.lines == 300 then message = message .. " (restart log full, the rest is not logged)" end
        log(message)
    end
    local function paramText(param)
        local ok, text = pcall(function()
            local value = param:get()
            if type(value) == "userdata" or type(value) == "table" then
                local okText, asText = pcall(function() return value:ToString() end)
                if okText and asText then return asText end
                local okClass, class = pcall(function() return value:GetClass():GetFName():ToString() end)
                if okClass and class then return class end
            end
            return tostring(value)
        end)
        return ok and tostring(text) or "?"
    end
    -- Engine functions with known parameters (unlike the game's own Blueprint functions, reading them is safe):
    -- name, label, the parameters to print.
    local nativeWatch = {
        { "/Script/Engine.GameplayStatics:SaveGameToSlot", "Save game", { 2, 1 } },
        { "/Script/Engine.GameplayStatics:AsyncSaveGameToSlot", "Save game (async)", { 2, 1 } },
        { "/Script/Engine.GameplayStatics:LoadGameFromSlot", "Load game", { 1 } },
        { "/Script/Engine.GameplayStatics:AsyncLoadGameFromSlot", "Load game (async)", { 1 } },
        { "/Script/Engine.GameplayStatics:DoesSaveGameExist", "Save exists?", { 1 } },
        { "/Script/Engine.GameplayStatics:DeleteGameInSlot", "Delete save", { 1 } },
        { "/Script/Engine.GameplayStatics:OpenLevel", "OpenLevel", { 2, 4 } },
        { "/Script/Engine.KismetSystemLibrary:ExecuteConsoleCommand", "Console command", { 2 } },
        { "/Script/Engine.PlayerController:RestartLevel", "RestartLevel", {} },
    }
    local watchedNatives = 0
    for _, watch in ipairs(nativeWatch) do
        local path, label, shown = watch[1], watch[2], watch[3]
        local ok = pcall(RegisterHook, path, function(_, ...)
            local params, parts = { ... }, {}
            for _, index in ipairs(shown) do
                if params[index] then parts[#parts + 1] = paramText(params[index]) end
            end
            local text = table.concat(parts, " ")
            if label == "Save exists?" then return rare("exists:" .. text, 60, label .. " " .. text) end
            restartLine(label .. (text ~= "" and (": " .. text) or ""))
        end)
        if ok then watchedNatives = watchedNatives + 1 end
    end
    log("Save and restart watch: " .. watchedNatives .. " of " .. #nativeWatch .. " engine functions")

    local function describeObject(prefix, object, functionLimit)
        local fields = {}
        for field, value in pairs(plainFields(object, { arrays = true })) do fields[#fields + 1] = field .. "=" .. value end
        table.sort(fields)
        local functions = {}
        for _, line in ipairs(functionLines(object, functionLimit)) do functions[#functions + 1] = (line:gsub("^%s*fn ", "")) end
        restartLine(prefix .. ": fields " .. table.concat(fields, ", "):sub(1, 1500))
        for first = 1, #functions, 40 do
            restartLine(prefix .. ": functions " .. table.concat(functions, ", ", first, math.min(#functions, first + 39)))
        end
    end

    -- Which save the game is about to load or has loaded: the game instance keeps the names (1.7.2 logs: the
    -- death screen's "Last save" loads a save without LoadGameFromSlot or a visible OpenLevel).
    local function saveState(when)
        local instance = validObject(FindFirstOf("Partisans_GameInstance_C"))
        if not instance then return end
        local fields = plainFields(instance, {})
        local parts = {}
        for _, field in ipairs({ "LoadSaveMap", "CurrentSaveName", "CurrentAutoSaveName", "CurrentQuickSaveName",
            "TemporarySaveName", "FirstLoad" }) do
            if fields[field] ~= nil then parts[#parts + 1] = field .. "=" .. fields[field] end
        end
        restartLine("Save state (" .. when .. "): " .. table.concat(parts, ", "))
    end

    -- Every function of the death screen's Blueprint classes is hooked (nothing is read from its parameters, so
    -- an unknown signature is safe): the log shows which event a button runs, and the host sends the button's
    -- event to player 2, whose game runs the same event on its own death screen.
    local function hookDeathScreen(screen)
        local class = screen:GetClass()
        local names, depth = {}, 0
        while validObject(class) and depth < 6 do
            local full = class:GetFullName()
            local path = full:match("^%S+ (%S+)$")
            if not path or full:find("/Script/", 1, true) then break end
            if not restartWatch.hooked[path] then
                restartWatch.hooked[path] = true
                pcall(function()
                    class:ForEachFunction(function(fn)
                        local name = fn:GetFName():ToString()
                        names[#names + 1] = name
                        if name:find("^ExecuteUbergraph") or name == "Tick" or
                            (name:find("__DelegateSignature$") and not name:find("^BndEvt__")) then return end
                        pcall(RegisterHook, path .. ":" .. name, function()
                            if not restartWatch.events[name] then
                                restartWatch.events[name] = 0
                                restartWatch.eventOrder[#restartWatch.eventOrder + 1] = name
                                restartLine("Death screen event: " .. name)
                            end
                            restartWatch.events[name] = restartWatch.events[name] + 1
                            if role == "Host" and name:find("^BndEvt__") then
                                deathButton.count, deathButton.fn = deathButton.count + 1, name
                                log("Death screen button: " .. name .. " (sent to player 2 as press " .. deathButton.count .. ")")
                                saveState("button")
                                pcall(writeWorld) -- now: the level may unload before the next regular write
                            end
                        end)
                    end)
                end)
            end
            local ok, super = pcall(function() return class:GetSuperStruct() end)
            class, depth = ok and super or nil, depth + 1
        end
        if #names > 0 then restartLine("Death screen functions: " .. table.concat(names, ", "):sub(1, 1500)) end
    end

    function watchRestart()
        if not restartWatch.instanceLogged then
            restartWatch.instanceLogged = true
            local instance = validObject(FindFirstOf("Partisans_GameInstance_C")) or validObject(FindFirstOf("GameInstance"))
            if instance then describeObject("Game instance " .. className(instance), instance, 200) end
        end
        if view.worldKey ~= restartWatch.lastWorld then
            restartWatch.lastWorld = view.worldKey
            saveState("world start")
        end
        local screen
        pcall(function() screen = validObject(FindFirstOf("Partisans_GameState_C").CurrentDeadScreen) end)
        local key = screen and (fname(screen) or "?") or nil
        if key and key ~= restartWatch.lastScreen then
            local class = className(screen)
            restartLine("Death screen shown: " .. class .. " on " .. shortMap(view.map) .. " (" .. role .. ")")
            story.deathScreens = story.deathScreens + 1 -- the other game shows its death screen too (share.failure)
            pcall(writeWorld)
            if not restartWatch.screens[class] then
                restartWatch.screens[class] = true
                describeObject("Death screen " .. class, screen, 120)
            end
            local ok, err = pcall(hookDeathScreen, screen)
            if not ok then restartLine("Death screen hooks: " .. tostring(err)) end
            saveState("death screen")
        elseif not key and restartWatch.lastScreen then
            local counts = {}
            for _, name in ipairs(restartWatch.eventOrder) do counts[#counts + 1] = name .. " x" .. restartWatch.events[name] end
            restartLine("Death screen closed" .. (#counts > 0 and (": events " .. table.concat(counts, ", ")) or ""))
            restartWatch.events, restartWatch.eventOrder = {}, {}
        end
        restartWatch.lastScreen = key
    end
end

-- ------------------------------------------------------------ sync check --
-- What the two games should agree on, written by both sides to UE4SS.log at the same moments (every 20 s by the
-- PC clock, and 3 s after an alert, a death or a handover), so that the two logs can be laid side by side:
--   Sync check <n> (<why>) t=<unix time> <role> map=<map> world=<session>/<serial> squad=<own|shared> alert=<0|1> speed=<x>
--   Sync fighters <n>: <id> <x> <y> <z> <alive> <health>; ...   id h.<name>: the host's fighter, g.<name>: player 2's
--   Sync enemies <n>: <name in the host's game> <x> <y> <z> <alive>; ...
--   Sync objects <n>: <name> <field>=<value>,...; ...           doors, quest keepers, save points, loot
-- Positions are rounded to 10 units (10 cm). tools/compare-sync.mjs compares two such logs.
-- Also here, written once: the game functions the next steps need (AddNewAction and its action types, abilities,
-- pause, loot, doors, quests), where the fighters keep their health, and every change of the game speed.
do
    local syncFields = { DoorState = true, IsActive = true, IsCompleted = true, IsInsideFail = true, WasSave = true,
        LootWasSpawned = true, IsOpened = true, IsOpen = true, IsEmpty = true, IsLooted = true, WasLooted = true }
    local function round(value) return math.floor((value or 0) / 10 + 0.5) * 10 end
    local function person(actor) return (className(actor):gsub("^BP_Partisan_", ""):gsub("_C$", "")) end

    function checks.want(reason)
        if not checks.wanted then checks.wanted, checks.wantedAt = reason, os.time() + 3 end
    end

    -- Health (1.9.0). The UE4SS header dump of the game (Ctrl+H, 7 December 2026) shows where it is: Core_Character
    -- has the component Attributes (Comp_Health_C, a child of the game's native AttributesComponent), with
    -- GetCurrentHealth(), SetCurrentHealth(float) and the attribute set Attributes (FAttributeSet: CurrentHealth, HP
    -- the maximum, ...). 1.8.x read only the component's blueprint numbers and found VisualHealth, which is only the
    -- health bar's share (1.0). CharacterStatus: Normal 0, NearDeath 1, Stable 2, Unconscious 3, Dead 4.
    function checks.healthOf(actor)
        local component
        pcall(function() component = actor.Attributes end)
        if not validObject(component) then return -1 end
        local value, how
        if not checks.health.noCall then
            local ok, result = pcall(function() return component:GetCurrentHealth() end)
            if ok and type(result) == "number" then value, how = result, "Attributes:GetCurrentHealth()"
            else checks.health.noCall = true; log("Health: Attributes:GetCurrentHealth() cannot be called: " .. tostring(result)) end
        end
        if value == nil then
            pcall(function() value = component.Attributes.CurrentHealth end)
            how = "Attributes.Attributes.CurrentHealth"
        end
        local class = className(actor)
        if not checks.health[class] then
            checks.health[class] = true
            local maximum, status = "?", "?"
            pcall(function() maximum = tostring(component.Attributes.HP) end)
            pcall(function() status = tostring(component.CharacterStatus) end)
            log(string.format("Health of %s: %s = %s (maximum %s, CharacterStatus %s)", class, how, tostring(value), maximum, status))
        end
        return type(value) == "number" and math.floor(value + 0.5) or -1
    end
    -- A copy takes the real fighter's health: the game's SetCurrentHealth (it updates the health bar), and if that
    -- did not take, the attribute set's CurrentHealth itself.
    function checks.setHealth(actor, value)
        local component
        pcall(function() component = actor.Attributes end)
        if not validObject(component) then return false, "no Attributes component" end
        local ok, err = pcall(function() component:SetCurrentHealth(value) end)
        if ok and math.abs(checks.healthOf(actor) - value) < 1 then return true end
        local wrote, why = pcall(function() component.Attributes.CurrentHealth = value end)
        if wrote and math.abs(checks.healthOf(actor) - value) < 1 then return true end
        return false, "SetCurrentHealth: " .. (ok and "no effect" or tostring(err)) .. "; CurrentHealth: " .. (wrote and "no effect" or tostring(why))
    end

    local function fighters()
        local list = {}
        for _, actor in ipairs(FindAllOf("Character") or {}) do
            local name = actor:IsValid() and fname(actor)
            if name and isPartisan(actor) then
                local key = view.bound[name]
                local entry = key and view.entries[key]
                local copy = copyNames[name] == true
                local hostSide
                if role == "Host" then hostSide = not copy else hostSide = copy or (entry ~= nil and entry.follower == true) end
                local position = actor:K2_GetActorLocation()
                local alive = lifeOf(actor, name)
                list[#list + 1] = string.format("%s.%s %d %d %d %d %d", hostSide and "h" or "g", person(actor),
                    round(position.X), round(position.Y), round(position.Z), alive, checks.healthOf(actor))
            end
        end
        table.sort(list)
        return list
    end

    local function enemies()
        local list = {}
        if role == "Host" then
            for _, actor in ipairs(FindAllOf("Character") or {}) do
                local name = actor:IsValid() and fname(actor)
                if name and not copyNames[name] and isEnemy(actor) then
                    local position = actor:K2_GetActorLocation()
                    list[#list + 1] = string.format("%s %d %d %d %d", name, round(position.X), round(position.Y), round(position.Z), lifeOf(actor, name))
                end
                if #list >= 120 then break end
            end
        else
            for key, entry in pairs(view.entries) do
                if entry.kind == "E" and entry.actor:IsValid() then
                    local position = entry.actor:K2_GetActorLocation()
                    local dead = entry.killed or (entry.localName and deaths[entry.localName]) or fallen(entry.actor)
                    list[#list + 1] = string.format("%s %d %d %d %d", key, round(position.X), round(position.Y), round(position.Z), dead and 0 or 1)
                end
                if #list >= 120 then break end
            end
        end
        table.sort(list)
        return list
    end

    local function objects()
        local list = {}
        if worldWatch.world ~= view.worldKey then return list end
        for _, name in ipairs(worldWatch.order) do
            local item = worldWatch.watched[name]
            if item and not item.character and not item.gone then
                local parts = {}
                for field, value in pairs(item.state) do
                    if syncFields[field:match("([^.]+)$")] then parts[#parts + 1] = field .. "=" .. value end
                end
                if #parts > 0 then
                    table.sort(parts)
                    list[#list + 1] = name .. " " .. table.concat(parts, ",")
                end
            end
            if #list >= 200 then break end
        end
        table.sort(list)
        return list
    end

    local function speed()
        local value
        pcall(function() value = gameplayStatics():GetGlobalTimeDilation(helpers.GetWorld()) end)
        return type(value) == "number" and value or nil
    end

    function checks.run(reason)
        checks.number = checks.number + 1
        local n = checks.number
        local state = gameState()
        local alertOn = false
        pcall(function() alertOn = state.IsAlertInProgress == true end)
        local pace = speed()
        log(string.format("Sync check %d (%s) t=%d %s map=%s world=%s/%d squad=%s alert=%d speed=%s", n, reason, os.time(), role,
            shortMap(view.map), sessionId, worldSerial, shared.on and "shared" or "own", alertOn and 1 or 0, pace and string.format("%.2f", pace) or "?"))
        log(string.format("Sync fighters %d: %s", n, table.concat(fighters(), "; ")))
        log(string.format("Sync enemies %d: %s", n, table.concat(enemies(), "; ")))
        log(string.format("Sync objects %d: %s", n, table.concat(objects(), "; ")))
    end

    -- One game function, as the engine describes it: parameter types, the names of an enum parameter's values,
    -- the fields of a struct parameter. Read from the function's definition only, nothing is called.
    local function enumText(enum)
        local names = {}
        pcall(function()
            enum:ForEachName(function(name, value)
                if #names < 40 then names[#names + 1] = (type(name) == "string" and name or name:ToString()) .. "=" .. tostring(value) end
            end)
        end)
        return "{" .. table.concat(names, " ") .. "}"
    end
    local function structText(struct)
        local fields = {}
        pcall(function()
            struct:ForEachProperty(function(property)
                if #fields < 30 then
                    fields[#fields + 1] = property:GetFName():ToString() .. ":" .. property:GetClass():GetFName():ToString()
                end
            end)
        end)
        return "{" .. table.concat(fields, " ") .. "}"
    end
    local function describeFunction(owner, fn, label)
        local params = {}
        pcall(function()
            fn:ForEachProperty(function(property)
                if #params >= 14 then return end
                local name = property:GetFName():ToString()
                local kind = property:GetClass():GetFName():ToString()
                local extra = ""
                pcall(function()
                    if kind == "ByteProperty" or kind == "EnumProperty" then
                        local enum = property:GetEnum()
                        if validObject(enum) then extra = " " .. enum:GetFName():ToString() .. enumText(enum) end
                    elseif kind == "StructProperty" then
                        local struct = property:GetStruct()
                        if validObject(struct) then extra = " " .. struct:GetFName():ToString() .. structText(struct) end
                    elseif kind == "ObjectProperty" then
                        local class = property:GetPropertyClass()
                        if validObject(class) then extra = " " .. class:GetFName():ToString() end
                    end
                end)
                params[#params + 1] = kind .. " " .. name .. extra
            end)
        end)
        log(("Game API: " .. owner .. ":" .. label .. "(" .. table.concat(params, ", ") .. ")"):sub(1, 3000))
    end
    local apiWanted = {
        { "BP_Partisan_C", { "AddNewAction", "ClearActionQueue", "UseAbility", "SetPause", "Death" } },
        { "BP_PartisanController_C", { "SetPause", "SetPauseImpl", "TakeLoot", "SelectPartisans", "SelectTargetPoint", "CreateDeadScreenWidget" } },
        { "Core_Character_C", { "Attack", "Fire", "SetUseInteractive" } },
        { "Core_Gate_C", { "ForceOpenDoor", "Open", "GetDoorState" } },
        { "BP_QuestKeeper_C", { "ForceFinishQuest", "CreateDeadScreen", "ForceFailQuest", "AddQuest" } },
        { "BP_QuestSpawner_C", { "SpawnQuestById", "CallQuestComplete", "AddGeneralQuest" } },
        -- 1.8.2, story: how triggers, dialogues and cutscenes are set off. A function found on "Actor" only means
        -- that the Blueprint does not override it.
        { "BP_SaveTriggerBox_C", { "ReceiveActorBeginOverlap", "GetNumLivingPartisans" } },
        { "BP_DialogueTrigger_C", { "ReceiveActorBeginOverlap" } },
        { "BP_TagTrigger_C", { "ReceiveActorBeginOverlap" } },
        { "BP_QuestPlace_C", { "ReceiveActorBeginOverlap", "ExecuteCallQuestKeeper" } },
        { "BP_NPC_C", { "StartDialogue", "OnDialogueFinished", "ShowDialogueWidget" } },
        { "LevelSequencePlayer", { "Play", "GoToEndAndStop", "GetPlaybackPosition", "GetLength", "GetCurrentTime", "GetDuration" } },
        { "Partisans_GameState_C", { "CallAlertStarted", "AddSharedExperienceToAllPartisans", "CreateDeadScreenWidget" } },
        { "BP_Interactive_LootActor_C", { "LootWasSpawned" } },
    }
    function checks.describeApi()
        local found, missing = 0, {}
        for _, wanted in ipairs(apiWanted) do
            local object
            pcall(function() object = FindFirstOf(wanted[1]) end)
            local class
            pcall(function() class = validObject(object) and object:GetClass() end)
            for _, fnName in ipairs(wanted[2]) do
                local fn, owner
                local walk, depth = class, 0
                while not fn and validObject(walk) and depth < 12 do
                    pcall(function()
                        local path = walk:GetFullName():match("^%S+ (%S+)$")
                        local candidate = path and StaticFindObject(path .. ":" .. fnName)
                        if validObject(candidate) then fn, owner = candidate, walk:GetFName():ToString() end
                    end)
                    local ok, super = pcall(function() return walk:GetSuperStruct() end)
                    walk, depth = ok and super or nil, depth + 1
                end
                if fn then
                    found = found + 1
                    describeFunction(owner, fn, fnName)
                else
                    missing[#missing + 1] = wanted[1] .. ":" .. fnName
                end
            end
        end
        log(string.format("Game API: %d functions described, not found here: %s", found, #missing > 0 and table.concat(missing, ", ") or "none"))
    end

    -- Tactical pause: the game slows time down. Each change of the game speed is logged with the time.
    local function watchSpeed()
        local pace = speed()
        if not pace then return end
        local rounded = math.floor(pace * 100 + 0.5) / 100
        if checks.speed and rounded ~= checks.speed then
            log(string.format("Game speed %.2f -> %.2f at t=%d%s", checks.speed, rounded, os.time(), rounded < 0.5 and " (tactical pause?)" or ""))
        end
        checks.speed = rounded
    end

    function checks.tick()
        local now = os.time()
        if now == checks.lastSecond then return end
        checks.lastSecond = now
        pcall(watchSpeed)
        if not checks.described and now - (view.startedAt or now) >= 15 then
            checks.described = true
            local ok, err = pcall(checks.describeApi)
            if not ok then log("Game API description failed: " .. tostring(err)) end
        end
        local reason
        if now % 20 == 0 then reason = "timer"
        elseif checks.wanted and now >= checks.wantedAt then reason = checks.wanted end
        if reason then
            checks.wanted = nil
            local ok, err = pcall(checks.run, reason)
            if not ok then rare("synccheck", 60, "Sync check failed: " .. tostring(err)) end
        end
    end
end

-- The common squad (1.9.1, share.commonSquad). Once the two games are paired in a mission, every fighter of the
-- host's squad that is in it (PartisanActivityState 0; Fetisov and Sanek wait at the camp with 1) is handed to player
-- 2 too, without a key, and so is one that joins later. The host orders them in its game as before; player 2's
-- orders for them run in the host's game (see orderBook), the last order wins. Player 2's own fighters follow them.
function shared.autoAssign()
    if role ~= "Host" or coopMode ~= "mirror" or not share.commonSquad or not view or not view.settledAt then return end
    if not view.peerFollows then
        return rare("common-old", 300, "Common squad: player 2's game does not say it follows the host's squad (a mod older than 1.9.1?): each player keeps their own squad")
    end
    local world = helpers.GetWorld()
    if not world or not world:IsValid() then return end
    validateAssignment()
    if assignedCount() == 0 then assignment.world = world:GetAddress() end
    local known, added = {}, {}
    for _, fighter in pairs(assignment.fighters) do known[fighter.name] = true end
    for _, actor in ipairs(FindAllOf("Character") or {}) do
        local name = actor:IsValid() and fname(actor)
        if name and not copyNames[name] and not view.copies[name] and isPartisan(actor) then
            local full = actor:GetFullName()
            local activity
            pcall(function() activity = actor.PartisanActivityState end)
            if not known[full] and (activity == nil or activity == 0) and lifeOf(actor, name) == 1 then
                for slot = 1, maxSlots do
                    if not assignment.fighters[slot] then
                        assignment.fighters[slot], known[full] = { actor = actor, name = full }, true
                        added[#added + 1] = slot .. " " .. name
                        break
                    end
                end
            end
        end
    end
    if #added == 0 then return end
    table.sort(added)
    assignment.generation = assignment.generation + 1
    checks.want("handover")
    log("Common squad: player 2 orders the host's fighters too: " .. table.concat(added, ", "))
    if not shared.on then
        shared.on = true
        if showEvent then showEvent("Отряд общий: друг тоже командует твоими бойцами") end
    end
end

local worldLoopTicks = 0
local function worldLoop()
    -- Before the mission check: the logos play before the main menu.
    if not intro.done then
        intro.ticks = (intro.ticks or 0) + 1
        if intro.ticks % 20 == 9 then
            local watched, stop = pcall(watchMedia)
            intro.done = not watched or stop == true
        end
    end
    if not inMissionWorld() then return end
    worldLoopTicks = worldLoopTicks + 1
    local ok, err
    if worldLoopTicks % 20 == 1 then
        ok, err = pcall(hookGame)
        if not ok then log("Game hooks: " .. tostring(err)) end
    end
    if worldLoopTicks % 6 == 0 then
        ok, err = pcall(writeWorld)
        if not ok then quiet("snapshot", "World snapshot: " .. tostring(err)) end
    end
    if worldLoopTicks % 5 == 0 then
        ok, err = pcall(readPeerWorld)
        if not ok then log("World apply: " .. tostring(err)) end
    end
    if worldLoopTicks % 20 == 3 then
        ok, err = pcall(syncArticy, view.peerMap ~= nil and view.peerMap == view.map)
        if not ok then rare("articy", 30, "Articy sync: " .. tostring(err)) end
    end
    if worldLoopTicks % 40 == 17 then
        ok, err = pcall(watchQuests)
        if not ok then rare("quests", 60, "Quest watch: " .. tostring(err)) end
    end
    if worldLoopTicks % 4 == 1 then
        ok, err = pcall(watchWorldObjects)
        if not ok then rare("worldwatch", 60, "World watch: " .. tostring(err)) end
    end
    if worldLoopTicks % 10 == 7 then
        ok, err = pcall(holdPuppets)
        if not ok then rare("hold", 30, "Puppet hold: " .. tostring(err)) end
    end
    if worldLoopTicks % 20 == 11 then
        ok, err = pcall(watchRestart)
        if not ok then rare("restartwatch", 60, "Restart watch: " .. tostring(err)) end
    end
    if worldLoopTicks % 30 == 13 then
        ok, err = pcall(watchTargets)
        if not ok then rare("targets", 30, "Target watch: " .. tostring(err)) end
    end
    if worldLoopTicks % 20 == 15 then
        ok, err = pcall(story.watch)
        if not ok then rare("story", 30, "Story watch: " .. tostring(err)) end
    end
    if worldLoopTicks % 10 == 4 and role == "Host" and coopMode == "mirror" and share.warn then
        ok, err = pcall(story.watchSpotted)
        if not ok then rare("spotted", 30, "Spotted watch: " .. tostring(err)) end
    end
    if worldLoopTicks % 20 == 5 then
        ok, err = pcall(shared.autoAssign)
        if not ok then rare("common", 30, "Common squad: " .. tostring(err)) end
    end
    if worldLoopTicks % 5 == 3 then
        ok, err = pcall(story.watchPause)
        if not ok then rare("pause", 30, "Pause watch: " .. tostring(err)) end
    end
    if worldLoopTicks % 10 == 9 then
        ok, err = pcall(story.watchDoors)
        if not ok then rare("doors", 30, "Door watch: " .. tostring(err)) end
    end
    if worldLoopTicks % 4 == 2 then
        ok, err = pcall(fog.tick)
        if not ok then rare("fog", 30, "Fog of war: " .. tostring(err)) end
    end
    ok, err = pcall(checks.tick)
    if not ok then rare("checks", 60, "Sync check: " .. tostring(err)) end
    ok, err = pcall(smoothWorld)
    if not ok then log("World smooth: " .. tostring(err)) end
end

-- ------------------------------------------------------------------ HUD --
-- A small text panel in the top-left corner: player count, fighters, hints and the latest event.
-- Built from plain UMG classes at runtime, so it needs no game assets. F8 hides or shows it.
local hud = { enabled = true, broken = false, widget = nil, text = nil, serial = 0, shown = nil }
local events = { text = nil, untilTick = 0, tick = 0 }
local presenceSeen = nil
local online = false
local peerWord = role == "Host" and "Друг" or "Хост"
local eventTexts = {
    joined = peerWord .. " подключился к кооперативу",
    back = "Связь восстановлена: " .. peerWord:lower() .. " снова в игре",
    lost = "Связь с игроком потеряна. Ждём переподключения...",
    left = peerWord .. " вышел из игры",
}

function showEvent(text)
    events.text = text
    events.untilTick = events.tick + 60 -- about 9 seconds at 150 ms per tick
    log("Event: " .. text)
end

local function readPresence()
    local text = read(paths.presence)
    if not text then return end
    local number, status, kind = text:match("^(%d+) (%a+) (%S+)")
    if not number or number == presenceSeen then return end
    presenceSeen = number
    online = status == "online"
    if eventTexts[kind] then showEvent(eventTexts[kind]) end
end

local function createHud()
    local outer = FindFirstOf("GameInstance")
    local userWidget = StaticFindObject("/Script/UMG.UserWidget")
    local widgetTree = StaticFindObject("/Script/UMG.WidgetTree")
    local textBlock = StaticFindObject("/Script/UMG.TextBlock")
    if not outer or not outer:IsValid() or not userWidget or not userWidget:IsValid() then error("UMG classes not found") end
    hud.serial = hud.serial + 1
    local widget = StaticConstructObject(userWidget, outer, FName("PartisansCoopHud" .. hud.serial))
    local tree = StaticConstructObject(widgetTree, widget, FName("PartisansCoopHudTree" .. hud.serial))
    widget.WidgetTree = tree
    local text = StaticConstructObject(textBlock, tree, FName("PartisansCoopHudText" .. hud.serial))
    tree.RootWidget = text
    pcall(function() text:SetColorAndOpacity({ SpecifiedColor = { R = 1, G = 0.88, B = 0.55, A = 1 }, ColorUseRule = 0 }) end)
    pcall(function() text:SetShadowOffset({ X = 1.5, Y = 1.5 }) end)
    pcall(function() text:SetShadowColorAndOpacity({ R = 0, G = 0, B = 0, A = 0.85 }) end)
    widget:SetVisibility(3) -- HitTestInvisible: never takes mouse clicks from the game
    text:SetVisibility(3)
    widget:AddToViewport(1000)
    pcall(function() widget:SetAlignmentInViewport({ X = 0, Y = 0 }) end)
    pcall(function() widget:SetPositionInViewport({ X = 24, Y = 96 }, true) end)
    pcall(function() widget:SetDesiredSizeInViewport({ X = 720, Y = 200 }) end)
    hud.widget, hud.text, hud.shown = widget, text, nil
    log("HUD created")
end

local function hudLines()
    local mirror = coopMode == "mirror"
    local lines = { string.format("Кооператив · игроков: %d/2 · %s", online and 2 or 1,
        mirror and (shared.on and "общий отряд хоста" or share.commonSquad and "отряд станет общим после сверки"
            or "у каждого свой отряд") or "вход в игру хоста") }
    if role == "Host" and shared.handsOver() then
        local count = 0
        for _ in pairs(assignment.fighters) do count = count + 1 end
        lines[#lines + 1] = count > 0 and ("Другу передано бойцов: " .. count .. " · " .. hud.keys.handOver .. " добавить · " .. hud.keys.takeBack .. " забрать")
            or ("Выдели бойцов и нажми " .. hud.keys.handOver .. ", чтобы передать их другу")
    elseif role == "Host" and mirror and share.commonSquad and shared.on then
        local count = 0
        for _ in pairs(assignment.fighters) do count = count + 1 end
        lines[#lines + 1] = "Друг тоже командует бойцами: " .. count .. " · выполняется последний приказ"
    elseif role ~= "Host" then
        local state = hostState()
        local count = state and state.count or 0
        if count > 0 and shared.on then
            lines[#lines + 1] = "Бойцы хоста у тебя: " .. count .. " · приказы получают выделенные из них"
            lines[#lines + 1] = hud.keys.move .. " идти · " .. hud.keys.addToRoute .. " в маршрут · " .. hud.keys.stop .. " стоп · приказы идут через хоста"
        elseif shared.on then
            lines[#lines + 1] = share.commonSquad and not shared.handsOver() and "Отряд общий: ждём бойцов хоста"
                or "Отряд общий: твои бойцы повторяют бойцов хоста. Попроси хоста передать бойцов (F5)"
        elseif count > 0 then
            local picked = {}
            for slot = 1, maxSlots do if chosen[slot] then picked[#picked + 1] = tostring(slot) end end
            lines[#lines + 1] = "Бойцы хоста у тебя: " .. count .. " · приказ получают: " .. (#picked == 0 and "все" or table.concat(picked, ", "))
            lines[#lines + 1] = hud.keys.move .. " идти · " .. hud.keys.addToRoute .. " в маршрут · 1–6 выбор, " ..
                hud.keys.pickAll .. " все · " .. hud.keys.stop .. " стоп"
        elseif not mirror then
            lines[#lines + 1] = "Ждём, пока хост передаст тебе бойцов"
        end
    end
    local w = view.stats
    if mirror and view.peerMap and view.peerMap ~= view.map then
        lines[#lines + 1] = string.format("У %s другая миссия (%s, у тебя %s). Начните одну и ту же миссию.",
            role == "Host" and "друга" or "хоста", shortMap(view.peerMap), shortMap(view.map))
    elseif mirror then
        if w.squad > 0 then lines[#lines + 1] = (role == "Host" and "Отряд друга" or "Отряд хоста") .. " в твоей игре: " .. w.squad end
        if role ~= "Host" and w.total - w.squad > 0 then
            lines[#lines + 1] = string.format("Враги хоста: %d · у тебя %d (создано %d) · убиты %d · лишних скрыто %d",
                w.total - w.squad, w.synced - w.squad, w.spawned, w.dead, w.hidden)
        end
    elseif role ~= "Host" and w.total > 0 then
        lines[#lines + 1] = string.format("Мир хоста: %d персонажей · синхр. %d (создано у тебя %d) · движок %d · убиты %d · нет у тебя %d",
            w.total, w.synced, w.spawned, w.engine, w.dead, w.missing)
    end
    if events.text and events.tick < events.untilTick then lines[#lines + 1] = "» " .. events.text end
    return table.concat(lines, "\n")
end

local worldTicks = 0
local missionTicks = 0
local missionWorld
local scannedWorld
local function hudTick()
    events.tick = events.tick + 1
    if inMissionWorld() then
        local world = helpers.GetWorld():GetAddress()
        if world ~= missionWorld then
            missionWorld, missionTicks = world, 0
            hud.widget, hud.text, hud.shown = nil, nil, nil -- the old widget went with the old level
        end
        missionTicks = missionTicks + 1
        if missionTicks >= 400 and scannedWorld ~= world and scan then
            scannedWorld = world
            local ok, err = pcall(scan, "auto")
            if not ok then log("Scan failed: " .. tostring(err)) end
        end
    else
        missionTicks = 0
    end
    readPresence()
    if hud.broken or not inMissionWorld() then return end
    if not hud.enabled then
        if hud.widget and hud.widget:IsValid() then pcall(function() hud.widget:RemoveFromParent() end) end
        hud.widget, hud.text = nil, nil
        return
    end
    local shown = false
    pcall(function() shown = hud.widget ~= nil and hud.widget:IsValid() and hud.widget:IsInViewport() == true end)
    if not shown then
        local ok, err = pcall(createHud)
        if not ok then
            hud.broken = true
            log("HUD is unavailable, events go to UE4SS.log only: " .. tostring(err))
            return
        end
    end
    local content = hudLines()
    if content ~= hud.shown then
        hud.text:SetText(FText(content))
        hud.shown = content
    end
end


-- ----------------------------------------------------------------- scan --
-- Reconnaissance for the next step (enemies, their visibility, objectives): writes what this PC's game has
-- into LauncherData/Scan-<role>.txt. Runs once about a minute into a mission and again on the scan key.
local scanPath = mailbox:gsub("/[^/]*$", "") .. "/Scan-" .. role .. ".txt"
local interesting = { "health", "dead", "alive", "alert", "detect", "visib", "seen", "spot", "fog", "hidden",
    "state", "team", "faction", "enemy", "target", "quest", "objective", "task", "goal", "mission", "complete", "progress",
    "squad", "partisan", "member", "perception", "sense", "attack", "aggro", "combat", "battle", "selected", "player",
    "cone", "vision", "sight", "look", "rotat", "focus", "radius" } -- where enemies look, 1.8.3

-- One value as text: an object by name, "none" for an empty reference, plain values as they are.
local function itemText(item)
    if item == nil then return "nil" end
    local kind = type(item)
    if kind == "number" or kind == "boolean" or kind == "string" then return tostring(item) end
    local text
    pcall(function()
        if item.IsValid and not item:IsValid() then text = "none"; return end
        if item.GetFName then text = item:GetFName():ToString() end
    end)
    if text then return text end
    pcall(function() if item.ToString then text = item:ToString() end end)
    return text or tostring(item)
end

-- An array: its size and the first elements. Each step is tried on its own and a failure is written out,
-- so the next scan says why if this UE4SS build reads arrays differently.
local function arrayText(raw)
    local count, problem
    local ok, value = pcall(function() return raw:GetArrayNum() end)
    if ok and type(value) == "number" then count = value else
        problem = "GetArrayNum: " .. tostring(value)
        local okLength, length = pcall(function() return #raw end)
        if okLength and type(length) == "number" then count = length end
    end
    local names = {}
    if (count or 0) > 0 then
        for index = 1, math.min(count, 7) do
            local okItem, item = pcall(function() return raw[index] end)
            if not okItem then problem = (problem and problem .. "; " or "") .. "index: " .. tostring(item); break end
            names[#names + 1] = itemText(item)
        end
    end
    if #names == 0 and count ~= 0 then
        local okEach, err = pcall(function()
            raw:ForEach(function(index, element)
                if index > 7 then return true end
                local got, item = pcall(function() return element:get() end)
                names[#names + 1] = got and itemText(item) or ("get: " .. tostring(item))
            end)
        end)
        if not okEach then problem = (problem and problem .. "; " or "") .. "ForEach: " .. tostring(err) end
    end
    return string.format("%s [%s]%s", count and tostring(count) or "?", table.concat(names, ", "),
        problem and (" (" .. problem .. ")") or "")
end

local function mapText(raw)
    local keys, count = {}, 0
    local ok, err = pcall(function()
        raw:ForEach(function(key, value)
            count = count + 1
            if count <= 7 then
                local okKey, item = pcall(function() return key:get() end)
                local okValue, other = pcall(function() return value:get() end)
                keys[#keys + 1] = (okKey and itemText(item) or "?") .. "=" .. (okValue and itemText(other) or "?")
            end
        end)
    end)
    return string.format("%d {%s}%s", count, table.concat(keys, ", "), ok and "" or (" (ForEach: " .. tostring(err) .. ")"))
end

-- A struct: its first fields with plain values (team data, target data).
local function structText(raw, property)
    local fields = {}
    pcall(function()
        property:GetStruct():ForEachProperty(function(field)
            if #fields >= 8 then return true end
            local name = field:GetFName():ToString()
            local got, value = pcall(function() return raw[name] end)
            fields[#fields + 1] = (name:gsub("_%d+_%x+$", "")) .. "=" .. (got and itemText(value) or "?")
        end)
    end)
    return #fields > 0 and ("{" .. table.concat(fields, ", ") .. "}") or nil
end

local function valueText(object, name, property, kindName)
    local ok, raw = pcall(function() return object[name] end)
    if not ok then return "read error: " .. tostring(raw) end
    if raw == nil then return "nil" end
    local kind = type(raw)
    if kind == "number" or kind == "boolean" or kind == "string" then return tostring(raw) end
    if kindName == "ArrayProperty" then return arrayText(raw) end
    if kindName == "MapProperty" or kindName == "SetProperty" then return mapText(raw) end
    if kindName == "StructProperty" then
        local text = structText(raw, property)
        if text then return text end
    end
    local text
    pcall(function()
        if raw.IsValid and not raw:IsValid() then text = "none"
        elseif raw.GetFullName then text = raw:GetFullName()
        elseif raw.ToString then text = raw:ToString() end
    end)
    return text or itemText(raw)
end

local function propertyLines(object, limit, everything)
    local lines = {}
    local ok, class = pcall(function() return object:GetClass() end)
    if not ok or not class then return lines end
    while class and class:IsValid() and #lines < limit do
        local className = class:GetFName():ToString()
        pcall(function()
            class:ForEachProperty(function(property)
                if #lines >= limit then return true end
                local name = property:GetFName():ToString()
                local lower = name:lower()
                for _, word in ipairs(everything and { "" } or interesting) do
                    if lower:find(word, 1, true) then
                        local kindName = "?"
                        pcall(function() kindName = property:GetClass():GetFName():ToString() end)
                        local okValue, value = pcall(valueText, object, name, property, kindName)
                        lines[#lines + 1] = string.format("      %s.%s [%s] = %s", className, name, kindName,
                            okValue and value or ("error: " .. tostring(value)))
                        break
                    end
                end
            end)
        end)
        local nextOk, super = pcall(function() return class:GetSuperStruct() end)
        if not nextOk or not super or not super:IsValid() or super:GetFullName():find("/Script/", 1, true) then break end
        class = super
    end
    return lines
end

-- Functions that look like interaction, dialogs, quests or death: what player 2 will forward to the host.
local functionWords = { "interact", "dialog", "talk", "quest", "task", "objective", "use", "pickup", "loot",
    "die", "death", "dead", "kill", "damage", "alert", "detect", "door", "open",
    "target", "attack", "shoot", "fire", "aim", "team", "percept", "sense", "squad", "select", "partisan", "enemy",
    "save", "load", "overlap", "begin", "trigger", "sequence", "cinematic", "skip", "finish", -- the story, 1.8.2
    "fog", "cone", "vision", "sight", "look", "rotat", "focus", "radius" } -- fog of war and where enemies look, 1.8.3
function functionLines(object, limit)
    local lines = {}
    local ok, class = pcall(function() return object:GetClass() end)
    while ok and class and class:IsValid() and #lines < limit do
        local owner = class:GetFName():ToString()
        pcall(function()
            class:ForEachFunction(function(fn)
                if #lines >= limit then return true end
                local name = fn:GetFName():ToString()
                local lower = name:lower()
                for _, word in ipairs(functionWords) do
                    if lower:find(word, 1, true) then lines[#lines + 1] = "      fn " .. owner .. ":" .. name; break end
                end
            end)
        end)
        local nextOk, super = pcall(function() return class:GetSuperStruct() end)
        if not nextOk or not super or not super:IsValid() or super:GetFullName():find("/Script/", 1, true) then break end
        class = super
    end
    return lines
end

function scan(reason)
    local out = { "Partisans co-op scan · role " .. role .. " · " .. reason .. " · " .. os.date("%Y-%m-%d %H:%M:%S") }
    local world = helpers.GetWorld()
    out[#out + 1] = "World: " .. (world and world:IsValid() and world:GetFullName() or "<none>")
    local controllers = FindAllOf("PlayerController") or {}
    out[#out + 1] = "PlayerControllers: " .. #controllers
    for _, controller in ipairs(controllers) do out[#out + 1] = "  " .. controller:GetFullName() end

    local byClass, order = {}, {}
    for _, actor in ipairs(FindAllOf("Character") or {}) do
        if actor:IsValid() then
            local className = actor:GetClass():GetFName():ToString()
            if not byClass[className] then byClass[className] = {}; order[#order + 1] = className end
            local list = byClass[className]
            list[#list + 1] = actor
        end
    end
    table.sort(order)
    out[#out + 1] = ""
    out[#out + 1] = "Characters by class (" .. #order .. " classes):"
    for _, className in ipairs(order) do
        local list = byClass[className]
        out[#out + 1] = string.format("  %s × %d", className, #list)
        for index, actor in ipairs(list) do
            if index > 40 then out[#out + 1] = "    ..."; break end
            local position = actor:K2_GetActorLocation()
            local hidden = "?"
            pcall(function() hidden = tostring(actor.bHidden) end)
            local role = "?"
            pcall(function() role = tostring(actor.Role) .. "/" .. tostring(actor.RemoteRole) end)
            out[#out + 1] = string.format("    %s  at %d %d %d  hidden=%s role=%s", actor:GetFullName():match("%S+$") or "?",
                math.floor(position.X), math.floor(position.Y), math.floor(position.Z), hidden, role)
        end
        for _, line in ipairs(propertyLines(list[1], 60)) do out[#out + 1] = line end
        for _, line in ipairs(functionLines(list[1], 60)) do out[#out + 1] = line end
    end

    -- Combat: who every enemy is after right now, and how the fighters (own ones and the other player's
    -- copies) are set up. The first enemy lists every key of its behaviour tree blackboard.
    out[#out + 1] = ""
    out[#out + 1] = "Combat (fighters and their controllers; who each enemy is after):"
    local firstOwn, firstCopy
    pcall(function()
        for _, actor in ipairs(FindAllOf("Character") or {}) do
            if actor:IsValid() and isPartisan(actor) then
                local name = fname(actor) or "?"
                if view.copySource[name] then firstCopy = firstCopy or actor else firstOwn = firstOwn or actor end
                local controller, player, activity, typeState, hidden = "none", "?", "?", "?", "?"
                pcall(function()
                    local c = actor.Controller
                    if c and c:IsValid() then
                        controller = "?"
                        controller = c:GetClass():GetFName():ToString() .. " " .. (fname(c) or "?")
                    end
                end)
                pcall(function() player = tostring(actor:IsPlayerControlled()) end)
                pcall(function() activity = tostring(actor.PartisanActivityState) end)
                pcall(function() typeState = tostring(actor.TypeState) end)
                pcall(function() hidden = tostring(actor.bHidden) end)
                out[#out + 1] = string.format("  P %s  controller=%s player=%s activity=%s type=%s hidden=%s",
                    whoseName(name), controller, player, activity, typeState, hidden)
            end
        end
        local shown = 0
        for _, actor in ipairs(FindAllOf("Character") or {}) do
            if shown < 80 and actor:IsValid() and isEnemy(actor) then
                shown = shown + 1
                local name = fname(actor) or "?"
                local typeState, hidden = "?", "?"
                pcall(function() typeState = tostring(actor.TypeState) end)
                pcall(function() hidden = tostring(actor.bHidden) end)
                out[#out + 1] = string.format("  E %s type=%s hidden=%s %s", name, typeState, hidden, targetText(actor, shown == 1))
            end
        end
    end)

    out[#out + 1] = ""
    out[#out + 1] = "Game mode, game state and objective-like objects:"
    local seen, count = {}, 0
    local function describe(object, everything)
        if count >= 160 or not object or not object:IsValid() then return end
        local name = object:GetFullName()
        if seen[name] or name:find("Default__", 1, true) then return end
        seen[name] = true
        count = count + 1
        out[#out + 1] = "  " .. name
        for _, line in ipairs(propertyLines(object, everything and 80 or 50, everything)) do out[#out + 1] = line end
        for _, line in ipairs(functionLines(object, 50)) do out[#out + 1] = line end
    end
    for _, className in ipairs({ "GameModeBase", "GameStateBase", "PlayerState", "PlayerController" }) do
        for _, object in ipairs(FindAllOf(className) or {}) do describe(object) end
    end
    -- Quest keepers with every property: what a quest step is made of, and what to share.
    pcall(function()
        local shown = 0
        gameState().QuestKeepers:ForEach(function(_, element)
            shown = shown + 1
            if shown > 12 then return true end
            describe(element:get(), true)
        end)
    end)
    -- Articy global variables: how many, and the first ones with their values.
    pcall(function()
        local globals = findGlobals()
        out[#out + 1] = "  Articy global variables: " .. (globals and globals:GetFullName() or "not found")
        if globals then
            local vars, names = loadVariables(globals)
            out[#out + 1] = "    " .. #names .. " variables"
            for index, full in ipairs(names) do
                if index > 80 then out[#out + 1] = "    ..."; break end
                out[#out + 1] = "    " .. full .. " = " .. tostring(readVariable(vars[full]))
            end
        end
    end)
    -- How an enemy picks its targets: the AI controller of one living enemy, its components and team mind.
    for _, actor in ipairs(FindAllOf("Character") or {}) do
        if actor:IsValid() and isEnemy(actor) and not view.hiddenByUs[fname(actor) or ""] then
            pcall(function() describe(actor.Controller) end)
            pcall(function() describe(actor.Comp_EnemyTargetDetector) end)
            pcall(function() describe(actor.BP_AbsoluteDetectionComponent) end)
            pcall(function() describe(actor.BP_TeamableCharacter) end)
            pcall(function() describe(actor.TeamMind) end)
            break
        end
    end
    -- A fighter of this player and a copy of the other player's one, side by side: controllers and components.
    for _, actor in pairs({ own = firstOwn, copy = firstCopy }) do
        pcall(function() describe(actor.Controller) end)
        pcall(function() describe(actor.BP_FogOfWarAffectComponent) end)
    end
    -- Our own copies of the other player's fighters, as this game sees them.
    for localName in pairs(view.copySource) do
        pcall(function()
            for _, actor in ipairs(FindAllOf("Character") or {}) do
                if fname(actor) == localName then describe(actor); break end
            end
        end)
    end
    -- 1.8.3: the fog of war and where enemies look. Our fighter, a copy and the controller with their fog timer and
    -- every fog function; one enemy's components (its cone of vision among them) with their rotation; every object
    -- of a fog or cone class and every fog material parameter collection.
    out[#out + 1] = ""
    out[#out + 1] = "Fog of war and cones of vision:"
    for _, item in ipairs({ { "own fighter", firstOwn }, { "copy", firstCopy }, { "controller", partisanController() } }) do
        pcall(function()
            local label, object = item[1], item[2]
            if not object or not object:IsValid() then return end
            local found = fog.functionsOf(object)
            out[#out + 1] = string.format("  %s %s: fog timer %s, %s actors in its fog radius; fog functions: %s", label,
                fname(object) or "?", tostring(fog.timer(object)), tostring(fog.count(object)),
                #found.list > 0 and table.concat(found.list, ", ") or "none")
        end)
    end
    pcall(function()
        for _, actor in ipairs(FindAllOf("Character") or {}) do
            if actor:IsValid() and isEnemy(actor) and not view.hiddenByUs[fname(actor) or ""] then
                local rotation = actor:K2_GetActorRotation()
                local look = "?"
                pcall(function() look = tostring(math.floor(actor.Controller:GetControlRotation().Yaw + 0.5)) end)
                out[#out + 1] = string.format("  enemy %s faces %d, its controller looks %s; its components:", fname(actor) or "?",
                    math.floor((rotation.Yaw or 0) + 0.5), look)
                componentClass = componentClass or StaticFindObject("/Script/Engine.ActorComponent")
                actor:K2_GetComponentsByClass(componentClass):ForEach(function(_, element)
                    local part = element:get()
                    if part and part:IsValid() then
                        local text = "    " .. part:GetClass():GetFName():ToString() .. " " .. (fname(part) or "?")
                        pcall(function() text = text .. " yaw " .. math.floor((part:K2_GetComponentRotation().Yaw or 0) + 0.5) end)
                        out[#out + 1] = text
                    end
                end)
                break
            end
        end
    end)
    pcall(function()
        local shown = 0
        ForEachUObject(function(object)
            if shown >= 30 then return end
            local ok, className = pcall(function() return object:GetClass():GetFName():ToString() end)
            if not ok or not className then return end
            local lower = className:lower()
            local fogClass = (lower:find("fog", 1, true) or lower:find("cone", 1, true) or lower:find("vision", 1, true))
                and not lower:find("widget", 1, true) and not lower:find("affectcomponent", 1, true)
            local collection = lower:find("materialparametercollection", 1, true)
                and (fname(object) or ""):lower():find("fog", 1, true)
            if fogClass or collection then
                shown = shown + 1
                describe(object, true)
            end
        end)
    end)
    pcall(function()
        ForEachUObject(function(object)
            if count >= 160 then return end
            local ok, className = pcall(function() return object:GetClass():GetFName():ToString() end)
            if ok and className and (className:find("Quest") or className:find("Objective") or className:find("Mission")
                or className:find("Task") or className:find("Goal") or className:find("Interact") or className:find("Dialog")) and not className:find("Widget") then
                describe(object)
            end
        end)
    end)

    local file = io.open(scanPath, "wb")
    if file then
        file:write(table.concat(out, "\r\n"))
        file:close()
        log("Scan written to " .. scanPath)
        if showEvent then showEvent("Разведка записана в LauncherData\\Scan-" .. role .. ".txt") end
    else
        log("Could not write " .. scanPath)
    end
end

-- ----------------------------------------------------------------- start --
local function bindControl(spec, callback)
    local key = Key[spec[1]]
    if not key then log("Unknown key in controls: " .. tostring(spec[1])); return end
    local modifiers = {}
    for index = 2, #spec do
        if ModifierKey[spec[index]] then modifiers[#modifiers + 1] = ModifierKey[spec[index]] end
    end
    bind(key, callback, modifiers)
end
local function keyName(spec)
    local names = { RIGHT_MOUSE_BUTTON = "ПКМ", DEL = "Delete", ZERO = "0", SHIFT = "Shift", CONTROL = "Ctrl", ALT = "Alt" }
    local parts = {}
    for index = #spec, 1, -1 do parts[#parts + 1] = names[spec[index]] or spec[index] end
    return table.concat(parts, "+")
end
hud.keys = {
    handOver = keyName(controls.handOver), takeBack = keyName(controls.takeBack), move = keyName(controls.move),
    addToRoute = keyName(controls.addToRoute), stop = keyName(controls.stop), pickAll = keyName(controls.pickAll),
}
-- The bridge folder must be reachable: Lua opens files through the ANSI C runtime and fails on non-ASCII paths.
local probeOk = pcall(write, mailbox .. "/lua-probe.txt", "ok", true)
if not probeOk then
    log("Cannot write to the bridge folder " .. mailbox .. ". A folder name with non-ASCII letters breaks Lua file access.")
    showEvent("Мод не может открыть папку моста. Переименуй папку Coop латиницей и запусти заново.")
    events.untilTick = math.huge
end
for _, name in ipairs(controls.skipIntro or {}) do
    bindControl({ name }, function() if os.time() - intro.started < 600 then skipIntro() end end)
end
bindControl(controls.hud, function() hud.enabled = not hud.enabled end)
bindControl(controls.scan, function() scan("manual") end)
if role == "Host" then
    if shared.handsOver() then
        bindControl(controls.handOver, handOverSelected)
        bindControl(controls.takeBack, releaseFighters)
    end
    bindControl(controls.move, orderBook.hostOrder)
    bindControl(controls.addToRoute, orderBook.hostOrder)
    LoopInGameThreadWithDelay(150, function()
        local ok, err = pcall(hostTick)
        if not ok then log(tostring(err)) end
        ok, err = pcall(hudTick)
        if not ok then log(tostring(err)) end
    end)
    LoopInGameThreadWithDelay(50, worldLoop)
    log("Loaded 1.9.1 (" .. coopMode .. "). " .. (shared.handsOver() and "F5 hands the selected fighters to player 2 (up to 6). F6 takes them back."
        or share.commonSquad and "One squad, the host's: once the games are paired, player 2 orders any of the host's fighters too; F5 and F6 are left to the game (F5 is its quick save)."
        or "Each player leads their own squad; F5 and F6 are left to the game (F5 is its quick save)."))
elseif role == "Client" then
    bindControl(controls.move, function() moveToCursor(false) end)
    bindControl(controls.addToRoute, function() moveToCursor(true) end)
    bindControl(controls.stop, function()
        if not inMission() or not hostState() then return end
        local slots = orderSlots()
        if slots then send("X:" .. slots) end
    end)
    for slot = 1, maxSlots do
        if controls.pick[slot] then bindControl({ controls.pick[slot] }, function() toggle(slot) end) end
    end
    bindControl(controls.pickAll, function() chosen = {}; log("Player 2 orders all handed-over fighters.") end)
    LoopInGameThreadWithDelay(150, function()
        local flushed, failure = pcall(outbox.flush)
        if not flushed then quiet("flush", "Order queue: " .. tostring(failure)) end
        local state = hostState()
        local count = state and state.count or 0
        if count ~= (hud.fighters or 0) then
            if count > (hud.fighters or 0) then showEvent("Хост передал тебе бойцов: " .. count)
            elseif count == 0 then showEvent("Хост забрал всех бойцов")
            else showEvent("Хост забрал часть бойцов, осталось: " .. count) end
            hud.fighters = count
        end
        local ok, err = pcall(hudTick)
        if not ok then log(tostring(err)) end
    end)
    LoopInGameThreadWithDelay(50, worldLoop)
    log("Loaded 1.9.1 (" .. coopMode .. "). " .. (shared.handsOver() and "Right click sends handed-over fighters to the cursor, Shift+right click adds to the route, 1..6 pick fighters, 0 picks all, Delete stops."
        or share.commonSquad and "One squad, the host's: once the games are paired, own fighters follow the host's, and orders to them run in the host's game."
        or "Each player leads their own squad with the game's own controls."))
else
    error("Unknown second-fighter role")
end
