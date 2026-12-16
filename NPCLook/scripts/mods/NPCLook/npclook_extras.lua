local mod = get_mod("NPCLook")
local util = mod.npclook_module("npclook_util")
local STATE = mod.npclook_module("npclook_state")
local SLOTS = mod.npclook_module("npclook_slots")
local RAW_UNITS = mod.npclook_module("npclook_raw_units")
local MESHES = mod.npclook_module("npclook_meshes")
local MATERIALS = mod.npclook_module("npclook_materials")
local TRANSFORMS = mod.npclook_module("npclook_transforms")
local ItemSlotSettings = require("scripts/settings/item/item_slot_settings")
local loc = util.localize
local normalize_opacity = util.normalize_opacity
local normalize_transform = TRANSFORMS.normalize
local transform_signature = TRANSFORMS.signature
local normalize_attach_node = TRANSFORMS.normalize_attach_node

-- Extra pieces as data: which extras a look has, the node each one hangs from, and the item each one spawns

local Extras = {}

local ANCHOR_ATTACH_NODE_BY_SLOT = {
    slot_gear_head = "j_head",
    slot_body_face = "j_head",
    slot_body_hair = "j_head",
    slot_body_hair_color = "j_head",
    slot_body_face_hair = "j_head",
    slot_body_face_hair_color = "j_head",
    slot_body_face_tattoo = "j_head",
    slot_body_face_scar = "j_head",
    slot_body_face_makeup = "j_head",
    slot_body_eye_color = "j_head",
    slot_body_eye_color_secondary = "j_head",
    slot_body_skin_color = "j_spine2",
    slot_body_skin_color_secondary = "j_spine2",
    slot_body_skin_discoloration = "j_spine2",
    slot_gear_upperbody = "j_spine2",
    slot_body_torso = "j_spine2",
    slot_body_arms = "j_spine2",
    slot_gear_lowerbody = "j_hips",
    slot_body_legs = "j_hips",
    slot_body_tattoo = "j_spine2",
    slot_gear_extra_cosmetic = "j_spine2",
    slot_gear_material_override_decal = "j_spine2",
}

local function normalize_override_names(values)
    local result = {}
    local seen = {}

    for i = 1, #(values or {}) do
        local value = values[i]

        if type(value) == "string" and value ~= "" and not seen[value] then
            seen[value] = true
            result[#result + 1] = value
        end
    end

    return result
end

local EXTRA_ITEM_DEPTH_LIMIT = 24

local function sanitize_raw_item_tree(item, definitions, memo, depth)
    if type(item) ~= "table" then
        return item
    elseif depth > EXTRA_ITEM_DEPTH_LIMIT then
        error(string.format("Raw item attachments exceed %d levels", EXTRA_ITEM_DEPTH_LIMIT))
    end

    memo = memo or {}
    item.npclook_generated = true
    item.voice_fx_preset = nil
    item.event_in_parent_state_machine = nil
    item.stabilize_neck = false

    local function sanitize_tree(tree, tree_depth)
        if type(tree) ~= "table" then
            return tree
        elseif depth + tree_depth > EXTRA_ITEM_DEPTH_LIMIT then
            error(string.format("Raw item attachments exceed %d levels", EXTRA_ITEM_DEPTH_LIMIT))
        end

        for _, entry in pairs(tree) do
            if type(entry) == "table" then
                local attached = entry.item

                if type(attached) == "string" then
                    local source = definitions and rawget(definitions, attached)
                    local clone = memo[attached]

                    if clone == false then
                        error(string.format("Raw item attachment cycle at %s", attached))
                    elseif clone == nil and type(source) == "table" then
                        memo[attached] = false
                        clone = table.clone_instance(source)
                        sanitize_raw_item_tree(clone, definitions, memo, depth + tree_depth + 1)
                        memo[attached] = clone
                    end

                    if type(clone) == "table" then
                        entry.item = clone
                    end
                elseif type(attached) == "table" then
                    sanitize_raw_item_tree(attached, definitions, memo, depth + tree_depth + 1)
                end

                sanitize_tree(entry.children, tree_depth + 1)
            end
        end

        return tree
    end

    sanitize_tree(item.attachments, 1)
    sanitize_tree(item.children, 1)

    return item
end

-- Mesh state rides on the variant signature so mesh edits respawn the extra like variant edits.
local function entry_variant_signature(variant_state, mesh_state)
    return RAW_UNITS.variant_signature(variant_state) .. "\29" .. MESHES.signature(mesh_state)
end

function Extras.item(item_name, breed_name, value, dependency_materials, anchor_attach_node, variant_state, opacity, mesh_state)
    local cache = mod.npclook_item_cache()
    local master_item = mod.npclook_item_definition(item_name)

    if type(master_item) ~= "table" then
        return nil, loc("error_missing_item", tostring(item_name))
    elseif util.item_is_2d(master_item, item_name) or not util.item_has_visual_base(master_item, breed_name) then
        return nil, loc("error_visual_slot_unavailable")
    end

    local item = table.clone_instance(master_item)
    item.npclook_generated = true
    item.voice_fx_preset = nil

    if item.npclook_raw_unit == true then
        local memo = {}

        if type(item.name) == "string" then
            memo[item.name] = false
        end

        sanitize_raw_item_tree(item, cache, memo, 0)

        if type(item.name) == "string" then
            memo[item.name] = item
        end
    end

    item.npclook_raw_variant_state = RAW_UNITS.normalize_variant_state(variant_state, item_name)
    item.npclook_mesh_state = MESHES.normalize_state(mesh_state, item_name)
    item.npclook_raw_variant_signature = entry_variant_signature(item.npclook_raw_variant_state, item.npclook_mesh_state)
    item.npclook_opacity = normalize_opacity(opacity)
    MESHES.add_package_dependencies(item, item.npclook_mesh_state, cache)

    -- Keep parent material overrides local to this item.
    item.material_override_apply_to_parent = false

    local transform = normalize_transform(value)
    local loose_transform = transform.enabled and not transform.deform
    local deformed_transform = transform.enabled and transform.deform
    local inherited_overrides = normalize_override_names(dependency_materials)
    local authored_overrides = type(item.material_override_items) == "table"
        and table.clone(item.material_override_items) or {}
    local combined_overrides = table.clone(authored_overrides)

    for i = 1, #inherited_overrides do
        combined_overrides[#combined_overrides + 1] = inherited_overrides[i]
    end

    item.npclook_dependency_material_overrides = inherited_overrides
    item.npclook_authored_material_overrides = authored_overrides
    item.material_override_items = combined_overrides
    item.npclook_material_signature = table.concat(inherited_overrides, "\30")
        .. "\29" .. table.concat(transform.materials, "\31")

    if #transform.materials > 0 then
        for i = 1, #transform.materials do
            local override_name = MATERIALS.material_item_name(transform.materials[i])

            if override_name then
                item.material_override_items[#item.material_override_items + 1] = override_name
            end
        end

        item.npclook_custom_material_overrides = transform.materials
    end

    -- Transformed items use a driver or the Studio mirror.
    if loose_transform then
        item.link_map_mode = "LINK_MODE_NONE"
        item.attach_node = anchor_attach_node or 1
        -- Use the selected anchor.
        rawset(item, "breed_attach_node", false)
    elseif deformed_transform then
        -- Deformed links use node names.
        item.link_map_mode = "LINK_MODE_NODE_NAME"
    end

    return item
end

local function desired_extra_slots(state, ids)
    local entries = {}

    for i = 1, #ids do
        local id = ids[i]
        local item_name = state.applied[id]

        if type(item_name) == "string" and item_name ~= "" and not state.suppressed[id] and not state.empty[id] then
            local transform = normalize_transform(state.extra_transforms[id])

            entries[#entries + 1] = {
                id = id,
                item_name = item_name,
                anchor = state.extra_anchors[id],
                transform = transform,
                transform_signature = transform_signature(transform, true),
            }
        end
    end

    return entries
end

local function loadout_item(value, definitions)
    if type(value) == "table" then
        return value
    elseif type(value) == "string" and type(definitions) == "table" then
        return rawget(definitions, value)
    end

    return nil
end

local function fallback_anchor_attach_node(slot_name)
    local configured = ANCHOR_ATTACH_NODE_BY_SLOT[slot_name]

    if configured then
        return configured
    elseif type(slot_name) == "string" then
        local lower = string.lower(slot_name)

        if string.find(lower, "head", 1, true)
            or string.find(lower, "face", 1, true)
            or string.find(lower, "hair", 1, true)
            or string.find(lower, "eye", 1, true) then
            return "j_head"
        elseif string.find(lower, "lower", 1, true)
            or string.find(lower, "leg", 1, true)
            or string.find(lower, "foot", 1, true)
            or string.find(lower, "shoe", 1, true) then
            return "j_hips"
        end
    end

    return "j_spine2"
end

local function material_parent_slots(slot_name, item, authored_parent_slots)
    local settings = ItemSlotSettings[slot_name]
    local forced = settings and settings.forced_parent_slot_names

    if type(forced) == "table" and next(forced) ~= nil then
        return forced, true
    end

    local parents = type(authored_parent_slots) == "table" and authored_parent_slots
        or type(item) == "table" and item.parent_slot_names

    return type(parents) == "table" and parents or nil, false
end

function Extras.is_parent_material_item(slot_name, item, authored_parent_slots)
    if type(item) ~= "table" or item.material_override_apply_to_parent ~= true then
        return false
    end

    local parents = material_parent_slots(slot_name, item, authored_parent_slots)

    return type(parents) == "table" and next(parents) ~= nil
end

local function append_item_overrides(result, seen, item)
    for i = 1, #(type(item) == "table" and item.material_override_items or {}) do
        local override_name = item.material_override_items[i]

        if type(override_name) == "string" and override_name ~= "" and not seen[override_name] then
            seen[override_name] = true
            result[#result + 1] = override_name
        end
    end
end

local function parent_list_contains(parents, slot_name)
    for i = 1, #(parents or {}) do
        if parents[i] == slot_name then
            return true
        end
    end

    return false
end

function Extras.prop_slot(state, slot_name)
    local item_name = state.applied[slot_name]

    return SLOTS.valid(slot_name) and item_name ~= nil and not state.suppressed[slot_name] and not state.empty[slot_name]
        and RAW_UNITS.is_prop(mod.npclook_item_definition(item_name))
end

-- The extra pieces of a look, with the material dependencies between them and the normal slots resolved
function Extras.plan(loadout, state)
    local definitions = mod.npclook_item_cache() or {}
    local ordered_ids = STATE.extra_ids(state)
    local raw_entries = desired_extra_slots(state, ordered_ids)

    -- Raw props in normal slots hang from the slot's anchor node
    for slot_name, item_name in pairs(state.applied) do
        if Extras.prop_slot(state, slot_name) then
            local transform = normalize_transform({ enabled = true, deform = false, first_person = false })

            raw_entries[#raw_entries + 1] = {
                id = "raw_slot:" .. tostring(slot_name),
                variant_key = slot_name,
                item_name = item_name,
                anchor = slot_name,
                transform = transform,
                transform_signature = transform_signature(transform),
            }
        end
    end

    local physical_entries = {}
    local physical_by_anchor = {}
    local overlay_by_anchor = {}
    local ordinal_by_id = {}
    local counts_by_anchor = {}

    for i = 1, #ordered_ids do
        local id = ordered_ids[i]
        local anchor = state.extra_anchors[id]
        counts_by_anchor[anchor] = (counts_by_anchor[anchor] or 0) + 1
        ordinal_by_id[id] = counts_by_anchor[anchor]
    end

    for i = 1, #raw_entries do
        local entry = raw_entries[i]
        local item = mod.npclook_item_definition(entry.item_name)
        local ordinal = ordinal_by_id[entry.id] or 1
        local state_key = entry.variant_key or entry.id

        entry.attach_node = entry.transform.enabled and not entry.transform.deform
            and normalize_attach_node(entry.transform.attach_node)
            or fallback_anchor_attach_node(entry.anchor)
        entry.variant_state = RAW_UNITS.normalize_variant_state(state.variants[state_key], entry.item_name)
        entry.mesh_state = MESHES.normalize_state(state.meshes[state_key], entry.item_name)
        entry.variant_signature = entry_variant_signature(entry.variant_state, entry.mesh_state)
        entry.opacity = normalize_opacity(state.opacity[state_key])

        if Extras.is_parent_material_item(entry.anchor, item) then
            local overlays = overlay_by_anchor[entry.anchor] or {}
            overlays[#overlays + 1] = {
                entry = entry,
                item = item,
                ordinal = ordinal,
            }
            overlay_by_anchor[entry.anchor] = overlays
        else
            entry.dependency_materials = {}
            physical_entries[#physical_entries + 1] = entry
            local entries = physical_by_anchor[entry.anchor] or {}
            entries[ordinal] = entry
            physical_by_anchor[entry.anchor] = entries
        end
    end

    local normal_dependencies = {}

    for slot_name, value in pairs(loadout or {}) do
        local item = loadout_item(value, definitions)

        if Extras.is_parent_material_item(slot_name, item) then
            local parents, forced = material_parent_slots(slot_name, item)
            normal_dependencies[#normal_dependencies + 1] = {
                slot_name = slot_name,
                item = item,
                parents = parents,
                forced = forced,
            }
        end
    end

    -- Slot-specific parent dependencies override broad authored dependencies.
    table.sort(normal_dependencies, function(left, right)
        if left.forced ~= right.forced then
            return left.forced == false
        end

        return left.slot_name < right.slot_name
    end)

    for i = 1, #physical_entries do
        local entry = physical_entries[i]
        local physical_item = rawget(definitions, entry.item_name)
        local seen = {}

        if not (physical_item and physical_item.npclook_raw_unit == true) then
            for j = 1, #normal_dependencies do
                local dependency = normal_dependencies[j]

                if parent_list_contains(dependency.parents, entry.anchor) then
                    append_item_overrides(entry.dependency_materials, seen, dependency.item)
                end
            end
        end
    end

    -- Pair dependency slots and visible extras by ordinal.
    for _, overlays in pairs(overlay_by_anchor) do
        for index = 1, #overlays do
            local overlay = overlays[index]
            local parents = material_parent_slots(overlay.entry.anchor, overlay.item)

            for parent_index = 1, #(parents or {}) do
                local parent_slot = parents[parent_index]
                local target = physical_by_anchor[parent_slot]
                    and physical_by_anchor[parent_slot][overlay.ordinal]

                if target then
                    local seen = {}

                    for existing_index = 1, #target.dependency_materials do
                        seen[target.dependency_materials[existing_index]] = true
                    end

                    append_item_overrides(target.dependency_materials, seen, overlay.item)

                    -- Inherit only material overrides from the paired dependency slot.
                    local target_transform = normalize_transform(target.transform)
                    local overlay_transform = normalize_transform(overlay.entry.transform)
                    local seen_materials = {}

                    for material_index = 1, #target_transform.materials do
                        seen_materials[target_transform.materials[material_index]] = true
                    end

                    for material_index = 1, #overlay_transform.materials do
                        local material = overlay_transform.materials[material_index]

                        if not seen_materials[material] then
                            seen_materials[material] = true
                            target_transform.materials[#target_transform.materials + 1] = material
                        end
                    end

                    target.transform = normalize_transform(target_transform)
                    target.transform_signature = transform_signature(target.transform, true)
                end
            end
        end
    end

    return physical_entries
end

-- Node a rigid extra hangs from on the character, first match of its anchor region
function Extras.anchor_node(unit, slot_name, preferred)
    local candidates = { normalize_attach_node(preferred), fallback_anchor_attach_node(slot_name) }
    local region = candidates[2]

    if region == "j_head" then
        candidates[3], candidates[4] = "j_neck", "j_spine2"
    elseif region == "j_hips" then
        candidates[3], candidates[4] = "j_spine1", "j_spine2"
    else
        candidates[3], candidates[4] = "j_spine1", "j_hips"
    end

    for i = 1, 4 do
        local node = candidates[i]

        if type(node) == "string" and Unit.has_node(unit, node) then
            return node
        elseif type(node) == "number" and node >= 1 and node <= Unit.num_scene_graph_items(unit) then
            return node
        end
    end

    return 1
end

-- Fields that would let an extra hide, mask or lock anything of the character; extras never did
local CHARACTER_RULE_FIELDS = {
    "hide_eyebrows", "hide_beard", "mask_hair_override", "mask_facial_hair_item", "mask_hair_item",
    "mask_face_item", "mask_face_accessory_item", "mask_torso_item", "mask_arms_item", "mask_legs_item",
}

local function pose_signature(transform)
    return string.format("%s,%.4f,%.4f,%.4f,%.3f,%.3f,%.3f,%.4f,%.4f,%.4f",
        transform.pivot and "1" or "0", transform.px, transform.py, transform.pz, transform.rx, transform.ry, transform.rz,
        transform.scale_x, transform.scale_y, transform.scale_z)
end

function Extras.pieces(entries, breed_name)
    local pieces, errors = {}, nil

    for i = 1, #entries do
        local entry = entries[i]
        local transform = entry.transform
        local item, item_error = Extras.item(entry.item_name, breed_name, transform, entry.dependency_materials,
            entry.attach_node, entry.variant_state, entry.opacity, entry.mesh_state)

        if item then
            item.hide_slots = {}
            item.hide_slot_groups = {}
            item.stabilize_neck = nil

            for j = 1, #CHARACTER_RULE_FIELDS do
                item[CHARACTER_RULE_FIELDS[j]] = nil
            end

            item.show_in_1p = transform.first_person

            pieces[#pieces + 1] = {
                id = entry.id,
                extra = true,
                item = item,
                anchor = entry.anchor,
                attach_node = entry.attach_node,
                transform = transform,
                signature = table.concat({
                    entry.item_name,
                    tostring(entry.anchor),
                    tostring(entry.attach_node),
                    transform.enabled and "1" or "0",
                    transform.deform and "1" or "0",
                    transform.first_person and "1" or "0",
                    item.npclook_raw_variant_signature,
                    item.npclook_material_signature,
                    tostring(item.npclook_opacity),
                }, "\31"),
                pose_signature = pose_signature(transform),
            }
        else
            errors = errors or {}
            errors[entry.id] = item_error
        end
    end

    return pieces, errors
end

return Extras
