local mod = get_mod("BloodStains")
local Breed = require("scripts/utilities/breed")
local PlayerUnitStatus = require("scripts/utilities/attack/player_unit_status")

-- The killer shows up this long before the end
local KILLER_TIME = 1.2
local ENEMY_RADIUS = 10
local ENEMY_INTERVAL = 0.25
local SAMPLE_INTERVAL = 1 / 30
-- Ground spots come 4 a second and weapon swaps are rarer, this covers the longest replay
local HISTORY = 64

local memory = {
    KILLER_TIME = KILLER_TIME,
}

local native, store
local clock = 0
local next_sample = 0
local next_look_around = 0
local local_player
local player
local down
local enemies = {}
local side_system, broadphase, enemy_sides
local you_x, you_y, you_z
-- Ring buffers, the counts only go up
local ground_count, ground_t, ground_x, ground_y, ground_z = 0, {}, {}, {}, {}
local slot_count, slot_t, slot_name = 0, {}, {}

function memory.init(native_module, store_module)
    native, store = native_module, store_module
end

local function follow_player()
    local_player = local_player or Managers.player:local_player_safe(1)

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
    local extension = Managers.state.extension

    side_system = extension:system("side_system")
    broadphase = extension:system("broadphase_system").broadphase
    enemy_sides = nil
    ground_count, slot_count = 0, 0
    player = {
        unit = unit,
        character_state = unit_data:read_component("character_state"),
        inventory = unit_data:read_component("inventory"),
        inair = unit_data:read_component("inair_state"),
        state = nil,
        slot = nil,
        look = nil,
        since = clock,
    }

    return player
end

local function note_slot()
    local slot = player.inventory.wielded_slot

    if slot ~= player.slot then
        local i = slot_count % HISTORY + 1

        player.slot = slot
        slot_count = slot_count + 1
        slot_t[i], slot_name[i] = clock, slot
    end
end

local function slots_since(start)
    local result, n = {}, 0

    for count = math.max(slot_count - HISTORY + 1, 1), slot_count do
        local i = (count - 1) % HISTORY + 1

        -- The last one before the window decides the starting slot
        if slot_t[i] <= start then
            result[1], n = { 0, slot_name[i] }, 1
        else
            n = n + 1
            result[n] = { slot_t[i] - start, slot_name[i] }
        end
    end

    return result
end

-- Where you stood, nobody can walk up to the bottom of a pit or over a ledge
local function note_ground()
    if player.inair.on_ground and not PlayerUnitStatus.is_disabled_for_mission_failure(player.character_state) then
        local i = ground_count % HISTORY + 1

        ground_count = ground_count + 1
        ground_t[i], ground_x[i], ground_y[i], ground_z[i] = clock, you_x, you_y, you_z
    end
end

local function ground_at(start)
    local oldest = math.max(ground_count - HISTORY + 1, 1)

    if ground_count == 0 then
        return { you_x, you_y, you_z }
    end

    local i

    for count = ground_count, oldest, -1 do
        i = (count - 1) % HISTORY + 1

        if ground_t[i] <= start then
            break
        end
    end

    return { ground_x[i], ground_y[i], ground_z[i] }
end

local function look_around()
    next_look_around = clock + ENEMY_INTERVAL
    note_ground()

    if not enemy_sides then
        local side = side_system.side_by_unit[player.unit]

        enemy_sides = side and side:relation_side_names("enemy")

        if not enemy_sides then
            return
        end
    end

    native.watch(enemies, Broadphase.query(broadphase, Vector3(you_x, you_y, you_z), ENEMY_RADIUS, enemies, enemy_sides))
end

-- Only one the dll recorded, an old hit from far away isnt what killed you
local function killer_unit()
    local reports = Managers.state.attack_report
    local ring = reports._ring_buffer
    local size = #ring
    local newest = reports._write_index - 2
    local unit = player.unit

    for back = 0, size - 1 do
        local report = ring[(newest - back) % size + 1]
        local attacker = report.attacked_unit == unit and report.attacking_unit

        if attacker and native.recorded(attacker) and Unit.alive(attacker) then
            local unit_data = ScriptUnit.has_extension(attacker, "unit_data_system")
            local breed = unit_data and unit_data:breed()

            if Breed.is_minion(breed) then
                return attacker, breed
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

local function snapshot()
    local length = mod:get("replay_length")
    local killer, killer_breed = killer_unit()
    local profile = local_player:profile()
    local breed = profile.archetype.breed
    local kept = native.keep(clock - length, clock, player.unit, breed, killer, killer_breed and killer_breed.name, clock - KILLER_TIME)

    if not kept then
        return nil
    end

    local start = math.max(clock - length, player.since)

    player.look = player.look or store.look_of(profile)

    return {
        kept = kept,
        position = ground_at(start),
        breed = breed,
        look = player.look,
        slots = slots_since(start),
        killer = killer and look_of(killer, killer_breed),
    }
end

local function watch_state()
    local state = player.character_state.state_name
    local was = player.state

    if state == was then
        return nil
    end

    player.state = state

    local pending = down

    down = nil

    if state == "dead" and was == "knocked_down" then
        -- Bleeding out shows how you went down, with downs recorded that one is already kept
        return pending or not mod:get("knockdowns") and snapshot() or nil
    end

    if pending then
        native.drop(pending.kept)
    end

    if state == "dead" then
        return snapshot()
    elseif state == "knocked_down" then
        local stain = snapshot()

        if mod:get("knockdowns") then
            return stain
        end

        down = stain
    end

    return nil
end

function memory.update(now, x, y, z)
    clock = now

    if now < next_sample then
        return nil
    end

    local due = next_sample + SAMPLE_INTERVAL

    next_sample = due > now and due or now + SAMPLE_INTERVAL

    -- The dll only follows a new unit from the next frame, the position is still the old units
    if not follow_player() or not x or player.since == now then
        return nil
    end

    you_x, you_y, you_z = x, y, z
    note_slot()

    if now >= next_look_around then
        look_around()
    end

    return watch_state()
end

function memory.save()
    return player and you_x and ALIVE[player.unit] and snapshot() or nil
end

-- A new replay length needs a new ring
function memory.restart()
    player = nil
end

function memory.clear()
    player = nil
    down = nil
    local_player = nil
    you_x = nil
    native.follow(nil, 0)
end

return memory
