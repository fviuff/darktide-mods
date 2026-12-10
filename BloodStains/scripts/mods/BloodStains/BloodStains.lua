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

memory.init(native)
ghost.init(native, memory.KILLER_TIME)
store.init(native)

local TRIGGER_RADIUS = 3
local TRIGGER_HEIGHT = 1.5
local REARM_RADIUS = 6
local FLOOR_FILTER = "filter_player_character_shooting_raycast_statics"

local world, level
local level_template, level_name
local clock = 0
local stains = {}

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

    if stain.loaded then
        native.unload(stain.loaded)
    end

    store.remove(level, stain, stains)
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

    local hit, floor = PhysicsWorld.raycast(World.physics_world(world), Vector3(x, y, z + 0.5), Vector3.down(), 3,
        "closest", "types", "statics", "collision_filter", FLOOR_FILTER)

    stain.position = hit and { Vector3.to_elements(floor) } or stain.position
    -- Waits until you walk off it
    stain.armed = false
    stains[#stains + 1] = stain
    store.save(level, stain, stains)
end

local function approach(x, y, z)
    for _, stain in ipairs(stains) do
        if not within(stain.position, x, y, z, REARM_RADIUS) then
            stain.armed = true
        end

        if stain.ghost and stain.armed and ghost.ready(stain) and not ghost.playing(stain) and within(stain.position, x, y, z, TRIGGER_RADIUS) then
            stain.armed = false
            ghost.play(stain, clock)
        end
    end
end

-- Worlds

-- Units of a world thats already gone cant be destroyed again
local function leave()
    local manager = Managers.world

    if world and manager:has_world("level_world") and manager:world("level_world") == world then
        for _, stain in ipairs(stains) do
            hide_stain(stain)
        end
    end

    for _, stain in ipairs(stains) do
        if stain.loaded then
            native.unload(stain.loaded)
        end
    end

    native.forget()
    native.reset()
    memory.clear()
    stains = {}
    world, level = nil, nil
end

local function enter(new_world, new_level)
    world, level = new_world, new_level
    stains = store.load(level)

    -- Max stains may have gone down since
    while #stains > mod:get("max_stains") do
        remove_stain(1)
    end

    for _, stain in ipairs(stains) do
        stain.armed = true
        ghost.prepare(stain, world)
    end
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
        add_stain(stain)
    end

    local x, y, z = native.frame(clock)

    for _, other in ipairs(stains) do
        if other.ghost then
            ghost.update(other, dt, clock)
        end
    end

    if x then
        approach(x, y, z)
    end
end

mod.on_unload = function()
    leave()
end
