local mod = get_mod("TF2ExampleMod")
local custom_assets = get_mod("CustomAssets")

-- TF2 models use the traitor guard skeleton
-- pyro uses flamer_base
local ENABLE_VISUAL_REPLACEMENT = true
local API_VERSION = 2
-- link bones by name
local PARENT_NODE = 1
local LINK_MODE = "LINK_MODE_NODE_NAME"

local classes = {
    scout = { breed = "cultist_assault", asset = "TF2ExampleMod:scout" },
    soldier = { breed = "renegade_shocktrooper", asset = "TF2ExampleMod:soldier" },
    pyro = { breed = "renegade_flamer", asset = "TF2ExampleMod:pyro" },
    demoman = { breed = "renegade_grenadier", asset = "TF2ExampleMod:demoman" },
    heavy = { breed = "chaos_ogryn_gunner", asset = "TF2ExampleMod:heavy" },
    engineer = { breed = "renegade_netgunner", asset = "TF2ExampleMod:engineer" },
    medic = { breed = "renegade_gunner", asset = "TF2ExampleMod:medic" },
    sniper = { breed = "renegade_sniper", asset = "TF2ExampleMod:sniper" },
    spy = { breed = "renegade_executor", asset = "TF2ExampleMod:spy" },
}

local class_by_breed = {}
for class_name, entry in pairs(classes) do
    class_by_breed[entry.breed] = class_name
end

local assets = {}
local tracked = {}
local pending_breed = setmetatable({}, { __mode = "k" })
local acquisition_started = false
local acquisition_failed = false
local ready_count = 0
local BREED_RESOLUTION_TIMEOUT = 12

local function alive(unit)
    if not unit or not Unit or type(Unit.alive) ~= "function" then
        return false
    end
    local ok, result = pcall(Unit.alive, unit)
    return ok and result == true
end

local function log_error(...)
    mod:error(...)
end

local function breed_name_for_unit(unit)
    if not alive(unit) or not ScriptUnit or type(ScriptUnit.has_extension) ~= "function" then
        return nil
    end

    local ok, unit_data = pcall(ScriptUnit.has_extension, unit, "unit_data_system")
    if not ok or not unit_data or type(unit_data.breed) ~= "function" then
        return nil
    end

    local breed_ok, breed = pcall(unit_data.breed, unit_data)
    return breed_ok and breed and breed.name or nil
end

-- hide non-weapon gear
local function hide_gear(parent)
    local hidden = {}
    local ok, loadout = pcall(ScriptUnit.has_extension, parent, "visual_loadout_system")
    local slots = ok and loadout and loadout._slots
    local inventory_slots = ok and loadout and loadout._inventory and loadout._inventory.slots
    if type(slots) ~= "table" or type(inventory_slots) ~= "table" then
        return hidden
    end
    for slot_name, slot in pairs(slots) do
        local slot_data = inventory_slots[slot_name]
        if slot_data and not slot_data.is_weapon and alive(slot.unit) then
            if pcall(Unit.set_unit_objects_visibility, slot.unit, false, true) then
                hidden[#hidden + 1] = slot.unit
            end
        end
    end
    return hidden
end

local function destroy_child(parent, restore_parent)
    if not parent then
        return
    end
    pending_breed[parent] = nil
    local record = tracked[parent]
    if not record then
        return
    end
    tracked[parent] = nil

    if restore_parent and alive(parent) and record.parent_hidden then
        pcall(Unit.set_unit_objects_visibility, parent, true, false)
        for _, gear in ipairs(record.hidden_gear or {}) do
            if alive(gear) then pcall(Unit.set_unit_objects_visibility, gear, true, true) end
        end
    end

    local child = record.child
    if not alive(child) then
        return
    end

    local world = record.world
    if world and World and type(World.unlink_unit) == "function" then
        pcall(World.unlink_unit, world, child)
    end
    if world and World and type(World.destroy_unit) == "function" then
        pcall(World.destroy_unit, world, child)
    end
end

local function attach_visual(parent, class_name)
    if not ENABLE_VISUAL_REPLACEMENT or not alive(parent) or tracked[parent] then
        return
    end

    local asset = assets[class_name]
    local primary = asset and asset.primary
    if not primary or primary.engine_type ~= "unit" or type(primary.name) ~= "string" then
        log_error("asset %s has no UNIT primary resource", tostring(class_name))
        return
    end

    local world = Unit.world(parent)
    local pose = Unit.world_pose(parent, 1)
    if not world or not pose or World[LINK_MODE] == nil then
        log_error("cannot attach %s: parent world, pose, or World.%s is unavailable", class_name, LINK_MODE)
        return
    end

    local spawned_ok, child = pcall(World.spawn_unit_ex, world, primary.name, nil, pose)
    if not spawned_ok or not alive(child) then
        log_error("could not spawn %s unit: %s", class_name, tostring(child))
        return
    end

    local linked, link_error = pcall(
        World.link_unit,
        world,
        child,
        1,
        parent,
        PARENT_NODE,
        World[LINK_MODE]
    )
    if not linked then
        pcall(World.destroy_unit, world, child)
        log_error("could not link %s to its minion: %s", class_name, tostring(link_error))
        return
    end

    -- hide the base model and gear, keep weapons
    local hidden, hide_error = pcall(Unit.set_unit_objects_visibility, parent, false, false)
    if not hidden then
        pcall(World.unlink_unit, world, child)
        pcall(World.destroy_unit, world, child)
        log_error("could not hide native renderer for %s: %s", class_name, tostring(hide_error))
        return
    end

    tracked[parent] = { child = child, world = world, parent_hidden = true, hidden_gear = hide_gear(parent) }
end

local function replace_for_unit(unit, fallback_breed_name)
    local breed_name = breed_name_for_unit(unit) or fallback_breed_name
    if not breed_name then
        return false
    end

    local class_name = class_by_breed[breed_name]
    if class_name then
        attach_visual(unit, class_name)
    end
    return true
end

local function try_replace_for_unit(unit, fallback_breed_name)
    local ok, resolved, err = pcall(replace_for_unit, unit, fallback_breed_name)
    if not ok then
        log_error("visual replacement failed safely: %s", tostring(err))
        return false
    end
    return resolved == true
end

local function queue_or_replace(unit, fallback_breed_name)
    if not ENABLE_VISUAL_REPLACEMENT or not unit then
        return
    end
    if not alive(unit) or tracked[unit] then
        pending_breed[unit] = nil
        return
    end

    if try_replace_for_unit(unit, fallback_breed_name) then
        pending_breed[unit] = nil
    else
        pending_breed[unit] = pending_breed[unit] or { age = 0 }
        pending_breed[unit].fallback_breed_name = fallback_breed_name
    end
end

local function cleanup_all_children()
    local parents = {}
    for parent in pairs(tracked) do
        parents[#parents + 1] = parent
    end
    for _, parent in ipairs(parents) do
        destroy_child(parent, true)
    end
    pending_breed = setmetatable({}, { __mode = "k" })
end

local function backfill_live_minions()
    if not ENABLE_VISUAL_REPLACEMENT or not Managers or not Managers.state then
        return
    end

    local spawn_manager = Managers.state.minion_spawn
    if not spawn_manager or type(spawn_manager.spawned_minions) ~= "function" then
        return
    end

    local ok, minions = pcall(spawn_manager.spawned_minions, spawn_manager)
    if not ok or type(minions) ~= "table" then
        return
    end

    for _, unit in ipairs(minions) do
        queue_or_replace(unit)
    end

    local husks = Managers.state.unit_spawner and Managers.state.unit_spawner._husk_units
    if type(husks) == "table" then
        for unit, is_husk in pairs(husks) do
            if is_husk then
                queue_or_replace(unit)
            end
        end
    end
end

local function update_pending_breeds(dt)
    if not ENABLE_VISUAL_REPLACEMENT then
        return
    end
    local elapsed = math.max(0, tonumber(dt) or 0)
    for unit, record in pairs(pending_breed) do
        if not alive(unit) then
            pending_breed[unit] = nil
        else
            record.age = record.age + elapsed
            if try_replace_for_unit(unit, record.fallback_breed_name) then
                pending_breed[unit] = nil
            elseif record.age >= BREED_RESOLUTION_TIMEOUT then
                pending_breed[unit] = nil
            end
        end
    end
end

local function acquire_all_assets()
    if acquisition_started or not ENABLE_VISUAL_REPLACEMENT then
        return
    end
    acquisition_started = true

    if not custom_assets or custom_assets.API_VERSION ~= API_VERSION or type(custom_assets.acquire) ~= "function" then
        acquisition_failed = true
        log_error("CustomAssets API %d with acquire() is required", API_VERSION)
        return
    end

    local class_names = {}
    for class_name in pairs(classes) do
        class_names[#class_names + 1] = class_name
    end
    table.sort(class_names)

    for _, class_name in ipairs(class_names) do
        local logical_id = classes[class_name].asset
        local ticket, acquire_error = custom_assets.acquire(mod, logical_id, function(loaded_ticket, asset, load_error)
            if acquisition_failed then
                return
            end
            if load_error or not asset then
                acquisition_failed = true
                log_error("asset acquisition failed for %s: %s", logical_id, tostring(load_error))
                custom_assets.release_owner(mod)
                assets = {}
                return
            end

            assets[class_name] = asset
            ready_count = ready_count + 1
            if ready_count == #class_names then
                backfill_live_minions()
            end
        end)

        if not ticket then
            acquisition_failed = true
            log_error("could not start acquisition for %s: %s", logical_id, tostring(acquire_error))
            custom_assets.release_owner(mod)
            assets = {}
            return
        end
    end
end

mod:hook("MinionSpawnManager", "spawn_minion", function(func, self, breed_name, ...)
    local unit = func(self, breed_name, ...)
    try_replace_for_unit(unit, breed_name)
    return unit
end)

-- keep the TF2 model on ragdolls
mod:hook_safe("UnitSpawnerManager", "mark_for_deletion", function(_, unit)
    destroy_child(unit, true)
end)

-- get the spawned client husk
mod:hook_safe("UnitSpawnerManager", "spawn_husk_unit", function(manager, game_object_id)
    local network_units = manager and manager._network_units
    local unit = type(network_units) == "table" and network_units[game_object_id] or nil
    queue_or_replace(unit)
end)

-- clean up client husks
mod:hook_safe("UnitSpawnerManager", "_world_delete_units", function(_, units, count)
    if type(units) ~= "table" or type(count) ~= "number" then
        return
    end
    for index = 1, count do
        destroy_child(units[index], false)
    end
end)

mod.update = update_pending_breeds

mod.on_all_mods_loaded = acquire_all_assets

mod.on_game_state_changed = function(status, state_name)
    local gameplay_states = { StateGameplay = true, GameplayStateRun = true, StateIngame = true }
    if status == "enter" and gameplay_states[state_name] then
        backfill_live_minions()
    elseif status == "exit" and gameplay_states[state_name] then
        cleanup_all_children()
    end
end

mod.on_enabled = function()
    backfill_live_minions()
end

mod.on_disabled = function()
    cleanup_all_children()
end

mod.on_unload = function()
    cleanup_all_children()
    if custom_assets and type(custom_assets.release_owner) == "function" then
        custom_assets.release_owner(mod)
    end
end
