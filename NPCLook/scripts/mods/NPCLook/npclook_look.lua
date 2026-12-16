local mod = get_mod("NPCLook")
local util = mod.npclook_module("npclook_util")
local SLOTS = mod.npclook_module("npclook_slots")
local STATE = mod.npclook_module("npclook_state")
local BODY = mod.npclook_module("npclook_body")
-- local FOOTSTEPS = mod.npclook_module("npclook_footsteps")
local RAW_UNITS = mod.npclook_module("npclook_raw_units")
local MASKS = mod.npclook_module("npclook_masks")
local MESHES = mod.npclook_module("npclook_meshes")
local MATERIALS = mod.npclook_module("npclook_materials")
local TRANSFORMS = mod.npclook_module("npclook_transforms")
local PACKAGES = mod.npclook_module("npclook_packages")
local EXTRAS = mod.npclook_module("npclook_extras")
local MasterItems = require("scripts/backend/master_items")
local ItemSlotSettings = require("scripts/settings/item/item_slot_settings")
local loc = util.localize

-- Every scene builds from here, so a look shows the same everywhere
local Look = {}

local ITEM_CACHE_LIMIT = 96
local TREE_DEPTH_LIMIT = 24

local function item_cache()
    return mod.npclook_item_cache()
end

local function item_definition(item_name)
    return mod.npclook_item_definition(item_name)
end

local function shallow_copy(source)
    local copy = {}

    for key, value in pairs(source or {}) do
        copy[key] = value
    end

    return copy
end

local function item_name_of(value)
    return type(value) == "table" and value.name or type(value) == "string" and value or nil
end

-- Generated items

-- Fields the visual loadout rebuild would otherwise reset from the master item
Look.OVERRIDE_FIELDS = {
    "hide_slots",
    "hide_slot_groups",
    "parent_slot_names",
    "mask_hair_item",
    "mask_facial_hair_item",
    "mask_hair_override",
    "mask_face_item",
    "mask_face_accessory_item",
    "hide_eyebrows",
    "hide_beard",
    "mask_torso_item",
    "mask_arms_item",
    "mask_legs_item",
    "material_override_apply_to_parent",
    "stabilize_neck",
    "voice_fx_preset",
    "event_in_parent_state_machine",
}

function Look.clone_value(value, seen)
    if type(value) ~= "table" then
        return value
    end

    seen = seen or {}

    if seen[value] then
        return seen[value]
    end

    local copy = {}
    seen[value] = copy

    for key, child in pairs(value) do
        copy[key] = Look.clone_value(child, seen)
    end

    return copy
end

local clone_tree

-- Authored hide rules stay unless a mask setting takes over the slot they hide
local function configure_item(item, slot_name, definitions, cloned, depth, mask_state, mute_parent_events)
    local authored_parents = item.parent_slot_names

    item.slots = slot_name and { slot_name } or {}
    item.hide_slot_groups = {}
    item.parent_slot_names = type(authored_parents) == "table" and shallow_copy(authored_parents) or {}
    item.hide_slots = MASKS.filtered_hide_slots(item.hide_slots, mask_state)
    MASKS.configure_item(item, mask_state, slot_name ~= nil)
    item.voice_fx_preset = false

    if mute_parent_events or item.npclook_raw_unit == true then
        item.event_in_parent_state_machine = false
    end

    if slot_name and slot_name ~= "slot_gear_material_override_decal"
        and not EXTRAS.is_parent_material_item(slot_name, item, authored_parents) then
        item.material_override_apply_to_parent = false
    end

    item.npclook_generated = true

    if item.npclook_raw_unit ~= true then
        item.is_ui_item_preview = true
    end

    if type(item.attachments) == "table" then
        item.attachments = clone_tree(item.attachments, definitions, cloned, depth + 1, mask_state, mute_parent_events)
    end

    if type(item.children) == "table" then
        item.children = clone_tree(item.children, definitions, cloned, depth + 1, mask_state, mute_parent_events)
    end
end

local function clone_attached_item(reference, definitions, cloned, depth, mask_state, mute_parent_events)
    local source = type(reference) == "string" and rawget(definitions, reference) or reference

    if type(source) ~= "table" then
        return reference
    end

    local key = type(reference) == "string" and reference or source.name or source

    if cloned[key] == false then
        error(string.format("attachment cycle at %s", tostring(source.name or "<inline>")))
    elseif cloned[key] then
        return cloned[key]
    end

    cloned[key] = false

    local copy = shallow_copy(source)

    configure_item(copy, nil, definitions, cloned, depth, mask_state, mute_parent_events)
    cloned[key] = copy

    return copy
end

clone_tree = function(tree, definitions, cloned, depth, mask_state, mute_parent_events)
    if depth > TREE_DEPTH_LIMIT then
        error(string.format("attachments deeper than %d levels", TREE_DEPTH_LIMIT))
    end

    local copy = {}

    for key, value in pairs(tree) do
        if type(value) == "table" then
            local entry = shallow_copy(value)

            if value.item ~= nil then
                entry.item = clone_attached_item(value.item, definitions, cloned, depth, mask_state, mute_parent_events)
            end

            if type(value.children) == "table" then
                entry.children = clone_tree(value.children, definitions, cloned, depth + 1, mask_state, mute_parent_events)
            end

            copy[key] = entry
        else
            copy[key] = value
        end
    end

    return copy
end

-- The visual loadout rebuilds root items from their gear, so the overrides have to live there too
local function persist_overrides(item)
    local gear = item.gear
    local master_data = type(gear) == "table" and gear.masterDataInstance

    if type(master_data) ~= "table" then
        return
    end

    local overrides = shallow_copy(type(master_data.overrides) == "table" and master_data.overrides or nil)

    for _, field in ipairs(Look.OVERRIDE_FIELDS) do
        local value = rawget(item, field)

        if value ~= nil then
            overrides[field] = Look.clone_value(value)
        end
    end

    master_data.overrides = overrides
end

local instance_counter = 0

-- A mutable copy of the master item; NPC items and items the UI builder rejects go through the gear path
local function mutable_item(master_item, slot_name, item_name)
    if master_item.npclook_raw_unit == true then
        local item = shallow_copy(master_item)

        item.npclook_raw_definition = nil

        return item
    end

    local ok, item = pcall(MasterItems.get_ui_item_instance, master_item)

    if ok and item then
        return item
    end

    instance_counter = instance_counter + 1

    local gear = { masterDataInstance = { id = item_name } }
    local ok_instance, instance = pcall(MasterItems.get_item_instance, gear, string.format("npclook_%d_%s", instance_counter, slot_name))

    if not ok_instance or not instance then
        return nil, tostring(instance)
    end

    local ok_preview, preview = pcall(MasterItems.create_preview_item_instance, instance)

    return ok_preview and preview or nil, not ok_preview and tostring(preview) or nil
end

local function build_item(slot_name, item_name, slot)
    local cache = item_cache()
    local master_item = item_definition(item_name)

    if not master_item then
        return nil, loc("error_missing_item", tostring(item_name))
    elseif util.item_is_2d(master_item, item_name) then
        return nil, loc("error_visual_slot_unavailable")
    end

    local item, item_error = mutable_item(master_item, slot_name, item_name)

    if not item then
        return nil, loc("error_visual_apply", tostring(item_error))
    end

    local raw_unit = master_item.npclook_raw_unit == true
    local masks = MASKS.normalize_state(slot.masks, item_name, MASKS.available_fields(master_item, cache, slot_name))
    local cloned = {}

    if item.name then
        cloned[item.name] = false
    end

    -- Item data from the game can hold attachment cycles
    local ok, configure_error = pcall(configure_item, item, slot_name, cache, cloned, 0, masks, raw_unit)

    if not ok then
        return nil, loc("error_visual_apply", tostring(configure_error))
    end

    MASKS.configure_effective_item(item, master_item, cache, slot_name, masks)
    persist_overrides(item)

    item.npclook_source_item_name = item_name
    item.npclook_raw_variant_state = RAW_UNITS.normalize_variant_state(slot.variants, item_name)
    item.npclook_raw_variant_signature = RAW_UNITS.variant_signature(item.npclook_raw_variant_state)
    item.npclook_mask_state = masks
    item.npclook_mask_signature = MASKS.signature(masks)
    item.npclook_opacity = util.normalize_opacity(slot.opacity)
    item.npclook_mesh_state = MESHES.normalize_state(slot.meshes, item_name)
    item.npclook_mesh_signature = MESHES.signature(item.npclook_mesh_state)
    MESHES.add_package_dependencies(item, item.npclook_mesh_state, cache)

    local materials = MATERIALS.normalize_materials(slot.materials)

    if #materials > 0 then
        local authored = type(item.material_override_items) == "table" and table.clone(item.material_override_items) or {}
        local combined = table.clone(authored)

        for i = 1, #materials do
            combined[#combined + 1] = MATERIALS.material_item_name(materials[i])
        end

        item.npclook_authored_material_overrides = authored
        item.npclook_custom_material_overrides = materials
        item.npclook_combined_material_overrides = combined
        item.material_override_items = combined
        item.npclook_material_signature = table.concat(materials, "\31")
    end

    local _, dependency_error = PACKAGES.item_dependencies(item, cache, nil)

    if dependency_error then
        return nil, loc("error_package_dependencies", tostring(dependency_error))
    end

    return item
end

-- Shared by every scene, so generated items are never changed after they are built
local items = {}
local item_order = {}
local items_for_cache

function Look.clear_items()
    table.clear(items)
    table.clear(item_order)
    items_for_cache = nil
end

local function slot_values(state, slot_name)
    return {
        materials = state.materials[slot_name],
        variants = state.variants[slot_name],
        masks = state.masks[slot_name],
        opacity = state.opacity[slot_name],
        meshes = state.meshes[slot_name],
    }
end

local function slot_key(slot_name, item_name, slot)
    return table.concat({
        slot_name,
        item_name,
        MATERIALS.material_list_signature(slot.materials),
        RAW_UNITS.variant_signature(slot.variants),
        MASKS.signature(slot.masks),
        tostring(util.normalize_opacity(slot.opacity)),
        MESHES.signature(slot.meshes),
    }, "\30")
end

function Look.slot_item(state, slot_name, item_name)
    local cache = item_cache()

    if cache ~= items_for_cache then
        Look.clear_items()
        items_for_cache = cache
    end

    local slot = slot_values(state, slot_name)
    local key = slot_key(slot_name, item_name, slot)
    local item = items[key]

    if item then
        for i = #item_order, 1, -1 do
            if item_order[i] == key then
                table.remove(item_order, i)
                break
            end
        end

        item_order[#item_order + 1] = key

        return item
    end

    local built, err = build_item(slot_name, item_name, slot)

    if not built then
        return nil, err
    end

    items[key] = built
    item_order[#item_order + 1] = key

    if #item_order > ITEM_CACHE_LIMIT then
        items[table.remove(item_order, 1)] = nil
    end

    return built
end

-- Same test as ProfileUtils.generate_visual_item
local function has_visual_base(item)
    if type(item.base_unit) == "string" and item.base_unit ~= "" then
        return true
    end

    for _, base_unit in pairs(type(item.breed_base_unit) == "table" and item.breed_base_unit or {}) do
        if base_unit ~= "" then
            return true
        end
    end

    return false
end

-- Nesting dependent slots writes into the gear, so it gets its own copy
function Look.visual_item(item)
    if type(item) ~= "table" or item.npclook_generated ~= true or item.gear_id == nil or not has_visual_base(item) then
        return nil
    end

    local gear = item.gear

    if type(gear) ~= "table" or type(gear.masterDataInstance) ~= "table" then
        return nil
    end

    return {
        item = item,
        gear = table.clone_instance(gear),
        item_id = item.gear_id,
    }
end

-- Loadout

-- A normal slot gets a generated item when the look sets or changes it
function Look.slot_overridden(state, slot_name)
    return state.applied[slot_name] ~= nil
        or state.materials[slot_name] ~= nil
        or state.masks[slot_name] ~= nil
        or state.meshes[slot_name] ~= nil
        or util.normalize_opacity(state.opacity[slot_name]) ~= util.opacity_default
end

-- Raw units outside the character and weapon folders spawn as extras, the profile slot only hides

local function profile_item_name(profile, slot_name)
    local loadout = profile and profile.loadout

    return item_name_of(loadout and loadout[slot_name])
end

-- A piece that cant be built keeps the profile piece
function Look.loadout(source_loadout, state)
    local loadout = shallow_copy(source_loadout)
    local errors

    for _, slot_name in ipairs(SLOTS.ORDER) do
        if state.suppressed[slot_name] or state.empty[slot_name] then
            loadout[slot_name] = nil
        elseif Look.slot_overridden(state, slot_name) then
            local item_name = state.applied[slot_name] or item_name_of(source_loadout[slot_name])
            local item, err

            if item_name then
                item, err = Look.slot_item(state, slot_name, item_name)
            end

            if item then
                loadout[slot_name] = item
            elseif err then
                errors = errors or {}
                errors[slot_name] = err
            end
        end
    end

    return loadout, errors
end

local function breed_name(profile)
    local archetype = profile and profile.archetype

    return archetype and archetype.breed
end

-- Changes when the look or the profile pieces it builds on change
function Look.signature(profile, state)
    local parts = {
        tostring(profile and profile.character_id or ""),
        tostring(breed_name(profile) or ""),
        tostring(mod.npclook_item_cache_version() or ""),
    }

    for _, slot_name in ipairs(SLOTS.ORDER) do
        local item = profile and profile.loadout and profile.loadout[slot_name]

        parts[#parts + 1] = tostring(item_name_of(item) or "") .. "#" .. tostring(type(item) == "table" and item.gear_id or "")
    end

    parts[#parts + 1] = STATE.signature(state)

    return table.concat(parts, "\31")
end

-- loadout: the look's loadout. extras: the planned extra pieces
function Look.resolve(profile, state)
    local source_loadout = profile and profile.loadout or {}
    local full_loadout, errors = Look.loadout(source_loadout, state)
    local loadout = shallow_copy(full_loadout)

    -- Raw props spawn as extra pieces on their slot's node
    for slot_name in pairs(full_loadout) do
        if EXTRAS.prop_slot(state, slot_name) then
            loadout[slot_name] = nil
        end
    end

    return {
        loadout = loadout,
        extras = EXTRAS.plan(full_loadout, state),
        body_type = state.body_type,
        -- footstep = state.footstep,
        errors = errors,
    }
end

-- Validation

local function item_parent_slots(slot_name, item)
    local settings = ItemSlotSettings[slot_name]

    return settings and settings.forced_parent_slot_names or item.parent_slot_names
end

-- Dependent slots nest under their parent when the game builds the visual loadout, a loop there never ends
function Look.has_attachment_cycle(source_loadout, state, breed)
    local visual = {}

    local function add(slot_name, value)
        local item = type(value) == "string" and item_definition(value) or value

        if util.item_has_visual_base(item, breed) then
            visual[slot_name] = item
        end
    end

    for slot_name, item in pairs(source_loadout or {}) do
        add(slot_name, item)
    end

    for slot_name, item_name in pairs(state.applied) do
        if SLOTS.valid(slot_name) then
            add(slot_name, item_name)
        end
    end

    for slot_name in pairs(state.suppressed) do
        visual[slot_name] = nil
    end

    for slot_name in pairs(state.empty) do
        visual[slot_name] = nil
    end

    local hidden = {}

    for _, item in pairs(visual) do
        for _, slot_name in ipairs(item.hide_slots or {}) do
            hidden[slot_name] = true
        end
    end

    for slot_name in pairs(hidden) do
        visual[slot_name] = nil
    end

    local visiting, visited = {}, {}

    local function loops(slot_name)
        if visiting[slot_name] then
            return true
        elseif visited[slot_name] or not visual[slot_name] then
            return false
        end

        visiting[slot_name] = true

        for _, parent in ipairs(item_parent_slots(slot_name, visual[slot_name]) or {}) do
            if visual[parent] and loops(parent) then
                return true
            end
        end

        visiting[slot_name] = nil
        visited[slot_name] = true

        return false
    end

    for slot_name in pairs(visual) do
        if loops(slot_name) then
            return true
        end
    end

    return false
end

local function prune_variants(variant, item)
    local metadata = RAW_UNITS.variant_metadata(item)
    local families, groups = {}, {}

    for _, family in ipairs(metadata and metadata.variant_families or {}) do
        local options = {}

        for _, option in ipairs(family.options or {}) do
            options[tostring(type(option) == "table" and option.name or option)] = true
        end

        families[tostring(family.name or "")] = options
    end

    for _, group in ipairs(metadata and metadata.visibility_groups or {}) do
        groups[tostring(type(group) == "table" and group.name or group)] = true
    end

    for family, option in pairs(variant.families) do
        if not (families[family] and families[family][option]) then
            variant.families[family] = nil
        end
    end

    for group in pairs(variant.visibility) do
        if not groups[group] then
            variant.visibility[group] = nil
        end
    end
end

-- strict rejects the look on a bad slot or piece, otherwise they are left out
function Look.validate(state, profile, strict)
    local cache = item_cache()

    if not cache then
        return nil, loc("error_master_cache_not_ready")
    end

    local breed = breed_name(profile)
    local result = STATE.new()
    local problem

    local function reject(message)
        problem = problem or message
    end

    for id, anchor in pairs(state.extra_anchors or {}) do
        if STATE.is_extra_id(id) and SLOTS.valid(anchor) then
            result.extra_anchors[id] = anchor
            result.extra_transforms[id] = TRANSFORMS.normalize(state.extra_transforms and state.extra_transforms[id])
        else
            reject(loc("error_invalid_slot_value", tostring(id)))
        end
    end

    if #STATE.extra_ids(result) > STATE.EXTRA_LIMIT then
        return nil, loc("error_code_too_many")
    end

    for slot_name, item_name in pairs(state.applied or {}) do
        local item, normalized = item_definition(item_name)
        local extra = STATE.is_extra(result, slot_name)

        if not STATE.valid_slot(result, slot_name) then
            reject(loc("error_invalid_slot_value", tostring(slot_name)))
        elseif not item then
            reject(loc("error_missing_item", tostring(item_name)))
        elseif util.item_is_2d(item, item_name)
            or extra and item.npclook_raw_unit ~= true and not util.item_has_visual_base(item, breed) then
            reject(loc("error_visual_slot_unavailable"))
        else
            result.applied[slot_name] = normalized or item_name
        end
    end

    for _, field in ipairs({ "suppressed", "empty" }) do
        for slot_name, value in pairs(state[field] or {}) do
            if value ~= true then
                -- Old states could carry false entries
            elseif STATE.valid_slot(result, slot_name) then
                result.applied[slot_name] = nil
                result.suppressed[slot_name] = nil
                result.empty[slot_name] = nil
                result[field][slot_name] = true
            else
                reject(loc(field == "suppressed" and "error_invalid_hidden_slot" or "error_invalid_empty_slot", tostring(slot_name)))
            end
        end
    end

    if strict and problem then
        return nil, problem
    end

    -- Masks and mesh edits may sit on the profile piece of a normal slot
    local function worn_item_name(slot_name)
        return result.applied[slot_name]
            or SLOTS.valid(slot_name) and not result.empty[slot_name] and profile_item_name(profile, slot_name)
            or nil
    end

    result.materials = MATERIALS.clone_material_map(state.materials)

    for slot_name, value in pairs(util.clone_opacity_map(state.opacity)) do
        if STATE.valid_slot(result, slot_name) then
            result.opacity[slot_name] = value
        elseif strict then
            return nil, loc("error_invalid_slot_value", tostring(slot_name))
        end
    end

    for slot_name, value in pairs(RAW_UNITS.clone_variant_map(state.variants)) do
        local item_name = result.applied[slot_name]
        local item = item_name and item_definition(item_name)

        if item and item.npclook_raw_unit == true and value.item_name == item_name then
            prune_variants(value, item)
            result.variants[slot_name] = value
        end
    end

    for slot_name, value in pairs(MASKS.clone_map(state.masks)) do
        local item_name = SLOTS.valid(slot_name) and worn_item_name(slot_name)
        local item = item_name and value.item_name == item_name and item_definition(item_name)

        if item then
            local mask = MASKS.normalize_state(value, item_name, MASKS.available_fields(item, cache, slot_name))

            for field, field_value in pairs(mask.fields) do
                if not MASKS.option_matches(field, field_value, item, cache, slot_name) then
                    mask = nil
                    break
                end
            end

            result.masks[slot_name] = mask and next(mask.fields) and mask or nil
        end
    end

    for slot_name, value in pairs(MESHES.clone_map(state.meshes)) do
        if STATE.valid_slot(result, slot_name) and value.item_name == worn_item_name(slot_name) then
            result.meshes[slot_name] = value
        end
    end

    result.body_type = BODY.normalize(state.body_type)

    -- result.footstep = FOOTSTEPS.normalize(state.footstep)

    if Look.has_attachment_cycle(profile and profile.loadout, result, breed) then
        return nil, loc("feedback_preview_attachment_cycle")
    end

    return result
end

-- Every normal slot spelled out, so the look comes out the same on another character
function Look.export_state(profile, state)
    local result = STATE.clone(state)
    local visual_loadout = profile and profile.visual_loadout

    for _, slot_name in ipairs(SLOTS.ORDER) do
        if not result.suppressed[slot_name] and not result.empty[slot_name] and not result.applied[slot_name] then
            local item_name = profile_item_name(profile, slot_name)
                or item_name_of(type(visual_loadout) == "table" and visual_loadout[slot_name])

            if item_name and item_name ~= "" then
                result.applied[slot_name] = item_name
            else
                result.empty[slot_name] = true
            end
        end
    end

    for _, id in ipairs(STATE.extra_ids(result)) do
        if not result.applied[id] and not result.suppressed[id] then
            result.empty[id] = true
        end
    end

    return result
end

return Look
