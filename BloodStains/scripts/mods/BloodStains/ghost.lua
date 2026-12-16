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
-- Characters nobody needs right now, kept for the next stain with the same look
local SPARE_BODIES = 2
-- Breed height x 1.3 plus a margin, same as the cutscenes
local TOPS = { human = 2.6, cryptic = 2.6, ogryn = 3.8 }
local EYES = { "j_lefteye", "j_righteye" }
-- Same red outline as a tagged enemy
local RED = { 1, 0.005, 0 }
local PLAYER_OUTLINE = "player_outline_general"
local MINION_OUTLINE = "minion_outline"

local ghost = {}

local native
local killer_time
local spawn_counter = 0
local world
local bodies = {}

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

local function show_killer(killer, shown)
    Unit.set_unit_visibility(killer.unit, shown, true)

    if shown then
        for _, item_unit in ipairs(killer.hidden_items) do
            Unit.set_unit_visibility(item_unit, false, true)
        end
    end
end

-- Patches can take items and enemies out again
local function still_in_game(killer)
    for _, entry in ipairs(killer.items) do
        if not MasterItems.item_exists(entry.name) then
            return false
        end
    end

    for _, name in ipairs(killer.overrides) do
        if not MasterItems.item_exists(name) then
            return false
        end
    end

    return rawget(Breeds, killer.breed) ~= nil
end

-- Missions load every enemy breed, so the base unit is there
local function spawn_killer(killer, loaded)
    local duration, position, rotation = native.clip(loaded, 1)

    if not duration or not still_in_game(killer) then
        return nil
    end

    local breed = Breeds[killer.breed]
    local definitions = MasterItems.get_cached()
    local pose = Matrix4x4.from_quaternion_position(rotation, position)

    Matrix4x4.set_scale(pose, Vector3(killer.scale, killer.scale, killer.scale))

    local spawner = UIUnitSpawner:new(world)
    local unit = spawner:spawn_unit(breed.base_unit, pose)
    local parts, hidden_items = {}, {}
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
            hidden_items[#hidden_items + 1] = item_unit
        end
    end

    red(unit, MINION_OUTLINE)

    local spawned = { unit = unit, spawner = spawner, parts = parts, hidden_items = hidden_items, duration = duration, fade = faded(unit, breed, 1) }

    show_killer(spawned, true)

    return spawned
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
        show_killer(killer, true)
    end

    local hidden = over > 0 and math.min(over / MATERIALIZE_OUT, 1) or 1 - math.min((t - killer.shown_at) / KILLER_IN, 1)

    if hidden ~= killer.hidden then
        killer.hidden = hidden
        Fade.set_min_fade(killer.fade, killer.unit, GHOST_FADE + (HIDDEN_FADE - GHOST_FADE) * hidden)
    end
end

-- You

local function spawn_data(body)
    return body.spawner._character_spawn_data
end

local function show_weapon(body, shown)
    local slot = spawn_data(body).wielded_slot

    body.weapon_shown = shown

    if slot then
        slot.wants_hidden_by_gameplay_3p = not shown
        body.spawner:_update_items_visibility()
    end
end

local function show_eyes(body, shown)
    local scale = shown and Vector3(1, 1, 1) or Vector3(0, 0, 0)

    body.eyes_shown = shown

    for _, child in pairs(Unit.get_child_units(body.unit) or {}) do
        for _, name in ipairs(EYES) do
            if Unit.has_node(child, name) then
                Unit.set_local_scale(child, Unit.node(child, name), scale)
            end
        end
    end
end

-- Pickups from the mission arent in the profile
local function wield_slot(body, slot)
    local data = spawn_data(body)

    if not data.slots[slot] then
        return
    end

    if data.wielded_slot then
        data.wielded_slot.wants_hidden_by_gameplay_3p = nil
    end

    data.slots[slot].wants_hidden_by_gameplay_3p = not body.weapon_shown or nil
    body.spawner:wield_slot(slot)
end

-- The materialize height is in world space, so it has to follow the root
local function materialize(body, progress, leaving)
    if progress >= 1 and body.whole then
        return
    end

    body.whole = progress >= 1

    local z = Unit.world_position(body.unit, 1).z

    Unit.set_scalar_for_materials(body.unit, "materialize_data", body.whole and z + 100 or z - 0.1 + (body.top + 0.1) * progress, true)

    -- Eyes and weapons dont dissolve, they pop in part way like in the cutscenes
    if body.eyes_shown ~= (progress >= (leaving and 0.65 or 0.9)) then
        show_eyes(body, not body.eyes_shown)
    end

    if body.weapon_shown ~= (progress >= (leaving and 0.5 or 0.6)) then
        show_weapon(body, not body.weapon_shown)
    end
end

-- Another class or build has to load its packages first
local function spawn_body(stain)
    local profile = ProfileUtils.unpack_profile(stain.look)
    local position = stain.position
    local spawner = UIProfileSpawner:new("BloodStains_" .. spawn_counter, world, nil, UIUnitSpawner:new(world), false, Managers.state.mission:mission())
    local body = { look = stain.look, breed = stain.breed, spawner = spawner }

    spawn_counter = spawn_counter + 1
    spawner:set_visibility(false)
    spawner:spawn_profile(profile, Vector3(position[1], position[2], position[3]), Quaternion.identity(), nil, nil, nil, nil, nil, false, false, nil, true, { ignore = true })
    bodies[#bodies + 1] = body

    return body
end

local function setup_body(body)
    local unit = body.spawner:spawned_character_unit()

    body.unit = unit
    body.top = TOPS[body.breed]
    red(unit, PLAYER_OUTLINE)
    Unit.set_permutation_for_materials(unit, "HAS_DEMATERIALIZE", true, true)
    body.eyes_shown = true
    show_eyes(body, false)
    body.weapon_shown = false
    materialize(body, 0, false)
    body.fade = faded(unit, Breeds[body.breed], GHOST_FADE)
    body.spawner:set_visibility(true)
    body.warm = WARM_FRAMES
end

local function update_body(body, dt, t)
    if body.ready then
        return
    end

    if not body.unit then
        body.spawner:update(dt, t)

        if body.spawner:spawned() then
            setup_body(body)
        end

        return
    end

    -- Drawn once while invisible, the first draw hitches
    body.warm = body.warm - 1

    if body.warm == 0 then
        body.spawner:set_visibility(false)
        body.ready = true
    end
end

local function remove_body(index)
    local body = table.remove(bodies, index)

    if body.unit then
        Fade.unregister_unit(body.fade, body.unit)
    end

    body.spawner:destroy()
end

local function take_body(stain)
    for _, body in ipairs(bodies) do
        if not body.taken and body.look == stain.look then
            body.taken = true

            return body
        end
    end

    local body = spawn_body(stain)

    body.taken = true

    return body
end

local function give_body(body)
    local spare = 0

    body.taken = false

    for i = #bodies, 1, -1 do
        if not bodies[i].taken then
            spare = spare + 1

            if spare > SPARE_BODIES then
                remove_body(i)
            end
        end
    end
end

-- Back to hidden between plays, respawning would hitch again
local function rest(g)
    native.stop(g.playing)
    g.playing = nil
    g.body.whole = false
    g.body.spawner:set_visibility(false)

    local killer = g.killer

    if killer then
        if killer.playing then
            native.stop(killer.playing)
        end

        killer.playing, killer.hidden = nil, nil
        show_killer(killer, false)
    end
end

-- Ghosts

-- With the mission, so the look you most likely meet first is already there
function ghost.enter(new_world, stain)
    world = new_world

    if stain then
        spawn_body(stain)
    end
end

function ghost.leave(world_exists)
    for i = #bodies, 1, -1 do
        if world_exists then
            remove_body(i)
        end
    end

    bodies = {}
    world = nil
end

function ghost.prepare(stain, loaded)
    local duration = native.clip(loaded, 0)

    stain.ghost = { loaded = loaded, duration = duration, body = take_body(stain), next_slot = 1 }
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
    g.playing = native.play(g.loaded, 0, g.body.unit, t)
    g.body.spawner:set_visibility(g.playing ~= nil)
end

function ghost.stop(stain)
    local g = stain.ghost

    stain.ghost = nil

    if g.playing then
        rest(g)
    end

    if g.killer then
        remove_killer(g.killer)
    end

    native.unload(g.loaded)
    give_body(g.body)
end

local function update_ghost(stain, t)
    local g = stain.ghost
    local body = g.body

    if not g.ready then
        if not body.ready then
            return
        end

        -- A frame after your ghost, both spawns in one frame hitch
        if stain.killer and g.killer == nil then
            g.killer = spawn_killer(stain.killer, g.loaded) or false
            g.warm = WARM_FRAMES
        elseif g.killer and g.warm > 0 then
            g.warm = g.warm - 1
        else
            if g.killer then
                show_killer(g.killer, false)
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
        wield_slot(body, slots[g.next_slot][2])
        g.next_slot = g.next_slot + 1
    end

    -- The last pose holds while it dematerializes
    local over = time - g.duration

    if over >= MATERIALIZE_OUT then
        rest(g)
        return
    end

    if over > 0 then
        body.whole = false
        materialize(body, 1 - over / MATERIALIZE_OUT, true)
    else
        materialize(body, math.min(time / MATERIALIZE_IN, 1), false)
    end

    if g.killer then
        update_killer(g.killer, g.loaded, t, g.start + g.duration, over)
    end
end

function ghost.update(stains, dt, t)
    for _, body in ipairs(bodies) do
        update_body(body, dt, t)
    end

    for _, stain in ipairs(stains) do
        if stain.ghost then
            update_ghost(stain, t)
        end
    end
end

return ghost
