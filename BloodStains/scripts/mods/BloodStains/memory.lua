local mod = get_mod("BloodStains")
local Breed = require("scripts/utilities/breed")
local PlayerUnitStatus = require("scripts/utilities/attack/player_unit_status")
local os = Mods.lua.os

-- The killer shows up this long before the end
local KILLER_TIME = 1.2
local ENEMY_RADIUS = 10
local ENEMY_INTERVAL = 0.25
local FLOOR_FILTER = "filter_player_character_shooting_raycast_statics"

local memory = {
    KILLER_TIME = KILLER_TIME,
}

local native, store
local clock = 0
local next_look_around = 0
local player
local down
local enemies = {}

function memory.init(native_module, store_module)
    native, store = native_module, store_module
end

local function follow_player()
    local local_player = Managers.player:local_player_safe(1)
    local unit = local_player and local_player.player_unit

    unit = ALIVE[unit] and unit or nil

    if unit == (player and player.unit) then
        return player
    end

    player = nil
    native.follow(unit, mod:get("replay_length") + 0.5)

    if not unit then
        return nil
    end

    local unit_data = ScriptUnit.extension(unit, "unit_data_system")

    player = {
        unit = unit,
        player = local_player,
        character_state = unit_data:read_component("character_state"),
        inventory = unit_data:read_component("inventory"),
        state = nil,
        slot = nil,
        slots = {},
        since = clock,
    }

    return player
end

local function note_slot()
    local slot = player.inventory.wielded_slot

    if slot == player.slot then
        return
    end

    local slots = player.slots

    player.slot = slot
    slots[#slots + 1] = { clock, slot }

    -- The one before the window decides the starting slot
    while slots[2] and slots[2][1] < clock - mod:get("replay_length") - 0.5 do
        table.remove(slots, 1)
    end
end

local function slots_since(start)
    local result = {}

    for _, change in ipairs(player.slots) do
        if change[1] <= start then
            result[1] = { 0, change[2] }
        else
            result[#result + 1] = { change[1] - start, change[2] }
        end
    end

    return result
end

local function look_around()
    if clock < next_look_around then
        return
    end

    next_look_around = clock + ENEMY_INTERVAL

    local extension = Managers.state.extension
    local side = extension:system("side_system").side_by_unit[player.unit]
    local broadphase = extension:system("broadphase_system").broadphase
    local position = Unit.world_position(player.unit, 1)
    local found = side and Broadphase.query(broadphase, position, ENEMY_RADIUS, enemies, side:relation_side_names("enemy")) or 0

    for i = 1, found do
        native.watch(enemies[i], Vector3.distance(position, Unit.world_position(enemies[i], 1)))
    end
end

local function killer_unit()
    local reports = Managers.state.attack_report
    local ring = reports._ring_buffer
    local size = #ring

    for back = 1, size do
        local report = ring[(reports._write_index - 1 - back) % size + 1]
        local attacker = report.attacked_unit == player.unit and report.attacking_unit

        if attacker and Unit.alive(attacker) then
            local unit_data = ScriptUnit.has_extension(attacker, "unit_data_system")

            if unit_data and Breed.is_minion(unit_data:breed()) then
                return attacker, unit_data:breed()
            end
        end
    end
end

-- Dead enemies keep their loadout until the corpse goes
local function look_of(unit, breed)
    local loadout = ScriptUnit.extension(unit, "visual_loadout_system")
    local items, overrides = {}, {}

    for _, slot in pairs(loadout:slots()) do
        local state = slot.state

        -- Unequipped and dropped items arent on the enemy
        if slot.unit and (state == "wielded" or state == "unwielded") then
            items[#items + 1] = { name = slot.item_data.name, wielded = state == "wielded", visible = slot.visible }
        end
    end

    for _, slot in pairs(loadout:material_override_slots()) do
        overrides[#overrides + 1] = slot.item_data.name
    end

    return { breed = breed.name, scale = Unit.local_scale(unit, 1).x, items = items, overrides = overrides }
end

local function mission()
    local state = Managers.state

    return {
        name = state.mission:mission_name(),
        side_mission = state.mission:side_mission_name(),
        circumstance = state.circumstance:circumstance_name(),
        challenge = state.difficulty:get_challenge(),
        resistance = state.difficulty:get_resistance(),
    }
end

local function floor_under(unit)
    local position = Unit.world_position(unit, 1)
    local hit, floor = PhysicsWorld.raycast(World.physics_world(Unit.world(unit)), position + Vector3(0, 0, 0.5), Vector3.down(), 3,
        "closest", "types", "statics", "collision_filter", FLOOR_FILTER)

    return { Vector3.to_elements(hit and floor or position) }
end

local function snapshot()
    local length = mod:get("replay_length")
    local killer, breed = killer_unit()
    local kept = native.keep(clock - length, clock, player.unit, killer, clock - KILLER_TIME)

    if not kept then
        return nil
    end

    local profile = player.player:profile()

    return {
        kept = kept,
        position = floor_under(player.unit),
        breed = profile.archetype.breed,
        archetype = profile.archetype.name,
        character = profile.name,
        look = store.look_of(profile),
        -- The clip starts no earlier than the ring did
        slots = slots_since(math.max(clock - length, player.since)),
        killer = killer and look_of(killer, breed),
        mission = mission(),
        date = os.time(),
        replay_length = length,
    }
end

local function take_down()
    local stain = down

    down = nil

    return stain
end

local function watch_state()
    local state = player.character_state.state_name
    local was = player.state

    if state == was then
        return nil
    end

    player.state = state

    if state == "dead" then
        -- Bleeding out shows how you went down, anything else how you died
        if was ~= "knocked_down" and down then
            native.drop(take_down().kept)
        end

        return take_down() or snapshot()
    elseif PlayerUnitStatus.is_disabled_for_mission_failure(player.character_state) then
        if state ~= "hogtied" then
            if down then
                native.drop(down.kept)
            end

            down = snapshot()
        end
    elseif down then
        local stain = take_down()

        if was == "knocked_down" and mod:get("knockdowns") then
            return stain
        end

        native.drop(stain.kept)
    end

    return nil
end

function memory.update(now)
    clock = now

    if not follow_player() then
        return take_down()
    end

    note_slot()
    look_around()

    return watch_state()
end

-- The mission is lost with everyone down, nobody has to die for it
function memory.finish()
    return take_down()
end

-- A new replay length needs a new ring
function memory.restart()
    player = nil
end

function memory.clear()
    player = nil
    native.follow(nil, 0)
end

return memory
