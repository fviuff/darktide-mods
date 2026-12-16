local mod = get_mod("NPCLook")

-- One instance of each file per load, so gameplay and the Studio views share their state
local modules = {}

function mod.npclook_module(name)
    local module = modules[name]

    if module == nil then
        module = mod:io_dofile("NPCLook/scripts/mods/NPCLook/" .. name)
        modules[name] = module
    end

    return module
end

local INSTANCE_GENERATION = (tonumber(rawget(mod, "npclook_instance_generation")) or 0) + 1
rawset(mod, "npclook_instance_generation", INSTANCE_GENERATION)

local util = mod.npclook_module("npclook_util")
local RAW_UNITS = mod.npclook_module("npclook_raw_units")
local MASKS = mod.npclook_module("npclook_masks")
local CUSTOM_ASSETS = mod.npclook_module("npclook_custom_assets")
local MESHES = mod.npclook_module("npclook_meshes")
local VISUALS = mod.npclook_module("npclook_visuals")
local MATERIALS = mod.npclook_module("npclook_materials")
local STATE = mod.npclook_module("npclook_state")
local CODES = mod.npclook_module("npclook_codes")
local LOOK = mod.npclook_module("npclook_look")
local loc = util.localize
local EXTRAS = mod.npclook_module("npclook_extras")

local MasterItems = require("scripts/backend/master_items")
local PlayerUnitVisualLoadoutExtension = require("scripts/extension_systems/visual_loadout/player_unit_visual_loadout_extension")
local EquipmentComponent = require("scripts/extension_systems/visual_loadout/equipment_component")
local HumanGameplay = require("scripts/managers/player/player_game_states/human_gameplay")
local UnitSpawnerManager = require("scripts/foundation/managers/unit_spawner/unit_spawner_manager")

-- Configuration and state

local _disk = get_mod("DMF"):persistent_table("NPCLook_disk")

if not _disk.io or not _disk.os then
    local dmf = get_mod("DMF")
    _disk.io = dmf.deepcopy(Mods.lua.io)
    _disk.os = dmf.deepcopy(Mods.lua.os)
end

-- No gameplay timer exists while the game is between states.
local function gameplay_time_manager()
    local time_manager = Managers.time

    return time_manager and time_manager:has_timer("gameplay") and time_manager or nil
end

local _look_state = STATE.new()

local PACKAGES = mod.npclook_module("npclook_packages")
local COSMETICS = mod.npclook_module("npclook_cosmetics")

-- Look pieces left over from before a mod reload
COSMETICS.clear_all(true)

local VisualLoadoutCustomization = require("scripts/extension_systems/visual_loadout/utilities/visual_loadout_customization")
local ProfileUtils = require("scripts/utilities/profile_utils")
local _master_items_cache
local _master_items_cache_version
-- Counts raw units added to the item cache, the Studio catalog lists them again
local _raw_unit_revision = 0
local _reapply_pending = false
-- Counts reapply requests so one made while a push runs is not lost
local _reapply_requests = 0
local _runtime_reports = {}
local _game_state_ready = gameplay_time_manager() ~= nil

local function hook_method(target, method_name, callback)
    local method = target and target[method_name]

    if type(method) ~= "function" then
        mod:warning("Compatibility: missing method %s", tostring(method_name))
        return false
    end

    local generation = INSTANCE_GENERATION
    local guarded_callback = function(func, ...)
        if rawget(mod, "npclook_instance_generation") ~= generation then
            return func(...)
        end

        return callback(func, ...)
    end
    mod:hook(target, method_name, guarded_callback)

    return true
end

local function hook_module(module_path, method_name, callback)
    local ok, target = pcall(require, module_path)

    if not ok then
        mod:warning("Compatibility: missing module %s", tostring(module_path))
        return false
    end

    return hook_method(target, method_name, callback)
end

local function player_unit_of(player)
    return player and player.player_unit
end

local function profile_of(player)
    return player and player:profile()
end

local function profile_breed_name(profile)
    local archetype = profile and profile.archetype

    return archetype and archetype.breed
end

-- Before the connection manager exists the local player is found among the human players
local function get_local_player()
    local player_manager = Managers.player

    if not player_manager then
        return nil
    end

    local player = player_manager:local_player_safe(1)

    if player then
        return player
    end

    for _, human_player in pairs(player_manager:human_players()) do
        if not human_player.remote then
            return human_player
        end
    end
end

local STUDIO

-- Darktide: scripts/managers/player/player_game_states/human_gameplay.lua
hook_method(HumanGameplay, "_input_active", function(func, self)
    if STUDIO and STUDIO.input_locked(self._player) then
        return false
    end

    return func(self)
end)

local SLOTS = mod.npclook_module("npclook_slots")

local live_visual = {}
live_visual.body = mod.npclook_module("npclook_body")

-- The local character's look and plan; bots (Pilgrimage) get a record of their own
live_visual.local_record = {
    state = _look_state,
}
live_visual.owners = {
    by_player = {},
    count = 0,
    due = false,
}

-- Nil until the backend has its items. A rebuild can keep the table, so the version counts too
local function item_cache()
    local backend = Managers.backend
    local master_data = backend and backend.interfaces and backend.interfaces.master_data
    local cache = master_data and MasterItems.get_cached()

    if not cache then
        return nil
    end

    local version = MasterItems.get_cached_version()

    if cache ~= _master_items_cache or version ~= _master_items_cache_version then
        _master_items_cache = cache
        _master_items_cache_version = version
        LOOK.clear_items()
    end

    return RAW_UNITS.install(cache)
end

local function item_definition(item_name)
    if type(item_name) ~= "string" or item_name == "" then
        return nil
    end

    local cache = item_cache()

    if not cache then
        return nil
    end

    if CUSTOM_ASSETS.is_material_item_name(item_name) then
        return CUSTOM_ASSETS.ensure_material_item(cache, item_name), item_name
    end

    local normalized = RAW_UNITS.normalize(item_name) or item_name
    local item = rawget(cache, normalized)

    if not item and RAW_UNITS.is_resource(normalized) then
        local added
        item, added = RAW_UNITS.ensure(cache, normalized, CUSTOM_ASSETS.unit_metadata(normalized))

        if added then
            _raw_unit_revision = _raw_unit_revision + 1
        end
    end

    return item, normalized
end

live_visual.stable_value = function(value, depth, seen)
    local value_type = type(value)

    if value == nil then
        return "nil"
    elseif value_type == "string" then
        return "s:" .. value
    elseif value_type == "number" or value_type == "boolean" then
        return value_type .. ":" .. tostring(value)
    elseif value_type ~= "table" then
        return value_type .. ":" .. tostring(value)
    elseif depth > 24 then
        return "<depth>"
    elseif seen[value] then
        return "<cycle>"
    end

    seen[value] = true
    local keys = table.keys(value)

    table.sort(keys, function(left, right)
        return tostring(left) < tostring(right)
    end)

    local parts = {}

    for i = 1, #keys do
        local key = keys[i]
        parts[#parts + 1] = tostring(key) .. "=" .. live_visual.stable_value(value[key], depth + 1, seen)
    end

    seen[value] = nil

    return "{" .. table.concat(parts, ",") .. "}"
end

live_visual.item_signature = function(item)
    if not item then
        return "0"
    end

    local parts = {}

    for i = 1, #live_visual.signature_fields do
        local field = live_visual.signature_fields[i]
        parts[#parts + 1] = field .. "=" .. live_visual.stable_value(item[field], 0, {})
    end

    return table.concat(parts, "|")
end

local function shallow_copy(source)
    local copy = {}

    for key, value in pairs(source or {}) do
        copy[key] = value
    end

    return copy
end

local function visual_extension(player_unit)
    if not util.safe_unit_alive(player_unit) then
        return nil
    end

    return ScriptUnit.has_extension(player_unit, "visual_loadout_system")
end

-- A request made while a bot is being equipped belongs to that bot
local function schedule_reapply()
    local owner = live_visual.equipping

    if owner and owner ~= live_visual.local_record then
        owner.reapply_pending = true
        return
    end

    if not STATE.is_empty(_look_state) then
        _reapply_pending = true
        _reapply_requests = _reapply_requests + 1
    end
end

mod.npclook_schedule_reapply = schedule_reapply

-- The game nests dependent slots inside the item that owns them
-- Darktide: scripts/utilities/profile_utils.lua
local function find_visual_item_for_slot(visual_loadout, slot_name)
    if type(visual_loadout) ~= "table" or type(slot_name) ~= "string" then
        return nil
    end

    if type(visual_loadout[slot_name]) == "table" then
        return visual_loadout[slot_name], visual_loadout, slot_name,
            visual_loadout[slot_name], visual_loadout, slot_name
    end

    local seen_items = {}
    local seen_trees = {}
    local visit_item
    local visit_tree

    visit_tree = function(tree)
        if type(tree) ~= "table" or seen_trees[tree] then
            return nil
        end

        seen_trees[tree] = true

        -- Check direct children before descending into an unordered attachment tree.
        for key, attachment in pairs(tree) do
            if key == slot_name and type(attachment) == "table"
                and type(attachment.item) == "table" then
                return attachment.item, attachment, "item"
            end
        end

        for _, attachment in pairs(tree) do
            if type(attachment) == "table" then
                local item, owner, owner_key = visit_item(attachment.item)

                if item then
                    return item, owner, owner_key
                end

                item, owner, owner_key = visit_tree(attachment.children)

                if item then
                    return item, owner, owner_key
                end
            end
        end

        return nil
    end

    visit_item = function(item)
        if type(item) ~= "table" or seen_items[item] then
            return nil
        end

        seen_items[item] = true

        local found, owner, owner_key = visit_tree(item.attachments)

        if found then
            return found, owner, owner_key
        end

        return visit_tree(item.children)
    end

    for root_key, item in pairs(visual_loadout) do
        local found, owner, owner_key = visit_item(item)

        if found then
            return found, owner, owner_key, item, visual_loadout, root_key
        end
    end

    return nil
end

-- The game builds visual items afresh; the look's materials go back on them and on the items nested in them
local function copy_generated_material_metadata(source_item, visual_item)
    if type(source_item) ~= "table" or type(visual_item) ~= "table"
        or #MATERIALS.collect_generated_material_scopes(source_item) == 0 then
        return visual_item
    end

    local visited = {}
    local copy_item

    local function copy_tree(source_tree, target_tree)
        if type(source_tree) ~= "table" or type(target_tree) ~= "table" or visited[target_tree] then
            return
        end

        visited[target_tree] = true

        for key, source_attachment in pairs(source_tree) do
            local target_attachment = target_tree[key]

            if type(source_attachment) == "table" and type(target_attachment) == "table" then
                copy_item(source_attachment.item, target_attachment.item)
                copy_tree(source_attachment.children, target_attachment.children)
            end
        end
    end

    copy_item = function(source, target)
        if type(source) ~= "table" or type(target) ~= "table" or visited[target] then
            return
        end

        visited[target] = true

        if type(source.npclook_custom_material_overrides) == "table" then
            rawset(target, "npclook_generated", source.npclook_generated == true)
            rawset(target, "npclook_authored_material_overrides", source.npclook_authored_material_overrides)
            rawset(target, "npclook_custom_material_overrides", source.npclook_custom_material_overrides)
            rawset(target, "npclook_combined_material_overrides", source.npclook_combined_material_overrides)
            rawset(target, "npclook_material_signature", source.npclook_material_signature)
            rawset(target, "material_override_items", source.npclook_combined_material_overrides or source.material_override_items)
        end

        copy_tree(source.attachments, target.attachments)
        copy_tree(source.children, target.children)
    end

    copy_item(source_item, visual_item)

    return visual_item
end

-- Fields the game rebuilds on a visual item that the look set on its own item
local GENERATED_VISUAL_STATE_FIELDS = {
    "is_ui_item_preview",
    "hide_slots",
    "hide_slot_groups",
    "parent_slot_names",
    "material_override_apply_to_parent",
    "stabilize_neck",
    "voice_fx_preset",
    "event_in_parent_state_machine",
    "npclook_source_item_name",
    "npclook_opacity",
    "npclook_mesh_state",
    "npclook_mesh_signature",
}

local function generated_visual_value(value)
    return type(value) == "table" and shallow_copy(value) or value
end

local function apply_generated_visual_state(source_item, visual_item)
    if type(source_item) ~= "table" or source_item.npclook_generated ~= true
        or type(visual_item) ~= "table" then
        return visual_item
    end

    for i = 1, #GENERATED_VISUAL_STATE_FIELDS do
        local field = GENERATED_VISUAL_STATE_FIELDS[i]

        rawset(visual_item, field, generated_visual_value(source_item[field]))
    end

    -- The game raises a root piece's neck lock to the highest of its attached pieces (a collar), keep that
    local own_neck = tonumber(source_item.stabilize_neck)
    local combined_neck = tonumber(visual_item.gear and visual_item.gear.masterDataInstance
        and visual_item.gear.masterDataInstance.overrides
        and visual_item.gear.masterDataInstance.overrides.stabilize_neck)

    if combined_neck and (not own_neck or combined_neck > own_neck) then
        rawset(visual_item, "stabilize_neck", combined_neck)
    end

    rawset(visual_item, "npclook_generated", true)

    return visual_item
end

local function apply_generated_mask_state(source_item, visual_item)
    local state = type(source_item) == "table" and source_item.npclook_mask_state

    if type(visual_item) ~= "table" or type(state) ~= "table" then
        return visual_item
    end

    MASKS.configure_item(visual_item, state, true)
    rawset(visual_item, "npclook_mask_state", state)
    rawset(visual_item, "npclook_mask_signature", source_item.npclook_mask_signature)

    return visual_item
end

local function copy_generated_visual_tree_state(source_item, visual_item)
    local seen = {}
    local copy_item

    local function copy_tree(source_tree, visual_tree)
        if type(source_tree) ~= "table" or type(visual_tree) ~= "table" then
            return
        end

        for key, source_attachment in pairs(source_tree) do
            local visual_attachment = visual_tree[key]

            if type(source_attachment) == "table" and type(visual_attachment) == "table" then
                copy_item(source_attachment.item, visual_attachment.item)
                copy_tree(source_attachment.children, visual_attachment.children)
            end
        end
    end

    copy_item = function(source, visual)
        if type(source) ~= "table" or type(visual) ~= "table" then
            return
        end

        local visual_seen = seen[source]

        if visual_seen and visual_seen[visual] then
            return
        elseif not visual_seen then
            visual_seen = {}
            seen[source] = visual_seen
        end

        visual_seen[visual] = true

        for _, field in ipairs(LOOK.OVERRIDE_FIELDS) do
            local value = rawget(source, field)

            if value ~= nil then
                rawset(visual, field, LOOK.clone_value(value))
            end
        end

        apply_generated_visual_state(source, visual)
        apply_generated_mask_state(source, visual)
        copy_tree(source.attachments, visual.attachments)
        copy_tree(source.children, visual.children)
    end

    copy_item(source_item, visual_item)

    return visual_item
end

-- Keeps the generated overrides while ProfileUtils nests dependent slots
hook_method(ProfileUtils, "generate_visual_item", function(func, item)
    return LOOK.visual_item(item) or func(item)
end)

live_visual.loadout_has_generated_items = function(loadout)
    for _, item in pairs(loadout) do
        if type(item) == "table" and item.npclook_generated == true then
            return true
        end
    end

    return false
end

-- Preserve generated metadata on the visual items produced by ProfileUtils.
hook_method(ProfileUtils, "generate_visual_loadout", function(func, loadout, ...)
    local visual_loadout = func(loadout, ...)

    -- Portraits and UI characters without a look skip the tree walk.
    if type(loadout) == "table" and type(visual_loadout) == "table"
        and live_visual.loadout_has_generated_items(loadout) then
        for slot_name, source_item in pairs(loadout) do
            local visual_item, owner, owner_key, visual_root, root_owner, root_key =
                find_visual_item_for_slot(visual_loadout, slot_name)

            if visual_item and owner and owner_key then
                local copied_item = copy_generated_material_metadata(
                    source_item,
                    visual_item
                )

                copied_item = apply_generated_visual_state(source_item, copied_item)
                copied_item = apply_generated_mask_state(source_item, copied_item)

                if type(source_item) == "table" and type(copied_item) == "table"
                    and source_item.npclook_raw_unit == true then
                    local variant_state = RAW_UNITS.normalize_variant_state(
                        source_item.npclook_raw_variant_state,
                        source_item.name
                    )
                    rawset(copied_item, "npclook_raw_variant_state", variant_state)
                    rawset(copied_item, "npclook_raw_variant_signature", source_item.npclook_raw_variant_signature)
                end

                owner[owner_key] = copied_item

                -- A profile piece holding a generated one (the face holding changed hair) spawns through the look's path, so the nested piece gets its opacity and mesh edits
                if visual_root ~= visual_item and visual_root and root_owner and root_key then
                    visual_root = apply_generated_mask_state(source_item, visual_root)

                    if type(source_item) == "table" and source_item.npclook_generated == true then
                        rawset(visual_root, "npclook_generated", true)
                    end

                    root_owner[root_key] = visual_root
                end
            end
        end
    end

    return visual_loadout
end)

-- First-person units of a slot: its first-person root and everything spawned under it
local function first_person_units(slot)
    local marked = {}
    local attachments = slot.attachments_by_unit_1p or {}

    local function mark(unit)
        if unit and not marked[unit] then
            marked[unit] = true

            for _, child in ipairs(attachments[unit] or {}) do
                mark(child)
            end

            if util.safe_unit_alive(unit) then
                for _, child in ipairs(Unit.get_child_units(unit) or {}) do
                    mark(child)
                end
            end
        end
    end

    mark(slot.unit_1p)

    for parent in pairs(attachments) do
        mark(parent)
    end

    return marked
end

local function apply_item_visuals(slot, key, item, units, scoped_units, item_definitions, visibility_only)
    local first_person = first_person_units(slot)
    local units_3p, units_1p = {}, {}

    for _, unit in ipairs(units) do
        local list = first_person[unit] and units_1p or units_3p

        list[#list + 1] = unit
    end

    VISUALS.apply(slot.npclook_character or slot.parent_unit_3p, key, {
        units_3p = units_3p,
        units_1p = units_1p,
        opacity = item.npclook_opacity,
        mesh_units = scoped_units,
        mesh_state = item.npclook_mesh_state,
    }, item_definitions or item_cache(), visibility_only)
end

-- Hair and beard spawn inside the face, so their units are found by item name
local function nested_owners(slot, equipment)
    local owners = {}
    local names = {}

    for _, other in pairs(equipment or {}) do
        local item = type(other) == "table" and other.item

        if type(item) == "table" and item.name then
            names[item.name] = true
        end
    end

    for _, other in pairs(equipment or {}) do
        local item = type(other) == "table" and other.item

        if other ~= slot and not other.unit_3p and type(item) == "table" and item.npclook_generated == true and item.name then
            local others = table.clone(names)

            others[item.name] = nil

            local units = MESHES.owned_units({ slot }, item.name, others)

            if #units > 0 then
                owners[#owners + 1] = { item = item, units = units }
            end
        end
    end

    return owners
end

-- Slots can spawn in any order, so a nested item may only get its materials after equipping
local nested_materials_host = setmetatable({}, { __mode = "k" })

-- visibility_only redoes just what the visibility pass of the game shows again
live_visual.apply_slot_visuals = function(slot, equipment, item_definitions, visibility_only)
    local owners = nested_owners(slot, equipment)
    local nested_units = {}

    for _, owner in ipairs(owners) do
        for _, entry in ipairs(owner.units) do
            nested_units[entry.unit] = true
        end
    end

    local item = slot.item

    if type(item) == "table" and item.npclook_generated == true then
        local units = {}

        for _, unit in ipairs(live_visual.capture_slot_units(slot)) do
            if not nested_units[unit] then
                units[#units + 1] = unit
            end
        end

        -- The slot's own item keeps the full scope, older looks reached nested pieces through it
        apply_item_visuals(slot, slot, item, units, MESHES.slot_scoped_units(slot, item.name), item_definitions, visibility_only)
    else
        VISUALS.remove(slot.npclook_character or slot.parent_unit_3p, slot)
    end

    for _, owner in ipairs(owners) do
        local units = {}
        local full = not visibility_only or nested_materials_host[owner.item] ~= slot.unit_3p

        for i, entry in ipairs(owner.units) do
            units[i] = entry.unit
        end

        apply_item_visuals(slot, owner.item, owner.item, units, owner.units, item_definitions, not full)
        nested_materials_host[owner.item] = slot.unit_3p
    end
end

local function apply_custom_materials_to_slot(slot, item)
    return MATERIALS.apply_generated_material_scopes_to_slot(
        slot,
        item,
        item_cache() or {},
        nil,
        "normal slot " .. tostring(slot and slot.name or item and item.name or "unknown")
    )
end

-- A throw here reaches the cosmetic component, which drops the piece
local function spawn_generated_item(func, self, slot, unit_3p, unit_1p, attach_settings, mission, equipment, scopes)
    func(self, slot, unit_3p, unit_1p, attach_settings, mission, equipment)
    MATERIALS.set_generated_material_scope_lists(scopes, true)
end

-- Darktide: scripts/extension_systems/visual_loadout/equipment_component.lua
hook_method(EquipmentComponent, "_spawn_player_item_units", function(func, self, slot, unit_3p, unit_1p, attach_settings, mission, equipment)
    local item = slot.item

    if not item or item.npclook_generated ~= true then
        return func(self, slot, unit_3p, unit_1p, attach_settings, mission, equipment)
    end

    local scopes = MATERIALS.collect_generated_material_scopes(item)

    MATERIALS.set_generated_material_scope_lists(scopes, false)

    local ok, err = pcall(spawn_generated_item, func, self, slot, unit_3p, unit_1p, attach_settings, mission, equipment, scopes)

    if not ok then
        MATERIALS.set_generated_material_scope_lists(scopes, true)
        error(err, 0)
    end

    if item.npclook_raw_unit == true then
        RAW_UNITS.apply_variants_to_slot(slot, item)
    end

    if #scopes > 0 then
        apply_custom_materials_to_slot(slot, item)
    end

    live_visual.apply_slot_visuals(slot, equipment, attach_settings.item_definitions, false)
end)

-- -- Darktide: scripts/extension_systems/visual_loadout/player_unit_visual_loadout_extension.lua
-- hook_method(PlayerUnitVisualLoadoutExtension, "resolve_gear_sound", function(func, self, sound_alias, ...)
--     local footstep, has_husk_event = COSMETICS.footstep_event(self, sound_alias)
--
--     if footstep then
--         return true, footstep, has_husk_event
--     end
--
--     return func(self, sound_alias, ...)
-- end)

-- Dialogue and emotes animate the face this returns
-- Darktide: scripts/extension_systems/visual_loadout/player_unit_visual_loadout_extension.lua
hook_method(PlayerUnitVisualLoadoutExtension, "unit_3p_from_slot", function(func, self, slot_name)
    return COSMETICS.shown_unit(self, slot_name) or func(self, slot_name)
end)

-- A new character (spawn, respawn, hub to mission) takes its look once its extensions are in
-- Darktide: scripts/extension_systems/visual_loadout/player_unit_visual_loadout_extension.lua
hook_method(PlayerUnitVisualLoadoutExtension, "extensions_ready", function(func, self, world, unit)
    func(self, world, unit)
    live_visual.character_ready(self._player, unit)
end)

-- The look goes with the character, before the game unequips its slots
-- Darktide: scripts/extension_systems/visual_loadout/player_unit_visual_loadout_extension.lua
hook_method(PlayerUnitVisualLoadoutExtension, "destroy", function(func, self, ...)
    COSMETICS.clear(self, false)
    live_visual.character_gone(self._unit)

    return func(self, ...)
end)

live_visual.capture_slot_units = function(slot)
    if not slot then
        return {}
    end

    local seen = {}
    local ordered = {}
    local protected = {}
    local attachment_maps = {
        slot.attachments_by_unit_3p or {},
        slot.attachments_by_unit_1p or {},
    }

    if slot.parent_unit_3p then
        protected[slot.parent_unit_3p] = true
    end

    if slot.parent_unit_1p then
        protected[slot.parent_unit_1p] = true
    end

    if slot.owner_unit_3p then
        protected[slot.owner_unit_3p] = true
    end

    if slot.use_existing_unit_3p and slot.unit_3p then
        protected[slot.unit_3p] = true
    end

    local function mapped_children(unit)
        local children = {}

        for i = 1, #attachment_maps do
            local mapped = attachment_maps[i][unit]

            if type(mapped) == "table" then
                for _, child in pairs(mapped) do
                    children[#children + 1] = child
                end
            end
        end

        return children
    end

    local function visit(unit)
        if not unit or protected[unit] or seen[unit] then
            return
        end

        seen[unit] = true

        for _, child in pairs(mapped_children(unit)) do
            if child ~= unit then
                visit(child)
            end
        end

        local ok_children, child_units = false, nil

        if util.safe_unit_alive(unit) then
            ok_children, child_units = pcall(Unit.get_child_units, unit)
        end

        if ok_children and type(child_units) == "table" then
            for _, child in pairs(child_units) do
                if child ~= unit then
                    visit(child)
                end
            end
        end

        ordered[#ordered + 1] = unit
    end

    if not slot.use_existing_unit_3p then
        visit(slot.unit_3p)
    end

    visit(slot.unit_1p)

    for i = 1, #attachment_maps do
        for parent, children in pairs(attachment_maps[i]) do
            visit(parent)

            if type(children) == "table" then
                for _, child in pairs(children) do
                    visit(child)
                end
            end
        end
    end

    return ordered
end

local HEAD_MASK_SOURCE_SLOTS = { "slot_gear_head", "slot_body_face" }
local UPPER_MASK_SOURCE_SLOTS = { "slot_gear_upperbody", "slot_body_torso" }
local LOWER_MASK_SOURCE_SLOTS = { "slot_gear_lowerbody", "slot_body_legs" }

-- The visibility pass applies masks in no set order and reads body masks from gear only
live_visual.EXPLICIT_MASKS = {
    { field = "mask_hair_item", sources = HEAD_MASK_SOURCE_SLOTS, target = "slot_body_face", shows = "slot_body_hair" },
    { field = "mask_facial_hair_item", sources = HEAD_MASK_SOURCE_SLOTS, target = "slot_body_face", shows = "slot_body_face_hair" },
    { field = "mask_face_item", sources = HEAD_MASK_SOURCE_SLOTS, target = "slot_body_face" },
    { field = "mask_face_accessory_item", sources = HEAD_MASK_SOURCE_SLOTS, target = "slot_body_face" },
    { field = "hide_eyebrows", sources = HEAD_MASK_SOURCE_SLOTS, target = "slot_body_face", group = "eyebrows" },
    { field = "mask_torso_item", sources = UPPER_MASK_SOURCE_SLOTS, target = "slot_body_torso", shows = "slot_body_torso" },
    { field = "mask_arms_item", sources = UPPER_MASK_SOURCE_SLOTS, target = "slot_body_arms", shows = "slot_body_arms", first_person = true },
    { field = "mask_legs_item", sources = LOWER_MASK_SOURCE_SLOTS, target = "slot_body_legs", shows = "slot_body_legs" },
}

-- A body slot's unit, or the unit another piece spawned for it (hair and beard spawn inside the face)
local function equipment_slot_unit(equipment, wanted_slot, side)
    local direct_slot = equipment[wanted_slot]
    local direct_unit = direct_slot and direct_slot["unit_" .. side]

    if direct_unit and Unit.alive(direct_unit) then
        return direct_unit, direct_slot
    end

    local lookup_key = "attachment_id_lookup_" .. side

    for _, slot in pairs(equipment) do
        local lookup = slot[lookup_key]
        local attachment_unit = lookup and lookup[wanted_slot]

        if attachment_unit and Unit.alive(attachment_unit) then
            return attachment_unit, slot
        end
    end
end

local function explicit_mask_value(equipment, slot_names, field)
    for i = 1, #slot_names do
        local slot = equipment[slot_names[i]]
        local state = slot and slot.item and slot.item.npclook_mask_state
        local value = state and state.fields and state.fields[field]

        if value ~= nil then
            return value
        end
    end
end

local function show_masked_slot(equipment, slot_name, side)
    local unit, slot = equipment_slot_unit(equipment, slot_name, side)

    if not unit then
        return
    end

    Unit.set_unit_visibility(unit, true, true)
    Unit.flow_event(unit, "lua_visible")

    if slot["unit_" .. side] == unit then
        slot["hidden_" .. side] = false
    end
end

-- After the game's pass on the shown equipment
live_visual.apply_explicit_masks = function(equipment, item_definitions, unit_3p, unit_1p, first_person_mode)
    local side = first_person_mode and "1p" or "3p"
    local parent_unit = first_person_mode and unit_1p or unit_3p

    for _, mask in ipairs(live_visual.EXPLICIT_MASKS) do
        local value = (mask.first_person or not first_person_mode)
            and explicit_mask_value(equipment, mask.sources, mask.field)

        if value ~= nil then
            if mask.shows then
                show_masked_slot(equipment, mask.shows, side)
            end

            local target = equipment_slot_unit(equipment, mask.target, side)

            if target and mask.group then
                if Unit.has_visibility_group(target, mask.group) then
                    Unit.set_visibility(target, mask.group, not value, true)
                end
            elseif target then
                local mask_item = MASKS.configured_value(mask.field, value)

                if type(mask_item) == "string" and mask_item ~= "" and rawget(item_definitions, mask_item) then
                    VisualLoadoutCustomization.apply_material_override_item(target, parent_unit, false, mask_item, false, item_definitions)
                end
            end
        end
    end
end

live_visual.equipment_has_generated_items = function(equipment)
    for _, slot in pairs(equipment or {}) do
        local item = type(slot) == "table" and slot.item

        if type(item) == "table" and item.npclook_generated == true then
            return true
        end
    end

    return false
end

-- The pass shows everything again, redo opacity and hidden meshes
local function apply_equipment_visual_state(equipment, item_definitions)
    for _, slot in pairs(equipment or {}) do
        if type(slot) == "table" and slot.unit_3p then
            live_visual.apply_slot_visuals(slot, equipment, item_definitions, true)
        end
    end
end

-- The game's pass, then the look's masks, opacity and hidden meshes it reset
live_visual.visibility_pass = function(func, equipment, wielded_slot, unit_3p, unit_1p, first_person_mode, item_definitions)
    func(equipment, wielded_slot, unit_3p, unit_1p, first_person_mode, item_definitions)

    if live_visual.equipment_has_generated_items(equipment) then
        live_visual.apply_explicit_masks(equipment, item_definitions, unit_3p, unit_1p, first_person_mode)
        apply_equipment_visual_state(equipment, item_definitions)
    end
end

-- Darktide: scripts/extension_systems/visual_loadout/equipment_component.lua
hook_method(EquipmentComponent, "update_item_visibility", function(
        func,
        equipment,
        wielded_slot,
        unit_3p,
        unit_1p,
        first_person_mode,
        item_definitions)
    local shown, cosmetics = COSMETICS.begin_pass(equipment, first_person_mode)

    live_visual.visibility_pass(func, shown, wielded_slot, unit_3p, unit_1p, first_person_mode, item_definitions)

    if cosmetics then
        COSMETICS.end_pass(cosmetics)
    end

    -- The pass showed the character and everything linked to it again
    VISUALS.reapply(unit_3p)
end)

live_visual.FadeSystem = require("scripts/extension_systems/fade/fade_system")

-- The engine fade rewrites the dither of everything linked to the character when the camera comes close or leaves
-- Darktide: scripts/extension_systems/fade/fade_system.lua
hook_method(live_visual.FadeSystem, "update", function(func, self, context, dt, t, ...)
    func(self, context, dt, t, ...)

    if not VISUALS.active() then
        return
    end

    local player = Managers.player and Managers.player:local_player(1)
    local camera_manager = Managers.state.camera

    if player and camera_manager then
        VISUALS.update_fade(camera_manager:camera_position(player.viewport_name))
    end
end)

hook_method(live_visual.FadeSystem, "set_min_fade", function(func, self, unit, min_fade)
    func(self, unit, min_fade)
    VISUALS.set_min_fade(unit, min_fade)
end)

live_visual.generate_loadout = function(loadout)
    -- The game nests the items itself and can throw on item data it does not expect
    local ok, visual_loadout = pcall(ProfileUtils.generate_visual_loadout, loadout)

    if not ok then
        return nil, visual_loadout
    end

    return visual_loadout or {}
end

local function build_errors_text(errors)
    local parts = {}

    for _, slot_name in ipairs(SLOTS.ORDER) do
        if errors[slot_name] then
            parts[#parts + 1] = string.format("%s: %s", slot_name, errors[slot_name])
        end
    end

    return table.concat(parts, "; ")
end

-- Look settings a raw unit's visual item (a fresh game instance) takes from the look item
local LOOK_ITEM_FIELDS = {
    "npclook_raw_variant_state",
    "npclook_raw_variant_signature",
    "npclook_mask_state",
    "npclook_mask_signature",
    "npclook_mesh_state",
    "npclook_mesh_signature",
    "npclook_opacity",
    "npclook_authored_material_overrides",
    "npclook_combined_material_overrides",
    "npclook_custom_material_overrides",
    "npclook_material_signature",
}

-- Look items are cached and shared between characters, so the signature and body go on a copy
local function plan_item(desired_item, source_item, signature)
    local item = setmetatable({}, getmetatable(desired_item))

    for key, value in pairs(desired_item) do
        rawset(item, key, value)
    end

    if source_item and source_item ~= desired_item then
        for _, field in ipairs(LOOK_ITEM_FIELDS) do
            rawset(item, field, source_item[field])
        end

        rawset(item, "material_override_items", source_item.npclook_combined_material_overrides or item.material_override_items)
        MESHES.add_package_dependencies(item, item.npclook_mesh_state, item_cache())
    end

    rawset(item, "npclook_source_item_name", desired_item.npclook_source_item_name or desired_item.name)
    rawset(item, "is_ui_item_preview", true)
    rawset(item, "npclook_generated", true)
    rawset(item, "npclook_visual_signature", signature)

    return item
end

-- The packages of the deform load with every piece that bends to it
local function bend_to_body(item, body_profile)
    rawset(item, "npclook_body_profile", body_profile)
    rawset(item, "npclook_body_deform_items",
        { live_visual.body.wrap_deform_item_name(body_profile.archetype, body_profile.npclook_body_type) })
end

live_visual.plan_for = function(profile, state)
    local resolved = LOOK.resolve(profile, state)
    local desired_visual, desired_error = live_visual.generate_loadout(resolved.loadout)
    local original_visual, original_error = live_visual.generate_loadout(profile.loadout or {})

    if not desired_visual or not original_visual then
        return nil, loc("error_visual_apply", tostring(desired_error or original_error))
    end

    local breed_name = profile_breed_name(profile)
    local extras, extra_errors = EXTRAS.pieces(resolved.extras, breed_name)
    local plan = {
        loadout = resolved.loadout,
        hidden = {},
        desired = {},
        extras = extras,
        -- character = { footstep = resolved.footstep },
        errors = resolved.errors,
    }
    local body_type = resolved.body_type
    local body_profile = body_type and { archetype = profile.archetype, npclook_body_type = body_type } or nil

    if body_type then
        for i = 1, #extras do
            bend_to_body(extras[i].item, body_profile)
            extras[i].signature = extras[i].signature .. "|body:" .. body_type
        end
    end

    for id, extra_error in pairs(extra_errors or {}) do
        plan.errors = plan.errors or {}
        plan.errors[id] = extra_error
    end

    for _, slot_name in ipairs(SLOTS.ORDER) do
        local desired_item = desired_visual[slot_name]
        local desired_signature = live_visual.item_signature(desired_item)

        -- With a body type every piece is the look's so it bends to that body
        if body_type and desired_item then
            desired_signature = desired_signature .. "|body:" .. body_type
        end

        if STATE.overrides_slot(state, slot_name)
            or desired_signature ~= live_visual.item_signature(original_visual[slot_name]) then
            plan.hidden[slot_name] = true

            if desired_item then
                local item = plan_item(desired_item, resolved.loadout[slot_name], desired_signature)

                if body_profile then
                    bend_to_body(item, body_profile)
                end

                plan.desired[slot_name] = item
            end
        end
    end

    return plan
end

-- Reused until the look or the profile pieces change
live_visual.build_plan = function(player, record)
    local profile = profile_of(player)

    if not profile then
        return nil, loc("error_local_player_not_ready")
    elseif not item_cache() then
        return nil, loc("error_master_cache_not_ready")
    end

    local signature = LOOK.signature(profile, record.state)

    if record.plan and record.plan_signature == signature then
        return record.plan
    end

    local plan, plan_error = live_visual.plan_for(profile, record.state)

    record.plan = plan
    record.plan_signature = plan and signature or nil

    return plan, plan_error
end

local function invalidate_plan(record)
    record.plan = nil
    record.plan_signature = nil
end

-- Returns ok, error, still loading, pieces equipped, pieces failed
live_visual.equip_all = function(player, record)
    local player_unit = player_unit_of(player)
    local ext = visual_extension(player_unit)

    if not ext then
        return false, loc("error_visual_extension_missing"), false, 0, 0
    end

    if record.unit ~= player_unit then
        invalidate_plan(record)
        record.unit = player_unit
    end

    local plan, plan_error = live_visual.build_plan(player, record)

    if not plan then
        return false, plan_error, false, 0, 1
    end

    live_visual.equipping = record

    local ok, changed, failed, sync_error, loading = COSMETICS.sync(ext, COSMETICS.extension_host(ext), plan)

    live_visual.equipping = nil

    return ok and not plan.errors, sync_error or plan.errors and build_errors_text(plan.errors), loading, changed, failed
end

live_visual.matches = function(player, record)
    local ext = visual_extension(player_unit_of(player))
    local plan = record.plan

    if not ext then
        return false, loc("error_visual_extension_missing")
    elseif not plan then
        return false, loc("error_local_visual_not_ready")
    end

    local matched, key = COSMETICS.matches(ext, plan)

    if matched then
        return true
    elseif plan.desired[key] then
        return false, loc("error_expected_item", key, plan.desired[key].name)
    end

    return false, loc("error_local_visual_not_ready")
end

-- Profile was never touched, nothing to wait for
local function direct_restore(player)
    COSMETICS.clear(visual_extension(player_unit_of(player)), true)
    invalidate_plan(live_visual.local_record)
end

-- Returns ok, error, still loading
local function push_look()
    local player = get_local_player()

    if not player then
        return false, loc("error_no_local_player"), false
    end

    local ok, err, loading = live_visual.equip_all(player, live_visual.local_record)

    if loading then
        return true, nil, true
    elseif ok then
        ok, err = live_visual.matches(player, live_visual.local_record)
    end

    if ok then
        local profile = profile_of(player)
        local archetype = profile and profile.archetype

        _look_state.character_id = profile and profile.character_id or _look_state.character_id
        _look_state.breed = type(archetype) == "table" and archetype.breed or _look_state.breed
        mod.npclook_refresh_portrait()
    end

    return ok, err, false
end

local function invalidate_live_plan()
    invalidate_plan(live_visual.local_record)
end

local function repair_visual_after_state_restore()
    invalidate_live_plan()

    local ok, err, loading = push_look()

    if not ok and not loading then
        schedule_reapply()
    end

    return ok, err
end

-- Companion owners

function live_visual.owners.unbind_unit(owner)
    if owner.unit ~= nil then
        COSMETICS.clear(visual_extension(owner.unit), true)
    end

    invalidate_plan(owner)
    owner.unit = nil
end

-- A failure is reported once and not retried, a look that is still loading stays pending
function live_visual.owners.equip(owner)
    local ok, err, loading, equipped, failed = live_visual.equip_all(owner.player, owner)

    owner.reapply_pending = false
    owner.loading = loading

    if ok or loading then
        util.report_once(owner, "reported_error", nil)
    else
        util.report_once(owner, "reported_error", tostring(err or loc("generic_unknown_error")), function(message)
            mod:warning("Companion look failed: %s", message)
        end)
    end

    return ok, err, loading, equipped, failed
end

function live_visual.owners.apply(player, state)
    local owners = live_visual.owners
    local player_unit = player_unit_of(player)

    if not player then
        return false, loc("error_no_target_player")
    elseif player == get_local_player() or player_unit ~= nil and player_unit == live_visual.local_record.unit then
        return false, loc("error_target_is_local_player")
    elseif not visual_extension(player_unit) then
        return false, loc("error_visual_extension_missing")
    end

    local validated, err = LOOK.validate(state, profile_of(player), false)

    if not validated then
        return false, err
    end

    local owner = owners.by_player[player]

    if not owner then
        owner = { player = player }
        owners.by_player[player] = owner
        owners.count = owners.count + 1
    end

    owner.state = validated

    return owners.equip(owner)
end

function live_visual.owners.clear(player)
    local owners = live_visual.owners
    local owner = player and owners.by_player[player]

    if not owner then
        return true
    end

    owners.unbind_unit(owner)
    owners.by_player[player] = nil
    owners.count = math.max(owners.count - 1, 0)

    return true
end

function live_visual.owners.release_all()
    local players = table.keys(live_visual.owners.by_player)

    for i = 1, #players do
        live_visual.owners.clear(players[i])
    end

    table.clear(live_visual.owners.by_player)
    live_visual.owners.count = 0
end

-- Owners waiting for a new character or for packages take their look once the game can spawn it
function live_visual.owners.update()
    local owners = live_visual.owners

    if not owners.due or not (_game_state_ready and gameplay_time_manager() and item_cache()) then
        return
    end

    owners.due = false

    for player, owner in pairs(owners.by_player) do
        if owner.reapply_pending and visual_extension(player_unit_of(player)) and owners.equip(owner)
            and STATE.is_empty(owner.state) then
            -- A cleared bot is vanilla again
            owners.clear(player)
        end
    end
end

function live_visual.owners.packages_ready()
    for _, owner in pairs(live_visual.owners.by_player) do
        if owner.loading then
            owner.reapply_pending = true
            live_visual.owners.due = true
        end
    end
end

live_visual.character_ready = function(player, unit)
    local owner = live_visual.owners.by_player[player]

    if owner then
        invalidate_plan(owner)
        owner.unit = nil
        owner.reapply_pending = true
        live_visual.owners.due = true
    elseif player and player == get_local_player() then
        invalidate_live_plan()
        live_visual.local_record.unit = nil
        schedule_reapply()
    end
end

-- The component went with the character; the record forgets the unit
live_visual.character_gone = function(unit)
    local record = live_visual.local_record

    if record.unit == unit then
        invalidate_live_plan()
        record.unit = nil
    end

    for _, owner in pairs(live_visual.owners.by_player) do
        if owner.unit == unit then
            invalidate_plan(owner)
            owner.unit = nil
        end
    end
end

mod.npclook_item_cache = item_cache
mod.npclook_item_definition = item_definition

function mod.npclook_item_cache_version()
    return _master_items_cache_version
end


-- Player presets

local PLAYER_PRESETS = mod.npclook_module("npclook_presets").new({
    mod = mod,
    disk = _disk,
    loc = loc,
    has_look_code_prefix = CODES.has_prefix,
})

PLAYER_PRESETS.initialize()

local function profile_matches_active_character(profile)
    local local_profile = profile_of(get_local_player())
    local character_id = local_profile and local_profile.character_id or _look_state.character_id

    return character_id and profile
        and (profile.npclook_character_id or profile.character_id) == character_id
end

-- The code of a look as worn by this character
mod.npclook_export_code = function(state)
    local profile = profile_of(get_local_player())

    return CODES.encode(LOOK.export_state(profile, state or _look_state), CODES.metadata(profile))
end

live_visual.has_active_look = function()
    return not STATE.is_empty(_look_state)
end

live_visual.clear_look_intent = function()
    _reapply_pending = false
    util.report_once(_runtime_reports, "reapply", nil)
    STATE.clear(_look_state)
    _look_state.character_id = nil
    _look_state.breed = nil
    invalidate_live_plan()
end

live_visual.clear_foreign_active_look = function(character_id)
    if not live_visual.has_active_look() then
        return true
    end

    local active_character_id = _look_state.character_id ~= nil and tostring(_look_state.character_id) or nil

    if active_character_id and active_character_id == (character_id ~= nil and tostring(character_id) or nil) then
        return true
    end

    live_visual.clear_look_intent()
    mod.npclook_refresh_portrait()

    return true
end

-- An unchanged look returns the same copy, so views that edit it later (pose props) keep their edits
live_visual.profile_with_look = function(profile, state)
    if type(profile) ~= "table" then
        return profile
    end

    local source_profile = profile.npclook_source_profile or profile

    if STATE.is_empty(state) then
        return source_profile
    end

    local signature = LOOK.signature(source_profile, state)

    if profile.npclook_active_look_signature == signature then
        return profile
    end

    local plan, plan_error = live_visual.plan_for(source_profile, state)

    if not plan then
        mod:warning("Look on a UI character: %s", tostring(plan_error))

        return source_profile
    end

    -- The UI spawns the profile itself; the cosmetic component puts the plan on once the character is in
    local copy = shallow_copy(source_profile)

    copy.npclook_plan = plan
    copy.npclook_source_profile = source_profile
    copy.npclook_active_look_signature = signature

    return copy
end

live_visual.preset_looks = {}

live_visual.invalidate_loadout_profile_cache = function()
    table.clear(live_visual.preset_looks)
end

-- Decoded once per preset code; a code that does not load is reported once
live_visual.decoded_profile_look = function(preset)
    local name = preset and preset.name
    local code = preset and preset.code

    if type(name) ~= "string" or type(code) ~= "string" or not item_cache() then
        return nil
    end

    local cached = live_visual.preset_looks[name]

    if not cached or cached.code ~= code then
        local state, err = CODES.decode(code)

        cached = { code = code, state = state }
        live_visual.preset_looks[name] = cached

        if not state then
            mod:warning("Could not prepare pinned preset %s for a UI character: %s", name, tostring(err))
        end
    end

    return cached.state
end

local LOADOUT_PRESETS = mod.npclook_module("npclook_loadout_presets").new({
    mod = mod,
    loc = loc,
    preset_store = PLAYER_PRESETS,
    get_local_player = get_local_player,
    has_active_look = live_visual.has_active_look,
    active_look_character_id = function()
        return _look_state.character_id ~= nil and tostring(_look_state.character_id) or nil
    end,
    clear_foreign_look = live_visual.clear_foreign_active_look,
    reset_look = function()
        local ok, _, changed = mod.npclook_reset_all()

        return ok == true, ok == true and nil or loc("error_slot_restore"), changed ~= false
    end,
    import_code = function(code)
        return mod.npclook_import_code(code)
    end,
    game_ready = function()
        local player = get_local_player()
        local player_unit = player and player_unit_of(player)

        return _game_state_ready and visual_extension(player_unit) ~= nil
    end,
    invalidate_profile_cache = live_visual.invalidate_loadout_profile_cache,
    hook_method = hook_method,
    button_visible = function()
        return mod:get("loadout_button_visible") ~= false
    end,
    button_position = function()
        return mod:get("loadout_button_x"), mod:get("loadout_button_y")
    end,
})

live_visual.profile_with_active_look = function(profile)
    return live_visual.profile_with_look(profile, _look_state)
end

live_visual.profile_with_selected_look = function(profile)
    if type(profile) ~= "table" then
        return profile
    end

    -- Companion mods decorate their own profiles.
    if profile.npclook_external_look == true then
        return profile
    end

    local source_profile = profile.npclook_source_profile or profile
    -- View-owned copies keep later loadout edits (pose props) while the look is unchanged
    local target = profile.npclook_keep_loadout == true and profile or source_profile
    local selection, preset = LOADOUT_PRESETS.profile_selection(source_profile)

    if selection == "default" then
        return source_profile
    elseif selection == "preset" then
        local state = live_visual.decoded_profile_look(preset)

        return state and live_visual.profile_with_look(target, state) or source_profile
    elseif profile_matches_active_character(source_profile) then
        return live_visual.profile_with_active_look(target)
    end

    return source_profile
end

-- Cosmetics previews swap in a placeholder character id
live_visual.view_profile_with_selected_look = function(profile, player)
    local local_player = get_local_player()

    if type(profile) ~= "table" or not local_player or player ~= local_player then
        return profile
    end

    local real_profile = profile_of(local_player)
    local character_id = real_profile and real_profile.character_id

    if character_id == nil then
        return profile
    end

    local source_profile = profile.npclook_source_profile or profile

    source_profile.npclook_character_id = character_id
    profile.npclook_character_id = character_id

    local decorated = live_visual.profile_with_selected_look(profile)

    if decorated ~= source_profile then
        decorated.npclook_keep_loadout = true
    end

    return decorated
end

live_visual.studio_profile_loader_reference_prefix = "UICharacterProfilePackageLoader_NPCLookStudioPreviewView"
live_visual._studio_loader_guard_fallback_reported = false

live_visual.studio_preview_package_cache = function(package_manager)
    local cache = rawget(mod, "npclook_studio_preview_package_cache")

    if type(cache) ~= "table" then
        cache = {
            manager = package_manager,
            package_ids = {},
            reported_errors = {},
        }
        rawset(mod, "npclook_studio_preview_package_cache", cache)
    elseif cache.manager ~= package_manager then
        cache.manager = package_manager
        cache.package_ids = {}
        cache.reported_errors = {}
    else
        cache.package_ids = type(cache.package_ids) == "table" and cache.package_ids or {}
        cache.reported_errors = type(cache.reported_errors) == "table" and cache.reported_errors or {}
    end

    return cache
end

live_visual.is_studio_profile_loader = function(profile_loader)
    local reference_name = profile_loader and profile_loader._reference_name
    local prefix = live_visual.studio_profile_loader_reference_prefix

    return type(reference_name) == "string"
        and string.sub(reference_name, 1, #prefix) == prefix
end

-- Unloading the last reference while a preview unit still uses the package crashes the game
-- Darktide: scripts/managers/ui/ui_character_profile_package_loader.lua
hook_module(
    "scripts/managers/ui/ui_character_profile_package_loader",
    "_unload_packages",
    function(func, self, packages_to_unload)
        if not live_visual.is_studio_profile_loader(self)
            or type(packages_to_unload) ~= "table"
            or #packages_to_unload == 0 then
            return func(self, packages_to_unload)
        end

        local package_manager = Managers.package
        local load_call_data = package_manager and package_manager._load_call_data

        if not package_manager or type(load_call_data) ~= "table" then
            -- Nothing else is known to hold these packages, so they stay loaded
            table.clear(packages_to_unload)

            if not live_visual._studio_loader_guard_fallback_reported then
                live_visual._studio_loader_guard_fallback_reported = true
                mod:warning("Studio package release guard retained native loader packages because PackageManager ownership data was unavailable.")
            end

            return
        end

        local cache = live_visual.studio_preview_package_cache(package_manager)
        local retained_ids = cache.package_ids
        local duplicate_ids = {}

        for i = 1, #packages_to_unload do
            local load_id = packages_to_unload[i]
            local load_data = load_call_data[load_id]
            local package_name = load_data and load_data.package_name

            if package_name then
                local retained_id = retained_ids[package_name]
                local retained_data = retained_id and load_call_data[retained_id]
                local retained_is_valid = retained_id == load_id
                    or (retained_data and retained_data.package_name == package_name)

                if retained_is_valid then
                    if retained_id ~= load_id then
                        duplicate_ids[#duplicate_ids + 1] = load_id
                    end
                else
                    retained_ids[package_name] = load_id
                end
            end
        end

        table.clear(packages_to_unload)

        if #duplicate_ids > 0 then
            return func(self, duplicate_ids)
        end
    end
)

-- Darktide: scripts/utilities/player_character_body.lua
hook_module("scripts/utilities/player_character_body", "body_wrap_deform_item_name", function(func, profile)
    local body_type = profile and profile.npclook_body_type

    if body_type then
        return live_visual.body.wrap_deform_item_name(profile.archetype, body_type)
    end

    return func(profile)
end)

-- Darktide: scripts/managers/ui/ui_profile_spawner.lua
hook_module("scripts/managers/ui/ui_profile_spawner", "spawn_profile", function(func, self, profile, ...)
    if self._reference_name ~= "NPCLookStudioPreviewView" then
        profile = live_visual.profile_with_selected_look(profile)
    end

    return func(self, profile, ...)
end)

-- Darktide: scripts/ui/views/inventory_background_view/inventory_background_view.lua
hook_module(
    "scripts/ui/views/inventory_background_view/inventory_background_view",
    "_spawn_profile",
    function(func, self, profile, ...)
        if self._preview_player == get_local_player() then
            profile = live_visual.profile_with_selected_look(profile)
        end

        return func(self, profile, ...)
    end
)

-- Darktide: scripts/ui/views/inventory_cosmetics_view/inventory_cosmetics_view.lua
hook_module("scripts/ui/views/inventory_cosmetics_view/inventory_cosmetics_view", "init", function(func, self, settings, context)
    func(self, settings, context)

    self._presentation_profile = live_visual.view_profile_with_selected_look(
        self._presentation_profile,
        self._preview_player
    )
end)

-- Darktide: scripts/ui/views/cosmetics_inspect_view/cosmetics_inspect_view.lua
hook_module("scripts/ui/views/cosmetics_inspect_view/cosmetics_inspect_view", "init", function(func, self, settings, context)
    func(self, settings, context)

    self._gear_profile = live_visual.view_profile_with_selected_look(self._gear_profile, self._preview_player)
end)

-- Darktide: scripts/ui/portrait_ui.lua
hook_module("scripts/ui/portrait_ui", "load_profile_portrait", function(func, self, profile, ...)
    profile = live_visual.profile_with_selected_look(profile)

    return func(self, profile, ...)
end)

-- Darktide: scripts/ui/portrait_ui.lua
hook_module("scripts/ui/portrait_ui", "profile_updated", function(func, self, profile, ...)
    profile = live_visual.profile_with_selected_look(profile)

    return func(self, profile, ...)
end)

-- The plan rides on the profile copy, so the same plan is synced once
live_visual.sync_ui_look = function(profile_spawner)
    local spawn_data = profile_spawner._character_spawn_data
    local plan = spawn_data and spawn_data.is_ready and spawn_data.profile.npclook_plan

    if not plan or profile_spawner._npclook_synced_plan == plan then
        return
    end

    local ok, _, _, sync_error, loading = COSMETICS.sync(profile_spawner, COSMETICS.ui_host(profile_spawner), plan)

    if not loading then
        profile_spawner._npclook_synced_plan = plan
        live_visual.set_ui_face_state_machine(profile_spawner)
        util.report_once(profile_spawner, "_npclook_reported", not ok and tostring(sync_error) or nil, function(message)
            mod:warning("Look on a UI character: %s", message)
        end)
    end
end

-- Darktide: scripts/managers/ui/ui_profile_spawner.lua
hook_module("scripts/managers/ui/ui_profile_spawner", "update", function(func, self, ...)
    func(self, ...)
    live_visual.sync_ui_look(self)
end)

-- Previews pose the face through the face slot; a look face takes the same state machine and events

local function ui_look_face(profile_spawner)
    return COSMETICS.shown_unit(profile_spawner, "slot_body_face")
end

live_visual.set_ui_face_state_machine = function(profile_spawner)
    local face = ui_look_face(profile_spawner)
    local key = profile_spawner._npclook_face_state_machine_key
    local name = face and key and COSMETICS.piece(profile_spawner, "slot_body_face").item[key]

    if name and name ~= "" then
        Unit.set_animation_state_machine(face, name)
    end
end

-- Darktide: scripts/managers/ui/ui_profile_spawner.lua
hook_module("scripts/managers/ui/ui_profile_spawner", "unit_3p_from_slot", function(func, self, slot_id)
    return COSMETICS.shown_unit(self, slot_id) or func(self, slot_id)
end)

-- Darktide: scripts/managers/ui/ui_profile_spawner.lua
hook_module("scripts/managers/ui/ui_profile_spawner", "assign_face_state_machine", function(func, self, key)
    func(self, key)
    self._npclook_face_state_machine_key = key
    live_visual.set_ui_face_state_machine(self)
end)

-- Darktide: scripts/managers/ui/ui_profile_spawner.lua
hook_module("scripts/managers/ui/ui_profile_spawner", "assign_face_animation_event", function(func, self, event_name)
    func(self, event_name)

    local face = event_name and ui_look_face(self)

    if face and Unit.has_animation_state_machine(face) then
        if Unit.has_animation_event(face, "no_anim") then
            Unit.animation_event(face, "no_anim")
        end

        if Unit.has_animation_event(face, event_name) then
            Unit.animation_event(face, event_name)
        end
    end
end)

-- A UI character counts as spawned once its look is on
-- Darktide: scripts/managers/ui/ui_profile_spawner.lua
hook_module("scripts/managers/ui/ui_profile_spawner", "spawned", function(func, self, ...)
    local spawned = func(self, ...)
    local spawn_data = self._character_spawn_data
    local plan = spawn_data and spawn_data.profile.npclook_plan

    return spawned and (not plan or self._npclook_synced_plan == plan)
end)

local function clear_ui_look(profile_spawner)
    profile_spawner._npclook_synced_plan = nil
    COSMETICS.clear(profile_spawner, false)
end

-- Darktide: scripts/managers/ui/ui_profile_spawner.lua
hook_module("scripts/managers/ui/ui_profile_spawner", "_despawn_current_character_profile", function(func, self, ...)
    clear_ui_look(self)

    return func(self, ...)
end)

-- Darktide: scripts/managers/ui/ui_profile_spawner.lua
hook_module("scripts/managers/ui/ui_profile_spawner", "destroy", function(func, self, ...)
    clear_ui_look(self)

    return func(self, ...)
end)

-- Since 1.13 the spawner spawns MasterItems entries by name, and raw units are registered under their own name so they would keep spawning themselves
-- Darktide: scripts/foundation/managers/unit_spawner/unit_spawner_manager.lua
hook_method(UnitSpawnerManager, "spawn_unit", function(func, self, unit_or_item_name, ...)
    local cache = type(unit_or_item_name) == "string" and MasterItems.get_cached() or nil
    local item = cache and rawget(cache, unit_or_item_name)

    if type(item) ~= "table" or item.npclook_raw_unit ~= true or item.base_unit ~= unit_or_item_name then
        return func(self, unit_or_item_name, ...)
    end

    local unit = World.spawn_unit_ex(self._world, unit_or_item_name, nil, ...)

    Unit.set_data(unit, "unit_name", unit_or_item_name)

    return unit
end)

-- Look pieces and extras go before the character
hook_method(UnitSpawnerManager, "mark_for_deletion", function(func, self, unit, ...)
    VISUALS.forget(unit)

    return func(self, unit, ...)
end)

local ScriptWorld = require("scripts/foundation/utilities/script_world")

-- Moved pieces that bend with the body take the character's pose right before their world renders
hook_method(ScriptWorld, "render", function(func, world)
    if COSMETICS.has_drivers() then
        COSMETICS.update_drivers(world)
    end

    return func(world)
end)

mod.npclook_refresh_portrait = function()
    local player = get_local_player()
    local profile = profile_of(player)
    local ui_manager = Managers.ui

    if profile and ui_manager and type(ui_manager.event_player_profile_character_appearance_update) == "function" then
        ui_manager:event_player_profile_character_appearance_update(profile)
    end
end

mod.npclook_inspect_item = function(item_name)
    local item, normalized_item_name = item_definition(item_name)
    item_name = normalized_item_name or item_name

    if not item then
        return nil
    end

    local variant_families = {}

    for _, family in ipairs(item.npclook_raw_variant_families or {}) do
        local options = {}

        for _, option in ipairs(family.options or {}) do
            options[#options + 1] = {
                name = tostring(type(option) == "table" and option.name or option),
            }
        end

        variant_families[#variant_families + 1] = {
            name = tostring(family.name or "variant"),
            options = options,
        }
    end

    local visibility_groups = {}

    for _, group in ipairs(item.npclook_raw_visibility_groups or {}) do
        visibility_groups[#visibility_groups + 1] = tostring(type(group) == "table" and group.name or group)
    end

    return {
        name = item_name,
        slots = item.slots,
        hide_slots = item.hide_slots,
        base_unit = item.base_unit,
        variant_families = variant_families,
        visibility_groups = visibility_groups,
        mesh_count = item.npclook_raw_mesh_count,
        estimated_variant_combinations = item.npclook_raw_estimated_variant_combinations,
        unit_category = item.npclook_raw_category_label,
        package_source = item.npclook_raw_package_source_label,
        package_name = item.npclook_raw_package,
        package_members = item.npclook_raw_package_members,
        package_count = item.npclook_raw_package_count,
        membership_count = item.npclook_raw_membership_count,
        variant_parse_failure = item.npclook_raw_variant_parse_failure,
    }
end

mod.npclook_state_snapshot = function()
    return STATE.clone(_look_state)
end

mod.npclook_refresh_look = function()
    if not get_local_player() then
        return false, loc("error_no_local_player")
    end

    return push_look()
end

mod.npclook_reset_all = function()
    local player = get_local_player()

    if not player then
        return false, loc("error_no_local_player")
    end

    -- Pins reconcile on sync, vanilla needs no restore
    if not live_visual.has_active_look()
        and not _reapply_pending
        and not COSMETICS.for_owner(visual_extension(player_unit_of(player))) then
        return true, nil, false
    end

    live_visual.clear_look_intent()
    direct_restore(player)
    mod.npclook_refresh_portrait()

    return true, nil, true
end

-- Applies a look to the local character. When it cannot be applied the previous look stays
mod.npclook_commit_state = function(state)
    local player = get_local_player()

    if not player then
        return false, loc("error_no_local_player")
    end

    local validated, validate_error = LOOK.validate(state, profile_of(player), true)

    if not validated then
        return false, validate_error
    end

    -- The same look is only pushed again when the character does not show it
    if STATE.same(validated, _look_state) then
        if live_visual.matches(player, live_visual.local_record) then
            return true
        end

        local ok, push_error = push_look()

        return ok, push_error
    end

    local previous = STATE.clone(_look_state)

    STATE.restore(_look_state, validated)

    local ok, push_error = push_look()

    if ok then
        _reapply_pending = false
        util.report_once(_runtime_reports, "reapply", nil)

        return true
    end

    STATE.restore(_look_state, previous)
    repair_visual_after_state_restore()

    return false, loc("error_visual_apply", tostring(push_error or loc("generic_unknown_error")))
end

mod.npclook_import_code = function(code)
    local state, count_or_error = CODES.decode(code)

    if not state then
        return false, count_or_error
    end

    local ok, err = mod.npclook_commit_state(state)

    if not ok then
        return false, err
    end

    return true, count_or_error
end

-- What the Studio takes from the runtime
mod.npclook_runtime = {
    live_visual = live_visual,
    look_state = _look_state,
    player_presets = PLAYER_PRESETS,
    loadout_presets = LOADOUT_PRESETS,
    item_cache = item_cache,
    item_definition = item_definition,
    item_cache_version = function()
        return _master_items_cache_version, _raw_unit_revision
    end,
    get_local_player = get_local_player,
    player_unit_of = player_unit_of,
    profile_of = profile_of,
    profile_breed_name = profile_breed_name,
    shallow_copy = shallow_copy,
}

STUDIO = mod.npclook_module("npclook_studio")

-- Lifecycle and reapply

-- A failure is reported once and not retried
local function run_reapply()
    local player = get_local_player()

    -- No character yet: its extensions_ready asks again
    if not visual_extension(player and player_unit_of(player)) then
        _reapply_pending = false
        return
    end

    local requests = _reapply_requests
    local ok, err = push_look()

    -- A request made during the push (a raw unit moved to the extras) runs on the next update
    _reapply_pending = _reapply_requests ~= requests

    util.report_once(_runtime_reports, "reapply", not ok and tostring(err) or nil, function(message)
        mod:warning("Could not apply the look: %s", message)
    end)
end

-- Companion mod API (Pilgrimage). States are plain copies; pass them back unchanged

mod.npclook_api_version = 1

mod.npclook_current_state = function()
    local state = STATE.clone(_look_state)

    state.character_id = _look_state.character_id
    state.breed = _look_state.breed

    return state
end

-- Returns the look, the number of slots it sets and its metadata, or nil and an error
mod.npclook_decode_look = function(code)
    return CODES.decode(code)
end

mod.npclook_add_look_to_loadout = function(source_loadout, state)
    if type(source_loadout) ~= "table" or not item_cache() then
        return source_loadout
    end

    local profile = { loadout = source_loadout }
    local validated = LOOK.validate(state or _look_state, profile, false)

    return validated and LOOK.resolve(profile, validated).loadout or source_loadout
end

-- Marked profiles keep their look; the local look and loadout pins skip them
mod.npclook_profile_with_look = function(profile, state)
    if type(profile) ~= "table" or not item_cache() then
        return profile
    end

    local source_profile = profile.npclook_source_profile or profile
    local validated = LOOK.validate(state or _look_state, source_profile, false)
    local decorated = validated and live_visual.profile_with_look(source_profile, validated) or source_profile

    if decorated == source_profile then
        decorated = shallow_copy(source_profile)
        decorated.npclook_source_profile = source_profile
    end

    decorated.npclook_external_look = true

    return decorated
end

-- A look that is still loading counts as accepted and finishes on its own
mod.npclook_apply_active_look_to_bot_unit = function(player, state)
    local ok, err, packages_loading, equipped, failed = live_visual.owners.apply(player, state or _look_state)

    return ok or packages_loading == true, err, packages_loading == true, equipped or 0, failed or 0
end

mod.npclook_apply_active_look_to_player = function(player)
    if player ~= nil and player == get_local_player() then
        local ok, err, packages_loading = push_look()

        return ok, err, packages_loading == true, 0, 0
    end

    return mod.npclook_apply_active_look_to_bot_unit(player, nil)
end

mod.npclook_clear_bot_look = function(player)
    return live_visual.owners.clear(player)
end

mod.update = function(dt)
    dt = math.max(tonumber(dt) or 0, 0)

    if PACKAGES.update(dt) then
        schedule_reapply()
        live_visual.owners.packages_ready()
    end

    LOADOUT_PRESETS.update(dt)
    live_visual.owners.update()

    if _reapply_pending and _game_state_ready and gameplay_time_manager() ~= nil then
        run_reapply()
    end
end

mod.on_setting_changed = function(setting_id)
    if setting_id == "localized_names" then
        STUDIO.refresh_localized_names()
    end

    if setting_id == "loadout_button_visible" or setting_id == "loadout_button_x"
        or setting_id == "loadout_button_y" then
        LOADOUT_PRESETS.settings_changed()
    end
end

mod.on_game_state_changed = function(status, state_name)
    local ui_manager = Managers.ui

    if ui_manager then
        STUDIO.close_views(ui_manager)
    end

    STUDIO.finish_session()

    -- StateGameplay exits after the local unit is already gone
    if status == "exit" and state_name == "StateGameplay" then
        _game_state_ready = false
        live_visual.owners.release_all()
        COSMETICS.prune()
        VISUALS.prune()

        if live_visual.has_active_look() then
            _reapply_pending = true
        end

        return
    end

    if state_name ~= "GameplayStateRun" then
        return
    end

    _game_state_ready = status == "enter"

    if type(LOADOUT_PRESETS.game_state_changed) == "function" then
        LOADOUT_PRESETS.game_state_changed(status, state_name)
    end

    if _game_state_ready then
        schedule_reapply()
    else
        live_visual.owners.release_all()
        COSMETICS.clear(visual_extension(live_visual.local_record.unit), false)
        invalidate_live_plan()
        live_visual.local_record.unit = nil

        if live_visual.has_active_look() then
            _reapply_pending = true
        end
    end
end

local function shut_down()
    local function shutdown_step(label, fn, ...)
        if type(fn) ~= "function" then
            return true
        end

        local ok, err = pcall(fn, ...)

        if not ok then
            mod:warning("Shutdown step failed (%s): %s", tostring(label), tostring(err))
        end

        return ok
    end

    if rawget(mod, "npclook_instance_generation") == INSTANCE_GENERATION then
        rawset(mod, "npclook_instance_generation", INSTANCE_GENERATION + 1)
    end

    local player = get_local_player()
    local ui_manager = Managers.ui

    if ui_manager then
        shutdown_step("close Studio views", STUDIO.close_views, ui_manager)
    end

    shutdown_step("finish Studio session", STUDIO.finish_session)
    shutdown_step("restore companion looks", live_visual.owners.release_all)

    if player then
        shutdown_step("restore live look", direct_restore, player)
    end

    shutdown_step("restore remaining looks", COSMETICS.clear_all, true)
    shutdown_step("stop loadout presets", LOADOUT_PRESETS.shutdown)
    shutdown_step("clear raw units", RAW_UNITS.release_all)

    invalidate_live_plan()
    STATE.clear(_look_state)
    _look_state.character_id = nil
    _look_state.breed = nil
    table.clear(_runtime_reports)
    shutdown_step("refresh portrait", mod.npclook_refresh_portrait)

    live_visual.local_record.unit = nil
    _reapply_pending = false
end

mod.on_unload = function(exit_game)
    if not exit_game then
        shut_down()
    end
end
