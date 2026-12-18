local mod = get_mod("BloodStains")

local native = mod:io_dofile("BloodStains/scripts/mods/BloodStains/native")

if native.error then
    mod:error("bin/bloodstains.dll: %s", native.error)
    return
end

local memory = mod:io_dofile("BloodStains/scripts/mods/BloodStains/memory")
local ghost = mod:io_dofile("BloodStains/scripts/mods/BloodStains/ghost")
local store = mod:io_dofile("BloodStains/scripts/mods/BloodStains/store")

memory.init(native, store)
ghost.init(native, memory.KILLER_TIME)
store.init(native)

local TRIGGER_RADIUS = 3
local TRIGGER_HEIGHT = 1.5
local REARM_RADIUS = 6
-- Only the nearest few stains get a ghost
local PREPARE_RADIUS = 25
local RELEASE_RADIUS = 35
local MAX_PREPARED = 4
local PREPARE_INTERVAL = 0.25
local TRIGGER2 = TRIGGER_RADIUS * TRIGGER_RADIUS
local REARM2 = REARM_RADIUS * REARM_RADIUS
local PREPARE2 = PREPARE_RADIUS * PREPARE_RADIUS
local RELEASE2 = RELEASE_RADIUS * RELEASE_RADIUS

local enabled = false
local world
local level_template, level_name
local clock = 0
local wake, last_wake = 0, 0
local next_prepare = 0
local stains = {}
local chosen, chosen_count = {}, 0

-- The mission manager comes a few init steps before the extension systems the ghosts need
local function mission()
    local missions = Managers.state.mission
    local template = missions and missions:mission()
    local manager = Managers.world

    if not template or template.is_hub or not template.level or not Managers.state.extension or not manager:has_world("level_world") then
        return nil
    end

    if template ~= level_template then
        level_template, level_name = template, template.level:match("[^/]+$"):gsub("[^%w_]", "_")
    end

    return manager:world("level_world"), level_name
end

-- Stains

local function hide_stain(stain)
    if stain.ghost then
        ghost.stop(stain)
    end
end

local function remove_stain(index)
    local stain = table.remove(stains, index)

    hide_stain(stain)
    store.remove_clip(stain)
end

local function within(spot, x, y, z)
    local dx, dy = x - spot[1], y - spot[2]

    return dx * dx + dy * dy < TRIGGER2 and math.abs(z - spot[3]) < TRIGGER_HEIGHT
end

local function add_stain(stain)
    local x, y, z = stain.position[1], stain.position[2], stain.position[3]

    if not mod:get("stack_ghosts") then
        for i = #stains, 1, -1 do
            if within(stains[i].position, x, y, z) then
                remove_stain(i)
            end
        end
    end

    while #stains >= mod:get("max_stains") do
        remove_stain(1)
    end

    stains[#stains + 1] = stain
    store.save_clip(stain)
    store.write(stains)
end

local function before(a, b)
    if a.rank ~= b.rank then
        return a.rank < b.rank
    end

    return a.distance2 < b.distance2
end

-- A stain pushed out of the list loses its ghost
local function choose(stain)
    local n = chosen_count

    if n == MAX_PREPARED then
        local last = chosen[n]

        if not before(stain, last) then
            if stain.ghost then
                ghost.stop(stain)
            end

            return
        end

        if last.ghost then
            ghost.stop(last)
        end
    else
        n = n + 1
        chosen_count = n
    end

    while n > 1 and before(stain, chosen[n - 1]) do
        chosen[n] = chosen[n - 1]
        n = n - 1
    end

    chosen[n] = stain
end

-- One new ghost at a time, so they never spawn in the same frame
local function prepare(x, y, z)
    local old_count = chosen_count

    chosen_count = 0

    for i = 1, #stains do
        local stain = stains[i]
        local spot = stain.position
        local dx, dy, dz = x - spot[1], y - spot[2], z - spot[3]
        local distance2 = dx * dx + dy * dy + dz * dz
        local playing = stain.ghost and ghost.playing(stain)

        if distance2 > REARM2 then
            stain.armed = true
        end

        stain.distance2 = distance2
        -- Stains that already played go last so the others get a ghost first
        stain.rank = playing and 0 or stain.armed and 1 or 2

        if playing or not stain.skip and distance2 < (stain.ghost and RELEASE2 or PREPARE2) then
            choose(stain)
        elseif stain.ghost then
            ghost.stop(stain)
        end
    end

    for i = chosen_count + 1, old_count do
        chosen[i] = nil
    end

    for i = 1, chosen_count do
        local stain = chosen[i]

        if not stain.ghost then
            local loaded = store.load_clip(stain)

            if loaded then
                ghost.prepare(stain, loaded)
                return
            end

            stain.skip = "cant load"
        end
    end
end

local function approach(x, y, z)
    if clock >= next_prepare then
        next_prepare = clock + PREPARE_INTERVAL
        prepare(x, y, z)
    end

    for i = 1, chosen_count do
        local stain = chosen[i]

        if stain.ghost and stain.armed and ghost.ready(stain) and not ghost.playing(stain) and within(stain.position, x, y, z) then
            stain.armed = false
            ghost.play(stain, clock)
        end
    end
end

-- Worlds

local function leave()
    local manager = Managers.world
    local world_exists = world ~= nil and manager:has_world("level_world") and manager:world("level_world") == world

    -- Units of a world thats already gone cant be destroyed again
    if world_exists then
        for i = 1, #stains do
            hide_stain(stains[i])
        end
    end

    ghost.leave(world_exists)
    native.forget()
    native.reset()
    memory.clear()
    stains, chosen, chosen_count = {}, {}, 0
    world = nil
end

local function enter()
    local new_world, level = mission()

    if not new_world or new_world == world then
        return
    end

    leave()
    world = new_world
    stains = store.load(level)

    -- The max stains setting may have been lowered since
    if #stains > mod:get("max_stains") then
        while #stains > mod:get("max_stains") do
            remove_stain(1)
        end

        store.write(stains)
    end

    ghost.enter(world, stains[#stains])
    wake, last_wake = clock, clock
end

-- Callbacks

mod.on_setting_changed = function(setting_id)
    if setting_id == "replay_length" then
        memory.restart()
    end
end

-- World and fade system still exist on exit
mod.on_game_state_changed = function(status, state_name)
    if status == "exit" and (state_name == "StateGameplay" or state_name == "GameplayStateRun") then
        leave()
    elseif status == "enter" and state_name == "GameplayStateRun" and enabled then
        enter()
    end
end

mod.on_enabled = function()
    enabled = true
    enter()
end

mod.on_disabled = function()
    enabled = false
    leave()
end

-- Only runs when the dll asks for it
mod.update = function(dt)
    if not world then
        return
    end

    clock = clock + dt

    if clock < wake then
        return
    end

    local x, y, z
    local elapsed = clock - last_wake

    last_wake = clock
    wake, x, y, z = native.frame(clock)

    local stain = memory.update(clock, x, y, z)

    if stain then
        stain.skip = "next run"
        add_stain(stain)
    end

    ghost.update(chosen, chosen_count, elapsed, clock)

    if x then
        approach(x, y, z)
    end
end

mod.on_unload = function()
    leave()
end

-- Commands

local function state_of(stain)
    if stain.skip then
        return stain.skip
    elseif stain.ghost and ghost.playing(stain) then
        return "playing"
    elseif not stain.armed then
        return "walk away and back"
    elseif stain.ghost then
        return ghost.ready(stain) and "ready" or "loading"
    end

    return stain.distance2 < PREPARE2 and "waiting" or "too far"
end

mod:command("bloodstains_clear", mod:localize("command_clear"), function()
    if not world then
        return
    end

    for i = #stains, 1, -1 do
        remove_stain(i)
    end

    chosen, chosen_count = {}, 0
    store.write(stains)
end)

mod:command("bloodstains_save", mod:localize("command_save"), function()
    local stain = world and memory.save()

    if stain then
        add_stain(stain)
    else
        mod:echo("nothing recorded")
    end
end)

mod:command("bloodstains_list", mod:localize("command_list"), function()
    local sorted = {}

    for i = 1, #stains do
        sorted[i] = stains[i]
    end

    table.sort(sorted, function(a, b)
        return (a.distance2 or 0) < (b.distance2 or 0)
    end)

    for i = 1, #sorted do
        local stain = sorted[i]
        local class = stain.look:match('"archetype":"([^"]+)"')

        mod:echo("%.0f m, %s, %s, %s", math.sqrt(stain.distance2 or 0), class, stain.killer and stain.killer.breed or "no killer", state_of(stain))
    end

    if #sorted == 0 then
        mod:echo("no ghosts")
    end
end)
