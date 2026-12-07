local script = [===[__EMBEDDED_MOD__]===]
local files, callbacks, ticks = {}, {}, {}
local calls = {}
local positions = { BP_Partisan_Nikitin_C = { X = 1000, Y = 2000, Z = 50 } }
local actor, statics
local world = {
    IsValid = function() return true end,
    GetAddress = function() return 7 end,
    GetFullName = function() return "World M1" end,
}
local controller = {
    IsValid = function() return true end,
    GetFullName = function() return "BP_PartisanController_C M1" end,
    GetHitResultUnderCursorByChannel = function(_, _, _, hit) hit.ImpactPoint = { X = 5000.4, Y = -300.6, Z = 12 } end,
}
local function fighter(name)
    return {
        IsValid = function() return true end,
        GetFullName = function() return name .. " M1:PersistentLevel." .. name end,
        K2_GetActorLocation = function() return positions[name] or { X = 100, Y = 200, Z = 40 } end,
        AddNewAction = function(_, queued, action, keys)
            calls[#calls+1] = { name, queued, action, keys.Location_6_561909B34832DD558DB389AC6602BA9A }
        end,
        ClearActionQueue = function() calls[#calls+1] = { name, "clear" } end,
    }
end
actor = fighter("BP_Partisan_Zorin_C")
controller.SelectedPartisans = { actor }
package.preload.UEHelpers = function()
    return { GetWorld = function() return world end, GetPlayerController = function() return controller end,
        GetGameplayStatics = function() return statics end }
end
Key = { SPACE="SPACE", RETURN="RETURN", ESCAPE="ESCAPE", LEFT_MOUSE_BUTTON="LMB", H="H", F5="F5", F8="F8", F9="F9", DEL="DEL", F3="F3", F6="F6", F7="F7", I="I", J="J", K="K", L="L", X="X", M="M", RIGHT_MOUSE_BUTTON="RMB",
    ZERO="0", ONE="1", TWO="2", THREE="3", FOUR="4", FIVE="5", SIX="6" }
ModifierKey = { CONTROL="Control", SHIFT="Shift", ALT="Alt" }
RegisterKeyBind = function(key, modifiers, cb)
    if cb == nil then cb, modifiers = modifiers, {} end
    local suffix = ""
    for _, m in ipairs(modifiers) do suffix = suffix .. m end
    callbacks[key .. suffix] = cb
end
ExecuteInGameThread = function(cb) cb() end
LoopInGameThreadWithDelay = function(_, cb) ticks[#ticks+1] = cb end
local characters = {}
FindAllOf = function(name) return name == "Character" and characters or {} end
local hudText
local function uobject()
    local o = { IsValid = function() return true end }
    setmetatable(o, { __index = function(_, k)
        if k == "SetText" then return function(_, t) hudText = t end end
        if k == "IsInViewport" then return function() return true end end
        return function() end
    end })
    return o
end
FindFirstOf = function() return uobject() end
StaticFindObject = function() return uobject() end
StaticConstructObject = function() return uobject() end
FName = function(v) return v end
FText = function(v) return v end
local hooks = {}
RegisterHook = function(path, cb) hooks[path] = cb end
io.open = function(path, mode)
    if mode == "rb" and files[path] == nil then return end
    return {
        read = function(_, n) if n == "*a" or n == "a" then return files[path] end return files[path]:sub(1, n) end,
        write = function(_, data) files[path] = data; return true end,
        close = function() return true end,
    }
end
os.rename = function(old, new)
    if files[old] == nil or files[new] ~= nil then return false end
    files[new], files[old] = files[old], nil
    return true
end
os.remove = function(path) files[path] = nil; return true end

local function start(role, mode)
    assert(load(script:gsub("__CONTROL_ROLE__", role):gsub("__CONTROL_DIRECTORY__", "test"):gsub("__COOP_MODE__", mode or "mirror")))()
end
local function submit(number, target, action)
    files["test/incoming.txt"] = string.format("deadbeef %d %d %s", number, target, action)
    ticks[1]()
    local receipt = files["test/receipt.txt"]
    files["test/receipt.txt"] = nil
    return receipt
end
local function reset() calls = {}; ticks = {}; callbacks = {}; files = {}; hooks = {} end
-- 1.8.0's shared squad in mirror mode: off since 1.8.1 (share.squad), still there to switch on.
local function startSquad(role)
    local saved = script
    script = script:gsub("squad       = false,", "squad       = true,")
    assert(script ~= saved, "share.squad not found in the mod")
    start(role, "mirror")
    script = saved
end
local zorin, nikitin = actor, fighter("BP_Partisan_Nikitin_C")

-- Host: hand over two fighters, then order them. Since 1.8.1 F5 hands fighters over in the join mode only (in
-- mirror mode each player leads their own squad, see the tests at the end).
start("Host", "join")
controller.SelectedPartisans = { zorin, nikitin }
callbacks.F5()
ticks[1]()
assert(files["test/state.txt"] == "1 1:100:200:40 2:1000:2000:50", files["test/state.txt"])
files["test/presence.txt"] = "1 online joined"
ticks[1]()
assert(hudText:find("игроков: 2/2", 1, true) and hudText:find("Другу передано бойцов: 2", 1, true) and hudText:find("Друг подключился", 1, true), hudText)
files["test/presence.txt"] = "2 offline left"
ticks[1]()
assert(hudText:find("игроков: 1/2", 1, true) and hudText:find("Друг вышел из игры", 1, true), hudText)
assert(submit(1, 1, "E:*") == "deadbeef 1 submitted")
assert(#calls == 2 and calls[1][2] == false and calls[1][4].X == 600 and calls[2][4].X == 1500)
assert(submit(2, 1, "MQ:2:5000:-300:12") == "deadbeef 2 submitted")
assert(#calls == 3 and calls[3][1] == "BP_Partisan_Nikitin_C" and calls[3][2] == true and calls[3][4].X == 5000 and calls[3][4].Y == -300)
assert(submit(3, 1, "M:1,2:0:0:0") == "deadbeef 3 submitted")
assert(#calls == 5 and calls[4][4].X == 0 and calls[4][4].Y == 0 and math.abs(calls[5][4].X - 120) < 1e-6)
assert(submit(4, 1, "X:1") == "deadbeef 4 submitted" and calls[6][1] == "BP_Partisan_Zorin_C" and calls[6][2] == "clear")
assert(submit(5, 1, "X:5") == "deadbeef 5 unassigned" and #calls == 6)
assert(submit(6, 1, "M:*:1:2") == "deadbeef 6 error")
-- Handing over one more fighter starts a new assignment: older orders become stale.
controller.SelectedPartisans = { fighter("BP_Partisan_Petrov_C") }
callbacks.F5()
assert(submit(7, 1, "W:*") == "deadbeef 7 stale" and #calls == 6)
ticks[1]()
assert(files["test/state.txt"]:match("^2 1:100:200:40 2:1000:2000:50 3:"))
-- Taking back a selected fighter keeps the others; with nothing handed over selected, take back all.
controller.SelectedPartisans = { nikitin }
callbacks.F6()
ticks[1]()
assert(files["test/state.txt"]:match("^3 1:") and not files["test/state.txt"]:find(" 2:"), files["test/state.txt"])
controller.SelectedPartisans = {}
callbacks.F6()
ticks[1]()
assert(files["test/state.txt"] == "-")
assert(submit(8, 3, "W:*") == "deadbeef 8 unassigned")

callbacks.F7()
assert(files["test/Scan-Host.txt"] and files["test/Scan-Host.txt"]:find("Characters by class", 1, true), "scan file missing")
-- Client: orders go to the newest host assignment, picked fighters and the cursor point.
reset()
start("Client")
callbacks.RMB()
assert(files["test/outgoing.txt"] == nil)
files["test/peer-state.txt"] = "Host state cafe 4 1:100:200:40 2:1000:2000:50"
callbacks.RMB()
assert(files["test/outgoing.txt"] == "cafe 4 M:*:5000:-301:12", files["test/outgoing.txt"])
ticks[1]()
assert(hudText:find("Бойцы хоста у тебя: 2", 1, true) and hudText:find("Хост передал тебе бойцов: 2", 1, true), hudText)
-- The bridge takes each order (removes outgoing.txt) only after the host answered the previous one.
callbacks["2"]()
callbacks.RMBShift()
assert(files["test/outgoing.txt"] == "cafe 4 M:*:5000:-301:12", "the second order waits for the bridge")
files["test/outgoing.txt"] = nil
ticks[1]()
assert(files["test/outgoing.txt"] == "cafe 4 MQ:2:5000:-301:12", files["test/outgoing.txt"])
files["test/outgoing.txt"] = nil
callbacks["1"]()
callbacks.RMB()
assert(files["test/outgoing.txt"] == "cafe 4 M:1,2:5000:-301:12")
files["test/outgoing.txt"] = nil
callbacks["0"]()
callbacks.DEL()
assert(files["test/outgoing.txt"] == "cafe 4 X:*")
-- Quick Shift+right clicks while the bridge is busy: every route point arrives, in order.
controller.GetHitResultUnderCursorByChannel = function(_, _, _, hit) hit.ImpactPoint = { X = 100, Y = 100, Z = 0 } end
callbacks.RMBShift()
controller.GetHitResultUnderCursorByChannel = function(_, _, _, hit) hit.ImpactPoint = { X = 200, Y = 200, Z = 0 } end
callbacks.RMBShift()
controller.GetHitResultUnderCursorByChannel = function(_, _, _, hit) hit.ImpactPoint = { X = 300, Y = 300, Z = 0 } end
callbacks.RMBShift()
local delivered = {}
for _ = 1, 5 do
    files["test/outgoing.txt"] = nil
    ticks[1]()
    if files["test/outgoing.txt"] then delivered[#delivered + 1] = files["test/outgoing.txt"] end
end
assert(#delivered == 3 and delivered[1] == "cafe 4 MQ:*:100:100:0" and delivered[3] == "cafe 4 MQ:*:300:300:0", table.concat(delivered, " | "))
-- A new move for the same fighters makes the route points still waiting pointless: only the move is sent.
callbacks.RMBShift()
callbacks.RMBShift()
callbacks.RMB()
delivered = {}
for _ = 1, 5 do
    ticks[1]()
    if files["test/outgoing.txt"] then delivered[#delivered + 1] = files["test/outgoing.txt"] end
    files["test/outgoing.txt"] = nil
end
assert(#delivered == 2 and delivered[1] == "cafe 4 MQ:*:300:300:0" and delivered[2] == "cafe 4 M:*:300:300:0", table.concat(delivered, " | "))
-- Orders given for an older handover are dropped, not sent to the new one.
callbacks.RMBShift()
callbacks.RMBShift()
files["test/peer-state.txt"] = "Host state cafe 5 1:100:200:40"
delivered = {}
for _ = 1, 5 do
    files["test/outgoing.txt"] = nil
    ticks[1]()
    if files["test/outgoing.txt"] then delivered[#delivered + 1] = files["test/outgoing.txt"] end
end
assert(#delivered == 0, table.concat(delivered, " | "))
files["test/outgoing.txt"] = nil
controller.GetHitResultUnderCursorByChannel = function(_, _, _, hit) hit.ImpactPoint = { X = 5000.4, Y = -300.6, Z = 12 } end
-- The bridge replaces peer-state.txt and a read at that moment fails: the last state holds, the click is sent and
-- the panel does not say that the host took the fighters back (1.3 lost a click and flashed that message).
ticks[1]()
files["test/peer-state.txt"] = nil
callbacks.RMB()
assert(files["test/outgoing.txt"] == "cafe 5 M:*:5000:-301:12", tostring(files["test/outgoing.txt"]))
ticks[1]()
assert(not hudText:find("Хост забрал всех бойцов", 1, true), hudText)
files["test/outgoing.txt"] = nil
files["test/peer-state.txt"] = "Host state cafe -"
files["test/outgoing.txt"] = nil
callbacks.DEL()
assert(files["test/outgoing.txt"] == nil)
-- World: host snapshot of every character, client applies it to locally simulated copies only.
local function fakeName(v) return { ToString = function() return v end } end
local function character(name, role, classChain, x, y, extra)
    local c = { position = { X = x, Y = y, Z = 0 }, hidden = false, moved = 0, stopped = false, Role = role }
    local classes = {}
    for i, cn in ipairs(classChain) do classes[i] = { IsValid = function() return true end, GetFName = function() return fakeName(cn) end,
        GetFullName = function() return "BlueprintGeneratedClass /Game/Chars/" .. cn:gsub("_C$", "") .. "." .. cn end } end
    for i, cl in ipairs(classes) do cl.GetSuperStruct = function() return classes[i + 1] end end
    c.IsValid = function() return true end
    c.GetFName = function() return fakeName(name) end
    c.GetFullName = function() return classChain[1] .. " M1:PersistentLevel." .. name end
    c.GetClass = function() return classes[1] end
    c.K2_GetActorLocation = function() return { X = c.position.X, Y = c.position.Y, Z = c.position.Z } end
    c.K2_GetActorRotation = function() return { Pitch = 0, Yaw = 45, Roll = 0 } end
    c.K2_SetActorLocationAndRotation = function(_, loc) c.position = loc; c.moved = c.moved + 1 end
    c.SetActorHiddenInGame = function(_, h) c.hidden = h end
    c.SetActorEnableCollision = function() end
    c.Controller = { IsValid = function() return true end, StopMovement = function() c.stopped = true end,
        BrainComponent = { StopLogic = function() c.stopped = true end } }
    for k, v in pairs(extra or {}) do c[k] = v end
    return c
end
local copies = {}
local damaged = {}
statics = {
    BeginDeferredActorSpawnFromClass = function(_, _, class, transform)
        local copy = character("Copy_" .. #copies, 3, { "BP_Enemy_C" }, transform.Translation.X, transform.Translation.Y)
        copy.destroyed = false
        copy.K2_DestroyActor = function() copy.destroyed = true end
        copies[#copies + 1] = copy
        characters[#characters + 1] = copy
        return copy
    end,
    FinishSpawningActor = function() end,
}
local function runWorld(n) for _ = 1, n do ticks[#ticks]() end end

-- Host snapshot: map, classes, partisans P, enemies E, everyone else N.
reset()
characters = { character("Enemy_1", 3, { "BP_Enemy_C", "BP_Character_C" }, 10, 20, { Health = 100 }),
    character("BP_Partisan_Zorin_C_1", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 1, 2),
    character("Movie_1", 3, { "Core_CinematicCharacter_C" }, 0, 0) }
start("Host")
runWorld(6)
local snapshot = files["test/world.txt"]
assert(snapshot and snapshot:find("^M ") and snapshot:find("E Enemy_1 10 20 0 45 1 100 BP_Enemy_C", 1, true)
    and snapshot:find("P BP_Partisan_Zorin_C_1 1 2 0 45 1 -1 BP_Partisan_Zorin_C", 1, true), snapshot)
assert(snapshot:find("C BP_Enemy_C /Game/Chars/BP_Enemy.BP_Enemy_C", 1, true) and not snapshot:find("Movie_1", 1, true), snapshot)
characters[1].Health = 0
runWorld(6)
assert(files["test/world.txt"]:find("E Enemy_1 10 20 0 45 0 0", 1, true), files["test/world.txt"])
-- Without a life property, a fall (ragdoll and movement off) counts as dead; Cyrillic travels as %XX.
reset()
local ragdoll = character("Dog_4", 3, { "BP_Dog_C" }, 0, 0)
ragdoll.Mesh = { IsSimulatingPhysics = function() return true end }
ragdoll.CharacterMovement = { MovementMode = 0 }
local wobbly = character("Dog_6", 3, { "BP_Dog_\208\161_C" }, 0, 0)
wobbly.Mesh = { IsSimulatingPhysics = function() return true end }
wobbly.CharacterMovement = { MovementMode = 1 }
characters = { ragdoll, wobbly }
start("Host")
runWorld(6)
assert(files["test/world.txt"]:find("N Dog_4 0 0 0 45 0 -1 BP_Dog_C", 1, true), files["test/world.txt"])
assert(files["test/world.txt"]:find("N Dog_6 0 0 0 45 1 -1 BP_Dog_%D0%A1_C", 1, true), "living ragdoll parts counted as death")

-- Join mode, player 2: the host's world is applied to the joined game.
reset()
local enemy = character("Enemy_1", 3, { "BP_Enemy_C" }, 0, 0)
local ghost = character("Ghost_9", 3, { "BP_Enemy_C" }, 5, 5)
local replicated = character("Replicated_2", 1, { "BP_Enemy_C" }, 7, 7)
local walker = character("Walker_5", 3, { "BP_Enemy_C" }, 0, 0)
walker.Controller.MoveToLocation = function(_, dest) walker.walkTo = dest end
local zorin2 = character("Zorin_7", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 0, 0)
characters = { enemy, ghost, replicated, walker, zorin2 }
copies = {}
start("Client", "join")
files["test/peer-world.txt"] = "C BP_Enemy_C /Game/Chars/BP_Enemy.BP_Enemy_C\nE Enemy_1 500 600 0 90 1 100 BP_Enemy_C\n" ..
    "E Replicated_2 0 0 0 0 1 -1 BP_Enemy_C\nE Spawned_3 300 300 0 0 1 -1 BP_Enemy_C\nE Walker_5 400 0 0 0 1 -1 BP_Enemy_C"
runWorld(5)
assert(enemy.stopped and enemy.moved > 0 and not replicated.stopped and replicated.moved == 0, "apply")
assert(#copies == 1 and copies[1].position.X == 300 and copies[1].stopped, "missing host character not created")
assert(walker.walkTo and walker.walkTo.X == 400 and walker.moved == 0, "copy does not walk with its own movement")
assert(files["test/world.txt"] == nil, "player 2 must not stream a world in join mode")
files["test/peer-world.txt"] = "P Zorin_7 0 0 0 0 0 -1 BP_Partisan_Zorin_C\nE Enemy_1 500 600 0 90 0 0 BP_Enemy_C\nE Replicated_2 0 0 0 0 1 -1 BP_Enemy_C\nE Walker_5 400 0 0 0 1 -1 BP_Enemy_C"
runWorld(10)
assert(enemy.hidden, "dead enemy not hidden")
assert(not zorin2.hidden and not zorin2.stopped, "partisan killed or stopped on player 2's side")
assert(copies[1].destroyed and #copies == 1, "copy of a removed host character kept")
assert(not ghost.hidden and not ghost.stopped, "never-matched local character touched")
assert(not replicated.hidden, "replicated character touched")
ticks[1]()
assert(hudText:find("Мир хоста: 4 персонажей", 1, true) and hudText:find("движок 1", 1, true), hudText)

-- Mirror mode, player 2: own squad stays its own, the host's squad appears as a copy, enemies follow the host.
reset()
local myZorin = character("BP_Partisan_Zorin_C_9", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 0, 0)
local nearEnemy = character("Enemy_A_77", 3, { "BP_Enemy_C" }, 700, 800)
local extraEnemy = character("Enemy_X", 3, { "BP_Enemy_C" }, 9000, 9000)
local villager = character("Npc_1", 3, { "BP_NPC_C" }, 0, 0)
local senses = 0
nearEnemy.Comp_EnemyTargetDetector = { IsValid = function() return true end, SetComponentTickEnabled = function() end,
    Deactivate = function() senses = senses + 1 end }
characters = { myZorin, nearEnemy, extraEnemy, villager }
copies = {}
start("Client", "mirror")
local hostWorld = "M ?\nC BP_Partisan_Zorin_C /Game/Chars/BP_Partisan_Zorin.BP_Partisan_Zorin_C\nC BP_Enemy_C /Game/Chars/BP_Enemy.BP_Enemy_C\n" ..
    "P Host_Zorin 100 100 0 0 1 -1 BP_Partisan_Zorin_C\nE Enemy_1 500 600 0 90 1 -1 BP_Enemy_C\nN Npc_1 0 0 0 0 1 -1 BP_NPC_C"
files["test/peer-world.txt"] = hostWorld
runWorld(60)
assert(#copies == 1 and copies[1].position.X == 100, "host squad not shown as a copy")
assert(not myZorin.stopped and myZorin.moved == 0 and not myZorin.hidden, "own Zorin touched")
assert(nearEnemy.stopped and nearEnemy.moved > 0 and not nearEnemy.hidden, "local enemy not bound to the nearest host enemy")
assert(extraEnemy.hidden and extraEnemy.stopped, "extra local enemy not hidden")
assert(not villager.stopped and not villager.hidden, "quest NPC touched in mirror mode")
assert(senses >= 1, "senses of the copied enemy not switched off")
-- The enemy's AI controller appears later and its behaviour tree keeps restarting: it is stopped every time,
-- forgets its target, and after three restarts loses the controller.
local brain = { stops = 0, running = true }
local cleared = {}
local lateController = { IsValid = function() return true end, GetAddress = function() return 501 end,
    StopMovement = function() end, SetActorTickEnabled = function(_, on) brain.tick = on end,
    BrainComponent = { IsRunning = function() return brain.running end, StopLogic = function() brain.stops = brain.stops + 1 end },
    Blackboard = { IsValid = function() return true end, ClearValue = function(_, key) cleared[key] = (cleared[key] or 0) + 1 end },
    UnPossess = function() brain.unpossessed = true end, K2_DestroyActor = function() brain.destroyed = true end }
nearEnemy.Controller = lateController
runWorld(12)
assert(brain.stops >= 1 and brain.tick == false and cleared.TargetActor and cleared.SuspiciousTarget, "late AI controller not stopped")
assert(not brain.destroyed, "controller removed too early")
runWorld(40)
assert(brain.destroyed and brain.unpossessed, "a controller that keeps restarting was not removed")
-- The host's enemies hit the copy of our Zorin there: the damage reaches our real Zorin.
statics.ApplyPointDamage = function(_, target, amount) damaged[#damaged + 1] = { target, amount } end
files["test/peer-world.txt"] = hostWorld .. "\nH 3 BP_Partisan_Zorin_C_9 25.0"
runWorld(10)
assert(#damaged == 1 and damaged[1][1] == myZorin and damaged[1][2] == 25, "hit from the host not applied once")
damaged = {}
local mine = files["test/world.txt"]
assert(mine and mine:find("P BP_Partisan_Zorin_C_9 ", 1, true) and not mine:find("\nE ") and not mine:find("Copy_0", 1, true), mine)
-- Player 2 kills its copy of a host enemy: the kill goes to the host until the host reports it dead.
hooks["/Game/BluePrints/CoreClasses/Character/BP_Enemy.BP_Enemy_C:Death"]({ get = function() return nearEnemy end })
runWorld(12)
assert(files["test/world.txt"]:find("K Enemy_1", 1, true), files["test/world.txt"])
files["test/peer-world.txt"] = hostWorld:gsub("E Enemy_1 500 600 0 90 1", "E Enemy_1 500 600 0 90 0")
runWorld(12)
assert(not files["test/world.txt"]:find("K Enemy_1", 1, true), "kill kept after the host confirmed it")
ticks[1]()
assert(hudText:find("Отряд хоста в твоей игре: 1", 1, true) and hudText:find("Враги хоста: 1", 1, true), hudText)
-- The same mission loaded again: new characters reuse the old names and are matched again, not duplicated.
local copiesBefore = #copies
local reloadedEnemy = character("Enemy_A_77", 3, { "BP_Enemy_C" }, 650, 820)
local reloadedZorin = character("BP_Partisan_Zorin_C_9", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 0, 0)
characters = { reloadedZorin, reloadedEnemy }
world.GetAddress = function() return 8 end
for _, c in ipairs(copies) do c.IsValid = function() return false end end
files["test/peer-world.txt"] = hostWorld
runWorld(30)
world.GetAddress = function() return 7 end
assert(reloadedEnemy.stopped and reloadedEnemy.moved > 0 and not reloadedEnemy.hidden, "enemy not matched again after a reload")
assert(#copies == copiesBefore + 1, "after a reload enemies were duplicated instead of matched: " .. (#copies - copiesBefore))
assert(not reloadedZorin.stopped and reloadedZorin.moved == 0, "own Zorin touched after a reload")
nearEnemy = reloadedEnemy
-- A different mission on the host: the copy goes away and the HUD says so.
files["test/peer-world.txt"] = "M /Game/GameMap/1_Main/M2.M2\nP Host_Zorin 100 100 0 0 1 -1 BP_Partisan_Zorin_C"
runWorld(10)
assert(copies[#copies].destroyed, "copy kept for a different mission")
ticks[1]()
assert(hudText:find("другая миссия (M2", 1, true), hudText)

-- Mirror mode, host: player 2's squad appears as a copy, player 2's kills are applied with the game's damage.
reset()
local hostEnemy = character("Enemy_H", 3, { "BP_Enemy_C" }, 0, 0)
characters = { hostEnemy, character("BP_Partisan_Zorin_C_1", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 1, 2) }
copies = {}
statics.ApplyPointDamage = function(_, target, amount) damaged[#damaged + 1] = { target, amount } end
start("Host", "mirror")
files["test/peer-world.txt"] = "M ?\nC BP_Partisan_Zorin_C /Game/Chars/BP_Partisan_Zorin.BP_Partisan_Zorin_C\nP Cl_Zorin 50 50 0 0 1 -1 BP_Partisan_Zorin_C\nK Enemy_H"
runWorld(40)
assert(#copies == 1 and copies[1].position.X == 50, "player 2's squad not shown on the host")
assert(#damaged == 1 and damaged[1][1] == hostEnemy and damaged[1][2] >= 1000, "player 2's kill not applied once")
assert(hostEnemy.hidden and hostEnemy.stopped, "an enemy that survived the damage was not dropped")
hooks["/Game/BluePrints/CoreClasses/Character/BP_Partisan.BP_Partisan_C:ReceivePointDamage"]({ get = function() return copies[1] end }, { get = function() return 25 end })
runWorld(6)
assert(files["test/world.txt"]:find("H 1 Cl_Zorin 25.0", 1, true), files["test/world.txt"])
assert(not files["test/world.txt"]:find("Copy_0", 1, true), "the copy of player 2's squad was sent back")
ticks[1]()
assert(hudText:find("Отряд друга в твоей игре: 1", 1, true), hudText)
-- Who the host's enemies are after: a change is logged, and a copy of player 2's fighter is named as such.
local logged = {}
local realPrint = print
print = function(text) logged[#logged + 1] = text end
local function keyType(name) return { GetClass = function() return { GetFName = function() return fakeName(name) end } end } end
local keys = { { EntryName = fakeName("TargetActor"), KeyType = keyType("BlackboardKeyType_Object") },
    { EntryName = fakeName("IsAlert"), KeyType = keyType("BlackboardKeyType_Bool") } }
local shooter = character("Enemy_S", 3, { "BP_Enemy_C" }, 10, 10)
shooter.CurrentTarget = copies[1]
shooter.Controller.GetFocusActor = function() return copies[1] end
shooter.Controller.Blackboard = { IsValid = function() return true end,
    BlackboardAsset = { IsValid = function() return true end, GetAddress = function() return 99 end,
        GetFullName = function() return "BlackboardData /Game/AI/BB_Enemy.BB_Enemy" end,
        Keys = { ForEach = function(_, cb) for i, k in ipairs(keys) do cb(i, { get = function() return k end }) end end } },
    GetValueAsObject = function(_, id) if id == "TargetActor" then return copies[1] end end,
    GetValueAsBool = function() return true end }
characters[#characters + 1] = shooter
runWorld(60)
local targetLine
for _, line in ipairs(logged) do if line:find("Target: Enemy_S", 1, true) then targetLine = line end end
assert(targetLine and targetLine:find("target=Copy_0 (copy of the other player's Cl_Zorin)", 1, true)
    and targetLine:find("focus=Copy_0", 1, true) and targetLine:find("TargetActor=Copy_0", 1, true), tostring(targetLine))
local count = 0
for _, line in ipairs(logged) do if line:find("Target: Enemy_S", 1, true) then count = count + 1 end end
assert(count == 1, "an unchanged target was logged again")
-- The scan: arrays and maps are read (size and first elements), the combat section lists who is after whom.
local function fakeArray(items)
    return setmetatable({ GetArrayNum = function() return #items end }, { __index = function(_, i) return items[i] end })
end
local stateClass = { IsValid = function() return true end, GetFName = function() return fakeName("Partisans_GameState_C") end,
    GetFullName = function() return "BlueprintGeneratedClass /Game/GS.Partisans_GameState_C" end,
    GetSuperStruct = function() return nil end,
    ForEachProperty = function(_, cb)
        for _, p in ipairs({ { "QuestKeepers", "ArrayProperty" }, { "SearchTeamMap", "MapProperty" }, { "IsAlertInProgress", "BoolProperty" } }) do
            cb({ GetFName = function() return fakeName(p[1]) end,
                GetClass = function() return { GetFName = function() return fakeName(p[2]) end } end })
        end
    end }
local gameState = { IsValid = function() return true end, GetFullName = function() return "Partisans_GameState_C M1:PersistentLevel.GS" end,
    GetClass = function() return stateClass end, IsAlertInProgress = false,
    QuestKeepers = fakeArray({ { IsValid = function() return true end, GetFName = function() return fakeName("Keeper_1") end } }),
    SearchTeamMap = { ForEach = function(_, cb) cb({ get = function() return "TeamA" end }, { get = function() return 3 end }) end } }
local findAll = FindAllOf
FindAllOf = function(name) if name == "GameStateBase" then return { gameState } end return findAll(name) end
callbacks.F7()
FindAllOf = findAll
print = realPrint
local scanText = files["test/Scan-Host.txt"]
assert(scanText:find("QuestKeepers [ArrayProperty] = 1 [Keeper_1]", 1, true), scanText)
assert(scanText:find("SearchTeamMap [MapProperty] = 1 {TeamA=3}", 1, true), scanText)
assert(scanText:find("IsAlertInProgress [BoolProperty] = false", 1, true), scanText)
assert(scanText:find("E Enemy_S type=nil hidden=nil target=Copy_0 focus=Copy_0 TargetActor=Copy_0", 1, true), scanText)
assert(scanText:find("P BP_Partisan_Zorin_C_1  controller=? player=?", 1, true), scanText)
assert(scanText:find("\nFog of war and cones of vision:\r\n  own fighter BP_Partisan_Zorin_C_1: fog timer nil, nil actors in its fog radius; fog functions: none", 1, true), scanText)
assert(scanText:find("\n  enemy Enemy_H faces 45, its controller looks ?; its components:", 1, true), scanText)
-- Mirror mode, shared state: damage to enemies both ways, the host's alert and restarts, Articy variables.
reset()
local fakeNow = 5000
local realTime = os.time
os.time = function() return fakeNow end
-- 1.8.2: kills, hits, damage and story steps wait until the two worlds are paired (10 s after this side first saw
-- the other one's world), copies of the other squad 20 s.
local function pairWorlds() fakeNow = fakeNow + 21; runWorld(6) end
local alertCalls = {}
local myState = { IsValid = function() return true end, IsAlertInProgress = false,
    CallAlertStarted = function(_, value) alertCalls[#alertCalls + 1] = value or "none" end }
local findFirst = FindFirstOf
FindFirstOf = function(name) if name == "Partisans_GameState_C" then return myState end return findFirst(name) end
local function articyClass(name, props)
    return { IsValid = function() return true end, GetFName = function() return fakeName(name) end,
        ForEachProperty = function(_, cb) for _, p in ipairs(props or {}) do cb({ GetFName = function() return fakeName(p) end }) end end }
end
local talked = { IsValid = function() return true end, Value = false, GetClass = function() return articyClass("ArticyBool") end }
local counter = { IsValid = function() return true end, Value = 0, GetClass = function() return articyClass("ArticyInt") end }
local questVars = { IsValid = function() return true end, TalkedToX = talked, Count = counter,
    GetClass = function() return articyClass("QuestVars", { "TalkedToX", "Count" }) end }
local setCalls = {}
local globals = { IsValid = function() return true end, Quest = questVars,
    GetFullName = function() return "PartisansGlobalVariables /Engine/Transient.GV" end,
    GetClass = function() return articyClass("PartisansGlobalVariables", { "Quest" }) end,
    SetBoolVariable = function(_, name, value) setCalls[#setCalls + 1] = name.FullName; if name.Namespace then talked.Value = value end end,
    SetIntVariable = function(_, name, value) setCalls[#setCalls + 1] = name.FullName; if name.Namespace then counter.Value = value end end }
local findAllBefore = FindAllOf
FindAllOf = function(name) if name == "ArticyGlobalVariables" then return { globals } end return findAllBefore(name) end
local enemyDamageHook = "/Game/BluePrints/CoreClasses/Character/BP_Enemy.BP_Enemy_C:ReceivePointDamage"
local puppet = character("Enemy_P", 3, { "BP_Enemy_C" }, 100, 100)
characters = { puppet, character("BP_Partisan_Zorin_C_3", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 0, 0) }
copies = {}
damaged = {}
statics.ApplyPointDamage = function(_, target, amount)
    damaged[#damaged + 1] = { target, amount }
    if hooks[enemyDamageHook] then hooks[enemyDamageHook]({ get = function() return target end }, { get = function() return amount end }) end
end
local opened = {}
statics.OpenLevel = function(_, _, level) opened[#opened + 1] = level end
start("Client", "mirror")
local base = "M ?\nC BP_Enemy_C /Game/Chars/BP_Enemy.BP_Enemy_C\nE Enemy_P 100 100 0 0 1 -1 BP_Enemy_C\nS 77 1\nA 0 0 -"
files["test/peer-world.txt"] = base
runWorld(45)
pairWorlds()
-- Player 2 shoots its puppet of the host's enemy: the hit goes to the host under the host's name.
hooks[enemyDamageHook]({ get = function() return puppet end }, { get = function() return 30 end })
runWorld(6)
assert(files["test/world.txt"]:find("D 1 Enemy_P 30.0", 1, true), files["test/world.txt"])
-- The host's hit on that enemy is applied here once and not sent back.
files["test/peer-world.txt"] = base .. "\nD 4 Enemy_P 12.0"
runWorld(12)
assert(#damaged == 1 and damaged[1][1] == puppet and damaged[1][2] == 12, "host damage not applied once")
assert(not files["test/world.txt"]:find("Enemy_P 12.0", 1, true), "remote damage was echoed back")
-- The host's alert starts here once; a restart of the host's mission restarts it here.
files["test/peer-world.txt"] = base:gsub("A 0 0 %-", "A 1 1 -")
runWorld(12)
assert(#alertCalls == 1, "host alert not started here once: " .. #alertCalls)
-- In the game IsAlertInProgress stays false after CallAlertStarted: a new alert counts all the same (1.7.x missed it).
myState.IsAlertInProgress = false
files["test/peer-world.txt"] = base:gsub("A 0 0 %-", "A 2 0 -")
runWorld(12)
assert(#alertCalls == 2, "a host alert without IsAlertInProgress not started here: " .. #alertCalls)
files["test/peer-world.txt"] = base:gsub("A 0 0 %-", "A 2 0 -")
runWorld(12)
assert(#alertCalls == 2, "the same host alert started twice")
fakeNow = fakeNow + 60 -- the mission here has been running for a minute
files["test/peer-world.txt"] = base:gsub("S 77 1", "S 77 2")
runWorld(12)
assert(#opened == 1, "host restart not followed")
-- Articy: after the quiet start a local change is sent; the host's values are applied, but not over our fresh change.
fakeNow = fakeNow + 20
runWorld(25)
talked.Value = true
runWorld(25)
assert(files["test/world.txt"]:find("G 1 Quest.TalkedToX 1", 1, true), files["test/world.txt"])
files["test/peer-world.txt"] = base .. "\nG 0 Quest.Count 5\nG 0 Quest.TalkedToX 0"
runWorld(12)
assert(counter.Value == 5 and setCalls[#setCalls] == "Quest.Count", "host Articy value not applied")
assert(talked.Value == true, "host state undid our fresh change")
assert(not files["test/world.txt"]:find("Quest.Count", 1, true), "applied Articy value was sent back")
-- Quests are read, not hooked: plain fields of the quest keepers are logged once and then on each change.
local function plainProperty(name, kind)
    return { GetFName = function() return fakeName(name) end,
        GetClass = function() return { GetFName = function() return fakeName(kind) end } end }
end
local nativeKeeperClass = { IsValid = function() return true end, GetFullName = function() return "Class /Script/Engine.Actor" end }
local keeperClass = { IsValid = function() return true end, GetFullName = function() return "BlueprintGeneratedClass /Game/Q.BP_QuestKeeper_C" end,
    GetSuperStruct = function() return nativeKeeperClass end,
    ForEachProperty = function(_, cb)
        for _, p in ipairs({ { "Stage", "IntProperty" }, { "bActive", "BoolProperty" }, { "Title", "TextProperty" }, { "Data", "StructProperty" } }) do
            cb(plainProperty(p[1], p[2]))
        end
    end }
local structRead = false
local keeperFields = { Stage = 1, bActive = false, Title = { ToString = function() return "Go to the camp" end } }
local keeper = setmetatable({ IsValid = function() return true end, GetFName = function() return fakeName("Keeper_Q") end,
    GetClass = function() return keeperClass end }, { __index = function(_, key)
        if key == "Data" then structRead = true end
        return keeperFields[key]
    end })
myState.QuestKeepers = { ForEach = function(_, cb) cb(1, { get = function() return keeper end }) end }
local questLogged = {}
print = function(text) questLogged[#questLogged + 1] = text end
runWorld(45)
keeperFields.Stage, keeperFields.bActive = 2, true
runWorld(45)
print = realPrint
local questText = table.concat(questLogged, "\n")
assert(questText:find("Quest keeper Keeper_Q: Stage=1, Title=Go to the camp, bActive=false", 1, true), questText)
assert(questText:find("Quest state: Keeper_Q: Stage 1 -> 2, bActive false -> true", 1, true), questText)
assert(questText:find("Quest keepers here: 1 (Keeper_Q)", 1, true), questText)
assert(not structRead, "a struct field of a quest keeper was read")
for path in pairs(hooks) do assert(not path:find("Quest", 1, true), "a quest function was hooked: " .. path) end
myState.QuestKeepers = nil
-- World objects are read, not hooked: a door's fields and functions are logged once, then each change and its removal.
local doorClass = { IsValid = function() return true end, GetFName = function() return fakeName("BP_Barrack_Door_A_C") end,
    GetFullName = function() return "BlueprintGeneratedClass /Game/D.BP_Barrack_Door_A_C" end,
    GetSuperStruct = function() return nativeKeeperClass end,
    ForEachProperty = function(_, cb) cb(plainProperty("IsOpen", "BoolProperty")); cb(plainProperty("Items", "ArrayProperty")) end,
    ForEachFunction = function(_, cb) cb({ GetFName = function() return fakeName("OpenDoor") end }) end }
local doorValid = true
local door = { IsValid = function() return doorValid end, GetFName = function() return fakeName("BP_Barrack_Door_A_C_1") end,
    GetClass = function() return doorClass end, IsOpen = false, Items = { GetArrayNum = function() return 2 end },
    K2_GetActorLocation = function() return { X = 10, Y = 20, Z = 30 } end,
    K2_GetComponentsByClass = function() return { ForEach = function() end } end }
local findAllWorld = FindAllOf
FindAllOf = function(name) if name == "Actor" then return { door } end return findAllWorld(name) end
local worldLogged = {}
print = function(text) worldLogged[#worldLogged + 1] = text end
world.GetAddress = function() return 11 end -- a fresh mission: its objects are scanned about 8 s in
runWorld(200)
door.IsOpen = true
runWorld(20)
doorValid = false
runWorld(20)
print = realPrint
FindAllOf = findAllWorld
world.GetAddress = function() return 7 end
local worldText = table.concat(worldLogged, "\n")
assert(worldText:find("World class BP_Barrack_Door_A_C (e.g. BP_Barrack_Door_A_C_1 at 10,20,30): fields IsOpen=false, Items#=2", 1, true), worldText)
assert(worldText:find("functions BP_Barrack_Door_A_C:OpenDoor", 1, true), worldText)
assert(worldText:find("World objects (mission start): 1 watched, 1 new: BP_Barrack_Door_A_Cx1", 1, true), worldText)
assert(worldText:find("World state: BP_Barrack_Door_A_C_1 at 10,20,30: IsOpen false -> true", 1, true), worldText)
assert(worldText:find("World object gone: BP_Barrack_Door_A_C_1 (BP_Barrack_Door_A_C)", 1, true), worldText)
-- The logos at start: a key press seeks the playing intro movie to its end; other movies are left alone.
local seeks = {}
local function moviePlayer(url)
    return { IsValid = function() return true end, IsPlaying = function() return true end,
        GetUrl = function() return { ToString = function() return url end } end,
        GetDuration = function() return { Ticks = 900 } end,
        Seek = function(_, at) seeks[#seeks + 1] = url .. "@" .. at.Ticks end }
end
local findAllMedia = FindAllOf
FindAllOf = function(name)
    if name == "MediaPlayer" then return { moviePlayer("./Movies/Tech_Daedalic_Intro_14thSeason_Publishing.mp4"), moviePlayer("./Movies/Intro/Part1_AirPlanes.mp4") } end
    return findAllMedia(name)
end
callbacks.SPACE()
FindAllOf = findAllMedia
assert(#seeks == 1 and seeks[1] == "./Movies/Tech_Daedalic_Intro_14thSeason_Publishing.mp4@900", table.concat(seeks, ";"))

-- Host side: its enemies' damage and alert go out, player 2's hits land on the real enemy.
reset()
copies = {}
damaged = {}
local realEnemy = character("Enemy_H2", 3, { "BP_Enemy_C" }, 0, 0)
characters = { realEnemy }
statics.ApplyPointDamage = function(_, target, amount)
    damaged[#damaged + 1] = { target, amount }
    if hooks[enemyDamageHook] then hooks[enemyDamageHook]({ get = function() return target end }, { get = function() return amount end }) end
end
myState.IsAlertInProgress = false
start("Host", "mirror")
files["test/peer-world.txt"] = "M ?\nS 88 1"
runWorld(25)
pairWorlds()
hooks[enemyDamageHook]({ get = function() return realEnemy end }, { get = function() return 20 end })
myState.IsAlertInProgress = true
hooks["/Game/BluePrints/GameModes/Partisans/GameStates/Partisans_GameState.Partisans_GameState_C:CallAlertStarted"]({ get = function() return myState end }, { get = function() return realEnemy end })
runWorld(6)
assert(files["test/world.txt"]:find("D 1 Enemy_H2 20.0", 1, true) and files["test/world.txt"]:find("A 1 1 -", 1, true), files["test/world.txt"])
files["test/peer-world.txt"] = "M ?\nS 88 1\nD 3 Enemy_H2 7.0"
runWorld(12)
assert(#damaged == 1 and damaged[1][1] == realEnemy and damaged[1][2] == 7, "player 2's hit not applied on the host")
assert(not files["test/world.txt"]:find("Enemy_H2 7.0", 1, true), "player 2's hit was echoed back")
-- The host reloads the mission while player 2's last hit is still listed: it does not land on the fresh enemy.
local freshEnemy = character("Enemy_H2", 3, { "BP_Enemy_C" }, 0, 0)
characters = { freshEnemy }
world.GetAddress = function() return 9 end
runWorld(12)
world.GetAddress = function() return 7 end
assert(#damaged == 1, "an old hit landed again after a reload")
assert(files["test/world.txt"]:find("S %d+ 2"), "the reload is not announced as a new world: " .. files["test/world.txt"])
-- Restarts must not leave clones (1.7.0: player 2's squad on the host grew 3 -> 6 -> 9 over a few restarts).
-- A copy that outlives a reset of the view is hidden and removed, and it is never sent as our own fighter.
reset()
FindAllOf = function(name) return name == "Character" and characters or {} end
local defaultSpawn = statics.BeginDeferredActorSpawnFromClass
statics.BeginDeferredActorSpawnFromClass = function(_, _, _, transform)
    local copy = character("BP_Partisan_Zorin_C_" .. (2147400000 - #copies), 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" },
        transform.Translation.X, transform.Translation.Y)
    copy.removals = 0
    copy.K2_DestroyActor = function() copy.removals = copy.removals + 1 end -- removing it does not work
    copies[#copies + 1] = copy
    characters[#characters + 1] = copy
    return copy
end
local ownZorin = character("BP_Partisan_Zorin_C_1", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 1, 2)
characters = { ownZorin }
copies = {}
start("Host", "mirror")
local squadLine = "M ?\nC BP_Partisan_Zorin_C /Game/Chars/BP_Partisan_Zorin.BP_Partisan_Zorin_C\nP %s 50 50 0 0 1 -1 BP_Partisan_Zorin_C"
files["test/peer-world.txt"] = squadLine:format("Cl_Zorin")
runWorld(20)
assert(#copies == 1 and not copies[1].hidden, "player 2's fighter not shown")
world.GetAddress = function() return 12 end -- the mission is loaded again, the old copy survives
files["test/peer-world.txt"] = squadLine:format("Cl_Zorin_2")
runWorld(40)
assert(#copies == 2 and not copies[2].hidden, "player 2's fighter not shown again after the restart")
assert(copies[1].hidden and copies[1].removals >= 2, "a leftover copy stays visible as a clone")
local sent = files["test/world.txt"]
assert(sent:find("P BP_Partisan_Zorin_C_1 ", 1, true), sent)
assert(not sent:find(copies[1]:GetFName():ToString(), 1, true) and not sent:find(copies[2]:GetFName():ToString(), 1, true),
    "a copy was sent back as our own fighter: " .. sent)
-- Whatever goes wrong on the other side, the number of its fighters shown here is capped.
local many = { "M ?", "C BP_Partisan_Zorin_C /Game/Chars/BP_Partisan_Zorin.BP_Partisan_Zorin_C" }
for i = 1, 14 do many[#many + 1] = string.format("P Cl_Many_%d %d 50 0 0 1 -1 BP_Partisan_Zorin_C", i, i * 100) end
local before = #copies
files["test/peer-world.txt"] = table.concat(many, "\n")
runWorld(60)
assert(#copies - before == 10, "copies of the other player's squad not capped: " .. (#copies - before))
statics.BeginDeferredActorSpawnFromClass = defaultSpawn
world.GetAddress = function() return 7 end
-- Both death screens were answered: player 2's game restarted on its own, then the host's restart arrives.
-- No second restart: the host's fresh world is matched again in place, and copies made in between go away.
reset()
local restarts = {}
statics.OpenLevel = function(_, _, level) restarts[#restarts + 1] = level end
characters = { character("BP_Partisan_Zorin_C_5", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 0, 0) }
copies = {}
start("Client", "mirror")
local hostSide = "M ?\nC BP_Partisan_Zorin_C /Game/Chars/BP_Partisan_Zorin.BP_Partisan_Zorin_C\nP Host_Zorin_%d 100 100 0 0 1 -1 BP_Partisan_Zorin_C\nS 91 %d"
files["test/peer-world.txt"] = hostSide:format(1, 1)
runWorld(30)
assert(#copies == 0, "copies made before the worlds were paired long enough (mission intro)")
pairWorlds()
assert(#copies == 1, "host squad not shown")
world.GetAddress = function() return 31 end -- player 2 pressed restart on its own death screen
runWorld(20)
fakeNow = fakeNow + 5
files["test/peer-world.txt"] = hostSide:format(2, 2) -- the host restarted too, a few seconds later
runWorld(30)
assert(#restarts == 0, "a mission restarted 5 s ago was restarted again")
pairWorlds()
local newest = copies[#copies]
assert(not newest.hidden and not newest.destroyed and newest.position.X == 100, "the host's fresh squad not shown after matching again")
for i = 1, #copies - 1 do assert(copies[i].destroyed or copies[i].hidden, "an old copy stayed after matching again") end
-- An old mission is restarted with the host as before.
fakeNow = fakeNow + 120
files["test/peer-world.txt"] = hostSide:format(3, 3)
runWorld(20)
assert(#restarts == 1, "the host's restart not followed in an old mission")
-- The other player's fighter died: its copy here is killed, and that killing blow is not sent back to it
-- (1.7.1 sent 100000 damage back, which would finish off a fighter that is only knocked down).
reset()
local partisanHook = "/Game/BluePrints/CoreClasses/Character/BP_Partisan.BP_Partisan_C:ReceivePointDamage"
local blows = 0
statics.ApplyPointDamage = function(_, target, amount)
    blows = blows + 1
    if hooks[partisanHook] then hooks[partisanHook]({ get = function() return target end }, { get = function() return amount end }) end
end
characters = { character("BP_Partisan_Zorin_C_8", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 0, 0) }
copies = {}
start("Host", "mirror")
local fellLine = "M ?\nC BP_Partisan_Zorin_C /Game/Chars/BP_Partisan_Zorin.BP_Partisan_Zorin_C\nP Cl_Fetisov 50 50 0 0 %d -1 BP_Partisan_Zorin_C"
files["test/peer-world.txt"] = fellLine:format(1)
runWorld(30)
assert(#copies == 1, "the other player's fighter not shown")
files["test/peer-world.txt"] = fellLine:format(0)
runWorld(30)
assert(blows >= 1, "the copy of a dead fighter was not killed")
assert(not files["test/world.txt"]:find("H %d+ Cl_Fetisov"), "the killing blow was sent back: " .. files["test/world.txt"])
-- 1.8.0: what the mod writes to the log is checked too.
local printed = {}
local realPrint = print
print = function(text) printed[#printed + 1] = tostring(text) end
local function logged(pattern)
    for _, line in ipairs(printed) do if line:find(pattern) then return line end end
end

-- Host: every order goes through received -> accepted -> passed to the game -> moving -> reached.
reset(); printed = {}
local walkerZorin = character("BP_Partisan_Zorin_C_5", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 0, 0)
walkerZorin.AddNewAction = function(_, queued, _, keys) walkerZorin.goal = keys.Location_6_561909B34832DD558DB389AC6602BA9A end
walkerZorin.ClearActionQueue = function() walkerZorin.goal = nil end
walkerZorin.GetFullName = function() return "BP_Partisan_Zorin_C M1:PersistentLevel.BP_Partisan_Zorin_C_5" end
characters = { walkerZorin }
copies = {}
startSquad("Host")
controller.SelectedPartisans = { walkerZorin }
callbacks.F5()
assert(submit(1, 1, "M:1:2000:0:0") == "deadbeef 1 submitted")
assert(logged("Order 1 received: M:1:2000:0:0") and logged("Order 1 accepted") and logged("Order 1: passed to the game: Zorin goes to 2000,0"))
walkerZorin.position = { X = 900, Y = 0, Z = 0 }
ticks[1]()
assert(logged("Order 1: Zorin is moving"), "moving not logged")
walkerZorin.position = { X = 1990, Y = 10, Z = 0 }
ticks[1]()
assert(logged("Order 1: Zorin reached the point in"), "arrival not logged")
-- An order that the game never runs is reported after 3 s.
assert(submit(2, 1, "M:1:-5000:0:0") == "deadbeef 2 submitted")
for _ = 1, 21 do ticks[1]() end
assert(logged("Order 2: Zorin did not start moving in 3 s"), "a stuck order not reported")
-- Shared squad: after F5 the host's world says so and names the handed-over fighters.
runWorld(6)
local hostSnapshot = files["test/world.txt"]
assert(hostSnapshot:find("\nY shared 1", 1, true) and hostSnapshot:find("\nO 1 BP_Partisan_Zorin_C_5", 1, true), hostSnapshot)
assert(logged("Shared squad: from now"), "shared squad not logged")
-- The host gives its own order to the handed-over fighter: the newest order wins, both are told.
callbacks.RMB()
assert(logged("Conflict: the host gave its own order to handed%-over Zorin"), "conflict not logged")
assert(logged("Order 2: replaced by the host's own order"), "replaced order still watched")
-- Player 2's own squad is not copied in a shared squad, and copies made before are removed.
files["test/peer-world.txt"] = "M ?\nC BP_Partisan_Sanek_C /Game/Chars/BP_Partisan_Sanek.BP_Partisan_Sanek_C\nP Cl_Sanek 50 50 0 0 1 -1 BP_Partisan_Sanek_C"
runWorld(30)
assert(#copies == 0, "player 2's squad copied in a shared squad")

-- Player 2, shared squad: own fighters follow the host's, orders go to the selected handed-over ones.
reset(); printed = {}
local ownZorin = character("BP_Partisan_Zorin_C_7", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 600, 100)
local ownSanek = character("BP_Partisan_Sanek_C_8", 3, { "BP_Partisan_Sanek_C", "BP_Partisan_C" }, 700, 100)
ownZorin.Controller.MoveToLocation = function(_, dest) ownZorin.walkTo = dest end
characters = { ownZorin, ownSanek }
copies = {}
startSquad("Client")
runWorld(6)
assert(files["test/world.txt"]:find("P BP_Partisan_Zorin_C_7", 1, true), "own squad not sent before the handover")
local sharedWorld = "M ?\nC BP_Partisan_Zorin_C /Game/Chars/BP_Partisan_Zorin.BP_Partisan_Zorin_C\nC BP_Partisan_Sanek_C /Game/Chars/BP_Partisan_Sanek.BP_Partisan_Sanek_C\n" ..
    "S 4000 1\nP H_Zorin_1 100 100 0 0 1 -1 BP_Partisan_Zorin_C\nP H_Sanek_2 200 100 0 0 1 -1 BP_Partisan_Sanek_C\nY shared 3\nO 1 H_Zorin_1"
files["test/peer-world.txt"] = sharedWorld
runWorld(30)
assert(#copies == 0, "copies made although own fighters can follow the host's")
assert(ownZorin.stopped and ownSanek.stopped, "own fighters not held")
assert(ownZorin.walkTo and ownZorin.walkTo.X == 100, "own Zorin does not follow the host's Zorin")
assert(not files["test/world.txt"]:find("\nP ", 1, true), "own squad still sent in a shared squad: " .. files["test/world.txt"])
assert(logged("own fighters now follow the host's fighters"), "shared squad not logged on player 2")
ticks[1]()
assert(hudText:find("общий отряд хоста", 1, true), hudText)
files["test/peer-state.txt"] = "Host state cafe 3 1:100:100:0"
controller.SelectedPartisans = { ownZorin }
callbacks.RMB()
assert(files["test/outgoing.txt"] == "cafe 3 M:1:5000:-301:12", tostring(files["test/outgoing.txt"]))
files["test/outgoing.txt"] = nil
controller.SelectedPartisans = { ownSanek } -- follows the host's Sanek, who was not handed over
callbacks.RMB()
assert(files["test/outgoing.txt"] == nil and logged("Order ignored: the selected fighters are the host's"), "an order for the host's fighter was sent")
controller.SelectedPartisans = { ownZorin, ownSanek }
callbacks.DEL()
assert(files["test/outgoing.txt"] == "cafe 3 X:1", tostring(files["test/outgoing.txt"]))
files["test/outgoing.txt"] = nil
-- The host's Zorin died: our Zorin, who follows it, dies too.
pairWorlds()
local killedHere = 0
statics.ApplyPointDamage = function(_, target) if target == ownZorin then killedHere = killedHere + 1 end end
files["test/peer-world.txt"] = sharedWorld:gsub("H_Zorin_1 100 100 0 0 1", "H_Zorin_1 100 100 0 0 0")
runWorld(10)
assert(killedHere >= 1, "the host's dead fighter did not die here")
-- Sync checks: at the same PC-clock seconds on both sides, fighters named the same way.
fakeNow = 6000
for _ = 1, 3 do ticks[#ticks]() end
local header = logged("^%[PartisansSecondFighter%] Sync check %d+ %(timer%) t=6000 Client map=")
assert(header and header:find("squad=shared", 1, true), tostring(header))
local fightersLine = logged("Sync fighters %d+: ")
assert(fightersLine and fightersLine:find("h%.Zorin %-?%d+ %-?%d+ %-?%d+ [01] %-?%d+") and fightersLine:find("h.Sanek ", 1, true)
    and not fightersLine:find("g.", 1, true), tostring(fightersLine))
-- Death screen: the host's button press is logged and sent; player 2's game presses the same button on its own
-- death screen, and the host's restart that follows is not repeated on top of that load.
local buttonEvent = "BndEvt__NewGame_K2Node_ComponentBoundEvent_1_OnButtonClickedEvent__DelegateSignature"
local function deathScreen(pressed)
    local class = { IsValid = function() return true end, GetFName = function() return fakeName("DeadScreen_C") end,
        GetFullName = function() return "WidgetBlueprintGeneratedClass /Game/UI/DeadScreen.DeadScreen_C" end,
        GetSuperStruct = function() return nil end, ForEachProperty = function() end,
        ForEachFunction = function(_, cb)
            for _, name in ipairs({ buttonEvent, "ExecuteUbergraph_DeadScreen", "Construct" }) do
                cb({ GetFName = function() return fakeName(name) end })
            end
        end }
    local screen = { IsValid = function() return true end, GetFName = function() return fakeName("DeadScreen_C_1") end,
        GetClass = function() return class end }
    screen[buttonEvent] = function() pressed[#pressed + 1] = buttonEvent end
    return screen
end
local instance = { IsValid = function() return true end, GetFName = function() return fakeName("GI") end,
    GetClass = function() return { IsValid = function() return true end, GetFName = function() return fakeName("Partisans_GameInstance_C") end,
        GetFullName = function() return "BlueprintGeneratedClass /Game/GI.Partisans_GameInstance_C" end,
        GetSuperStruct = function() return nil end, ForEachFunction = function() end,
        ForEachProperty = function(_, cb)
            for _, p in ipairs({ { "CurrentSaveName", "StrProperty" }, { "LoadSaveMap", "BoolProperty" } }) do
                cb({ GetFName = function() return fakeName(p[1]) end, GetClass = function() return { GetFName = function() return fakeName(p[2]) end } end })
            end
        end } end,
    CurrentSaveName = { ToString = function() return "TemporarySave" end }, LoadSaveMap = false }
local screenState = { IsValid = function() return true end, IsAlertInProgress = false, CurrentDeadScreen = nil }
local findBeforeScreen = FindFirstOf
FindFirstOf = function(name)
    if name == "Partisans_GameState_C" then return screenState end
    if name == "Partisans_GameInstance_C" then return instance end
    return findBeforeScreen(name)
end
reset(); printed = {}
characters = { character("BP_Partisan_Zorin_C_9", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 0, 0) }
copies = {}
local hostPressed = {}
screenState.CurrentDeadScreen = deathScreen(hostPressed)
start("Host", "mirror")
runWorld(25)
assert(logged("Death screen shown: DeadScreen_C"), "death screen not seen")
assert(logged("Death screen functions: .*BndEvt__NewGame"), "death screen functions not listed in full")
local buttonHook = hooks["/Game/UI/DeadScreen.DeadScreen_C:" .. buttonEvent]
assert(buttonHook and not hooks["/Game/UI/DeadScreen.DeadScreen_C:ExecuteUbergraph_DeadScreen"], "button events not hooked")
buttonHook({ get = function() return screenState.CurrentDeadScreen end })
assert(logged("Death screen button: " .. buttonEvent .. " %(sent to player 2 as press 1%)"), "button press not logged")
assert(logged("Save state %(button%): .*CurrentSaveName=TemporarySave"), "save names not logged")
assert(files["test/world.txt"]:find("\nB 1 " .. buttonEvent, 1, true), files["test/world.txt"])
screenState.CurrentDeadScreen = nil
runWorld(25)
assert(logged("Death screen closed: events " .. buttonEvent .. " x1"), "death screen events not summed up")
-- Player 2: a press made before its world was seen is not repeated; a new one presses the same button here.
reset(); printed = {}
characters = { character("BP_Partisan_Zorin_C_5", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 0, 0) }
copies = {}
local pressedHere = {}
restarts = {}
statics.OpenLevel = function(_, _, level) restarts[#restarts + 1] = level end
start("Client", "mirror")
local screenSide = hostSide .. "\nB %d " .. buttonEvent
files["test/peer-world.txt"] = screenSide:format(1, 1, 4)
runWorld(30)
screenState.CurrentDeadScreen = deathScreen(pressedHere)
fakeNow = fakeNow + 120
runWorld(20)
assert(#pressedHere == 0, "an old press of the host was repeated")
files["test/peer-world.txt"] = screenSide:format(1, 1, 5)
runWorld(12)
assert(#pressedHere == 1 and logged("The host pressed " .. buttonEvent .. " on its death screen: pressed it here too"), "the host's button not pressed here")
files["test/peer-world.txt"] = screenSide:format(2, 2, 5) -- the host's game loaded its save
runWorld(20)
assert(#restarts == 0 and logged("this game pressed the same death screen button"), "the host's restart repeated over the load")
assert(#pressedHere == 1, "the same press repeated")
-- No death screen here: the host's restart is followed as before.
screenState.CurrentDeadScreen = nil
fakeNow = fakeNow + 120
files["test/peer-world.txt"] = screenSide:format(2, 2, 6)
runWorld(12)
assert(logged("there is none here: the host's restart is followed as before"), "a missing death screen not logged")
files["test/peer-world.txt"] = screenSide:format(3, 3, 6)
runWorld(20)
assert(#restarts == 1, "the host's restart not followed without a death screen here")
FindFirstOf = findBeforeScreen
-- 1.8.1, mirror mode: no handover by key. F5 and F6 stay the game's (F5 is its quick save). 1.9.1: the squad is one,
-- the host's, by itself: once the two games are paired, every fighter of the host's that is in the mission is
-- handed to player 2 too, and one that joins later as well; a fighter waiting at the camp is not.
do
reset(); printed = {}
local keptZorin = character("BP_Partisan_Zorin_C_11", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 0, 0)
keptZorin.AddNewAction = function(_, _, _, keys) keptZorin.goal = keys.Location_6_561909B34832DD558DB389AC6602BA9A end
keptZorin.ClearActionQueue = function() keptZorin.goal = nil end
local campFetisov = character("BP_Partisan_Fetisov_C_15", 3, { "BP_Partisan_Fetisov_C", "BP_Partisan_C" }, 50, 0,
    { PartisanActivityState = 1 })
characters = { keptZorin, campFetisov }
copies = {}
controller.SelectedPartisans = { keptZorin }
start("Host", "mirror")
assert(callbacks.F5 == nil and callbacks.F6 == nil, "F5/F6 still hand fighters over in mirror mode")
assert(logged("Loaded 1%.9%.1 %(mirror%)%. One squad, the host's"), "mirror load line")
runWorld(12)
assert(not files["test/world.txt"]:find("\nY shared", 1, true), "the squad shared before the games are paired: " .. files["test/world.txt"])
ticks[1]()
assert(hudText:find("отряд станет общим после сверки", 1, true) and not hudText:find("передать их другу", 1, true), hudText)
callbacks.RMB()
assert(not logged("Conflict: the host gave its own order"), "the host's order to its own fighter reported before the squad is shared")
local olderGuest = "M ?\nC BP_Partisan_Sanek_C /Game/Chars/BP_Partisan_Sanek.BP_Partisan_Sanek_C\nS 4300 1\n" ..
    "P Cl_Sanek 50 50 0 0 1 -1 BP_Partisan_Sanek_C"
files["test/peer-world.txt"] = olderGuest
runWorld(12)
pairWorlds()
runWorld(20)
-- Player 2's mod is older than 1.9.1 (it does not say "Y follow"): it would keep its own squad, so nothing is shared.
assert(not files["test/world.txt"]:find("\nY shared", 1, true) and logged("does not say it follows the host's squad"), files["test/world.txt"])
files["test/peer-world.txt"] = olderGuest .. "\nY follow"
runWorld(20)
local commonWorld = files["test/world.txt"]
assert(commonWorld:find("\nY shared 1", 1, true) and commonWorld:find("\nO 1 BP_Partisan_Zorin_C_11", 1, true)
    and not commonWorld:find("\nO %d BP_Partisan_Fetisov") and not commonWorld:find("\nO 2 ", 1, true), commonWorld)
assert(logged("Common squad: player 2 orders the host's fighters too: 1 BP_Partisan_Zorin_C_11%s*$"), "the common squad not logged")
assert(#copies == 0 or copies[1].destroyed, "player 2's own squad still copied in the common squad")
ticks[1]()
assert(files["test/state.txt"]:match("^1 1:0:0:0$"), tostring(files["test/state.txt"]))
assert(hudText:find("общий отряд хоста", 1, true) and hudText:find("Друг тоже командует бойцами: 1", 1, true), hudText)
-- The host orders its fighter as before: nothing to report while player 2 has no order running for it.
callbacks.RMB()
assert(not logged("Conflict: the host gave its own order"), "the host's own order reported in the common squad")
assert(submit(1, 1, "M:1:2000:0:0") == "deadbeef 1 submitted" and keptZorin.goal and keptZorin.goal.X == 2000,
    "player 2's order to the host's fighter not run")
callbacks.RMB()
assert(logged("Order 1: replaced by the host's own order") and logged("Conflict: the host gave its own order to handed%-over Zorin"),
    "the host's order over player 2's not reported")
-- A fighter that joins the mission later is shared too.
local lateNikitin = character("BP_Partisan_Nikitin_C_16", 3, { "BP_Partisan_Nikitin_C", "BP_Partisan_C" }, 80, 0,
    { PartisanActivityState = 0 })
characters[#characters + 1] = lateNikitin
runWorld(20)
assert(files["test/world.txt"]:find("\nY shared 2", 1, true) and files["test/world.txt"]:find("\nO 2 BP_Partisan_Nikitin_C_16", 1, true), files["test/world.txt"])
assert(logged("Common squad: player 2 orders the host's fighters too: 2 BP_Partisan_Nikitin_C_16%s*$"), "the late fighter not logged")
-- Player 2: own fighters follow the host's (no copy of them, not sent as a squad of its own), and the right
-- click orders the host's fighter that our own one follows.
reset(); printed = {}
local guestZorin = character("BP_Partisan_Zorin_C_12", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 600, 100)
guestZorin.Controller.MoveToLocation = function(_, dest) guestZorin.walkTo = dest end
guestZorin.bIsCrouched = false
guestZorin.Crouch = function(self) self.bIsCrouched = true end
guestZorin.UnCrouch = function(self) self.bIsCrouched = false end
characters = { guestZorin }
copies = {}
start("Client", "mirror")
runWorld(6)
assert(files["test/world.txt"]:find("\nP BP_Partisan_Zorin_C_12 ", 1, true) and files["test/world.txt"]:find("\nY follow", 1, true),
    "own squad or the follow line not sent before the squad is shared: " .. files["test/world.txt"])
files["test/peer-world.txt"] = "M ?\nC BP_Partisan_Zorin_C /Game/Chars/BP_Partisan_Zorin.BP_Partisan_Zorin_C\nS 4100 1\n" ..
    "P H_Zorin_1 100 100 0 0 1 -1 BP_Partisan_Zorin_C\nT H_Zorin_1 1 0 0 0 0 0 - -\nY shared 3\nO 1 H_Zorin_1"
runWorld(30)
-- Not before the two worlds are paired: right after a restart the host's game may still send its old world.
assert(not logged("own fighters now follow") and not guestZorin.stopped, "the host's squad followed before the pairing")
pairWorlds()
assert(#copies == 0 and guestZorin.stopped, "own Zorin does not follow the host's")
assert(guestZorin.bIsCrouched == true, "own Zorin does not crouch with the host's Zorin it follows")
assert(guestZorin.walkTo and guestZorin.walkTo.X == 100, "own Zorin does not walk after the host's")
assert(not files["test/world.txt"]:find("\nP ", 1, true), "own squad still sent in the common squad: " .. files["test/world.txt"])
assert(logged("own fighters now follow the host's fighters") and logged("Own BP_Partisan_Zorin_C_12 now follows the host's H_Zorin_1"),
    "the common squad not logged on player 2")
ticks[1]()
assert(hudText:find("общий отряд хоста", 1, true) and hudText:find("Отряд общий: ждём бойцов хоста", 1, true), hudText)
files["test/peer-state.txt"] = "Host state cafe 3 1:100:100:0"
controller.SelectedPartisans = { guestZorin }
callbacks.RMB()
assert(files["test/outgoing.txt"] == "cafe 3 M:1:5000:-301:12", tostring(files["test/outgoing.txt"]))
files["test/outgoing.txt"] = nil
end

-- 1.8.1: a fighter's pose goes with its position, and the copy in the other game takes it. In 1.8.0 player 2's
-- Zorin hid behind a crate while its copy in the host's game stood upright on the other side and was spotted.
reset(); printed = {}
local hider = character("BP_Partisan_Zorin_C_13", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 0, 0,
    { bIsCrouched = false, TypeState = 0, HideoutPointState = 0, PartisanActivityState = 1, IsBattle = false, bHidden = false })
characters = { hider }
copies = {}
start("Client", "mirror")
runWorld(12)
assert(files["test/world.txt"]:find("\nT BP_Partisan_Zorin_C_13 0 0 0 1 0 0", 1, true), files["test/world.txt"])
hider.bIsCrouched, hider.HideoutPointState = true, 2
runWorld(12)
assert(files["test/world.txt"]:find("\nT BP_Partisan_Zorin_C_13 1 0 2 1 0 0", 1, true), files["test/world.txt"])
assert(logged("Own fighter BP_Partisan_Zorin_C_13 pose: crouched 0 %-> 1, HideoutPointState 0 %-> 2"), "own pose change not logged")
-- The host's side: the copy crouches, takes the cover state and hides like the real fighter.
reset(); printed = {}
local poseSpawn = statics.BeginDeferredActorSpawnFromClass
statics.BeginDeferredActorSpawnFromClass = function(_, _, _, transform)
    local copy = character("BP_Partisan_Zorin_C_" .. (2147300000 - #copies), 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" },
        transform.Translation.X, transform.Translation.Y,
        { bIsCrouched = false, TypeState = 0, HideoutPointState = 0, PartisanActivityState = 1, IsBattle = false, bHidden = false })
    copy.Crouch = function(self) self.bIsCrouched = true end
    copy.UnCrouch = function(self) self.bIsCrouched = false end
    copy.K2_DestroyActor = function() copy.destroyed = true end
    copies[#copies + 1] = copy
    characters[#characters + 1] = copy
    return copy
end
characters = { character("BP_Partisan_Zorin_C_14", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 5000, 5000) }
copies = {}
start("Host", "mirror")
local posed = "M ?\nC BP_Partisan_Zorin_C /Game/Chars/BP_Partisan_Zorin.BP_Partisan_Zorin_C\nS 4200 1\n" ..
    "P Cl_Zorin %d 0 0 0 1 -1 BP_Partisan_Zorin_C\nT Cl_Zorin %s"
files["test/peer-world.txt"] = posed:format(0, "0 0 0 0 0 0")
runWorld(12)
pairWorlds()
assert(#copies == 1, "the other player's fighter not shown")
local hiderCopy = copies[1]
files["test/peer-world.txt"] = posed:format(0, "1 0 2 0 0 0")
runWorld(12)
assert(hiderCopy.bIsCrouched == true and hiderCopy.HideoutPointState == 2, "the copy did not take the pose")
assert(logged("of the other player's Cl_Zorin takes its pose: crouched 0 %-> 1, HideoutPointState 0 %-> 2 %(here: crouch, HideoutPointState 2%)"), "copy pose not logged")
files["test/peer-world.txt"] = posed:format(0, "1 0 2 0 0 1")
runWorld(12)
assert(hiderCopy.hidden == true, "the copy not hidden with the real fighter")
files["test/peer-world.txt"] = posed:format(0, "0 0 0 0 0 0")
runWorld(12)
assert(hiderCopy.bIsCrouched == false and hiderCopy.HideoutPointState == 0 and hiderCopy.hidden == false, "the copy kept the old pose")
-- The copy's walk ends short of the real fighter (behind the crate): it slides the rest of the way.
hiderCopy.Controller.MoveToLocation = function() hiderCopy.walkCalls = (hiderCopy.walkCalls or 0) + 1 end
files["test/peer-world.txt"] = posed:format(300, "1 0 2 0 0 0")
runWorld(10)
assert((hiderCopy.walkCalls or 0) >= 1 and hiderCopy.position.X < 1, "the copy did not try to walk first")
runWorld(40)
assert(hiderCopy.position.X > 240, "the stuck copy stayed short: " .. hiderCopy.position.X)
assert(logged("stopped 300 units short of the other game's position %(300,0%): sliding it there"), "stuck copy not logged")
-- An enemy here that watches the copy: where the copy stands and how, next to the real fighter.
local watcher = character("BP_Enemy_Kar_1", 3, { "BP_Enemy_Kar_C", "BP_Enemy_C" }, 900, 0)
watcher.CurrentTarget = hiderCopy
characters[#characters + 1] = watcher
runWorld(70)
assert(logged("Target: copy BP_Partisan_Zorin_C_2147300000 stands %d+ units from the other player's fighter; pose here 1 0 2 1 0 0 %- %-, there 1 0 2 0 0 0 %(crouched TypeState HideoutPointState PartisanActivityState IsBattle hidden speed health%)"), "copy target detail not logged")
statics.BeginDeferredActorSpawnFromClass = poseSpawn
-- F9 is the game's quick load: the scan moved to F7 and F9 is left to the game.
assert(callbacks.F7 and not callbacks.F9, "the scan still on F9")
-- 1.8.2: right after a load the other game may still show its old world (1.8.1: player 2's game loaded first, took
-- the host's old world, killed a guard there and sent that kill back as damage, which killed the guard in the host's
-- fresh world and failed the mission again and again). Nothing dies, gets hit or is reported before the two worlds
-- are paired, and a death the other game reported is not sent back to it as damage.
reset(); printed = {}
local guard = character("Guard_1", 3, { "BP_Enemy_C" }, 500, 500)
local guard2 = character("Guard_2", 3, { "BP_Enemy_C" }, 900, 900)
characters = { character("BP_Partisan_Zorin_C_20", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 0, 0), guard, guard2 }
copies = {}
damaged = {}
statics.ApplyPointDamage = function(_, target, amount)
    damaged[#damaged + 1] = { target, amount }
    if hooks[enemyDamageHook] then hooks[enemyDamageHook]({ get = function() return target end }, { get = function() return amount end }) end
end
start("Client", "mirror")
local oldWorld = "M ?\nC BP_Enemy_C /Game/Chars/BP_Enemy.BP_Enemy_C\nS 5000 %d\nE Guard_1 500 500 0 0 %d -1 BP_Enemy_C\n" ..
    "E Guard_2 900 900 0 0 1 -1 BP_Enemy_C\nD 9 Guard_2 50.0"
files["test/peer-world.txt"] = oldWorld:format(1, 0)
runWorld(30)
assert(#damaged == 0, "a death or damage from the other world applied before the worlds were paired")
assert(logged("Damage from the other game dropped: the two worlds are not paired yet"), "dropped damage not logged")
-- Our own guard dies by the mission's script before the pairing: that is not reported to the host, ever.
hooks["/Game/BluePrints/CoreClasses/Character/BP_Enemy.BP_Enemy_C:Death"]({ get = function() return guard2 end })
runWorld(12)
assert(not files["test/world.txt"]:find("K Guard_2", 1, true), "a death before the pairing was reported")
pairWorlds()
assert(logged("Paired with the other game's world for %d+ s"), "pairing not logged")
assert(#damaged == 1 and damaged[1][1] == guard and damaged[1][2] >= 1000, "the host's dead guard not killed here after the pairing")
runWorld(6)
assert(not files["test/world.txt"]:find("\nD ", 1, true), "the kill was sent back as damage: " .. files["test/world.txt"])
assert(not files["test/world.txt"]:find("K Guard_2", 1, true), "a death before the pairing was reported after it")
assert(logged("Our Guard_2 died before the worlds were paired: not telling the host"), "unpaired death not logged")
-- A new world over there: pairing starts again, and its old damage numbers are not replayed.
files["test/peer-world.txt"] = oldWorld:format(2, 1)
runWorld(6)
assert(logged("The other game entered a new world %(5000/2%): pairing again"), "new world of the other game not logged")

-- Host: player 2's kill waits for the pairing, then is applied once and not sent back as damage.
reset(); printed = {}
local hostGuard = character("Guard_H", 3, { "BP_Enemy_C" }, 0, 0)
characters = { hostGuard }
damaged = {}
start("Host", "mirror")
files["test/peer-world.txt"] = "M ?\nS 7000 1\nK Guard_H"
runWorld(30)
assert(#damaged == 0, "player 2's kill applied before the worlds were paired")
assert(logged("Kills from player 2 wait: the two worlds are not paired yet"), "waiting kill not logged")
pairWorlds()
assert(#damaged == 1 and damaged[1][1] == hostGuard, "player 2's kill not applied after the pairing")
runWorld(6)
assert(not files["test/world.txt"]:find("\nD ", 1, true), "player 2's kill was sent back as damage: " .. files["test/world.txt"])

-- Player 2 pressed the host's death screen button and loaded first: until the host's game enters its new world,
-- the old one is not matched at all (no guard killed from it, even after the usual pairing time).
reset(); printed = {}
local waitGuard = character("Guard_1", 3, { "BP_Enemy_C" }, 500, 500)
characters = { character("BP_Partisan_Zorin_C_22", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 0, 0), waitGuard }
copies = {}
damaged = {}
local awaitPressed = {}
screenState.CurrentDeadScreen = nil
FindFirstOf = function(name)
    if name == "Partisans_GameState_C" then return screenState end
    if name == "Partisans_GameInstance_C" then return instance end
    return findBeforeScreen(name)
end
start("Client", "mirror")
local pressWorld = "M ?\nC BP_Enemy_C /Game/Chars/BP_Enemy.BP_Enemy_C\nS 6000 %d\nE Guard_1 500 500 0 0 %d -1 BP_Enemy_C\nB %d " .. buttonEvent
files["test/peer-world.txt"] = pressWorld:format(1, 1, 1)
runWorld(20)
pairWorlds()
screenState.CurrentDeadScreen = deathScreen(awaitPressed)
files["test/peer-world.txt"] = pressWorld:format(1, 0, 2) -- the guard died there, the host pressed its button
runWorld(6)
assert(#awaitPressed == 1, "the host's button not pressed here")
screenState.CurrentDeadScreen = nil
local killsBefore = #damaged
world.GetAddress = function() return 51 end -- this game loads its save first
waitGuard.IsValid = function() return true end
runWorld(20)
fakeNow = fakeNow + 15
runWorld(20)
assert(#damaged == killsBefore, "the host's old world killed the guard in this fresh one")
assert(logged("Waiting for the host's game to enter its new world"), "waiting for the host's new world not logged")
files["test/peer-world.txt"] = pressWorld:format(2, 1, 2) -- the host's fresh world: the guard is alive
runWorld(12)
assert(logged("The host's game entered its new world: matching it"), "the host's new world not taken")
pairWorlds()
assert(#damaged == killsBefore, "a guard alive in the host's fresh world was killed")
world.GetAddress = function() return 7 end
FindFirstOf = findBeforeScreen

-- Copies of the other player's fighters: not for a fighter that is not in the mission there, not during a cutscene
-- there, and not in the first 20 s of a pairing (the mission intro). A copy walks at the real fighter's speed.
reset(); printed = {}
local storySpawn = statics.BeginDeferredActorSpawnFromClass
statics.BeginDeferredActorSpawnFromClass = function(_, _, _, transform)
    local copy = character("BP_Partisan_Zorin_C_" .. (2147200000 - #copies), 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" },
        transform.Translation.X, transform.Translation.Y, { TypeState = 0, CharacterMovement = { MaxWalkSpeed = 600 } })
    copy.K2_DestroyActor = function() copy.destroyed = true end
    copies[#copies + 1] = copy
    characters[#characters + 1] = copy
    return copy
end
local runner = character("BP_Partisan_Zorin_C_23", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 5000, 5000,
    { TypeState = 2, PartisanActivityState = 0, CharacterMovement = { MaxWalkSpeed = 375 } })
local spotter = character("Enemy_W", 3, { "BP_Enemy_Kar_C", "BP_Enemy_C" }, 900, 0)
characters = { runner, spotter }
copies = {}
start("Host", "mirror")
local squadWorld = "M ?\nC BP_Partisan_Zorin_C /Game/Chars/BP_Partisan_Zorin.BP_Partisan_Zorin_C\nS 4300 1\n" ..
    "P Cl_Zorin 100 0 0 0 1 -1 BP_Partisan_Zorin_C\nT Cl_Zorin 0 2 0 %s 0 0 150\n" ..
    "P Cl_Fetisov -1000 16000 0 0 1 -1 BP_Partisan_Zorin_C\nT Cl_Fetisov 0 0 0 1 0 0 -"
files["test/peer-world.txt"] = squadWorld:format("0")
runWorld(12)
assert(#copies == 0, "copies made in the first seconds of the pairing")
assert(logged("No copy of the other player's Cl_Zorin for now: its world was seen here %d+ s ago"), "intro wait not logged")
assert(files["test/world.txt"]:find("\nT BP_Partisan_Zorin_C_23 %- 2 %- 0 %- %- 375"), files["test/world.txt"])
pairWorlds()
assert(#copies == 1, "copies: " .. #copies)
local runnerCopy = copies[1]
assert(logged("No copy of the other player's Cl_Fetisov for now: not in the mission there %(PartisanActivityState 1%)"), "inactive fighter not held")
assert(runnerCopy.CharacterMovement.MaxWalkSpeed == 165, "the copy does not walk at the real fighter's speed: " .. runnerCopy.CharacterMovement.MaxWalkSpeed)
-- The host's enemy grows suspicious of the copy: player 2 is told.
spotter.Controller.Blackboard = { IsValid = function() return true end,
    GetValueAsObject = function(_, key) if key == "SuspiciousTarget" then return runnerCopy end end }
runWorld(12)
assert(files["test/world.txt"]:find("\nW Cl_Zorin Enemy_W s", 1, true), files["test/world.txt"])
assert(logged("Enemy Enemy_W is suspicious of player 2's Cl_Zorin %(its copy here%): warning player 2"), "spotting not logged")
spotter.Controller.Blackboard = nil
-- A cutscene there: the copy goes away until it ends.
files["test/peer-world.txt"] = squadWorld:format("0") .. "\nV Seq_Intro"
runWorld(12)
assert(runnerCopy.destroyed, "the copy stayed during the other player's cutscene")
assert(logged("No copy of the other player's Cl_Zorin for now: a cutscene plays there"), "cutscene hold not logged")
files["test/peer-world.txt"] = squadWorld:format("0")
runWorld(12)
assert(#copies == 2 and not copies[2].destroyed, "the copy did not come back after the cutscene")
-- The fighter leaves the mission there: its copy goes away.
files["test/peer-world.txt"] = squadWorld:format("1")
runWorld(12)
assert(copies[2].destroyed, "the copy of a fighter that left the mission stayed")
statics.BeginDeferredActorSpawnFromClass = storySpawn

-- 1.8.3: where an enemy looks. The host sends its enemies' control rotation, player 2's copy of the enemy turns its
-- controller the same way (and forgets any focus); an "E" line without it (1.8.2) still works.
reset(); printed = {}
local lookGuard = character("Guard_L", 3, { "BP_Enemy_C" }, 0, 0)
lookGuard.Controller.GetControlRotation = function() return { Pitch = 0, Yaw = -120.4, Roll = 0 } end
characters = { lookGuard }
start("Host", "mirror")
runWorld(6)
assert(files["test/world.txt"]:find("\nE Guard_L 0 0 0 45 1 %-1 BP_Enemy_C %-120\n"), files["test/world.txt"])
reset(); printed = {}
local looks, focusCleared = {}, 0
local function lookController(list)
    return { IsValid = function() return true end, GetAddress = function() return 600 + #list end, StopMovement = function() end,
        SetActorTickEnabled = function() end, BrainComponent = { IsRunning = function() return false end, StopLogic = function() end },
        Blackboard = { IsValid = function() return true end, ClearValue = function() end },
        SetControlRotation = function(_, rotation) list[#list + 1] = rotation.Yaw end,
        K2_ClearFocus = function() focusCleared = focusCleared + 1 end }
end
local puppetL = character("Guard_L", 3, { "BP_Enemy_C" }, 500, 500)
local puppetM = character("Guard_M", 3, { "BP_Enemy_C" }, 900, 900)
local oldLooks = {}
puppetL.Controller, puppetM.Controller = lookController(looks), lookController(oldLooks)
characters = { character("BP_Partisan_Zorin_C_40", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 0, 0), puppetL, puppetM }
copies = {}
start("Client", "mirror")
files["test/peer-world.txt"] = "M ?\nC BP_Enemy_C /Game/Chars/BP_Enemy.BP_Enemy_C\nS 6100 1\n" ..
    "E Guard_L 500 500 0 90 1 -1 BP_Enemy_C -120\nE Guard_M 900 900 0 45 1 -1 BP_Enemy_C"
runWorld(20)
pairWorlds()
runWorld(30)
assert(looks[#looks] == -120, "the copy of the host's enemy does not look where the host's one looks: " .. tostring(looks[#looks]))
assert(#looks >= 2 and #looks <= 6, "the look is not kept or is set on every tick: " .. #looks)
assert(focusCleared >= 1, "the copy of the host's enemy kept its focus")
assert(#oldLooks == 0, "an enemy line without a look turned the copy")
assert(logged("Guard_L faces 45 here and 90 in the other game %(looks %-120 there%) for 2 s: something here turns it back"), "a body turned away not logged")

-- 1.9.1: the cone of vision is a component of its own (BP_Enemy_C.ViewCone), which the game turns by itself while
-- a guard looks around. The host sends where the cone points (yaw and pitch); player 2's copy stops turning its cone
-- by itself and turns it the same way, also when the copy has no controller left.
reset(); printed = {}
local function viewCone(yaw, pitch)
    local cone = { IsValid = function() return true end, IsViewConeRotBySensor = true, rotation = { Pitch = pitch, Yaw = yaw, Roll = 0 }, sets = 0 }
    cone.K2_GetComponentRotation = function(self) return self.rotation end
    cone.K2_SetWorldRotation = function(self, rotation) self.rotation = { Pitch = rotation.Pitch, Yaw = rotation.Yaw, Roll = 0 }; self.sets = self.sets + 1 end
    return cone
end
local coneGuard = character("Guard_C", 3, { "BP_Enemy_C" }, 0, 0)
coneGuard.Controller.GetControlRotation = function() return { Pitch = 0, Yaw = -120, Roll = 0 } end
coneGuard.ViewCone = viewCone(75.4, -10.2)
characters = { coneGuard }
start("Host", "mirror")
runWorld(6)
assert(files["test/world.txt"]:find("\nE Guard_C 0 0 0 45 1 %-1 BP_Enemy_C 75 %-10\n"), files["test/world.txt"])
assert(logged("Enemy Guard_C: its cone looks at 75 %(pitch %-10%), its controller at %-120, its body at 45 %(cone turned by sensor: true%)"), "cone and controller looking apart not logged")
-- In the host's real game (7 December) most guards' cones were switched off and read 0 (pitch 0) while the guards
-- looked elsewhere: the controller's look is sent for them, without a pitch.
coneGuard.ViewCone.IsViewConeActivated = false
runWorld(6)
assert(files["test/world.txt"]:find("\nE Guard_C 0 0 0 45 1 %-1 BP_Enemy_C %-120\n"), "a switched-off cone was sent: " .. files["test/world.txt"])
assert(logged("Enemy Guard_C: its cone reads 75 %(pitch %-10%) and is switched off; its controller's %-120 is sent instead"), "a switched-off cone not logged")
coneGuard.ViewCone.IsViewConeActivated = true
coneGuard.ViewCone.rotation = { Pitch = 0, Yaw = 0, Roll = 0 }
runWorld(6)
assert(files["test/world.txt"]:find("\nE Guard_C 0 0 0 45 1 %-1 BP_Enemy_C %-120\n"), "a cone never turned (0, 0) was sent: " .. files["test/world.txt"])
coneGuard.ViewCone.rotation = { Pitch = -10.2, Yaw = 75.4, Roll = 0 }
runWorld(6)
assert(files["test/world.txt"]:find("\nE Guard_C 0 0 0 45 1 %-1 BP_Enemy_C 75 %-10\n"), "a turned cone not sent again: " .. files["test/world.txt"])
reset(); printed = {}
local coneLooks = {}
local conePuppet = character("Guard_C", 3, { "BP_Enemy_C" }, 500, 500)
conePuppet.Controller = lookController(coneLooks)
conePuppet.ViewCone = viewCone(0, 0)
local bareCone = character("Guard_D", 3, { "BP_Enemy_C" }, 900, 900) -- its controller was removed (see holdPuppet)
bareCone.Controller = nil
bareCone.ViewCone = viewCone(0, 0)
characters = { character("BP_Partisan_Zorin_C_41", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 0, 0), conePuppet, bareCone }
copies = {}
start("Client", "mirror")
local coneWorld = "M ?\nC BP_Enemy_C /Game/Chars/BP_Enemy.BP_Enemy_C\nS 6200 1\n" ..
    "E Guard_C 500 500 0 45 1 -1 BP_Enemy_C %d -10\nE Guard_D 900 900 0 45 1 -1 BP_Enemy_C 30"
files["test/peer-world.txt"] = coneWorld:format(75)
runWorld(20)
pairWorlds()
runWorld(30)
assert(conePuppet.ViewCone.IsViewConeRotBySensor == false, "the copy's cone still turns by itself")
assert(conePuppet.ViewCone.rotation.Yaw == 75 and conePuppet.ViewCone.rotation.Pitch == -10, "the copy's cone does not point where the host's one points")
assert(coneLooks[#coneLooks] == 75, "the copy's controller does not look where the host's cone looks")
assert(bareCone.ViewCone.rotation.Yaw == 30 and bareCone.ViewCone.rotation.Pitch == 0, "a copy without a controller keeps its cone where it was")
local coneSets = conePuppet.ViewCone.sets
files["test/peer-world.txt"] = coneWorld:format(-60) -- the host's guard looks around
runWorld(12)
assert(conePuppet.ViewCone.rotation.Yaw == -60, "the copy's cone does not follow the host's guard looking around")
assert(conePuppet.ViewCone.sets <= coneSets + 2, "the cone is set on every tick: " .. (conePuppet.ViewCone.sets - coneSets))
conePuppet.ViewCone.rotation = { Pitch = 0, Yaw = 170, Roll = 0 } -- something here turns it away
runWorld(30)
assert(conePuppet.ViewCone.rotation.Yaw == -60, "a cone turned away here is not turned back")
assert(logged("Copy Guard_C: its cone turned to 170 here after it was set to %-60: something here turns it"), "a cone turned away here is not logged")

-- 1.8.3: the fog of war. A copy of the other player's fighter has no fog timer (the game starts it for its own
-- squad only): the fighter class's fog check runs on the copy every 0.2 s. A function that takes values, or one
-- that switches the fog off, is never called.
local function fogFunction(name, values)
    return { GetFName = function() return fakeName(name) end,
        ForEachProperty = function(_, cb) for _, value in ipairs(values or {}) do cb({ GetFName = function() return fakeName(value) end }) end end }
end
local fogChecks, fogToggled, fogStarts = 0, 0, 0
local function fogSpawn(functions, extra)
    return function(_, _, _, transform)
        local copy = character("BP_Partisan_Zorin_C_" .. (2147300000 - #copies), 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" },
            transform.Translation.X, transform.Translation.Y, { TypeState = 0, FogTimerHandle = { Handle = 0 },
                CurrFogActors = { GetArrayNum = function() return 3 end } })
        copy:GetClass():GetSuperStruct().ForEachFunction = function(_, cb) for _, fn in ipairs(functions) do cb(fn) end end
        copy.CheckFog = function() fogChecks = fogChecks + 1 end
        copy.ToggleFogCheck = function() fogToggled = fogToggled + 1 end
        copy.UpdateFogRadius = function() fogToggled = fogToggled + 1 end
        copy.StartFogTimer = function(self) fogStarts = fogStarts + 1; self.FogTimerHandle.Handle = 77 end
        for k, v in pairs(extra or {}) do copy[k] = v end
        copy.K2_DestroyActor = function() copy.destroyed = true end
        copies[#copies + 1] = copy
        characters[#characters + 1] = copy
        return copy
    end
end
local fogWorld = "M ?\nC BP_Partisan_Zorin_C /Game/Chars/BP_Partisan_Zorin.BP_Partisan_Zorin_C\nS 4400 1\n" ..
    "P Cl_Zorin 100 0 0 0 1 -1 BP_Partisan_Zorin_C\nT Cl_Zorin 0 2 0 0 0 0 150"
reset(); printed = {}
statics.BeginDeferredActorSpawnFromClass = fogSpawn({ fogFunction("ToggleFogCheck"), fogFunction("UpdateFogRadius", { "NewRadius" }),
    fogFunction("CheckFog", { "CallFunc_GetOverlappingActors_OverlappingActors", "Temp_int_Loop_Counter_Variable" }) })
characters = { character("BP_Partisan_Zorin_C_41", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 5000, 5000) }
copies = {}
start("Host", "mirror")
files["test/peer-world.txt"] = fogWorld
runWorld(12)
pairWorlds()
assert(#copies == 1, "copies: " .. #copies)
runWorld(120)
assert(fogChecks >= 25, "the copy's fog check did not run: " .. fogChecks)
assert(fogToggled == 0, "a fog function that takes values or switches the fog off was called")
assert(logged("Fog functions of BP_Partisan_Zorin_C: BP_Partisan_C:ToggleFogCheck%(%), BP_Partisan_C:UpdateFogRadius%(NewRadius%), BP_Partisan_C:CheckFog%(%) %(start: nil, check: CheckFog%)"), "fog functions not logged")
assert(logged("Copy BP_Partisan_Zorin_C_2147300000 %(Cl_Zorin%) has no fog timer: CheckFog runs here every 0%.2 s"), "fog check not logged")
assert(logged("Copy BP_Partisan_Zorin_C_2147300000: CheckFog ran 25 times, 3 actors in its fog radius"), "fog check result not logged")
-- A start function: called once, the game's own timer then runs.
reset(); printed = {}
fogChecks = 0
statics.BeginDeferredActorSpawnFromClass = fogSpawn({ fogFunction("CheckFog"), fogFunction("StartFogTimer") })
characters = { character("BP_Partisan_Zorin_C_42", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 5000, 5000) }
copies = {}
start("Host", "mirror")
files["test/peer-world.txt"] = fogWorld
runWorld(12)
pairWorlds()
runWorld(60)
assert(fogStarts == 1 and fogChecks == 0, "the fog start was not called once: " .. fogStarts .. " starts, " .. fogChecks .. " checks")
assert(logged("Copy BP_Partisan_Zorin_C_2147300000 %(Cl_Zorin%): started the fog of war with StartFogTimer"), "fog start not logged")
assert(logged("Copy BP_Partisan_Zorin_C_2147300000: StartFogTimer took, its fog timer runs %(3 actors in its fog radius%)"), "fog start result not logged")
-- A copy whose fog timer already runs is left alone.
reset(); printed = {}
fogStarts = 0
statics.BeginDeferredActorSpawnFromClass = fogSpawn({ fogFunction("StartFogTimer") }, { FogTimerHandle = { Handle = 5 } })
characters = { character("BP_Partisan_Zorin_C_43", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 5000, 5000) }
copies = {}
start("Host", "mirror")
files["test/peer-world.txt"] = fogWorld
runWorld(12)
pairWorlds()
runWorld(30)
assert(fogStarts == 0 and logged("clears the fog of war by itself"), "a copy with a running fog timer was started again")
statics.BeginDeferredActorSpawnFromClass = storySpawn

-- The story: quest stages, a lost mission, triggers, cutscenes and saves, replayed only after the pairing.
reset(); printed = {}
local finished, plays, stops, skipsHere = {}, 0, 0, 0
local questState = { IsValid = function() return true end, IsAlertInProgress = false, CurrentDeadScreen = nil }
local function keeper(name, id)
    local class = { IsValid = function() return true end, GetFName = function() return fakeName("BP_QuestKeeper_Move_C") end }
    local k = { IsValid = function() return true end, GetFName = function() return fakeName(name) end, GetClass = function() return class end,
        IsActive = true, IsCompleted = false, Quest = { QuestID = id } }
    k.ForceFinishQuest = function(self) self.IsCompleted = true; finished[#finished + 1] = name end
    k.CreateDeadScreen = function() questState.CurrentDeadScreen = deathScreen({}) end
    return k
end
local keeperA, keeperB = keeper("Keeper_A", 3), keeper("BP_QuestKeeper_Move_C_2147400000", 7)
questState.QuestKeepers = { ForEach = function(_, cb)
    for i, k in ipairs({ keeperA, keeperB }) do cb(i, { get = function() return k end }) end
end }
local saveNames = { auto = "Autosave1", quick = "" }
local saveInstance = { IsValid = function() return true end, GetFName = function() return fakeName("GI") end,
    GetClass = function() return { IsValid = function() return true end, GetFName = function() return fakeName("Partisans_GameInstance_C") end,
        GetFullName = function() return "BlueprintGeneratedClass /Game/GI.Partisans_GameInstance_C" end,
        GetSuperStruct = function() return nil end, ForEachFunction = function() end, ForEachProperty = function() end } end,
    CurrentAutoSaveName = { ToString = function() return saveNames.auto end },
    CurrentQuickSaveName = { ToString = function() return saveNames.quick end } }
local storyZorin = character("BP_Partisan_Zorin_C_30", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 0, 0)
local saveBox = { IsValid = function() return true end, GetFName = function() return fakeName("BP_SaveTriggerBox3") end, WasSave = false }
saveBox.ReceiveActorBeginOverlap = function(self, who) self.with = who; self.WasSave = true end
local position = 0
local seqPlayer = { IsValid = function() return true end, playing = false }
seqPlayer.IsPlaying = function(self) return self.playing end
seqPlayer.Play = function(self) self.playing = true; plays = plays + 1 end
seqPlayer.GoToEndAndStop = function(self) self.playing = false; stops = stops + 1 end
seqPlayer.GetPlaybackPosition = function() return position end
seqPlayer.GetLength = function() return 30 end
local seqActor = { IsValid = function() return true end, GetFName = function() return fakeName("Seq_Intro") end, SequencePlayer = seqPlayer }
FindFirstOf = function(name)
    if name == "Partisans_GameState_C" then return questState end
    if name == "Partisans_GameInstance_C" then return saveInstance end
    return findBeforeScreen(name)
end
local findAllStory = FindAllOf
FindAllOf = function(name)
    if name == "BP_SaveTriggerBox_C" then return { saveBox } end
    if name == "LevelSequenceActor" then return { seqActor } end
    return findAllStory(name)
end
characters = { storyZorin }
copies = {}
start("Client", "mirror")
local storyWorld = "M ?\nS 9000 1\nQ Keeper_A 1 %d\nQ BP_QuestKeeper_Move_C#7 1 %d\nF %d\nZ %d %s"
local function storyLines(a, b, f, extra) return storyWorld:format(a, b, f, 0, "-") .. (extra or "") end
files["test/peer-world.txt"] = storyLines(0, 0, 0)
runWorld(20)
assert(files["test/world.txt"]:find("\nQ Keeper_A 1 0", 1, true) and files["test/world.txt"]:find("\nQ BP_QuestKeeper_Move_C#7 1 0", 1, true), files["test/world.txt"])
-- A stage finished there before the pairing is the other game's own: logged, not replayed (a door it opened
-- three times before the pairing too, see the doors below).
files["test/peer-world.txt"] = storyLines(1, 0, 0, "\nJ BP_Barrack_Door_A_C_0 3")
runWorld(6)
pairWorlds()
assert(#finished == 0, "a stage finished before the pairing was replayed")
assert(logged("Story paired: 2 quest stages here, 2 there; not the same: Keeper_A %(done there%)"), "pairing differences not logged")
-- A stage finished there after the pairing is finished here (a stage spawned while playing is matched by its quest id).
files["test/peer-world.txt"] = storyLines(1, 1, 0)
runWorld(6)
assert(#finished == 1 and finished[1] == "BP_QuestKeeper_Move_C_2147400000", "the other game's finished stage not finished here")
assert(logged("Quest stage BP_QuestKeeper_Move_C#7 was finished in the other game: finished here too"), "finished stage not logged")
runWorld(6)
assert(#finished == 1, "a finished stage finished twice")
-- The mission is lost there: after a moment the death screen comes up here too.
files["test/peer-world.txt"] = storyLines(1, 1, 1)
runWorld(6)
assert(questState.CurrentDeadScreen == nil, "the death screen came up at once (it gets a moment to come by itself)")
fakeNow = fakeNow + 2
runWorld(6)
assert(questState.CurrentDeadScreen ~= nil and logged("The other game lost the mission %(death screen there%): death screen here too, through the quest keeper's CreateDeadScreen"), "the other game's lost mission not shown here")
runWorld(20)
assert(files["test/world.txt"]:find("\nF 1", 1, true), "our own death screen not counted: " .. files["test/world.txt"])
questState.CurrentDeadScreen = nil
-- A save point set off there is set off here with our own fighter, and checked.
files["test/peer-world.txt"] = storyLines(1, 1, 1, "\nR BP_SaveTriggerBox3")
runWorld(20)
assert(saveBox.with == storyZorin, "the other game's save point not set off here")
fakeNow = fakeNow + 3
runWorld(20)
assert(logged("Trigger BP_SaveTriggerBox3 %(BP_SaveTriggerBox_C%) set off like in the other game: it took"), "trigger result not logged")
assert(files["test/world.txt"]:find("\nR BP_SaveTriggerBox3", 1, true), files["test/world.txt"])
-- A cutscene starts there: it starts here; skipped there: skipped here.
files["test/peer-world.txt"] = storyLines(1, 1, 1, "\nV Seq_Intro")
runWorld(20)
assert(plays == 1 and logged("Cutscene Seq_Intro started in the other game: started here too"), "the other game's cutscene not started here")
assert(logged("Cutscene Seq_Intro started here %(30%.0 s long%)"), "cutscene start not logged")
files["test/peer-world.txt"] = storyLines(1, 1, 1, "\nX Seq_Intro")
runWorld(6)
assert(stops == 1 and logged("Cutscene Seq_Intro was skipped in the other game: skipped here too"), "the other game's skip not repeated here")
runWorld(20)
assert(files["test/world.txt"]:find("\nX Seq_Intro", 1, true) and logged("Cutscene Seq_Intro ended here after %d+ s %(skipped at 0%.0 of 30%.0 s%)"), "our own skip not sent")
-- Saves: ours are counted and sent, the other game's are logged.
saveNames.auto = "Autosave2"
runWorld(20)
assert(logged("Saved here %(auto save 1%): Autosave1 %- %-> Autosave2 %-"), "our save not logged")
assert(files["test/world.txt"]:find("\nZ 1 auto", 1, true), files["test/world.txt"])
files["test/peer-world.txt"] = storyWorld:format(1, 1, 1, 1, "quick")
runWorld(6)
assert(logged("The other game saved %(quick save 1%): a quick save is not repeated here"), "the other game's save not logged")
-- The host's enemy notices our fighter (its copy there): a warning here.
files["test/peer-world.txt"] = storyLines(1, 1, 1, "\nW BP_Partisan_Zorin_C_30 Guard_9 s")
runWorld(6)
ticks[1]()
assert(hudText:find("Тебя замечают у хоста: Zorin", 1, true), hudText)
assert(logged("The host's Guard_9 is suspicious of our BP_Partisan_Zorin_C_30: warned"), "warning not logged")

-- 1.9.0: doors. A door opened here is counted and sent; one opened there opens here (Open(), then ForceOpenDoor() if
-- it stays shut), and an opening replayed here is not counted, or the two games would open it back and forth.
local gate = { IsValid = function() return true end, GetFName = function() return fakeName("BP_Barrack_Door_A_C_0") end,
    DoorState = 1, opens = 0, forced = 0 }
gate.Open = function(self) self.opens = self.opens + 1 end -- stays shut here: ForceOpenDoor() must follow
gate.ForceOpenDoor = function(self) self.forced = self.forced + 1; self.DoorState = 0 end
local spawnedGate = { IsValid = function() return true end, GetFName = function() return fakeName("BP_Door_C_2147300001") end, DoorState = 1 }
local findAllDoors = FindAllOf
FindAllOf = function(name)
    if name == "Core_Gate_C" then return { gate, spawnedGate } end
    return findAllDoors(name)
end
runWorld(20)
assert(logged("Doors watched: 1 new %(BP_Barrack_Door_A_C_0%)"), "the doors were not found")
gate.DoorState = 0
runWorld(10)
assert(logged("Door BP_Barrack_Door_A_C_0 opened here %(1%)"), "our own door opening not logged")
runWorld(6)
assert(files["test/world.txt"]:find("\nJ BP_Barrack_Door_A_C_0 1", 1, true), files["test/world.txt"])
assert(not files["test/world.txt"]:find("BP_Door_C_2147300001", 1, true), "a door spawned while playing was sent")
gate.DoorState = 1 -- shut by itself after its CloseTime
runWorld(10)
files["test/peer-world.txt"] = storyLines(1, 1, 1, "\nJ BP_Barrack_Door_A_C_0 3") -- its openings before the pairing
runWorld(12)
assert(gate.opens == 0 and gate.forced == 0, "a door the other game opened before the pairing was opened here")
files["test/peer-world.txt"] = storyLines(1, 1, 1, "\nJ BP_Barrack_Door_A_C_0 4")
runWorld(6)
assert(gate.opens == 1 and logged("Door BP_Barrack_Door_A_C_0 was opened in the other game: opened here too"), "the other game's door not opened here")
fakeNow = fakeNow + 2
runWorld(10)
assert(gate.forced == 1 and gate.DoorState == 0 and logged("Door BP_Barrack_Door_A_C_0 stayed shut after Open%(%): ForceOpenDoor%(%)"), "a door that stayed shut was not forced open")
runWorld(20)
assert(files["test/world.txt"]:find("\nJ BP_Barrack_Door_A_C_0 1", 1, true), "a door opened from the other game was counted: " .. files["test/world.txt"])
assert(gate.opens == 1 and gate.forced == 1, "the other game's door was opened again")
gate.DoorState = 1 -- shut again: the same opening there does not open it once more
runWorld(12)
assert(gate.opens == 1 and gate.forced == 1, "one opening there opened the door here twice")

-- 1.9.0: the tactical pause. Set or lifted here by the player: counted and sent; set by the game itself (IsForce, a
-- dialogue): not shared; set or lifted there: the same here through SetPause, and not counted back.
local pauseHook = "/Game/BluePrints/CoreClasses/NewController/BP_PartisanController.BP_PartisanController_C:SetPause"
assert(hooks[pauseHook], "SetPause not hooked")
local function pauseCall(set, force)
    hooks[pauseHook]({ get = function() return controller end }, { get = function() return set end }, { get = function() return force end })
end
local pauseCalls = {}
controller.SetPause = function(self, set, force)
    pauseCalls[#pauseCalls + 1] = { set, force }
    pauseCall(set, force)
    self.IsPause = set
end
controller.IsPause = true; pauseCall(true, false)
runWorld(6)
assert(logged("Pause here: SetPause%(IsSet=true, IsForce=false%)") and logged("Pause here set by the player %(1%)"), "our own pause not counted")
assert(files["test/world.txt"]:find("\nU 1 1", 1, true), files["test/world.txt"])
controller.IsPause = false; pauseCall(false, false)
runWorld(6)
assert(files["test/world.txt"]:find("\nU 2 0", 1, true), files["test/world.txt"])
controller.IsForcePaused, controller.IsPause = true, true; pauseCall(true, true)
runWorld(6)
controller.IsForcePaused, controller.IsPause = false, false; pauseCall(false, true)
runWorld(6)
assert(logged("Pause here set by the game itself %(not shared%)") and files["test/world.txt"]:find("\nU 2 0", 1, true), "the game's own pause was shared: " .. files["test/world.txt"])
files["test/peer-world.txt"] = storyLines(1, 1, 1, "\nJ BP_Barrack_Door_A_C_0 4\nU 1 1")
runWorld(6)
ticks[1]()
assert(#pauseCalls == 1 and pauseCalls[1][1] == true and pauseCalls[1][2] == false, "the other game's pause not set here")
assert(logged("The other game set the tactical pause: paused here too") and logged("SetPause%(IsSet=true, IsForce=false%) %(from the other game%)"), "the other game's pause not logged")
assert(hudText:find("Напарник поставил паузу", 1, true), hudText)
runWorld(16)
assert(files["test/world.txt"]:find("\nU 2 1", 1, true), "the other game's pause was counted here: " .. files["test/world.txt"])
files["test/peer-world.txt"] = storyLines(1, 1, 1, "\nU 2 0")
runWorld(16) -- read, then IsPause seen, then written
assert(#pauseCalls == 2 and pauseCalls[2][1] == false and controller.IsPause == false and files["test/world.txt"]:find("\nU 2 0", 1, true), "the other game's unpause not made here")
files["test/peer-world.txt"] = storyLines(1, 1, 1, "\nU 3 0") -- a change there that leaves both games unpaused
runWorld(10)
assert(#pauseCalls == 2, "SetPause called for a pause state this game already has")
controller.SetPause, controller.IsPause, controller.IsForcePaused = nil, nil, nil
FindAllOf = findAllDoors
FindFirstOf, FindAllOf = findBeforeScreen, findAllStory

-- 1.9.0: health. Our fighter's health goes with its pose (read through its Attributes component, the game's
-- Comp_Health_C); the copy of the other player's fighter takes it through SetCurrentHealth (or, if that does not
-- take, through the attribute set's CurrentHealth). No health (0) is not taken: a death goes its own way.
reset(); printed = {}
local function healthComponent(value)
    local component = { IsValid = function() return true end, Attributes = { CurrentHealth = value, HP = 300 }, CharacterStatus = 0 }
    component.GetCurrentHealth = function(self) return self.Attributes.CurrentHealth end
    component.SetCurrentHealth = function(self, v) self.Attributes.CurrentHealth = v end
    return component
end
local healthy = character("BP_Partisan_Zorin_C_40", 3, { "BP_Partisan_Zorin_C", "BP_Partisan_C" }, 0, 0, { Attributes = healthComponent(212.4) })
local spawnBeforeHealth = statics.BeginDeferredActorSpawnFromClass
statics.BeginDeferredActorSpawnFromClass = function(_, _, _, transform)
    local copy = character("BP_Partisan_Sanek_C_" .. (2147300000 - #copies), 3, { "BP_Partisan_Sanek_C", "BP_Partisan_C" },
        transform.Translation.X, transform.Translation.Y, { Attributes = healthComponent(300) })
    copy.K2_DestroyActor = function() copy.destroyed = true end
    copies[#copies + 1] = copy
    characters[#characters + 1] = copy
    return copy
end
characters = { healthy }
copies = {}
start("Host", "mirror")
local wounded = "M ?\nC BP_Partisan_Sanek_C /Game/Chars/BP_Partisan_Sanek.BP_Partisan_Sanek_C\nS 4300 1\n" ..
    "P Cl_Sanek 500 0 0 0 1 -1 BP_Partisan_Sanek_C\nT Cl_Sanek 0 0 0 0 0 0 - %s"
files["test/peer-world.txt"] = wounded:format("300")
runWorld(12)
assert(files["test/world.txt"]:find("\nT BP_Partisan_Zorin_C_40 - - - - - - - 212", 1, true), files["test/world.txt"])
assert(logged("Health of BP_Partisan_Zorin_C: Attributes:GetCurrentHealth%(%) = 212%.4 %(maximum 300, CharacterStatus 0%)"), "health source not logged")
pairWorlds()
assert(#copies == 1, "the other player's fighter not shown")
local woundedCopy = copies[1]
files["test/peer-world.txt"] = wounded:format("120")
runWorld(12)
assert(woundedCopy.Attributes.Attributes.CurrentHealth == 120, "the copy did not take the health: " .. woundedCopy.Attributes.Attributes.CurrentHealth)
assert(logged("Copy BP_Partisan_Sanek_C_2147300000 takes the health of the other player's fighter: 300 %-> 120"), "copy health not logged")
assert(not logged("takes its pose: speed"), "a health change was logged as a pose change")
-- 1.9.1: the copy is hit here. Until the real fighter there has taken the same hit, the other game still sends the
-- old health: the copy keeps what it has left for 3 s (1.9.0 logs: "25 -> 70" right after the hit), then follows again.
woundedCopy.Attributes.Attributes.CurrentHealth = 90
hooks[partisanHook]({ get = function() return woundedCopy end }, { get = function() return 30 end })
runWorld(12)
assert(woundedCopy.Attributes.Attributes.CurrentHealth == 90, "the copy healed back right after a hit: " .. woundedCopy.Attributes.Attributes.CurrentHealth)
assert(files["test/world.txt"]:find("\nH %d+ Cl_Sanek 30%.0"), "the hit on the copy not sent: " .. files["test/world.txt"])
fakeNow = fakeNow + 4
runWorld(12)
assert(woundedCopy.Attributes.Attributes.CurrentHealth == 120, "the copy kept its health after the hold: " .. woundedCopy.Attributes.Attributes.CurrentHealth)
files["test/peer-world.txt"] = wounded:format("0")
runWorld(12)
assert(woundedCopy.Attributes.Attributes.CurrentHealth == 120, "a dead fighter's 0 was taken by its copy")
woundedCopy.Attributes.SetCurrentHealth = function() end -- the game kept it: the attribute set is written
files["test/peer-world.txt"] = wounded:format("90")
runWorld(12)
assert(woundedCopy.Attributes.Attributes.CurrentHealth == 90, "the copy's attribute set was not written")
files["test/peer-world.txt"] = wounded:format("-") -- an older version, or no health known there
runWorld(12)
assert(woundedCopy.Attributes.Attributes.CurrentHealth == 90, "a missing health changed the copy")
statics.BeginDeferredActorSpawnFromClass = spawnBeforeHealth
print = realPrint

os.time, FindFirstOf, FindAllOf = realTime, findFirst, findAllBefore
print("PASS Lua game API boundary: hand over several fighters (join mode), point and step orders, groups, stale and released assignments, client keys, own squads in mirror mode, copy poses and stuck copies, world pairing after loads, copy holds, story replay, enemy look, fog of war for copies, doors, shared pause, fighters' health, enemy cones, common squad, health hold after a hit")
