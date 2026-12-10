local Breeds = require("scripts/settings/breed/breeds")
local MasterItems = require("scripts/backend/master_items")
local ProfileUtils = require("scripts/utilities/profile_utils")
local UIProfileSpawner = require("scripts/managers/ui/ui_profile_spawner")
local UIUnitSpawner = require("scripts/managers/ui/ui_unit_spawner")
local VisualLoadoutCustomization = require("scripts/extension_systems/visual_loadout/utilities/visual_loadout_customization")

local MATERIALIZE_IN = 0.8
local MATERIALIZE_OUT = 1.2
local KILLER_IN = 0.3
local GHOST_FADE = 0.5
local HIDDEN_FADE = 0.9
local WARM_FRAMES = 3
-- Breed height x 1.3 plus a margin, same as the cutscenes
local TOPS = { human = 2.6, ogryn = 3.8 }
local EYES = { "j_lefteye", "j_righteye" }
-- Same red outline as a tagged enemy
local RED = { 1, 0.005, 0 }
local PLAYER_OUTLINE = "player_outline_general"
local MINION_OUTLINE = "minion_outline"

local ghost = {}

local native
local killer_time
local spawn_counter = 0

function ghost.init(native_module, killer_seconds)
    native = native_module
    killer_time = killer_seconds
end

local function units_in(unit, list)
    list[#list + 1] = unit

    for _, child in pairs(Unit.get_child_units(unit) or {}) do
        units_in(child, list)
    end

    return list
end

local function red(unit, layer)
    for _, part in ipairs(units_in(unit, {})) do
        Unit.set_material_layer(part, layer, true)
        Unit.disable_physics(part)
    end

    Unit.set_vector3_for_materials(unit, "outline_color", Vector3(RED[1], RED[2], RED[3]), true)
    Unit.set_unit_culling(unit, false, true)

    -- The dll poses it, the state machine would pull it back every frame
    if Unit.has_animation_state_machine(unit) then
        Unit.disable_animation_state_machine(unit)
    end
end

-- The games own fade (the cloaked zealot one), from the breeds fade node like the fade system does
local function faded(unit, breed, min_fade)
    local fade = Managers.state.extension:system("fade_system")._fade_system

    Fade.register_unit(fade, unit, 0.5, 0.7, 1, breed.fade and breed.fade.node_name or "j_spine")
    Fade.set_min_fade(fade, unit, min_fade)

    return fade
end

-- Killer

-- Missions load every enemy breed, so the base unit is there
local function spawn_killer(world, killer, loaded)
    local duration, position, rotation = native.clip(loaded, 1)

    if not duration then
        return nil
    end

    local breed = Breeds[killer.breed]
    local definitions = MasterItems.get_cached()
    local pose = Matrix4x4.from_quaternion_position(rotation, position)

    Matrix4x4.set_scale(pose, Vector3(killer.scale, killer.scale, killer.scale))

    local spawner = UIUnitSpawner:new(world)
    local unit = spawner:spawn_unit(breed.base_unit, pose)
    local parts = {}
    local settings = { world = world, unit_spawner = spawner, character_unit = unit, item_definitions = definitions, is_minion = true }

    for _, name in ipairs(killer.overrides) do
        for _, override in pairs(definitions[name].material_override_items or {}) do
            VisualLoadoutCustomization.apply_material_override_item(unit, unit, false, override, false, definitions)
        end
    end

    for _, entry in ipairs(killer.items) do
        local item = definitions[entry.name]
        local node = item.unwielded_attach_node or item.attach_node

        -- Same as the games minion items, the script component path links straight to the wielded node
        settings.from_script_component = entry.wielded
        settings.attach_pose = Unit.world_pose(unit, tonumber(node) or Unit.node(unit, node))

        local item_unit, attachments = VisualLoadoutCustomization.spawn_item(item, settings, unit, false, false, false)

        parts[#parts + 1] = item_unit

        for _, attachment in ipairs(attachments and attachments[item_unit] or {}) do
            parts[#parts + 1] = attachment
        end

        if not entry.visible then
            Unit.set_unit_visibility(item_unit, false, true)
        end
    end

    red(unit, MINION_OUTLINE)

    return { unit = unit, spawner = spawner, parts = parts, duration = duration, fade = faded(unit, breed, 1) }
end

local function remove_killer(killer)
    local spawner = killer.spawner

    if killer.playing then
        native.stop(killer.playing)
    end

    Fade.unregister_unit(killer.fade, killer.unit)

    -- Children first, a unit with linked units isnt destroyed
    for i = #killer.parts, 1, -1 do
        spawner:mark_for_deletion(killer.parts[i])
    end

    spawner:mark_for_deletion(killer.unit)
    spawner:remove_pending_units()
end

local function update_killer(killer, loaded, t, ends, over)
    if t < ends - killer_time then
        return
    end

    if not killer.playing then
        killer.shown_at = t
        killer.playing = native.play(loaded, 1, killer.unit, ends - killer.duration)
        Unit.set_unit_visibility(killer.unit, true, true)
    end

    local hidden = over > 0 and math.min(over / MATERIALIZE_OUT, 1) or 1 - math.min((t - killer.shown_at) / KILLER_IN, 1)

    if hidden ~= killer.hidden then
        killer.hidden = hidden
        Fade.set_min_fade(killer.fade, killer.unit, GHOST_FADE + (HIDDEN_FADE - GHOST_FADE) * hidden)
    end
end

-- You

local function spawn_data(g)
    return g.spawner._character_spawn_data
end

local function show_weapon(g, shown)
    local slot = spawn_data(g).wielded_slot

    g.weapon_shown = shown

    if slot then
        slot.wants_hidden_by_gameplay_3p = not shown
        g.spawner:_update_items_visibility()
    end
end

local function show_eyes(g, shown)
    local scale = shown and Vector3(1, 1, 1) or Vector3(0, 0, 0)

    g.eyes_shown = shown

    for _, child in pairs(Unit.get_child_units(g.unit) or {}) do
        for _, name in ipairs(EYES) do
            if Unit.has_node(child, name) then
                Unit.set_local_scale(child, Unit.node(child, name), scale)
            end
        end
    end
end

-- Pickups from the mission arent in the profile
local function wield_slot(g, slot)
    local data = spawn_data(g)

    if not data.slots[slot] then
        return
    end

    if data.wielded_slot then
        data.wielded_slot.wants_hidden_by_gameplay_3p = nil
    end

    data.slots[slot].wants_hidden_by_gameplay_3p = not g.weapon_shown or nil
    g.spawner:wield_slot(slot)
end

-- The materialize height is in world space, so it has to follow the root
local function materialize(g, progress, leaving)
    if progress >= 1 and g.whole then
        return
    end

    g.whole = progress >= 1

    local z = Unit.world_position(g.unit, 1).z

    Unit.set_scalar_for_materials(g.unit, "materialize_data", g.whole and z + 100 or z - 0.1 + (g.top + 0.1) * progress, true)

    -- Eyes and weapons dont dissolve, they pop in part way like in the cutscenes
    if g.eyes_shown ~= (progress >= (leaving and 0.65 or 0.9)) then
        show_eyes(g, not g.eyes_shown)
    end

    if g.weapon_shown ~= (progress >= (leaving and 0.5 or 0.6)) then
        show_weapon(g, not g.weapon_shown)
    end
end

local function setup(stain, g)
    local unit = g.spawner:spawned_character_unit()

    g.unit = unit
    g.top = TOPS[stain.breed]
    red(unit, PLAYER_OUTLINE)
    Unit.set_permutation_for_materials(unit, "HAS_DEMATERIALIZE", true, true)
    g.eyes_shown = true
    show_eyes(g, false)
    g.weapon_shown = false
    materialize(g, 0, false)
    g.fade = faded(unit, Breeds[stain.breed], GHOST_FADE)
    g.spawner:set_visibility(true)
    g.warm = WARM_FRAMES
end

-- Back to hidden between plays, respawning would hitch again
local function rest(g)
    native.stop(g.playing)
    g.playing = nil
    g.whole = false
    g.spawner:set_visibility(false)

    local killer = g.killer

    if killer then
        if killer.playing then
            native.stop(killer.playing)
        end

        killer.playing, killer.hidden = nil, nil
        Unit.set_unit_visibility(killer.unit, false, true)
    end
end

-- Ghosts

-- Spawned with the mission, another class or build has to load its packages first
function ghost.prepare(stain, world)
    stain.profile_data = stain.profile_data or ProfileUtils.unpack_profile(stain.profile)

    local duration, position, rotation = native.clip(stain.loaded, 0)
    local missions = Managers.state.mission
    local spawner = UIProfileSpawner:new("BloodStains_" .. spawn_counter, world, nil, UIUnitSpawner:new(world), true, missions:mission())

    spawn_counter = spawn_counter + 1
    spawner:set_visibility(false)
    spawner:spawn_profile(stain.profile_data, position, rotation, nil, nil, nil, nil, nil, false, false, nil, true, { ignore = true })
    stain.ghost = { spawner = spawner, world = world, duration = duration, next_slot = 1 }
end

function ghost.ready(stain)
    return stain.ghost.ready
end

function ghost.playing(stain)
    return stain.ghost.playing ~= nil
end

function ghost.play(stain, t)
    local g = stain.ghost

    g.start = t
    g.next_slot = 1
    g.playing = native.play(stain.loaded, 0, g.unit, t)
    g.spawner:set_visibility(true)
end

function ghost.stop(stain)
    local g = stain.ghost

    stain.ghost = nil

    if g.playing then
        native.stop(g.playing)
    end

    if g.unit then
        Fade.unregister_unit(g.fade, g.unit)
    end

    if g.killer then
        remove_killer(g.killer)
    end

    g.spawner:destroy()
end

function ghost.update(stain, dt, t)
    local g = stain.ghost

    g.spawner:update(dt, t)

    if not g.unit then
        if g.spawner:spawned() then
            setup(stain, g)
        end

        return
    end

    -- A frame after your ghost, both spawns in one frame hitch
    if stain.killer and g.killer == nil then
        g.killer = spawn_killer(g.world, stain.killer, stain.loaded) or false

        return
    end

    -- Drawn once while invisible, the first draw hitches
    if g.warm then
        g.warm = g.warm > 1 and g.warm - 1 or nil

        if not g.warm then
            g.spawner:set_visibility(false)

            if g.killer then
                Unit.set_unit_visibility(g.killer.unit, false, true)
            end

            g.ready = true
        end

        return
    end

    if not g.playing then
        return
    end

    local time = t - g.start
    local slots = stain.slots

    while slots[g.next_slot] and slots[g.next_slot][1] <= time do
        wield_slot(g, slots[g.next_slot][2])
        g.next_slot = g.next_slot + 1
    end

    -- The last pose holds while it dematerializes
    local over = time - g.duration

    if over >= MATERIALIZE_OUT then
        rest(g)
        return
    end

    if over > 0 then
        g.whole = false
        materialize(g, 1 - over / MATERIALIZE_OUT, true)
    else
        materialize(g, math.min(time / MATERIALIZE_IN, 1), false)
    end

    if g.killer then
        update_killer(g.killer, stain.loaded, t, g.start + g.duration, over)
    end
end

return ghost
