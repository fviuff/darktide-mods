local mod = get_mod("BloodStains")

-- The console formats logged lines again, a % in there errors
local function plain(text)
    return (tostring(text):gsub("%%", ""))
end

local native = mod:io_dofile("BloodStains/scripts/mods/BloodStains/native")

if native.error then
    mod:error("bin/bloodstains.dll: %s", plain(native.error))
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
-- Ghosts only exist this close, the nearest few
local PREPARE_RADIUS = 25
local RELEASE_RADIUS = 35
local MAX_PREPARED = 4
local PREPARE_INTERVAL = 0.25

local world
local level_template, level_name
local clock = 0
local next_prepare = 0
local stains = {}
-- The ones with a ghost or about to get one, so not every stain is gone through every frame
local near_stains = {}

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

local function within(spot, x, y, z, radius)
    return (x - spot[1]) ^ 2 + (y - spot[2]) ^ 2 < radius ^ 2 and math.abs(z - spot[3]) < TRIGGER_HEIGHT
end

local function add_stain(stain)
    local x, y, z = stain.position[1], stain.position[2], stain.position[3]

    if not mod:get("stack_ghosts") then
        for i = #stains, 1, -1 do
            if within(stains[i].position, x, y, z, TRIGGER_RADIUS) then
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

-- Ones that played already make room for the rest of the pile
local function rank(stain)
    return stain.ghost and ghost.playing(stain) and 0 or stain.armed and 1 or 2
end

local function before(a, b)
    if a.rank ~= b.rank then
        return a.rank < b.rank
    end

    return a.distance < b.distance
end

-- One new ghost at a time, so they never spawn in the same frame
local function prepare(x, y, z)
    near_stains = {}

    for _, stain in ipairs(stains) do
        local spot = stain.position
        local distance = math.sqrt((x - spot[1]) ^ 2 + (y - spot[2]) ^ 2 + (z - spot[3]) ^ 2)

        if distance > REARM_RADIUS then
            stain.armed = true
        end

        stain.distance = distance
        stain.rank = rank(stain)

        if stain.rank == 0 or not stain.skip and distance < (stain.ghost and RELEASE_RADIUS or PREPARE_RADIUS) then
            near_stains[#near_stains + 1] = stain
        else
            hide_stain(stain)
        end
    end

    table.sort(near_stains, before)

    local spawned = false

    for i, stain in ipairs(near_stains) do
        if i > MAX_PREPARED then
            if stain.ghost and not ghost.playing(stain) then
                hide_stain(stain)
            end
        elseif not stain.ghost and not spawned then
            local loaded = store.load_clip(stain)

            if loaded then
                ghost.prepare(stain, loaded)
                spawned = true
            else
                stain.skip = "cant load"
            end
        end
    end
end

local function approach(x, y, z)
    if clock >= next_prepare then
        next_prepare = clock + PREPARE_INTERVAL
        prepare(x, y, z)
    end

    for _, stain in ipairs(near_stains) do
        if stain.ghost and stain.armed and ghost.ready(stain) and not ghost.playing(stain) and within(stain.position, x, y, z, TRIGGER_RADIUS) then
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
        for _, other in ipairs(stains) do
            hide_stain(other)
        end
    end

    ghost.leave(world_exists)
    native.forget()
    native.reset()
    memory.clear()
    stains, near_stains = {}, {}
    world = nil
end

local function enter(new_world, level)
    world = new_world
    stains = store.load(level)

    -- Max stains may have gone down since
    if #stains > mod:get("max_stains") then
        while #stains > mod:get("max_stains") do
            remove_stain(1)
        end

        store.write(stains)
    end

    ghost.enter(world, stains[#stains])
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
    end
end

mod.on_disabled = function()
    leave()
end

mod.update = function(dt)
    if not mod:is_enabled() then
        return
    end

    clock = clock + dt

    local new_world, new_level = mission()

    if new_world ~= world then
        leave()

        if new_world then
            enter(new_world, new_level)
        end
    end

    if not world then
        return
    end

    local stain = memory.update(clock)

    if stain then
        stain.skip = "next run"
        add_stain(stain)
    end

    local x, y, z = native.frame(clock)

    ghost.update(near_stains, dt, clock)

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

    return stain.distance < PREPARE_RADIUS and "waiting" or "too far"
end

mod:command("bloodstains_clear", mod:localize("command_clear"), function()
    if not world then
        return
    end

    for i = #stains, 1, -1 do
        remove_stain(i)
    end

    near_stains = {}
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

    for i, stain in ipairs(stains) do
        sorted[i] = stain
    end

    table.sort(sorted, function(a, b)
        return (a.distance or 0) < (b.distance or 0)
    end)

    for _, stain in ipairs(sorted) do
        local class = stain.look:match('"archetype":"([^"]+)"')

        mod:echo("%.0f m, %s, %s, %s", stain.distance or 0, class, stain.killer and stain.killer.breed or "no killer", state_of(stain))
    end

    if #sorted == 0 then
        mod:echo("no ghosts")
    end
end)
