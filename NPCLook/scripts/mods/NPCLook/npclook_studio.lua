local mod = get_mod("NPCLook")
local util = mod.npclook_module("npclook_util")
local RAW_UNITS = mod.npclook_module("npclook_raw_units")
local MASKS = mod.npclook_module("npclook_masks")
local CUSTOM_ASSETS = mod.npclook_module("npclook_custom_assets")
local BONES = mod.npclook_module("npclook_bones")
local MESHES = mod.npclook_module("npclook_meshes")
local MATERIALS = mod.npclook_module("npclook_materials")
local TRANSFORMS = mod.npclook_module("npclook_transforms")
local STATE = mod.npclook_module("npclook_state")
local CODES = mod.npclook_module("npclook_codes")
local LOOK = mod.npclook_module("npclook_look")
-- local FOOTSTEPS = mod.npclook_module("npclook_footsteps")
local SLOTS = mod.npclook_module("npclook_slots")
local loc = util.localize

-- The Studio: one session that both views read and act on, staging a look until it is applied

local runtime = mod.npclook_runtime
local live_visual = runtime.live_visual
local _look_state = runtime.look_state
local PLAYER_PRESETS = runtime.player_presets
local LOADOUT_PRESETS = runtime.loadout_presets
local item_cache = runtime.item_cache
local item_definition = runtime.item_definition
local get_local_player = runtime.get_local_player
local player_unit_of = runtime.player_unit_of
local profile_of = runtime.profile_of
local profile_breed_name = runtime.profile_breed_name
local shallow_copy = runtime.shallow_copy
local valid_look_slot = SLOTS.valid
local STUDIO_SLOT_LABELS = SLOTS.LABELS

local VIEW_CONFIG = {
    studio_name = "npclook_studio_view",
    preview_name = "npclook_studio_preview_view",
    studio_module_path = "NPCLook/scripts/mods/NPCLook/npclook_view",
    preview_module_path = "NPCLook/scripts/mods/NPCLook/npclook_preview_view",
    studio_package = "packages/ui/views/options_view/options_view",
    preview_package = "packages/ui/views/inventory_cosmetics_view/inventory_cosmetics_view",
    studio_level = "content/levels/ui/cosmetics_preview/cosmetics_preview",
}

local _studio_view_registered = false
local _studio_session
local _studio_item_catalog

local CAMERA_FOCUS_LABELS = {
    full = loc("ui_camera_full"),
    head = loc("ui_camera_head"),
    torso = loc("ui_camera_torso"),
    legs = loc("ui_camera_legs"),
}

local LIBRARY_MODE_LABELS = {
    all = loc("ui_mode_all"),
    slot = loc("ui_mode_slot"),
    units = loc("ui_mode_units"),
    materials = loc("ui_mode_materials"),
    nodes = loc("ui_mode_nodes"),
    assets = loc("ui_mode_assets"),
}

local function copy_to_clipboard(value)
    local clipboard = rawget(_G, "Clipboard")

    return clipboard ~= nil and clipboard.put(value) ~= false
end

local SLOT_CONFIG = require("scripts/settings/player_character/player_character_constants").slot_configuration

local NPC_SLOT_REMAP = {
    slot_gear_torso   = "slot_gear_upperbody",
    slot_gear_legs    = "slot_gear_lowerbody",
    slot_gear_arms    = "slot_body_arms",
    slot_gear_head    = "slot_gear_head",
    slot_gear_face    = "slot_body_face",
    slot_body_face    = "slot_body_face",
    slot_body_hair    = "slot_body_hair",
    slot_gear_gloves  = "slot_gear_extra_cosmetic",
    slot_gear_shoes   = "slot_body_tattoo",
}

local function item_slots(item)
    local slots = item and item.slots

    return type(slots) == "table" and slots or nil
end

local function first_slot(item)
    local slots = item_slots(item)

    return slots and slots[1] or nil
end

local function target_slot_for_item(item)
    local slots = item_slots(item)
    local first = slots and slots[1]

    if not slots then
        return nil, first
    end

    -- NPC item slots and player loadout slots don't line up
    for i = 1, #slots do
        local source_slot = slots[i]
        local remapped_slot = NPC_SLOT_REMAP[source_slot]

        if remapped_slot and SLOT_CONFIG[remapped_slot] then
            return remapped_slot, source_slot
        end
    end

    for i = 1, #slots do
        local source_slot = slots[i]

        if valid_look_slot(source_slot) then
            return source_slot, source_slot
        end
    end

    return nil, first
end

-- Catalog rows are cached; item instances are built on selection.
local function studio_item_catalog()
    local version, raw_revision = runtime.item_cache_version()

    if _studio_item_catalog and _studio_item_catalog.version == version then
        if _studio_item_catalog.raw_revision ~= raw_revision then
            _studio_item_catalog.units = nil
            _studio_item_catalog.units_loaded = false
            _studio_item_catalog.raw_revision = raw_revision
        end

        return _studio_item_catalog
    end

    local cache = item_cache()

    if not cache then
        return nil
    end

    local catalog = {
        version = version,
        raw_revision = raw_revision,
        all = {},
        units = nil,
        units_loaded = false,
        by_slot = {},
        materials = {},
        texture_slots = {},
        material_slots = {},
    }
    local texture_slot_counts = {}
    local material_slot_counts = {}

    local function has_visual_base(item)
        if type(item.base_unit) == "string" and item.base_unit ~= "" then
            return true
        end

        for _, base_unit in pairs(type(item.breed_base_unit) == "table" and item.breed_base_unit or {}) do
            if type(base_unit) == "string" and base_unit ~= "" then
                return true
            end
        end

        return false
    end

    local function count_override_slots(values, field, counts)
        for _, value in pairs(type(values) == "table" and values or {}) do
            local slot = type(value) == "table" and value[field]

            if type(slot) == "string" and slot ~= "" and not string.find(slot, "/", 1, true) then
                counts[slot] = (counts[slot] or 0) + 1
            end
        end
    end

    for item_name, item in pairs(cache) do
        -- Raw units live only in the Units tab and custom overrides only in Assets.
        if item.npclook_raw_unit ~= true and item.npclook_custom_material ~= true then
            if MATERIALS.is_material_override_item(item) then
                catalog.materials[#catalog.materials + 1] = {
                    name = item_name,
                    sub = MATERIALS.material_override_summary(item),
                    material_override = true,
                }

                -- Custom textures and materials reuse the slot names authored by Fatshark.
                count_override_slots(item.texture_material_overrides, "texture_slot", texture_slot_counts)
                count_override_slots(item.texture_material_overrides, "material_slot", material_slot_counts)
                count_override_slots(item.material_overrides, "material_slot", material_slot_counts)
            end

            local slot_name, source_slot = target_slot_for_item(item)
            local authored_slot = first_slot(item)
            -- Wearable 3D pieces only: no emotes, poses, frames or other UI items.
            local catalog_item = (authored_slot ~= nil or item.base_unit ~= nil)
                and not util.item_is_2d(item, item_name)
                and not string.find(item_name, "/animations/", 1, true)
                and (slot_name ~= nil or has_visual_base(item))

            if catalog_item then
                local entry = {
                    name = item_name,
                    slot = slot_name,
                    source_slot = source_slot or authored_slot,
                }

                catalog.all[#catalog.all + 1] = entry

                if slot_name then
                    local slot_entries = catalog.by_slot[slot_name]

                    if not slot_entries then
                        slot_entries = {}
                        catalog.by_slot[slot_name] = slot_entries
                    end

                    slot_entries[#slot_entries + 1] = entry
                end
            end
        end
    end

    local function sort_entries(entries)
        table.sort(entries, function(a, b)
            return a.name < b.name
        end)
    end

    sort_entries(catalog.all)
    sort_entries(catalog.materials)

    local function sorted_slots(counts, destination)
        for slot in pairs(counts) do
            destination[#destination + 1] = slot
        end

        table.sort(destination, function(a, b)
            if counts[a] ~= counts[b] then
                return counts[a] > counts[b]
            end

            return a < b
        end)
    end

    sorted_slots(texture_slot_counts, catalog.texture_slots)
    sorted_slots(material_slot_counts, catalog.material_slots)

    for _, entries in pairs(catalog.by_slot) do
        sort_entries(entries)
    end

    _studio_item_catalog = catalog

    return catalog
end


live_visual.signature_fields = {
    "name",
    "base_unit",
    "breed_base_unit",
    "attach_node",
    "wielded_attach_node",
    "unwielded_attach_node",
    "attachments",
    "children",
    "material_override_items",
    "material_override_apply_to_parent",
    "hide_slots",
    "hide_slot_groups",
    "parent_slot_names",
    "hide_eyebrows",
    "hide_beard",
    "stabilize_neck",
    "mask_facial_hair_item",
    "mask_hair_item",
    "mask_hair_override",
    "mask_torso_item",
    "mask_arms_item",
    "mask_legs_item",
    "mask_face_item",
    "mask_face_accessory_item",
    "deform_override_items",
    "npclook_raw_variant_signature",
    "npclook_mask_signature",
    "npclook_opacity",
    "npclook_mesh_signature",
}


-- One session feeds both views.

local STUDIO_ITEM_PAGE_SIZE = 8
local STUDIO_SEARCH_MAX_LENGTH = 256
local STUDIO_PRESET_PAGE_SIZE = 9
local STUDIO_HISTORY_LIMIT = 32

local INTERNAL = {}

function INTERNAL.invalidate_raw_units()
    if _studio_item_catalog then
        _studio_item_catalog.units = nil
        _studio_item_catalog.units_loaded = false
    end
end

INTERNAL.extra_slot_page_size = 22

-- Extras read as their anchor plus a number per anchor
function INTERNAL.slot_label(slot_name, state)
    local anchor = state.extra_anchors[slot_name]

    if not anchor then
        return STUDIO_SLOT_LABELS[slot_name] or slot_name
    end

    local index = 0

    for _, id in ipairs(STATE.extra_ids(state)) do
        if state.extra_anchors[id] == anchor then
            index = index + 1

            if id == slot_name then
                break
            end
        end
    end

    return string.format("%s +%d", STUDIO_SLOT_LABELS[anchor] or anchor, index)
end


-- The bones pieces most often hang from, with readable names; offered as they are while there is no character
INTERNAL.common_nodes = {
    { "root_point", "ROOT" },
    { "j_hips", "HIPS" },
    { "j_spine", "SPINE" },
    { "j_spine1", "SPINE 1" },
    { "j_spine2", "SPINE 2 / CHEST" },
    { "j_neck", "NECK" },
    { "j_head", "HEAD" },
    { "j_leftshoulder", "LEFT SHOULDER" },
    { "j_leftarm", "LEFT UPPER ARM" },
    { "j_leftforearm", "LEFT FOREARM" },
    { "j_lefthand", "LEFT HAND" },
    { "j_rightshoulder", "RIGHT SHOULDER" },
    { "j_rightarm", "RIGHT UPPER ARM" },
    { "j_rightforearm", "RIGHT FOREARM" },
    { "j_righthand", "RIGHT HAND" },
    { "j_leftupleg", "LEFT THIGH" },
    { "j_leftleg", "LEFT SHIN" },
    { "j_leftfoot", "LEFT FOOT" },
    { "j_lefttoebase", "LEFT TOE" },
    { "j_rightupleg", "RIGHT THIGH" },
    { "j_rightleg", "RIGHT SHIN" },
    { "j_rightfoot", "RIGHT FOOT" },
    { "j_righttoebase", "RIGHT TOE" },
    { "ap_head", "HEAD ATTACHMENT" },
    { "ap_chest", "CHEST ATTACHMENT" },
    { "ap_backpack", "BACKPACK ATTACHMENT" },
    { "ap_hips", "HIP ATTACHMENT" },
    { "ap_left_hand", "LEFT HAND ATTACHMENT" },
    { "ap_right_hand", "RIGHT HAND ATTACHMENT" },
}
INTERNAL.node_labels = {}

for _, node in ipairs(INTERNAL.common_nodes) do
    INTERNAL.node_labels[node[1]] = node[2]
end

function INTERNAL.display_token(value)
    local token = string.match(value or "", "([^/]+)$") or tostring(value or "")

    return string.gsub(token, "_", " ")
end

function INTERNAL.refresh_localized_names()
    INTERNAL.localized_names = mod:get("localized_names") == true and {} or nil

    if _studio_session then
        _studio_session.item_search_cache_key = nil
        _studio_session.item_search_results = nil
    end
end

function INTERNAL.localized_item_name(item_name)
    local names = INTERNAL.localized_names

    if not names or type(item_name) ~= "string" then
        return nil
    end

    local label = names[item_name]

    if label == nil then
        label = false

        local cache = item_cache()
        local item = cache and cache[item_name]
        local localization = Managers.localization

        if type(item) == "table" and localization then
            -- Weapons are named from their lore parts like Items.display_name
            local keys = (item.item_type == "WEAPON_MELEE" or item.item_type == "WEAPON_RANGED") and {
                item.weapon_family_display_name and item.weapon_family_display_name.loc_id,
                item.weapon_pattern_display_name and item.weapon_pattern_display_name.loc_id,
                item.weapon_mark_display_name and item.weapon_mark_display_name.loc_id,
            } or { item.display_name }
            local parts = {}

            for i = 1, 3 do
                local key = keys[i]

                if type(key) == "string" and key ~= "" and localization:exists(key) then
                    parts[#parts + 1] = Localize(key)
                end
            end

            if #parts > 0 then
                label = table.concat(parts, " ")
            end
        end

        names[item_name] = label
    end

    return label or nil
end

function INTERNAL.item_label(item_name)
    return INTERNAL.localized_item_name(item_name) or INTERNAL.display_token(item_name)
end

INTERNAL.refresh_localized_names()

function INTERNAL.clamp_page(page, count, page_size)
    local page_count = math.max(1, math.ceil(count / page_size))

    return math.clamp(page or 1, 1, page_count), page_count
end

function INTERNAL.signed_delta(value, fallback)
    value = tonumber(value)

    if value == nil then
        return fallback or 0
    elseif value < 0 then
        return -1
    elseif value > 0 then
        return 1
    end

    return 0
end

function INTERNAL.page_slice(entries, page, page_size)
    local result = {}
    local first = (page - 1) * page_size + 1
    local last = math.min(#entries, first + page_size - 1)

    for index = first, last do
        result[#result + 1] = entries[index]
    end

    return result
end

-- Hide and empty only matter for slots, so a light copy is enough for the cycle check
function INTERNAL.creates_cycle(session, applied, suppressed, empty)
    local profile = profile_of(session.player)

    return LOOK.has_attachment_cycle(profile and profile.loadout, {
        applied = applied or session.applied,
        suppressed = suppressed or session.suppressed,
        empty = empty or session.empty,
    }, profile_breed_name(profile))
end

function INTERNAL.studio_item_is_applicable(session, item_name)
    if session.item_mode == "assets" and CUSTOM_ASSETS.parse_entry_id(item_name) then
        local engine_type = CUSTOM_ASSETS.parse_entry_id(item_name)

        return (STATE.valid_slot(session, session.selected_slot))
            and #INTERNAL.asset_slot_options(engine_type) > 0
    end

    if session.item_mode == "nodes" then
        return INTERNAL.attachment_node_available(session, item_name)
    elseif session.item_mode == "materials" then
        local item = item_definition(item_name)
        return (STATE.valid_slot(session, session.selected_slot))
            and MATERIALS.is_material_override_item(item)
    end

    local profile = profile_of(session.player)
    local breed_name = profile_breed_name(profile)
    local is_extra_slot = STATE.is_extra(session, session.selected_slot)
    local cache_key = table.concat({
        tostring(breed_name or ""),
        tostring(session.selected_slot or ""),
        tostring(item_name or ""),
    }, "\31")
    local cached = session.item_applicability_cache[cache_key]

    if cached ~= nil then
        return cached
    end

    local item = item_definition(item_name)
    local applicable = type(item) == "table" and not util.item_is_2d(item, item_name)
    local raw_unit = applicable and item.npclook_raw_unit == true

    if raw_unit then
        local resource = item.base_unit or item.name
        applicable = RAW_UNITS.is_resource(resource) and RAW_UNITS.resource_loadable(resource)
    elseif applicable and is_extra_slot then
        applicable = util.item_has_visual_base(item, breed_name)
    end

    session.item_applicability_cache[cache_key] = applicable

    return applicable
end

function INTERNAL.preview_candidate_is_safe(session, item_name)
    if session.item_mode == "nodes" then
        return INTERNAL.attachment_node_available(session, item_name)
    elseif session.item_mode == "materials"
        or session.item_mode == "assets" and CUSTOM_ASSETS.parse_entry_id(item_name) then
        return INTERNAL.studio_item_is_applicable(session, item_name)
    end

    if not INTERNAL.studio_item_is_applicable(session, item_name) then
        return false
    end

    local slot_name = session.selected_slot
    local applied = shallow_copy(session.applied)
    local suppressed = shallow_copy(session.suppressed)
    local empty = shallow_copy(session.empty)

    applied[slot_name] = item_name
    suppressed[slot_name] = nil
    empty[slot_name] = nil

    return not INTERNAL.creates_cycle(session, applied, suppressed, empty)
end

-- Removes a slot from the look and from every per-slot table the Studio keeps beside it
function INTERNAL.drop_slot(session, slot_name)
    STATE.drop_slot(session, slot_name)
    session.detected_material_slots[slot_name] = nil
    session.hidden_opacity_restore[slot_name] = nil
    session.pivot_offsets[slot_name] = nil
    session.mesh_inventory[slot_name] = nil
    session.mesh_inventory_signatures[slot_name] = nil
end

function INTERNAL.history_snapshot(session)
    local snapshot = STATE.clone(session)

    snapshot.hidden_opacity_restore = table.clone(session.hidden_opacity_restore)

    return snapshot
end

function INTERNAL.push_history(session, snapshot)
    session.history[#session.history + 1] = snapshot

    if #session.history > STUDIO_HISTORY_LIMIT then
        table.remove(session.history, 1)
    end

    table.clear(session.redo)
end

function INTERNAL.history_state_matches(session, snapshot)
    return STATE.same(session, snapshot)
end

function INTERNAL.record_history_change(session, previous)
    if INTERNAL.history_state_matches(session, previous) then
        return false
    end

    INTERNAL.push_history(session, previous)

    return true
end

-- Undo, redo, discard and imports all replace the whole staged look the same way
function INTERNAL.replace_stage(session, state)
    STATE.restore(session, state)
    table.clear(session.detected_material_slots)
    session.material_target = nil
    session.preview_item = nil
    session.preview_material_item = nil
    session.preview_attach_node = nil

    if not STATE.valid_slot(session, session.selected_slot) then
        INTERNAL.focus_slot(session, "slot_gear_upperbody")
    end
end

function INTERNAL.restore_history_snapshot(session, snapshot)
    INTERNAL.replace_stage(session, snapshot)
    session.hidden_opacity_restore = table.clone(snapshot.hidden_opacity_restore)
end

function INTERNAL.studio_dirty_count(session)
    return STATE.difference_count(session, session.live)
end

function INTERNAL.original_item_name(source_loadout, slot_name)
    local item = source_loadout and source_loadout[slot_name]

    return item and item.name
end

-- The native loadout follows the live profile, which can change while Studio is open.
function INTERNAL.session_source_loadout(session)
    local profile = session and profile_of(session.player)

    return profile and profile.loadout or nil
end

function INTERNAL.selected_visual_item_name(session)
    if not session then
        return nil
    end

    if session.item_mode ~= "materials" and session.item_mode ~= "nodes" and session.selected_item
        and not INTERNAL.selected_asset_material(session) then
        return session.selected_item
    end

    local slot_name = session.selected_slot

    if session.suppressed[slot_name] or session.empty[slot_name] then
        return nil
    end

    return session.applied[slot_name]
        or INTERNAL.original_item_name(INTERNAL.session_source_loadout(session), slot_name)
end

function INTERNAL.material_list_with_preview(materials, preview_item, target)
    local list = MATERIALS.normalize_materials(materials)
    local entry = MATERIALS.material_entry(preview_item, target)

    if not entry then
        return list
    end

    local index

    for i = 1, #list do
        if list[i] == entry then
            index = i
            break
        end
    end

    if index then
        table.remove(list, index)
    else
        list[#list + 1] = entry
    end

    return MATERIALS.normalize_materials(list)
end

-- The material the user last clicked, while it is still the selected library row.
function INTERNAL.clicked_preview_material(session)
    local preview_item = session.preview_material_item

    if type(preview_item) ~= "string" or preview_item == "" then
        return nil
    elseif session.item_mode == "assets" then
        if not INTERNAL.selected_asset_material(session)
            or preview_item ~= INTERNAL.asset_material_item(session, session.selected_item) then
            return nil
        end
    elseif session.item_mode ~= "materials" or preview_item ~= session.selected_item then
        return nil
    end

    local slot_name = session.selected_slot

    if not STATE.valid_slot(session, slot_name) then
        return nil
    end

    return preview_item
end

-- A selected mesh previews the material on that mesh only.
function INTERNAL.selected_preview_material_item(session)
    if INTERNAL.mesh_material_mode(session) then
        return nil
    end

    return INTERNAL.clicked_preview_material(session)
end

function INTERNAL.selected_preview_mesh_material(session)
    if not INTERNAL.mesh_material_mode(session) then
        return nil
    end

    local preview_item = INTERNAL.clicked_preview_material(session)
    local override = preview_item and MATERIALS.material_override_item(item_cache() or {}, preview_item)

    return MESHES.supports_override(override) and preview_item or nil
end

-- The staged look plus what the Studio only previews: the clicked piece, material and node, and isolation
function INTERNAL.preview_state(session)
    local state = STATE.clone(session)
    local slot_name = session.selected_slot
    local extra = STATE.is_extra(session, slot_name)

    if session.preview_item then
        state.applied[slot_name] = session.preview_item
        state.suppressed[slot_name] = nil
        state.empty[slot_name] = nil

        -- A clicked piece shows even when its slot is hidden
        if util.normalize_opacity(state.opacity[slot_name]) == 0 then
            local entry = session.hidden_opacity_restore[slot_name]
            local restore = type(entry) == "table" and entry.item_name == session.preview_item
                and util.normalize_opacity(entry.opacity) or util.opacity_default

            state.opacity[slot_name] = restore ~= 0 and restore ~= util.opacity_default and restore or nil
        end
    end

    local mesh_material = INTERNAL.selected_preview_mesh_material(session)
    local slot_material = INTERNAL.selected_preview_material_item(session)

    if mesh_material then
        local mesh_state = INTERNAL.selected_mesh_state(session, true)

        if mesh_state then
            mesh_state.materials[session.selected_mesh] = INTERNAL.material_list_with_preview(
                mesh_state.materials[session.selected_mesh],
                mesh_material,
                nil
            )
            state.meshes[slot_name] = MESHES.normalize_state(mesh_state, mesh_state.item_name)
        end
    elseif slot_material and not extra then
        local list = INTERNAL.material_list_with_preview(state.materials[slot_name], slot_material, session.material_target)

        state.materials[slot_name] = #list > 0 and list or nil
    end

    local preview_node = session.item_mode == "nodes" and TRANSFORMS.normalize_attach_node(session.preview_attach_node)

    if extra and (slot_material or preview_node) then
        local transform = state.extra_transforms[slot_name]

        if slot_material then
            transform.materials = INTERNAL.material_list_with_preview(transform.materials, slot_material, session.material_target)
        end

        transform.attach_node = preview_node or transform.attach_node
        state.extra_transforms[slot_name] = TRANSFORMS.normalize(transform)
    end

    -- Isolation is preview only and never reaches the look
    if session.isolate_piece then
        local target = util.normalize_opacity(session.isolate_opacity)

        for _, other_slot in ipairs(STATE.slot_order(state)) do
            if other_slot ~= slot_name and target < util.normalize_opacity(state.opacity[other_slot]) then
                state.opacity[other_slot] = target
            end
        end
    end

    return state
end

function INTERNAL.preview_visual_signature(session)
    return STATE.signature(INTERNAL.preview_state(session))
end


function INTERNAL.preset_entries()
    local entries = {}

    for i = 1, #PLAYER_PRESETS.items do
        local preset = PLAYER_PRESETS.items[i]
        entries[#entries + 1] = {
            id = preset.name,
            label = string.upper(preset.name),
        }
    end

    return entries
end

-- Nodes and the gizmo place a rigid extra: transform on, deform off
function INTERNAL.node_library_available(session)
    local slot_name = session.selected_slot

    if not STATE.is_extra(session, slot_name) then
        return false
    end

    local transform = TRANSFORMS.normalize(session.extra_transforms[slot_name])

    return transform.enabled == true and transform.deform == false
end

-- The character rig's bones, read once per character unit; nil while there is no character
function INTERNAL.rig_bones(session)
    local unit = player_unit_of(session.player)

    if not unit or not Unit.alive(unit) then
        return nil
    end

    if session.rig_bones_unit ~= unit then
        local names, nodes = {}, {}

        for i, bone in ipairs(BONES.read(unit)) do
            names[i] = bone.name
            nodes[bone.name] = bone.node
        end

        session.rig_bones = { names = names, nodes = nodes, count = Unit.num_scene_graph_items(unit) }
        session.rig_bones_unit = unit
    end

    return session.rig_bones
end

-- Numeric anchors come from older looks
function INTERNAL.attachment_node_available(session, node_name)
    node_name = TRANSFORMS.normalize_attach_node(node_name)

    if not node_name or not INTERNAL.node_library_available(session) then
        return false
    end

    local rig = INTERNAL.rig_bones(session)

    if type(node_name) == "number" then
        return rig ~= nil and node_name >= 1 and node_name <= rig.count
    elseif rig then
        return rig.nodes[node_name] ~= nil
    end

    return INTERNAL.node_labels[node_name] ~= nil
end

local function node_entry(name, node)
    return {
        name = name,
        node = node,
        label = type(name) == "number" and string.format("NODE %03d", name)
            or INTERNAL.node_labels[name] or string.upper(INTERNAL.display_token(name)),
        sub = tostring(name),
    }
end

-- The anchor in use first, then the rig's bones
function INTERNAL.attachment_node_entries(session)
    if not INTERNAL.node_library_available(session) then
        return {}
    end

    local rig = INTERNAL.rig_bones(session)
    local current = TRANSFORMS.normalize(session.extra_transforms[session.selected_slot]).attach_node
    local entries = {}

    if current and INTERNAL.attachment_node_available(session, current) then
        entries[1] = node_entry(current, type(current) == "number" and current or rig and rig.nodes[current])
    end

    if rig then
        for _, name in ipairs(rig.names) do
            if name ~= current then
                entries[#entries + 1] = node_entry(name, rig.nodes[name])
            end
        end
    else
        for _, node in ipairs(INTERNAL.common_nodes) do
            if node[1] ~= current then
                entries[#entries + 1] = node_entry(node[1])
            end
        end
    end

    return entries
end

local ASSET_TYPE_LABEL_KEYS = {
    unit = "ui_asset_unit",
    texture = "ui_asset_texture",
    material = "ui_asset_material",
}

function INTERNAL.asset_entries(session)
    if session.asset_entries then
        return session.asset_entries
    end

    local entries = {}
    local assets = CUSTOM_ASSETS.entries()

    for i = 1, #assets do
        local asset = assets[i]

        entries[#entries + 1] = {
            name = CUSTOM_ASSETS.entry_id(asset),
            label = asset.label,
            sub = loc(ASSET_TYPE_LABEL_KEYS[asset.engine_type] or "ui_asset_unit"),
            variant_search = asset.name,
        }
    end

    session.asset_entries = entries

    return entries
end

-- Lua cannot list a material's variables, so common shader names and typed names come first.
INTERNAL.asset_texture_slot_suggestions = {
    "texture_map",
    "diffuse_map",
    "normal",
    "mask",
    "detail",
    "noise",
    "gradient_map",
    "flow_map",
    "distortion_map",
    "effect_mask",
    "effect_gradient",
    "color_transition_mask",
    "fur_color_gradient",
}

INTERNAL.typed_asset_slots = {
    texture = {},
    material = {},
}
INTERNAL.typed_asset_slot_revision = 0

function INTERNAL.asset_slot_options(engine_type)
    local catalog = studio_item_catalog()

    if not catalog then
        return {}
    end

    local key = engine_type == "material" and "material" or "texture"
    local cached = catalog.asset_slot_options and catalog.asset_slot_options[key]

    if cached and cached.revision == INTERNAL.typed_asset_slot_revision then
        return cached.options
    end

    local options = {}
    local seen = {}

    local function add_all(values)
        for i = 1, #(values or {}) do
            local value = values[i]

            if type(value) == "string" and value ~= "" and not seen[value] then
                seen[value] = true
                options[#options + 1] = value
            end
        end
    end

    add_all(INTERNAL.typed_asset_slots[key])

    if key == "texture" then
        add_all(INTERNAL.asset_texture_slot_suggestions)
        add_all(catalog.texture_slots)
    else
        add_all(catalog.material_slots)
    end

    catalog.asset_slot_options = catalog.asset_slot_options or {}
    catalog.asset_slot_options[key] = {
        revision = INTERNAL.typed_asset_slot_revision,
        options = options,
    }

    return options
end

function INTERNAL.selected_asset_slot(session, engine_type)
    local options = INTERNAL.asset_slot_options(engine_type)
    local index = session.asset_slot_index[engine_type] or 1

    index = math.clamp(index, 1, math.max(#options, 1))
    session.asset_slot_index[engine_type] = index

    return options[index], index, #options
end

-- Custom textures and materials apply through a synthetic override item per material slot.
function INTERNAL.asset_material_item(session, entry_id)
    local engine_type, resource = CUSTOM_ASSETS.parse_entry_id(entry_id)

    if not engine_type then
        return nil
    end

    local material_slot = INTERNAL.selected_asset_slot(session, engine_type)
    local item_name = CUSTOM_ASSETS.material_item_name(engine_type, material_slot, resource)
    local cache = item_cache()

    if not item_name or not cache or not CUSTOM_ASSETS.ensure_material_item(cache, item_name) then
        return nil
    end

    return item_name
end

function INTERNAL.selected_asset_material(session)
    if session.item_mode ~= "assets" then
        return nil
    end

    return CUSTOM_ASSETS.parse_entry_id(session.selected_item)
end

function INTERNAL.raw_item_entries(session, catalog)
    if session.item_mode == "nodes" then
        return INTERNAL.attachment_node_entries(session)
    elseif session.item_mode == "materials" then
        return (STATE.valid_slot(session, session.selected_slot)) and (catalog.materials or {}) or {}
    elseif session.item_mode == "all" then
        return catalog.all or {}
    elseif session.item_mode == "assets" then
        return INTERNAL.asset_entries(session)
    elseif session.item_mode == "units" then
        if not RAW_UNITS.available() then
            return {}
        elseif not catalog.units_loaded then
            catalog.units = RAW_UNITS.catalog_entries()
            catalog.units_loaded = true
        end

        return catalog.units or {}
    end

    local slot_name = STATE.anchor(session, session.selected_slot)

    return catalog.by_slot and catalog.by_slot[slot_name] or {}
end

function INTERNAL.truncate_search_query(value)
    if type(value) ~= "string" then
        return ""
    end

    if Utf8 and type(Utf8.string_length) == "function" and type(Utf8.sub_string) == "function"
        and Utf8.string_length(value) > STUDIO_SEARCH_MAX_LENGTH then
        return Utf8.sub_string(value, 1, STUDIO_SEARCH_MAX_LENGTH)
    end

    return string.sub(value, 1, STUDIO_SEARCH_MAX_LENGTH)
end

function INTERNAL.normalize_search_query(value)
    value = type(value) == "string" and string.lower(value) or ""
    value = string.gsub(value, "^%s+", "")
    value = string.gsub(value, "%s+$", "")
    value = string.gsub(value, "%s+", " ")

    return value
end

function INTERNAL.search_terms(query)
    local terms = {}

    for term in string.gmatch(query, "%S+") do
        terms[#terms + 1] = term
    end

    return terms
end

-- The search box doubles as the slot name field for custom textures and materials
function INTERNAL.searched_slot_name(session)
    local name = string.match(session.item_search or "", "^%s*([%w_]+)%s*$")

    return name and #name <= 96 and string.lower(name) or nil
end

function INTERNAL.item_search_text(entry)
    local slot_name = entry.slot or entry.source_slot
    local slot_label = slot_name and (STUDIO_SLOT_LABELS[slot_name] or slot_name) or ""
    local value = string.lower(table.concat({
        tostring(entry.name or ""),
        tostring(entry.label or ""),
        INTERNAL.display_token(entry.name or ""),
        INTERNAL.localized_item_name(entry.name) or "",
        tostring(slot_name or ""),
        tostring(slot_label),
        tostring(entry.sub or ""),
        tostring(entry.variant_search or ""),
    }, " "))

    return value
end

function INTERNAL.matches_terms(text, terms)
    for i = 1, #terms do
        if not string.find(text, terms[i], 1, true) then
            return false
        end
    end

    return true
end

-- -- One page of the footstep library under the search of the Character screen
-- function INTERNAL.footstep_library(session)
--     local terms = INTERNAL.search_terms(INTERNAL.normalize_search_query(session.item_search))
--     local entries = {}
--
--     for _, entry in ipairs(FOOTSTEPS.library()) do
--         if INTERNAL.matches_terms(entry.search_text, terms) then
--             entries[#entries + 1] = entry
--         end
--     end
--
--     local page_count
--
--     session.footstep_page, page_count = INTERNAL.clamp_page(session.footstep_page, #entries, STUDIO_ITEM_PAGE_SIZE)
--
--     return {
--         rows = INTERNAL.page_slice(entries, session.footstep_page, STUDIO_ITEM_PAGE_SIZE),
--         page = session.footstep_page,
--         page_count = page_count,
--         count = #entries,
--     }
-- end

function INTERNAL.body_types_available(session)
    local profile = profile_of(session.player)

    return live_visual.body.available(profile and profile.archetype)
end

function INTERNAL.selected_item_entries(session, catalog)
    local entries = INTERNAL.raw_item_entries(session, catalog)
    local query = INTERNAL.normalize_search_query(session.item_search)
    local raw_path = session.item_mode == "units" and RAW_UNITS.normalize(session.item_search) or nil
    local raw_entry

    if raw_path and RAW_UNITS.is_resource(raw_path) then
        local item, added = RAW_UNITS.ensure(item_cache(), raw_path)

        if item then
            raw_entry = {
                name = raw_path,
                label = item.npclook_raw_label,
                sub = item.npclook_raw_category_label or loc("ui_raw_unit_path"),
            }

            if added then
                INTERNAL.invalidate_raw_units()
            end
        end
    end

    if query == "" then
        return entries
    end

    local cache_key = table.concat({
        session.item_mode or "slot",
        session.selected_slot or "",
        query,
    }, "\31")

    if session.item_search_cache_key == cache_key and session.item_search_results then
        return session.item_search_results
    end

    local terms = INTERNAL.search_terms(query)
    local filtered = {}

    if raw_entry then
        filtered[#filtered + 1] = raw_entry
    end

    for i = 1, #entries do
        local entry = entries[i]
        -- Entries are rebuilt with the catalog, so their search text is computed once.
        local haystack = entry.search_text or INTERNAL.item_search_text(entry)
        entry.search_text = haystack

        if INTERNAL.matches_terms(haystack, terms) and (not raw_entry or entry.name ~= raw_entry.name) then
            filtered[#filtered + 1] = entry
        end
    end

    session.item_search_cache_key = cache_key
    session.item_search_results = filtered

    return filtered
end

function INTERNAL.begin_studio_session(player)
    player = player or get_local_player()

    if not player then
        return false, loc("error_local_player_not_ready")
    end

    if _studio_session then
        local owners = type(_studio_session.view_owners) == "table"
            and _studio_session.view_owners or {}

        if _studio_session.closing == true and next(owners) == nil then
            INTERNAL.finalize_studio_session(_studio_session)
        else
            return false, loc("error_bridge_not_ready")
        end
    end

    PLAYER_PRESETS.initialize()

    -- The session is the staged look itself, live keeps what is applied
    local session = STATE.clone(_look_state)

    for key, value in pairs({
        player = player,
        live = STATE.clone(_look_state),
        studio_tab = "look",
        selected_mesh = nil,
        mesh_page = 1,
        mesh_inventory = {},
        mesh_inventory_signatures = {},
        report_revision = 0,
        isolate_piece = false,
        isolate_opacity = 0,
        -- footstep_page = 1,
        gizmo_mode = "move",
        gizmos_visible = true,
        pivot_offsets = {},
        hidden_opacity_restore = {},
        asset_slot_index = {},
        asset_entries = nil,
        selected_slot = "slot_gear_upperbody",
        slot_page = 1,
        selected_item = nil,
        preview_item = nil,
        preview_material_item = nil,
        preview_attach_node = nil,
        node_skeleton_visible = false,
        material_target = nil,
        variant_family_index = 1,
        visibility_group_index = 1,
        variant_control_mode = "families",
        visual_options_mode = "variants",
        detected_material_slots = {},
        item_mode = "slot",
        item_page = 1,
        item_search = "",
        item_search_cache_key = nil,
        item_search_results = nil,
        preset_page = 1,
        selected_preset = nil,
        history = {},
        redo = {},
        item_applicability_cache = {},
        camera_focus = nil,
        inspect_mode = false,
        camera_reset_revision = 0,
        preview_input = nil,
        preview_revision = 1,
        view_owners = {},
        closing = false,
        feedback = "",
    }) do
        session[key] = value
    end

    _studio_session = session

    return true
end

local studio_preview_snapshot

function INTERNAL.finalize_studio_session(session)
    if not session or session ~= _studio_session then
        return _studio_session == nil
    end

    session.preview_input = nil
    _studio_session = nil
    RAW_UNITS.release_transient_cache()
    CUSTOM_ASSETS.release_cache()

    return true
end

function INTERNAL.studio_attach_view(view_name)
    local session = _studio_session

    if not session or session.closing == true then
        return false
    end

    view_name = type(view_name) == "string" and view_name or nil

    if not view_name or view_name == "" then
        return false
    end

    session.view_owners = type(session.view_owners) == "table" and session.view_owners or {}
    session.view_owners[view_name] = true

    return true
end

function INTERNAL.studio_detach_view(view_name)
    local session = _studio_session

    if not session then
        return true
    end

    local owners = type(session.view_owners) == "table" and session.view_owners or {}
    session.view_owners = owners

    if type(view_name) == "string" then
        owners[view_name] = nil
    end

    if session.closing == true and next(owners) == nil then
        return INTERNAL.finalize_studio_session(session)
    end

    return true
end

function INTERNAL.finish_studio_session(force)
    local session = _studio_session

    if not session then
        return true
    end

    session.preview_input = nil
    session.closing = true

    local owners = type(session.view_owners) == "table" and session.view_owners or {}
    session.view_owners = owners

    if force == true or next(owners) == nil then
        return INTERNAL.finalize_studio_session(session)
    end

    return true
end

function INTERNAL.studio_view_attached(view_name)
    local session = _studio_session
    local owners = session and session.view_owners

    return type(owners) == "table" and owners[view_name] == true
end

function INTERNAL.studio_session_available()
    return _studio_session ~= nil
end

function INTERNAL.studio_session_closing()
    return _studio_session ~= nil and _studio_session.closing == true
end

function INTERNAL.selected_materials(session)
    local slot_name = session.selected_slot

    if STATE.is_extra(session, slot_name) then
        return TRANSFORMS.normalize(session.extra_transforms[slot_name]).materials
    end

    return MATERIALS.normalize_materials(session.materials[slot_name])
end

function INTERNAL.set_selected_materials(session, materials)
    local slot_name = session.selected_slot

    if STATE.is_extra(session, slot_name) then
        local transform = TRANSFORMS.normalize(session.extra_transforms[slot_name])
        transform.materials = materials
        session.extra_transforms[slot_name] = TRANSFORMS.normalize(transform)
    elseif valid_look_slot(slot_name) then
        local normalized = MATERIALS.normalize_materials(materials)
        session.materials[slot_name] = #normalized > 0 and normalized or nil
    end
end

local STUDIO_MESH_PAGE_SIZE = 11

-- A mesh selection only targets the slot it was made on.
function INTERNAL.mesh_material_mode(session)
    return session.studio_tab == "meshes" and type(session.selected_mesh) == "string"
        and session.selected_mesh_slot == session.selected_slot
end

function INTERNAL.selected_mesh_state(session, create)
    local slot_name = session.selected_slot
    local item_name = INTERNAL.slot_visual_item_name(session, slot_name)

    if not item_name then
        return nil, slot_name
    end

    local state = MESHES.normalize_state(session.meshes[slot_name], item_name)

    if not state and create then
        state = {
            item_name = item_name,
            hidden = {},
            materials = {},
        }
    end

    return state, slot_name, item_name
end

function INTERNAL.store_mesh_state(session, slot_name, state)
    session.meshes[slot_name] = state and MESHES.normalize_state(state, state.item_name) or nil
end

-- Materials shown and toggled for the current target: one mesh in the Meshes tab, else the slot.
function INTERNAL.active_materials(session)
    if INTERNAL.mesh_material_mode(session) then
        local state = INTERNAL.selected_mesh_state(session, false)

        return state and table.clone(state.materials[session.selected_mesh] or {}) or {}
    end

    return INTERNAL.selected_materials(session)
end

function INTERNAL.active_material_entry(session, material_item)
    return MATERIALS.material_entry(
        material_item,
        not INTERNAL.mesh_material_mode(session) and session.material_target or nil
    )
end

function INTERNAL.set_active_materials(session, materials)
    if not INTERNAL.mesh_material_mode(session) then
        INTERNAL.set_selected_materials(session, materials)
        return true
    end

    local state, slot_name = INTERNAL.selected_mesh_state(session, true)

    if not state then
        return false
    end

    state.materials[session.selected_mesh] = MATERIALS.normalize_materials(materials)
    INTERNAL.store_mesh_state(session, slot_name, state)

    return true
end

function INTERNAL.report_mesh_inventory(slot_name, rows)
    local session = _studio_session

    if not session or session.closing == true or (not valid_look_slot(slot_name)
        and not STATE.is_extra(session, slot_name)) then
        return false
    end

    local result = {}

    for i = 1, math.min(#(rows or {}), 512) do
        local row = rows[i]

        if type(row) == "table" and MESHES.valid_key(row.key) then
            result[#result + 1] = {
                key = row.key,
                scope = tostring(row.scope or "root"),
                index = tonumber(row.index) or 1,
                material_count = tonumber(row.material_count) or 0,
            }
        end
    end

    local keys = {}

    for i = 1, #result do
        keys[i] = result[i].key .. "\30" .. result[i].material_count
    end

    local signature = table.concat(keys, "\31")

    session.mesh_inventory[slot_name] = result

    -- The studio only redraws on input, so it watches this to show scans that finish later
    if session.mesh_inventory_signatures[slot_name] ~= signature then
        session.mesh_inventory_signatures[slot_name] = signature
        session.report_revision = session.report_revision + 1
    end

    return true
end

function INTERNAL.mesh_label(key)
    local scope, index = MESHES.key_parts(key)

    if not scope then
        return nil
    end

    local scope_label = scope == "root" and loc("ui_mesh_base") or string.upper(INTERNAL.display_token(scope))

    return string.format("%s %02d  %s", loc("ui_mesh"), index, scope_label)
end

function INTERNAL.all_meshes_hidden(inventory, state)
    if not state or #inventory == 0 then
        return false
    end

    for _, entry in ipairs(inventory) do
        if state.hidden[entry.key] ~= true then
            return false
        end
    end

    return true
end

function INTERNAL.mesh_rows(session)
    local inventory = session.mesh_inventory[session.selected_slot] or {}
    local state = INTERNAL.selected_mesh_state(session, false)

    session.mesh_page, session.mesh_page_count = INTERNAL.clamp_page(session.mesh_page, #inventory, STUDIO_MESH_PAGE_SIZE)

    local rows = {}

    for _, entry in ipairs(INTERNAL.page_slice(inventory, session.mesh_page, STUDIO_MESH_PAGE_SIZE)) do
        local hidden = state and state.hidden[entry.key] == true
        local overrides = state and #(state.materials[entry.key] or {}) or 0

        rows[#rows + 1] = {
            id = entry.key,
            label = INTERNAL.mesh_label(entry.key),
            sub = loc("ui_mesh_details", entry.material_count, overrides),
            selected = session.selected_mesh == entry.key,
            hidden = hidden,
        }
    end

    return rows, #inventory, INTERNAL.all_meshes_hidden(inventory, state)
end

function INTERNAL.studio_snapshot()
    local session = _studio_session

    if not session or session.closing == true then
        return nil, loc("error_snapshot_bridge")
    end

    local player = get_local_player()

    if not player then
        return nil, loc("error_local_player_not_ready")
    end

    session.player = player

    -- Pages and modes are kept valid for what exists now, the rest of the snapshot only reads
    if INTERNAL.leave_unavailable_mode(session) then
        session.feedback = loc("feedback_nodes_unavailable")
    elseif session.item_mode == "units" and not RAW_UNITS.available()
        or session.item_mode == "assets" and not (RAW_UNITS.available() and CUSTOM_ASSETS.available()) then
        INTERNAL.set_library_mode(session, "slot")
        session.feedback = loc("feedback_units_require_resource_loader")
    end

    local catalog = studio_item_catalog()

    if not catalog then
        return nil, loc("error_master_cache_not_ready")
    end

    local item_entries = INTERNAL.selected_item_entries(session, catalog)
    session.item_page, session.item_page_count = INTERNAL.clamp_page(session.item_page, #item_entries, STUDIO_ITEM_PAGE_SIZE)
    local visible_items = INTERNAL.page_slice(item_entries, session.item_page, STUDIO_ITEM_PAGE_SIZE)
    local item_rows = {}

    for i = 1, #visible_items do
        local entry = visible_items[i]
        local slot_hint = session.item_mode == "slot" and entry.slot and (STUDIO_SLOT_LABELS[entry.slot] or entry.slot)
            or tostring(entry.sub or "")
        local selected = session.selected_item == entry.name

        if session.item_mode == "nodes" then
            local current_node = TRANSFORMS.normalize(
                session.extra_transforms[session.selected_slot]
            ).attach_node
            selected = selected or current_node == entry.name
        elseif session.item_mode == "materials" or session.item_mode == "assets" and CUSTOM_ASSETS.parse_entry_id(entry.name) then
            local material_item = session.item_mode == "materials" and entry.name
                or INTERNAL.asset_material_item(session, entry.name)
            local material_entry = INTERNAL.active_material_entry(session, material_item)
            local applied_material = material_entry
                and table.contains(INTERNAL.active_materials(session), material_entry)
            selected = selected or applied_material
            slot_hint = applied_material and loc("ui_material_applied", slot_hint) or slot_hint
        end

        item_rows[#item_rows + 1] = {
            id = entry.name,
            label = entry.label or INTERNAL.item_label(entry.name),
            sub = slot_hint,
            slot = entry.slot,
            selected = selected,
            applicable = INTERNAL.studio_item_is_applicable(session, entry.name),
        }
    end

    local preset_entries = INTERNAL.preset_entries()
    session.preset_page, session.preset_page_count = INTERNAL.clamp_page(session.preset_page, #preset_entries, STUDIO_PRESET_PAGE_SIZE)
    local visible_presets = INTERNAL.page_slice(preset_entries, session.preset_page, STUDIO_PRESET_PAGE_SIZE)

    for i = 1, #visible_presets do
        visible_presets[i].selected = session.selected_preset == visible_presets[i].id
    end

    local profile = profile_of(player)
    local source_loadout = profile and profile.loadout or {}
    local original_slots = {}
    local extra_slots = {}
    local slot_order = STATE.slot_order(session)

    for i = 1, #slot_order do
        local slot_name = slot_order[i]
        local is_extra = STATE.is_extra(session, slot_name)
        local item_name = session.applied[slot_name]
        local hidden = INTERNAL.slot_is_hidden(session, slot_name)
        local empty = session.empty[slot_name] == true
        local inherited = not is_extra and INTERNAL.original_item_name(source_loadout, slot_name) or nil
        local display_name = item_name or inherited
        local item_label = loc("generic_empty")
        local changed = STATE.slot_signature(session, slot_name) ~= STATE.slot_signature(session.live, slot_name)

        if hidden then
            item_label = loc("generic_hidden")
        elseif not empty and display_name then
            item_label = INTERNAL.item_label(display_name)
        end

        local slot_entry = {
            id = slot_name,
            label = INTERNAL.slot_label(slot_name, session),
            item = display_name,
            item_label = item_label,
            hidden = hidden,
            empty = empty,
            changed = changed,
            selected = slot_name == session.selected_slot,
            inherited = not is_extra and not hidden and not empty and item_name == nil,
        }

        if is_extra then
            extra_slots[#extra_slots + 1] = slot_entry
        else
            original_slots[#original_slots + 1] = slot_entry
        end
    end

    local extra_page_size = INTERNAL.extra_slot_page_size
    local extra_page_count = math.ceil(#extra_slots / extra_page_size)
    session.slot_page_count = math.max(1, 1 + extra_page_count)
    session.slot_page = math.clamp(session.slot_page or 1, 1, session.slot_page_count)

    local slots

    if session.slot_page == 1 then
        slots = original_slots
    else
        slots = INTERNAL.page_slice(extra_slots, session.slot_page - 1, extra_page_size)
    end

    local selected_details = session.item_mode ~= "nodes"
        and session.selected_item and mod.npclook_inspect_item(session.selected_item) or nil
    local detected_targets = session.detected_material_slots[session.selected_slot] or {}
    local material_targets = { MATERIALS.material_target_all }

    for i = 1, #detected_targets do
        material_targets[#material_targets + 1] = detected_targets[i]
    end

    local selected_materials = INTERNAL.active_materials(session)
    local mesh_rows, mesh_count, mesh_all_hidden

    if session.studio_tab == "meshes" then
        mesh_rows, mesh_count, mesh_all_hidden = INTERNAL.mesh_rows(session)
    end

    local selected_material_displays = {}

    for i = 1, #selected_materials do
        selected_material_displays[i] = MATERIALS.material_display(selected_materials[i])
    end

    local selected_visual_name = INTERNAL.selected_visual_item_name(session)
    local selected_variant_name = selected_visual_name
    local selected_variant_item = selected_variant_name and item_definition(selected_variant_name)
    local selected_variant_state = RAW_UNITS.normalize_variant_state(
        session.variants[session.selected_slot],
        selected_variant_name
    )
    local variant_families = selected_variant_item and selected_variant_item.npclook_raw_variant_families or {}
    local visibility_groups = selected_variant_item and selected_variant_item.npclook_raw_visibility_groups or {}
    session.variant_family_index = math.clamp(session.variant_family_index or 1, 1, math.max(#variant_families, 1))
    session.visibility_group_index = math.clamp(session.visibility_group_index or 1, 1, math.max(#visibility_groups, 1))
    local selected_family = variant_families[session.variant_family_index]
    local selected_group = visibility_groups[session.visibility_group_index]
    local selected_family_name = selected_family and tostring(selected_family.name or "") or nil
    local selected_group_name = selected_group
        and tostring(type(selected_group) == "table" and selected_group.name or selected_group)
        or nil
    local selected_mask_name = selected_visual_name
    local selected_mask_item = selected_mask_name and item_definition(selected_mask_name)
    local mask_rows = {}

    local selected_mask_slot = session.selected_slot

    if selected_mask_item and valid_look_slot(selected_mask_slot) then
        local rows = MASKS.rows(
            selected_mask_item,
            item_cache(),
            selected_mask_slot,
            session.masks[session.selected_slot]
        )

        for i = 1, #rows do
            local row = rows[i]

            mask_rows[i] = {
                can_toggle = row.can_toggle,
                enabled = row.enabled,
                field = row.field,
                field_label = loc(MASKS.field_label_key(row.field)),
                option_count = row.option_count,
                value_label = row.value_label,
            }
        end
    end

    local can_edit_variants = selected_variant_item ~= nil and selected_variant_item.npclook_raw_unit == true
        and (#variant_families > 0 or #visibility_groups > 0)
    local can_edit_masks = #mask_rows > 0

    if session.variant_control_mode == "visibility" and #visibility_groups == 0 then
        session.variant_control_mode = "families"
    elseif session.variant_control_mode ~= "visibility" and #variant_families == 0
        and #visibility_groups > 0 then
        session.variant_control_mode = "visibility"
    end

    -- The extra-slot controls share the bottom of the slot area with the first page of normal slots
    local selected_transform = TRANSFORMS.normalize(session.extra_transforms[session.selected_slot])
    local extra_controls = STATE.is_extra(session, session.selected_slot) and session.slot_page > 1

    if session.visual_options_mode == "masks" and not can_edit_masks then
        session.visual_options_mode = "variants"
    elseif session.visual_options_mode ~= "masks" and not can_edit_variants and can_edit_masks then
        session.visual_options_mode = "masks"
    end

    return {
        slots = slots,
        selected_slot = session.selected_slot,
        selected_slot_label = INTERNAL.slot_label(session.selected_slot, session),
        selected_opacity = util.normalize_opacity(session.opacity[session.selected_slot]),
        selected_hidden = INTERNAL.slot_is_hidden(session, session.selected_slot),
        clipboard_label = INTERNAL.slot_clipboard and INTERNAL.slot_clipboard.label or nil,
        studio_tab = session.studio_tab,
        mesh_rows = mesh_rows or {},
        mesh_count = mesh_count or 0,
        mesh_all_hidden = mesh_all_hidden == true,
        mesh_page = session.mesh_page,
        mesh_page_count = session.mesh_page_count or 1,
        selected_mesh = session.selected_mesh,
        mesh_target_label = INTERNAL.mesh_material_mode(session) and INTERNAL.mesh_label(session.selected_mesh) or nil,
        isolate_piece = session.isolate_piece,
        isolate_opacity = session.isolate_opacity,
        body_type = session.body_type,
        -- footstep = session.footstep,
        -- footstep_library = session.studio_tab == "character" and INTERNAL.footstep_library(session) or nil,
        body_types_available = INTERNAL.body_types_available(session),
        has_mesh_state = session.meshes[session.selected_slot] ~= nil,
        can_edit_meshes = INTERNAL.slot_visual_item_name(session, session.selected_slot) ~= nil,
        all_hidden = INTERNAL.all_slots_hidden(session),
        can_toggle_extra_first_person = extra_controls,
        can_toggle_extra_transform = extra_controls,
        can_edit_extra_transform = extra_controls and selected_transform.enabled,
        can_toggle_extra_transform_deform = extra_controls and selected_transform.enabled,
        can_toggle_extra_xyz_scale = extra_controls and selected_transform.enabled,
        selected_extra_transform = selected_transform,
        can_use_nodes = INTERNAL.node_library_available(session),
        can_use_gizmo = INTERNAL.node_library_available(session),
        gizmo_mode = session.gizmo_mode,
        gizmos_visible = session.gizmos_visible,
        node_mode = session.item_mode == "nodes",
        node_skeleton_visible = session.item_mode == "nodes" and session.node_skeleton_visible == true,
        selected_attach_node = selected_transform.attach_node,
        preview_attach_node = TRANSFORMS.normalize_attach_node(session.preview_attach_node) or selected_transform.attach_node,
        slot_page = session.slot_page,
        slot_page_count = session.slot_page_count,
        can_remove_extra_slot = STATE.is_extra(session, session.selected_slot),
        can_remove_all_extra_slots = #STATE.extra_ids(session) > 0,
        items = item_rows,
        item_mode = session.item_mode,
        can_use_units = RAW_UNITS.available(),
        can_use_assets = RAW_UNITS.available() and CUSTOM_ASSETS.available(),
        asset_material_selected = INTERNAL.selected_asset_material(session) ~= nil,
        asset_slot_label = (function()
            local engine_type = INTERNAL.selected_asset_material(session)

            if not engine_type then
                return nil
            end

            local material_slot, index, count = INTERNAL.selected_asset_slot(session, engine_type)

            return material_slot and string.format("%s %d/%d: %s",
                loc(engine_type == "material" and "ui_asset_material_slot" or "ui_asset_texture_slot"),
                index, count, material_slot) or loc("ui_asset_no_slots")
        end)(),
        can_type_asset_slot = INTERNAL.searched_slot_name(session) ~= nil,
        item_page = session.item_page,
        item_page_count = session.item_page_count,
        item_result_count = #item_entries,
        item_search = session.item_search or "",
        selected_item = session.selected_item,
        selected_item_applicable = session.selected_item ~= nil
            and INTERNAL.studio_item_is_applicable(session, session.selected_item),
        selected_details = selected_details,
        can_edit_variants = can_edit_variants,
        can_edit_masks = can_edit_masks,
        can_switch_visual_options = can_edit_variants and can_edit_masks,
        visual_options_mode = session.visual_options_mode == "masks" and "masks" or "variants",
        can_switch_variant_controls = #variant_families > 0 and #visibility_groups > 0,
        variant_control_mode = session.variant_control_mode == "visibility"
            and "visibility" or "families",
        mask_rows = mask_rows,
        variant_family_count = #variant_families,
        variant_family_index = session.variant_family_index,
        variant_family_name = selected_family_name,
        variant_family_options = selected_family and selected_family.options or {},
        variant_family_value = selected_family_name and selected_variant_state.families[selected_family_name] or nil,
        visibility_group_count = #visibility_groups,
        visibility_group_index = session.visibility_group_index,
        visibility_group_name = selected_group_name,
        visibility_group_value = selected_group_name and selected_variant_state.visibility[selected_group_name] or nil,
        show_authored_slots = session.item_mode == "slot",
        material_mode = session.item_mode == "materials",
        selected_materials = selected_material_displays,
        material_targets = material_targets,
        material_target = session.material_target or MATERIALS.material_target_all,
        material_target_label = type(session.material_target) == "string" and session.material_target ~= ""
            and MATERIALS.material_target_label(session.material_target)
            or loc("ui_material_target_all"),
        can_pick_materials = STATE.valid_slot(session, session.selected_slot),
        presets = visible_presets,
        preset_page = session.preset_page,
        preset_page_count = session.preset_page_count,
        selected_preset = session.selected_preset,
        dirty_count = INTERNAL.studio_dirty_count(session),
        can_undo = #session.history > 0,
        can_redo = #session.redo > 0,
        inspect_mode = session.inspect_mode == true,
        camera_focus = session.camera_focus,
        feedback = session.feedback or "",
    }
end

local STUDIO_ACTIONS = {}

-- mutate returns false when nothing changed
function INTERNAL.stage(session, slot_rule, mutate)
    local slot_name = session.selected_slot

    if slot_rule == "extra" and not STATE.is_extra(session, slot_name) then
        session.feedback = loc("feedback_extra_slot_select")
        return false
    elseif slot_rule == "any" and not STATE.valid_slot(session, slot_name) then
        session.feedback = loc("feedback_select_destination")
        return false
    end

    local previous = INTERNAL.history_snapshot(session)

    if mutate(slot_name) == false then
        return false
    end

    session.preview_item = nil
    session.preview_material_item = nil
    INTERNAL.record_history_change(session, previous)

    return true
end

-- The selected extra's transform, normalized again after the edit
function INTERNAL.edit_transform(session, edit)
    return INTERNAL.stage(session, "extra", function(id)
        local transform = TRANSFORMS.normalize(session.extra_transforms[id])

        if edit(transform, id) == false then
            return false
        end

        session.extra_transforms[id] = TRANSFORMS.normalize(transform)
        session.feedback = loc("feedback_extra_transform_updated")
    end)
end

-- Library modes that no longer fit the selected slot fall back to the slot library
function INTERNAL.leave_unavailable_mode(session)
    if session.item_mode == "nodes" and not INTERNAL.node_library_available(session) then
        session.item_mode = "slot"
        session.item_page = 1
        session.selected_item = nil
        session.preview_attach_node = nil
        session.node_skeleton_visible = false
        session.item_search_cache_key = nil
        session.item_search_results = nil

        return true
    end

    return false
end

-- Selecting a slot drops everything picked for the previous one
function INTERNAL.focus_slot(session, slot_name)
    session.selected_slot = slot_name
    session.selected_item = nil
    session.selected_mesh = nil
    session.mesh_page = 1
    session.preview_item = nil
    session.preview_material_item = nil
    session.preview_attach_node = nil
    session.material_target = nil
    session.variant_family_index = 1
    session.visibility_group_index = 1
    session.variant_control_mode = "families"
    session.item_applicability_cache = {}
    session.slot_page = STATE.is_extra(session, slot_name)
        and 1 + math.ceil(table.index_of(STATE.extra_ids(session), slot_name) / INTERNAL.extra_slot_page_size)
        or 1
    INTERNAL.leave_unavailable_mode(session)
end

STUDIO_ACTIONS.camera_focus = function(session, action)
    local camera = CAMERA_FOCUS_LABELS[action.camera] and action.camera or "full"

    session.camera_focus = camera
    session.feedback = loc("feedback_camera_focus", CAMERA_FOCUS_LABELS[camera])
end

STUDIO_ACTIONS.toggle_inspect = function(session)
    session.inspect_mode = not session.inspect_mode
    session.camera_reset_revision = session.camera_reset_revision + 1
    session.feedback = session.inspect_mode and loc("feedback_inspect_on") or loc("feedback_inspect_off")
end

STUDIO_ACTIONS.reset_camera = function(session)
    session.camera_reset_revision = session.camera_reset_revision + 1
    session.feedback = loc("feedback_camera_reset")
end

-- Clicking a library row: materials preview on the slot, pieces preview in it
function INTERNAL.preview_entry(session, item_name)
    if session.item_mode == "materials" then
        session.preview_item = nil
        session.preview_material_item = item_name
        session.feedback = loc("feedback_selected_material", INTERNAL.display_token(item_name))
        return
    elseif session.item_mode == "assets" and CUSTOM_ASSETS.parse_entry_id(item_name) then
        session.preview_item = nil
        session.preview_material_item = INTERNAL.asset_material_item(session, item_name)
        session.feedback = session.preview_material_item
            and loc("feedback_selected_material", INTERNAL.display_token(item_name))
            or loc("feedback_asset_slot_missing")
        return
    end

    session.preview_material_item = nil
    session.preview_item = nil
    session.variant_family_index = 1
    session.visibility_group_index = 1
    session.variant_control_mode = "families"

    if not INTERNAL.studio_item_is_applicable(session, item_name) then
        session.feedback = loc("error_visual_slot_unavailable")
    elseif INTERNAL.preview_candidate_is_safe(session, item_name) then
        session.preview_item = item_name
        session.feedback = loc("feedback_previewing_item", INTERNAL.item_label(item_name))
    else
        session.feedback = loc("feedback_preview_attachment_cycle")
    end
end

STUDIO_ACTIONS.cycle_item = function(session, action)
    local catalog = studio_item_catalog()
    local entries = catalog and INTERNAL.selected_item_entries(session, catalog) or {}
    local count = #entries

    if count == 0 then
        session.feedback = loc("feedback_no_library_pieces")
        return
    end

    local current_index = 0

    for i = 1, count do
        if entries[i].name == session.selected_item then
            current_index = i
            break
        end
    end

    local next_index = (current_index - 1 + INTERNAL.signed_delta(action.delta, 1)) % count + 1
    local entry = entries[next_index]

    session.selected_item = entry.name
    session.item_page = math.ceil(next_index / STUDIO_ITEM_PAGE_SIZE)

    if session.item_mode == "nodes" then
        session.preview_attach_node = entry.name
        session.feedback = loc("feedback_previewing_node", tostring(entry.name))
    else
        INTERNAL.preview_entry(session, entry.name)
    end
end

STUDIO_ACTIONS.set_search = function(session, action)
    local query = INTERNAL.truncate_search_query(action.query)

    if query ~= session.item_search then
        session.item_search = query
        session.item_search_cache_key = nil
        session.item_search_results = nil
        session.item_page = 1
        -- session.footstep_page = 1
        session.feedback = query == "" and loc("feedback_search_clear") or loc("feedback_searching", query)
    end
end

STUDIO_ACTIONS.select_slot = function(session, action)
    if not STATE.valid_slot(session, action.slot) then
        return false
    end

    INTERNAL.focus_slot(session, action.slot)
    session.camera_focus = nil
    session.feedback = loc("feedback_selected_item", INTERNAL.slot_label(action.slot, session))
end

STUDIO_ACTIONS.slot_page = function(session, action)
    session.slot_page = session.slot_page + INTERNAL.signed_delta(action.delta)
end

STUDIO_ACTIONS.set_opacity = function(session, action)
    local value = util.normalize_opacity(action.value)

    return INTERNAL.stage(session, "any", function(slot_name)
        session.opacity[slot_name] = value ~= util.opacity_default and value or nil
        session.feedback = loc("feedback_opacity_set", value)
    end)
end

-- The slot clipboard outlives preset loads and Studio sessions until the mod reloads
INTERNAL.slot_clipboard = nil

-- Extras keep their materials in the transform, normal slots in the materials map
function INTERNAL.capture_slot(session, slot_name)
    local is_extra = STATE.is_extra(session, slot_name)

    if not STATE.valid_slot(session, slot_name) then
        return nil, loc("feedback_select_destination")
    end

    local hidden = session.suppressed[slot_name] == true
    local item_name = not hidden and INTERNAL.slot_visual_item_name(session, slot_name) or nil

    if not item_name and not hidden then
        return nil, loc("feedback_clone_slot_empty")
    end

    local transform = is_extra and TRANSFORMS.normalize(session.extra_transforms[slot_name]) or nil

    return {
        source_slot = slot_name,
        anchor = STATE.anchor(session, slot_name),
        label = INTERNAL.slot_label(slot_name, session),
        item_name = item_name,
        hidden = hidden,
        transform = transform,
        materials = transform and transform.materials or MATERIALS.normalize_materials(session.materials[slot_name]),
        variants = item_name and session.variants[slot_name]
            and RAW_UNITS.normalize_variant_state(session.variants[slot_name], item_name) or nil,
        masks = not is_extra and item_name and session.masks[slot_name] and MASKS.clone_state(session.masks[slot_name]) or nil,
        opacity = session.opacity[slot_name],
        hidden_opacity_restore = session.hidden_opacity_restore[slot_name],
        meshes = item_name and session.meshes[slot_name] and MESHES.normalize_state(session.meshes[slot_name], item_name) or nil,
    }
end

function INTERNAL.clipboard_item_usable(session, clip)
    if not clip.item_name then
        return true
    end

    local item = item_definition(clip.item_name)

    if not item then
        return false, loc("feedback_clone_slot_empty")
    elseif util.item_is_2d(item, clip.item_name)
        or item.npclook_raw_unit ~= true and not util.item_has_visual_base(item, profile_breed_name(profile_of(session.player))) then
        return false, loc("error_visual_slot_unavailable")
    end

    return true
end

function INTERNAL.write_clip_to_slot(session, slot_name, clip)
    local materials = MATERIALS.normalize_materials(clip.materials)

    session.applied[slot_name] = clip.item_name
    session.suppressed[slot_name] = clip.hidden or nil
    session.empty[slot_name] = not clip.item_name and not clip.hidden or nil
    session.variants[slot_name] = clip.variants and RAW_UNITS.normalize_variant_state(clip.variants, clip.item_name) or nil
    session.opacity[slot_name] = clip.opacity
    session.hidden_opacity_restore[slot_name] = clip.hidden_opacity_restore
    session.meshes[slot_name] = clip.meshes and MESHES.normalize_state(clip.meshes, clip.item_name) or nil

    if STATE.is_extra(session, slot_name) then
        local transform = TRANSFORMS.normalize(clip.transform or session.extra_transforms[slot_name])

        transform.materials = materials
        session.extra_transforms[slot_name] = TRANSFORMS.normalize(transform)
        session.masks[slot_name] = nil
    else
        session.materials[slot_name] = #materials > 0 and materials or nil
        -- Mask fields are authored per slot
        session.masks[slot_name] = clip.masks and clip.source_slot == slot_name and MASKS.clone_state(clip.masks) or nil
    end
end

-- Extras never nest, so only a paste into a normal slot can loop the attachments
function INTERNAL.paste_creates_cycle(session, slot_name, clip)
    if STATE.is_extra(session, slot_name) then
        return false
    end

    local applied = shallow_copy(session.applied)
    local suppressed = shallow_copy(session.suppressed)
    local empty = shallow_copy(session.empty)

    applied[slot_name] = clip.item_name
    suppressed[slot_name] = clip.hidden or nil
    empty[slot_name] = not clip.item_name and not clip.hidden or nil

    return INTERNAL.creates_cycle(session, applied, suppressed, empty)
end

function INTERNAL.paste_clip(session, clip, as_extra)
    local usable, usable_error = INTERNAL.clipboard_item_usable(session, clip)

    if not usable then
        session.feedback = usable_error
        return false
    elseif not as_extra and INTERNAL.paste_creates_cycle(session, session.selected_slot, clip) then
        session.feedback = loc("feedback_preview_attachment_cycle")
        return false
    end

    local target
    local pasted = INTERNAL.stage(session, not as_extra and "any" or nil, function(slot_name)
        target = slot_name

        if as_extra then
            target = STATE.next_extra_id(session)
            session.extra_anchors[target] = clip.anchor
            session.extra_transforms[target] = TRANSFORMS.normalize(clip.transform)
        end

        INTERNAL.write_clip_to_slot(session, target, clip)
    end)

    if pasted then
        INTERNAL.focus_slot(session, target)
    end

    return pasted, target
end

STUDIO_ACTIONS.clone_slot = function(session)
    local clip, clip_error = INTERNAL.capture_slot(session, session.selected_slot)

    if not clip then
        session.feedback = clip_error
        return false
    end

    local ok, id = INTERNAL.paste_clip(session, clip, true)

    if ok then
        session.feedback = loc("feedback_slot_cloned", INTERNAL.slot_label(id, session))
    end

    return ok
end

STUDIO_ACTIONS.copy_slot = function(session)
    local clip, clip_error = INTERNAL.capture_slot(session, session.selected_slot)

    if not clip then
        session.feedback = clip_error
        return false
    end

    INTERNAL.slot_clipboard = clip
    session.feedback = loc("feedback_slot_copied", clip.label)
end

local function paste_from_clipboard(session, as_extra)
    local clip = INTERNAL.slot_clipboard

    if not clip then
        session.feedback = loc("feedback_clipboard_empty")
        return false
    end

    local ok, slot_name = INTERNAL.paste_clip(session, clip, as_extra)

    if ok then
        session.feedback = loc("feedback_slot_pasted", INTERNAL.slot_label(slot_name, session))
    end

    return ok
end

STUDIO_ACTIONS.paste_slot_extra = function(session)
    return paste_from_clipboard(session, true)
end

STUDIO_ACTIONS.paste_slot_into = function(session)
    return paste_from_clipboard(session, false)
end

STUDIO_ACTIONS.add_extra_slot = function(session)
    local id = STATE.next_extra_id(session)
    local ok = INTERNAL.stage(session, "any", function(slot_name)
        session.extra_anchors[id] = STATE.anchor(session, slot_name)
        session.extra_transforms[id] = TRANSFORMS.normalize(nil)
        session.empty[id] = true
    end)

    if ok then
        INTERNAL.focus_slot(session, id)
        session.feedback = loc("feedback_extra_slot_added", INTERNAL.slot_label(id, session))
    end

    return ok
end

STUDIO_ACTIONS.remove_extra_slot = function(session)
    local anchor = session.extra_anchors[session.selected_slot]
    local ok = INTERNAL.stage(session, "extra", function(id)
        INTERNAL.drop_slot(session, id)
    end)

    if ok then
        INTERNAL.focus_slot(session, anchor)
        session.feedback = loc("feedback_extra_slot_removed")
    end

    return ok
end

STUDIO_ACTIONS.remove_all_extra_slots = function(session)
    local ids = STATE.extra_ids(session)
    local selected_anchor = session.extra_anchors[session.selected_slot]

    if #ids == 0 then
        return false
    end

    INTERNAL.stage(session, nil, function()
        for _, id in ipairs(ids) do
            INTERNAL.drop_slot(session, id)
        end
    end)

    if selected_anchor then
        INTERNAL.focus_slot(session, selected_anchor)
    end

    session.slot_page = 1
    session.feedback = loc("feedback_extra_slots_removed", #ids)
end

-- Field names the transform panel and the gizmo may set
INTERNAL.TRANSFORM_FIELDS = table.set({ "px", "py", "pz", "rx", "ry", "rz", "scale", "scale_x", "scale_y", "scale_z" })
INTERNAL.SCALE_FIELDS = table.set({ "scale", "scale_x", "scale_y", "scale_z" })

STUDIO_ACTIONS.set_extra_transform = function(session, action)
    local value = TRANSFORMS.finite(action.value, nil)

    if not INTERNAL.TRANSFORM_FIELDS[action.field] or value == nil then
        return false
    end

    return INTERNAL.edit_transform(session, function(transform)
        transform[action.field] = value
    end)
end

STUDIO_ACTIONS.adjust_extra_transform = function(session, action)
    local field = action.field

    if not INTERNAL.TRANSFORM_FIELDS[field] then
        return false
    end

    return INTERNAL.edit_transform(session, function(transform)
        local current = TRANSFORMS.finite(transform[field], TRANSFORMS.DEFAULT[field])
        local value = current + TRANSFORMS.finite(action.delta, 0)

        if INTERNAL.SCALE_FIELDS[field] then
            value = math.clamp(value, -30, 30)
        end

        if value == current then
            return false
        end

        transform[field] = value
    end)
end

STUDIO_ACTIONS.set_extra_transform_values = function(session, action)
    local values = type(action.values) == "table" and action.values or {}
    local result = INTERNAL.edit_transform(session, function(transform)
        local changed = false

        for field in pairs(INTERNAL.TRANSFORM_FIELDS) do
            local value = TRANSFORMS.finite(values[field], nil)

            if value ~= nil and value ~= transform[field] then
                transform[field] = value
                changed = true
            end
        end

        return changed
    end)

    -- Gizmo drags commit from the preview, so the Studio has to be told to redraw
    session.report_revision = session.report_revision + 1

    return result
end

-- Switching the pivot moves the offset by the reported pivot so the piece stays where it is
STUDIO_ACTIONS.toggle_extra_pivot = function(session)
    return INTERNAL.edit_transform(session, function(transform, id)
        local offset = session.pivot_offsets[id]
        local sign = transform.pivot and -1 or 1

        if type(offset) == "table" and transform.enabled and not transform.deform then
            transform.px = transform.px + sign * offset[1]
            transform.py = transform.py + sign * offset[2]
            transform.pz = transform.pz + sign * offset[3]
        end

        transform.pivot = not transform.pivot
    end)
end

STUDIO_ACTIONS.toggle_gizmos = function(session)
    session.gizmos_visible = not session.gizmos_visible
end

STUDIO_ACTIONS.gizmo_mode = function(session, action)
    local mode = (action.mode == "move" or action.mode == "rotate" or action.mode == "scale") and action.mode or nil

    session.gizmo_mode = mode ~= session.gizmo_mode and mode or nil
end

STUDIO_ACTIONS.reset_extra_transform = function(session)
    local ok = INTERNAL.edit_transform(session, function(transform)
        for field in pairs(INTERNAL.TRANSFORM_FIELDS) do
            transform[field] = TRANSFORMS.DEFAULT[field]
        end
    end)

    if ok then
        session.feedback = loc("feedback_extra_transform_reset")
    end

    return ok
end

STUDIO_ACTIONS.toggle_extra_first_person = function(session)
    local ok = INTERNAL.edit_transform(session, function(transform)
        transform.first_person = not transform.first_person
    end)

    if ok then
        session.feedback = loc("feedback_extra_first_person_updated")
    end

    return ok
end

STUDIO_ACTIONS.toggle_extra_xyz_scale = function(session)
    return INTERNAL.edit_transform(session, function(transform)
        if transform.xyz_scale then
            transform.scale = transform.scale_z
        else
            transform.scale_x = transform.scale
            transform.scale_y = transform.scale
            transform.scale_z = transform.scale
        end

        transform.xyz_scale = not transform.xyz_scale
    end)
end

-- Transform and deform decide whether nodes and the gizmo apply
local function toggle_transform_flag(session, field)
    local ok = INTERNAL.edit_transform(session, function(transform)
        transform[field] = not transform[field]
    end)

    if ok then
        session.preview_attach_node = nil
        INTERNAL.leave_unavailable_mode(session)
    end

    return ok
end

STUDIO_ACTIONS.toggle_extra_transform = function(session)
    return toggle_transform_flag(session, "enabled")
end

STUDIO_ACTIONS.toggle_extra_transform_deform = function(session)
    return toggle_transform_flag(session, "deform")
end

function INTERNAL.selected_variant_item_and_state(session)
    local item_name = INTERNAL.selected_visual_item_name(session)
    local item = item_name and item_definition(item_name)

    if not item or item.npclook_raw_unit ~= true then
        return nil
    end

    return item, RAW_UNITS.normalize_variant_state(session.variants[session.selected_slot], item_name), item_name
end

-- Variant and mask edits show the piece they belong to, which can be a library pick not worn yet
function INTERNAL.stage_piece_setting(session, field, value, item_name)
    local ok = INTERNAL.stage(session, nil, function(slot_name)
        session[field][slot_name] = value
    end)

    if ok then
        session.preview_item = item_name
    end

    return ok
end

local function cycle_index(index, count, delta)
    return ((index or 1) - 1 + INTERNAL.signed_delta(delta, 1)) % count + 1
end

local function option_name(option)
    return tostring(type(option) == "table" and option.name or option)
end

STUDIO_ACTIONS.cycle_variant_family = function(session, action)
    local item = INTERNAL.selected_variant_item_and_state(session)
    local count = item and #(item.npclook_raw_variant_families or {}) or 0

    if count == 0 then
        return false
    end

    session.variant_family_index = cycle_index(session.variant_family_index, count, action.delta)
end

-- The authored default sits before the first option
STUDIO_ACTIONS.cycle_variant_option = function(session, action)
    local item, variant, item_name = INTERNAL.selected_variant_item_and_state(session)
    local families = item and item.npclook_raw_variant_families or {}
    local family = families[math.clamp(session.variant_family_index, 1, math.max(#families, 1))]

    if not family then
        return false
    end

    local family_name = tostring(family.name or "")
    local options = family.options or {}
    local current_index = 0

    for i, option in ipairs(options) do
        if option_name(option) == variant.families[family_name] then
            current_index = i
            break
        end
    end

    local next_index = (current_index + INTERNAL.signed_delta(action.delta, 1)) % (#options + 1)

    variant.families[family_name] = next_index > 0 and option_name(options[next_index]) or nil

    return INTERNAL.stage_piece_setting(session, "variants", variant, item_name)
end

STUDIO_ACTIONS.cycle_visibility_group = function(session, action)
    local item = INTERNAL.selected_variant_item_and_state(session)
    local count = item and #(item.npclook_raw_visibility_groups or {}) or 0

    if count == 0 then
        return false
    end

    session.visibility_group_index = cycle_index(session.visibility_group_index, count, action.delta)
end

-- Authored, shown, hidden
STUDIO_ACTIONS.cycle_visibility_value = function(session, action)
    local item, variant, item_name = INTERNAL.selected_variant_item_and_state(session)
    local groups = item and item.npclook_raw_visibility_groups or {}
    local group = groups[math.clamp(session.visibility_group_index, 1, math.max(#groups, 1))]

    if not group then
        return false
    end

    local name = option_name(group)
    local values = { nil, true, false }
    local current = variant.visibility[name]
    local index = cycle_index(current == nil and 1 or current and 2 or 3, 3, action.delta)

    variant.visibility[name] = values[index]

    return INTERNAL.stage_piece_setting(session, "variants", variant, item_name)
end

STUDIO_ACTIONS.cycle_visual_options_mode = function(session)
    session.visual_options_mode = session.visual_options_mode == "masks" and "variants" or "masks"
end

STUDIO_ACTIONS.cycle_variant_control_mode = function(session)
    session.variant_control_mode = session.variant_control_mode == "visibility" and "families" or "visibility"
end

-- Masks are authored per normal slot
function INTERNAL.selected_mask_item_and_state(session)
    local slot_name = session.selected_slot
    local item_name = valid_look_slot(slot_name) and INTERNAL.selected_visual_item_name(session)
    local item = item_name and item_definition(item_name)
    local fields = item and MASKS.available_fields(item, item_cache(), slot_name) or {}

    if #fields == 0 then
        return nil
    end

    return item, MASKS.normalize_state(session.masks[slot_name], item_name, fields), item_name, slot_name
end

STUDIO_ACTIONS.toggle_mask_field = function(session, action)
    local item, mask, item_name, slot_name = INTERNAL.selected_mask_item_and_state(session)

    if not item or type(action.field) ~= "string" then
        return false
    end

    local next_mask = MASKS.toggle_field(item, item_cache(), slot_name, mask, action.field)

    return INTERNAL.stage_piece_setting(session, "masks", next_mask, item_name)
end

STUDIO_ACTIONS.cycle_mask_value = function(session, action)
    local item, mask, item_name, slot_name = INTERNAL.selected_mask_item_and_state(session)

    if not item or type(action.field) ~= "string" then
        return false
    end

    local next_mask, changed = MASKS.cycle_field(item, item_cache(), slot_name, mask, action.field,
        INTERNAL.signed_delta(action.delta, 1))

    return changed and INTERNAL.stage_piece_setting(session, "masks", next_mask, item_name)
end

STUDIO_ACTIONS.item_mode = function(session, action)
    local mode = action.mode

    if (mode == "units" or mode == "assets") and not RAW_UNITS.available() then
        session.feedback = loc("feedback_units_require_resource_loader")
        return false
    elseif mode == "assets" and not CUSTOM_ASSETS.available() then
        session.feedback = loc("feedback_assets_unavailable")
        return false
    elseif mode == "nodes" and not INTERNAL.node_library_available(session) then
        session.feedback = loc("feedback_nodes_unavailable")
        return false
    elseif mode == "materials" and not STATE.valid_slot(session, session.selected_slot) or not LIBRARY_MODE_LABELS[mode] then
        mode = "slot"
    end

    INTERNAL.set_library_mode(session, mode)
    session.feedback = loc("feedback_library_mode", LIBRARY_MODE_LABELS[mode])
end

function INTERNAL.set_library_mode(session, mode)
    session.item_mode = mode
    session.selected_item = nil
    session.preview_item = nil
    session.preview_material_item = nil
    session.preview_attach_node = nil
    session.node_skeleton_visible = mode == "nodes" and session.node_skeleton_visible == true
    session.variant_family_index = 1
    session.visibility_group_index = 1
    session.variant_control_mode = "families"
    session.item_page = 1
    session.item_search = mode == "nodes" and "" or session.item_search
    session.item_search_cache_key = nil
    session.item_search_results = nil
end

STUDIO_ACTIONS.cycle_asset_slot = function(session, action)
    local engine_type = INTERNAL.selected_asset_material(session)
    local options = engine_type and INTERNAL.asset_slot_options(engine_type) or {}

    if #options <= 1 then
        return false
    end

    local _, index = INTERNAL.selected_asset_slot(session, engine_type)

    session.asset_slot_index[engine_type] = cycle_index(index, #options, action.delta)
    session.preview_material_item = INTERNAL.asset_material_item(session, session.selected_item)
    session.feedback = loc("feedback_asset_slot", tostring(options[session.asset_slot_index[engine_type]]))
end

STUDIO_ACTIONS.type_asset_slot = function(session)
    local engine_type = INTERNAL.selected_asset_material(session)
    local value = INTERNAL.searched_slot_name(session)

    if not engine_type or not value then
        return false
    end

    local typed = INTERNAL.typed_asset_slots[engine_type == "material" and "material" or "texture"]

    for i = #typed, 1, -1 do
        if typed[i] == value then
            table.remove(typed, i)
        end
    end

    table.insert(typed, 1, value)

    while #typed > 16 do
        table.remove(typed)
    end

    INTERNAL.typed_asset_slot_revision = INTERNAL.typed_asset_slot_revision + 1
    session.asset_slot_index[engine_type] = 1
    session.preview_material_item = INTERNAL.asset_material_item(session, session.selected_item)
    session.feedback = loc("feedback_asset_slot", value)
end

STUDIO_ACTIONS.studio_tab = function(session, action)
    local tab = (action.tab == "meshes" or action.tab == "character") and action.tab or "look"

    -- -- Pieces and footsteps share the search box
    -- if (tab == "character") ~= (session.studio_tab == "character") then
    --     STUDIO_ACTIONS.set_search(session, { query = "" })
    -- end

    session.studio_tab = tab
    session.selected_mesh = nil
    session.mesh_page = 1
    session.preview_material_item = nil
    session.isolate_piece = session.isolate_piece and tab == "meshes"

    -- The Meshes tab pairs with a material library
    if tab == "meshes" and session.item_mode ~= "materials" and session.item_mode ~= "assets"
        and STATE.valid_slot(session, session.selected_slot) then
        INTERNAL.set_library_mode(session, "materials")
    end

    session.feedback = tab == "meshes" and loc("feedback_meshes_tab") or loc("feedback_look_tab")
end

STUDIO_ACTIONS.mesh_page = function(session, action)
    session.mesh_page = session.mesh_page + INTERNAL.signed_delta(action.delta)
end

-- Only how the worn pieces bend, the pieces stay
STUDIO_ACTIONS.set_body_type = function(session, action)
    local body_type = live_visual.body.normalize(action.body_type)

    if body_type and not INTERNAL.body_types_available(session) then
        session.feedback = loc("feedback_body_unavailable")
        return false
    end

    return INTERNAL.stage(session, nil, function()
        session.body_type = body_type
        session.feedback = loc("feedback_body_type_set")
    end)
end

-- STUDIO_ACTIONS.set_footstep = function(session, action)
--     local footstep = FOOTSTEPS.normalize(action.footstep)
--
--     return INTERNAL.stage(session, nil, function()
--         session.footstep = footstep
--         session.feedback = loc("feedback_footstep_set")
--     end)
-- end

-- STUDIO_ACTIONS.footstep_page = function(session, action)
--     session.footstep_page = session.footstep_page + INTERNAL.signed_delta(action.delta)
-- end

STUDIO_ACTIONS.toggle_isolate = function(session)
    session.isolate_piece = not session.isolate_piece
    session.feedback = session.isolate_piece and loc("feedback_isolate_on") or loc("feedback_isolate_off")
end

STUDIO_ACTIONS.isolate_opacity = function(session, action)
    session.isolate_opacity = util.normalize_opacity(action.value)
end

STUDIO_ACTIONS.select_mesh = function(session, action)
    if not MESHES.valid_key(action.mesh) then
        return false
    end

    local same = session.selected_mesh == action.mesh and session.selected_mesh_slot == session.selected_slot

    session.selected_mesh = not same and action.mesh or nil
    session.selected_mesh_slot = session.selected_slot
    session.preview_material_item = nil
    session.feedback = session.selected_mesh and loc("feedback_mesh_selected") or loc("feedback_mesh_cleared")
end

-- Mesh edits sit on the piece the slot shows, worn or from the profile
local function stage_mesh_edit(session, edit)
    return INTERNAL.stage(session, "any", function(slot_name)
        local mesh_state = INTERNAL.selected_mesh_state(session, true)

        if not mesh_state or edit(mesh_state) == false then
            session.feedback = mesh_state and session.feedback or loc("feedback_hide_nothing")
            return false
        end

        INTERNAL.store_mesh_state(session, slot_name, mesh_state)
    end)
end

STUDIO_ACTIONS.toggle_mesh_hidden = function(session, action)
    if not MESHES.valid_key(action.mesh) then
        return false
    end

    return stage_mesh_edit(session, function(mesh_state)
        local hidden = not mesh_state.hidden[action.mesh]

        mesh_state.hidden[action.mesh] = hidden or nil
        session.feedback = hidden and loc("feedback_mesh_hidden") or loc("feedback_mesh_shown")
    end)
end

STUDIO_ACTIONS.toggle_all_meshes_hidden = function(session)
    local inventory = session.mesh_inventory[session.selected_slot] or {}

    return stage_mesh_edit(session, function(mesh_state)
        if #inventory == 0 then
            session.feedback = loc("feedback_hide_nothing")
            return false
        end

        local hidden = not INTERNAL.all_meshes_hidden(inventory, mesh_state)

        for _, entry in ipairs(inventory) do
            mesh_state.hidden[entry.key] = hidden or nil
        end

        session.feedback = hidden and loc("feedback_meshes_all_hidden") or loc("feedback_meshes_all_shown")
    end)
end

STUDIO_ACTIONS.reset_meshes = function(session)
    return INTERNAL.stage(session, "any", function(slot_name)
        if not session.meshes[slot_name] then
            return false
        end

        session.meshes[slot_name] = nil
        session.feedback = loc("feedback_meshes_reset")
    end)
end

STUDIO_ACTIONS.item_page = function(session, action)
    session.item_page = session.item_page + INTERNAL.signed_delta(action.delta)
end

STUDIO_ACTIONS.cycle_material_target = function(session, action)
    local options = { MATERIALS.material_target_all }

    for _, target in ipairs(session.detected_material_slots[session.selected_slot] or {}) do
        options[#options + 1] = target
    end

    local current = session.material_target or MATERIALS.material_target_all
    local index = cycle_index(math.max(table.index_of(options, current), 1), #options, action.delta)

    session.material_target = options[index] ~= MATERIALS.material_target_all and options[index] or nil
    session.feedback = loc("feedback_material_target", session.material_target
        and MATERIALS.material_target_label(session.material_target) or loc("ui_material_target_all"))
end

STUDIO_ACTIONS.select_item = function(session, action)
    local item_name = action.item

    if session.item_mode == "nodes" then
        local node_name = TRANSFORMS.normalize_attach_node(item_name)

        if not node_name or not INTERNAL.attachment_node_available(session, node_name) then
            return false
        end

        session.selected_item = node_name
        session.preview_attach_node = node_name
        session.preview_item = nil
        session.preview_material_item = nil
        session.feedback = loc("feedback_previewing_node", tostring(node_name))
        return
    elseif type(item_name) ~= "string"
        or not (session.item_mode == "assets" and CUSTOM_ASSETS.parse_entry_id(item_name) or item_definition(item_name)) then
        return false
    end

    session.selected_item = item_name
    INTERNAL.preview_entry(session, item_name)
end

-- Materials toggle on the selected mesh in the Meshes tab, otherwise on the slot
local function wear_material(session)
    local material_item = session.item_mode == "materials" and session.selected_item
        or INTERNAL.asset_material_item(session, session.selected_item)

    if not material_item or not INTERNAL.studio_item_is_applicable(session, session.selected_item) then
        session.feedback = loc("feedback_select_material")
        return false
    elseif INTERNAL.mesh_material_mode(session)
        and not MESHES.supports_override(MATERIALS.material_override_item(item_cache(), material_item)) then
        session.feedback = loc("feedback_mesh_material_unsupported")
        return false
    end

    return INTERNAL.stage(session, "any", function()
        local materials = INTERNAL.active_materials(session)
        local entry = INTERNAL.active_material_entry(session, material_item)
        local index = table.index_of(materials, entry)

        if index > 0 then
            table.remove(materials, index)
            session.feedback = loc("feedback_material_removed", MATERIALS.material_display(entry))
        else
            materials[#materials + 1] = entry
            session.feedback = loc("feedback_material_applied", MATERIALS.material_display(entry))
        end

        if not INTERNAL.set_active_materials(session, materials) then
            session.feedback = loc("feedback_select_piece")
            return false
        end

        -- Library rows mark the materials worn on the target
        session.item_search_cache_key = nil
    end)
end

local function wear_node(session)
    local node_name = TRANSFORMS.normalize_attach_node(session.selected_item)

    if not INTERNAL.node_library_available(session) then
        session.feedback = loc("feedback_nodes_unavailable")
        return false
    elseif not node_name or not INTERNAL.attachment_node_available(session, node_name) then
        session.feedback = loc("feedback_select_node")
        return false
    end

    local ok = INTERNAL.edit_transform(session, function(transform)
        transform.attach_node = node_name
    end)

    if ok then
        session.preview_attach_node = nil
        session.feedback = loc("feedback_node_attached", tostring(node_name))
    end

    return ok
end

-- A new piece drops the settings that belonged to the piece before it
local function wear_piece(session)
    local item_name = session.selected_item

    if not item_name then
        session.feedback = loc("feedback_select_piece")
        return false
    elseif not INTERNAL.studio_item_is_applicable(session, item_name) then
        session.feedback = loc("error_visual_slot_unavailable")
        return false
    elseif not INTERNAL.preview_candidate_is_safe(session, item_name) then
        session.feedback = loc("feedback_preview_attachment_cycle")
        return false
    end

    return INTERNAL.stage(session, "any", function(slot_name)
        local previous_item = session.applied[slot_name]
            or not STATE.is_extra(session, slot_name) and INTERNAL.original_item_name(INTERNAL.session_source_loadout(session), slot_name)
        local item = item_definition(item_name)

        if previous_item ~= item_name then
            -- Component targets do not carry across pieces
            INTERNAL.set_selected_materials(session, MATERIALS.filter_materials_for_targets(INTERNAL.selected_materials(session), {}))
        end

        session.applied[slot_name] = item_name
        session.suppressed[slot_name] = nil
        session.empty[slot_name] = nil

        -- A freshly worn piece should be visible
        if util.normalize_opacity(session.opacity[slot_name]) == 0 then
            INTERNAL.set_slot_hidden(session, slot_name, false)
        end

        local variant = session.variants[slot_name]
        local mask = session.masks[slot_name]
        local mesh_state = session.meshes[slot_name]

        if not (item and item.npclook_raw_unit == true and type(variant) == "table" and variant.item_name == item_name) then
            session.variants[slot_name] = nil
        end

        if not (type(mask) == "table" and mask.item_name == item_name) then
            session.masks[slot_name] = nil
        end

        if not (type(mesh_state) == "table" and mesh_state.item_name == item_name) then
            session.meshes[slot_name] = nil
        end

        session.feedback = loc("feedback_wore_piece", INTERNAL.slot_label(slot_name, session))
    end)
end

STUDIO_ACTIONS.wear_item = function(session)
    if session.item_mode == "nodes" then
        return wear_node(session)
    elseif session.item_mode == "materials" or INTERNAL.selected_asset_material(session) then
        return wear_material(session)
    end

    return wear_piece(session)
end

STUDIO_ACTIONS.reset_attach_node = function(session)
    if not INTERNAL.node_library_available(session) then
        session.feedback = loc("feedback_nodes_unavailable")
        return false
    end

    local ok = INTERNAL.edit_transform(session, function(transform)
        if not transform.attach_node then
            return false
        end

        transform.attach_node = nil
    end)

    if ok then
        session.selected_item = nil
        session.preview_attach_node = nil
        session.feedback = loc("feedback_node_reset")
    end

    return ok
end

STUDIO_ACTIONS.toggle_node_skeleton = function(session)
    if not INTERNAL.node_library_available(session) then
        session.feedback = loc("feedback_nodes_unavailable")
        return false
    end

    session.node_skeleton_visible = not session.node_skeleton_visible
    session.feedback = session.node_skeleton_visible and loc("feedback_node_skeleton_on") or loc("feedback_node_skeleton_off")
end

STUDIO_ACTIONS.clear_materials = function(session)
    return INTERNAL.stage(session, "any", function()
        if #INTERNAL.active_materials(session) == 0 then
            return false
        end

        INTERNAL.set_active_materials(session, {})
        session.item_search_cache_key = nil
        session.feedback = loc("feedback_materials_cleared")
    end)
end

function INTERNAL.slot_visual_item_name(session, slot_name)
    if session.empty[slot_name] then
        return nil
    end

    return session.applied[slot_name]
        or not STATE.is_extra(session, slot_name) and INTERNAL.original_item_name(INTERNAL.session_source_loadout(session), slot_name)
        or nil
end

function INTERNAL.slot_is_hidden(session, slot_name)
    return session.suppressed[slot_name] == true or util.normalize_opacity(session.opacity[slot_name]) == 0
end

-- 0% opacity instead of removing the piece, so it keeps its masks, materials and transform
function INTERNAL.set_slot_hidden(session, slot_name, hidden)
    if not hidden then
        -- Codes from older builds removed the piece instead
        session.suppressed[slot_name] = nil

        if util.normalize_opacity(session.opacity[slot_name]) == 0 then
            local entry = session.hidden_opacity_restore[slot_name]
            local restore = type(entry) == "table" and entry.item_name == INTERNAL.slot_visual_item_name(session, slot_name)
                and util.normalize_opacity(entry.opacity) or util.opacity_default

            session.opacity[slot_name] = restore ~= 0 and restore ~= util.opacity_default and restore or nil
        end

        session.hidden_opacity_restore[slot_name] = nil

        return true
    elseif INTERNAL.slot_is_hidden(session, slot_name) or not INTERNAL.slot_visual_item_name(session, slot_name) then
        return false
    end

    session.hidden_opacity_restore[slot_name] = {
        item_name = INTERNAL.slot_visual_item_name(session, slot_name),
        opacity = session.opacity[slot_name],
    }
    session.opacity[slot_name] = 0

    return true
end

STUDIO_ACTIONS.hide_slot = function(session)
    return INTERNAL.stage(session, "any", function(slot_name)
        local hidden = INTERNAL.slot_is_hidden(session, slot_name)

        if not INTERNAL.set_slot_hidden(session, slot_name, not hidden) then
            session.feedback = loc("feedback_hide_nothing")
            return false
        end

        session.feedback = hidden and loc("feedback_shown_slot") or loc("feedback_hidden_slot")
    end)
end

STUDIO_ACTIONS.empty_slot = function(session)
    -- Materials and an extra's transform stay for the next piece worn there
    return INTERNAL.stage(session, "any", function(slot_name)
        session.applied[slot_name] = nil
        session.suppressed[slot_name] = nil
        session.empty[slot_name] = true
        session.variants[slot_name] = nil
        session.masks[slot_name] = nil
        session.meshes[slot_name] = nil
        session.opacity[slot_name] = nil
        session.preview_attach_node = nil
        session.feedback = loc("feedback_empty_slot")
    end)
end

STUDIO_ACTIONS.restore_slot = function(session)
    local slot_name = session.selected_slot
    local ok = INTERNAL.stage(session, "any", function()
        if STATE.is_extra(session, slot_name) and not session.live.extra_anchors[slot_name] then
            INTERNAL.drop_slot(session, slot_name)
        else
            STATE.copy_slot(session, session.live, slot_name)
        end

        session.feedback = loc("feedback_restored_slot")
    end)

    if ok then
        INTERNAL.focus_slot(session, STATE.valid_slot(session, slot_name) and slot_name or "slot_gear_upperbody")
    end

    return ok
end

STUDIO_ACTIONS.preset_page = function(session, action)

    session.preset_page = session.preset_page + INTERNAL.signed_delta(action.delta)
end

STUDIO_ACTIONS.select_preset = function(session, action)
    if type(action.preset) ~= "string" then
        return false
    end

    session.selected_preset = action.preset
end

function INTERNAL.all_slots_hidden(session)
    local found = false

    for _, slot_name in ipairs(STATE.slot_order(session)) do
        if INTERNAL.slot_visual_item_name(session, slot_name) or session.suppressed[slot_name] then
            found = true

            if not INTERNAL.slot_is_hidden(session, slot_name) then
                return false
            end
        end
    end

    return found
end

STUDIO_ACTIONS.full_hide = function(session)
    local hide = not INTERNAL.all_slots_hidden(session)

    return INTERNAL.stage(session, nil, function()
        for _, slot_name in ipairs(STATE.slot_order(session)) do
            INTERNAL.set_slot_hidden(session, slot_name, hide)
        end

        session.feedback = hide and loc("feedback_full_hide") or loc("feedback_full_show")
    end)
end

STUDIO_ACTIONS.undo = function(session)
    local snapshot = table.remove(session.history)

    if snapshot then
        session.redo[#session.redo + 1] = INTERNAL.history_snapshot(session)
        INTERNAL.restore_history_snapshot(session, snapshot)
        session.feedback = loc("feedback_undo")
    end
end

STUDIO_ACTIONS.redo = function(session)
    local snapshot = table.remove(session.redo)

    if snapshot then
        session.history[#session.history + 1] = INTERNAL.history_snapshot(session)
        INTERNAL.restore_history_snapshot(session, snapshot)
        session.feedback = loc("feedback_redo")
    end
end

STUDIO_ACTIONS.revert_stage = function(session)
    INTERNAL.replace_stage(session, session.live)
    table.clear(session.history)
    table.clear(session.redo)
    session.feedback = loc("feedback_reverted")
end

function INTERNAL.stage_look_code(session, code)
    local state, count_or_error = CODES.decode(code)

    if not state then
        return false, count_or_error
    elseif INTERNAL.creates_cycle(session, state.applied, state.suppressed, state.empty) then
        return false, loc("feedback_preview_attachment_cycle")
    end

    local previous = INTERNAL.history_snapshot(session)

    INTERNAL.replace_stage(session, state)
    INTERNAL.record_history_change(session, previous)

    return true, count_or_error
end

-- The staged look as a code, with every slot spelled out
function INTERNAL.export_code(session)
    local profile = profile_of(session.player)

    return CODES.encode(LOOK.export_state(profile, session), CODES.metadata(profile))
end

STUDIO_ACTIONS.import_code = function(session, action)
    local ok, count_or_error = INTERNAL.stage_look_code(session, action.code)
    session.feedback = ok and loc("feedback_imported", count_or_error) or loc("feedback_import_failed", tostring(count_or_error))
end

STUDIO_ACTIONS.save_player_preset = function(session, action)
    local name = PLAYER_PRESETS.normalize_name(action.name)

    if name == "" then
        session.feedback = loc("feedback_preset_name_required")
        return
    end

    local previous_presets = PLAYER_PRESETS.clone()
    local index = PLAYER_PRESETS.index(name)
    local code = INTERNAL.export_code(session)

    if index then
        PLAYER_PRESETS.items[index].name = name
        PLAYER_PRESETS.items[index].code = code
    else
        PLAYER_PRESETS.items[#PLAYER_PRESETS.items + 1] = { name = name, code = code }
    end

    PLAYER_PRESETS.sort()

    local saved, save_error = PLAYER_PRESETS.write()

    if not saved then
        PLAYER_PRESETS.items = previous_presets
        session.feedback = loc("feedback_preset_save_failed", tostring(save_error))
        return
    end

    session.selected_preset = name
    session.preset_page = math.ceil((PLAYER_PRESETS.index(name) or 1) / STUDIO_PRESET_PAGE_SIZE)
    session.feedback = loc("feedback_preset_saved", name)
    LOADOUT_PRESETS.presets_changed()
end

STUDIO_ACTIONS.load_player_preset = function(session)
    local index = session.selected_preset and PLAYER_PRESETS.index(session.selected_preset)
    local preset = index and PLAYER_PRESETS.items[index]

    if not preset then
        session.feedback = loc("feedback_select_player_preset")
        return
    end

    local ok, count_or_error = INTERNAL.stage_look_code(session, preset.code)
    session.feedback = ok
        and loc("feedback_preset_loaded", preset.name, count_or_error)
        or loc("feedback_import_failed", tostring(count_or_error))
end

STUDIO_ACTIONS.delete_player_preset = function(session)
    local index = session.selected_preset and PLAYER_PRESETS.index(session.selected_preset)
    local preset = index and PLAYER_PRESETS.items[index]

    if not preset then
        session.feedback = loc("feedback_select_player_preset")
        return
    end

    local previous_presets = PLAYER_PRESETS.clone()
    table.remove(PLAYER_PRESETS.items, index)

    local saved, save_error = PLAYER_PRESETS.write()

    if not saved then
        PLAYER_PRESETS.items = previous_presets
        session.feedback = loc("feedback_preset_delete_failed", tostring(save_error))
        return
    end

    session.selected_preset = nil
    session.feedback = loc("feedback_preset_deleted", preset.name)
    LOADOUT_PRESETS.preset_deleted(preset.name)
end

STUDIO_ACTIONS.copy_code = function(session)
    session.feedback = copy_to_clipboard(INTERNAL.export_code(session)) and loc("feedback_export_copied")
        or loc("feedback_clipboard_unavailable")
end

STUDIO_ACTIONS.commit = function(session)
    local ok, err = mod.npclook_commit_state(session)

    if not ok then
        session.feedback = loc("feedback_apply_failed", tostring(err or loc("generic_unknown")))
        return
    end

    -- Both copies take what was applied, so anything the commit dropped does not read as clean
    STATE.restore(session.live, _look_state)
    STATE.restore(session, _look_state)
    table.clear(session.history)
    table.clear(session.redo)
    session.preview_item = nil
    session.preview_material_item = nil
    session.feedback = loc("feedback_applied")
end

STUDIO_ACTIONS.reset_player = function(session)
    if not mod.npclook_reset_all() then
        session.feedback = loc("feedback_reset_failed")
        return
    end

    STATE.clear(session)
    STATE.clear(session.live)
    table.clear(session.detected_material_slots)
    session.material_target = nil
    session.selected_slot = "slot_gear_upperbody"
    session.slot_page = 1
    table.clear(session.history)
    table.clear(session.redo)
    session.preview_item = nil
    session.preview_material_item = nil
    session.feedback = loc("feedback_reset")
end

STUDIO_ACTIONS.refresh_player = function(session)
    local ok, err = mod.npclook_refresh_look()
    session.feedback = ok and loc("feedback_refreshed") or loc("feedback_refresh_failed", tostring(err or loc("generic_unknown")))
end

function INTERNAL.studio_action(action)
    local session = _studio_session
    local handler = type(action) == "table" and STUDIO_ACTIONS[action.kind]

    if not session or session.closing == true or not handler then
        return false
    end

    if handler(session, action) == false then
        return false
    end

    -- The preview rebuilds only when what it shows changed
    local signature = INTERNAL.preview_visual_signature(session)

    if signature ~= session.preview_signature then
        session.preview_signature = signature
        session.preview_revision = session.preview_revision + 1
    end

    return true
end

-- Item identity is enough: the shared cache hands out the same item until its settings change
studio_preview_snapshot = function()
    local session = _studio_session

    if not session or session.closing == true then
        return nil, loc("error_snapshot_bridge")
    end

    local player = get_local_player() or session.player

    if not player then
        return nil, loc("error_local_player_not_ready")
    end

    session.player = player

    local cache = session.preview_cache

    if not cache or cache.preview_revision ~= session.preview_revision then
        local profile = profile_of(player)
        local state = INTERNAL.preview_state(session)

        -- The staged look never loops, only a previewed piece can
        if LOOK.has_attachment_cycle(profile and profile.loadout, state, profile_breed_name(profile)) then
            session.preview_item = nil
            session.feedback = loc("feedback_preview_attachment_cycle")
            state = INTERNAL.preview_state(session)
        end

        local plan, plan_error = live_visual.plan_for(profile, state)
        local item_names = {}

        for slot_name, value in pairs(plan and plan.loadout or {}) do
            item_names[slot_name] = type(value) == "table" and value.name or value
        end

        for id, item_name in pairs(state.applied) do
            if STATE.is_extra(state, id) then
                item_names[id] = item_name
            end
        end

        if not plan then
            session.feedback = tostring(plan_error)
        end

        cache = {
            preview_plan = plan,
            preview_item_names = item_names,
            preview_revision = session.preview_revision,
        }
        session.preview_cache = cache
    end

    cache.player = player
    cache.selected_slot = session.selected_slot
    cache.mesh_tab = session.studio_tab == "meshes"
    cache.camera_focus = session.camera_focus
    cache.inspect_mode = session.inspect_mode == true
    cache.camera_reset_revision = session.camera_reset_revision
    cache.node_skeleton_visible = session.item_mode == "nodes" and session.node_skeleton_visible == true
    cache.gizmo_mode = INTERNAL.node_library_available(session) and session.gizmos_visible and session.gizmo_mode or nil
    cache.preview_attach_node = session.item_mode == "nodes"
        and (TRANSFORMS.normalize_attach_node(session.preview_attach_node)
            or TRANSFORMS.normalize(session.extra_transforms[session.selected_slot]).attach_node)
        or nil

    return cache
end

function INTERNAL.report_detected_material_slots(slot_name, slots, authoritative)
    local session = _studio_session

    if not session or session.closing == true or (not valid_look_slot(slot_name)
        and not STATE.is_extra(session, slot_name)) then
        return false
    end

    local result = {}
    local seen = {}

    for i = 1, math.min(#(slots or {}), 128) do
        local target = MATERIALS.normalize_material_target(slots[i])

        if target and not seen[target] then
            seen[target] = true
            result[#result + 1] = target
        end
    end

    -- The detector orders actual spawned item components by their display label.
    local previous = session.detected_material_slots[slot_name]

    session.detected_material_slots[slot_name] = result

    if table.concat(previous or {}, "\31") ~= table.concat(result, "\31") then
        session.report_revision = session.report_revision + 1
    end

    if session.selected_slot == slot_name and authoritative == true then
        local previous_materials = INTERNAL.selected_materials(session)
        local filtered_materials = MATERIALS.filter_materials_for_targets(previous_materials, result)

        if MATERIALS.material_list_signature(previous_materials)
            ~= MATERIALS.material_list_signature(filtered_materials) then
            INTERNAL.set_selected_materials(session, filtered_materials)
            session.item_search_cache_key = nil
            session.preview_revision = (session.preview_revision or 0) + 1
        end
    end

    if session.selected_slot == slot_name and session.material_target and not seen[session.material_target] then
        session.material_target = nil
        session.preview_revision = (session.preview_revision or 0) + 1
    end

    return true
end

mod.npclook_view_api = {
    begin = INTERNAL.begin_studio_session,
    active = function()
        return _studio_session ~= nil and _studio_session.closing ~= true
    end,
    available = INTERNAL.studio_session_available,
    closing = INTERNAL.studio_session_closing,
    attach_view = INTERNAL.studio_attach_view,
    detach_view = INTERNAL.studio_detach_view,
    view_attached = INTERNAL.studio_view_attached,
    snapshot = INTERNAL.studio_snapshot,
    preview_snapshot = studio_preview_snapshot,
    item_cache = item_cache,
    material_targets_from_item_maps = MATERIALS.material_targets_from_item_maps,
    report_material_slots = INTERNAL.report_detected_material_slots,
    report_mesh_inventory = INTERNAL.report_mesh_inventory,
    report_revision = function()
        local session = _studio_session

        return session and session.closing ~= true and session.report_revision or nil
    end,
    report_pivot_offset = function(slot_name, offset)
        local session = _studio_session

        if session and session.closing ~= true and type(slot_name) == "string" then
            session.pivot_offsets[slot_name] = type(offset) == "table" and offset or nil
        end
    end,
    preview_input = function()
        local session = _studio_session

        if session and session.closing ~= true then
            return session.preview_input, session.preview_pointer_blocked
        end
    end,
    set_preview_input = function(input_service, pointer_blocked)
        local session = _studio_session

        if session and session.closing ~= true then
            session.preview_input = input_service
            session.preview_pointer_blocked = pointer_blocked
        end
    end,
    action = INTERNAL.studio_action,
    finish = INTERNAL.finish_studio_session,
}

function INTERNAL.register_studio_view(view_name, module_path, class_name, view_settings)
    package.loaded[module_path] = nil

    local view_class = mod:io_dofile(module_path)

    if type(view_class) ~= "table" then
        error(string.format("Could not load view class %s", class_name))
    end

    package.preload[module_path] = function()
        return view_class
    end

    mod:register_view({
        view_name = view_name,
        view_settings = view_settings,
        view_transitions = {},
        view_options = {
            close_all = false,
            close_previous = false,
        },
    })
end

-- name, module, class, view settings beyond the shared ones
INTERNAL.STUDIO_VIEWS = {
    {
        VIEW_CONFIG.preview_name, VIEW_CONFIG.preview_module_path, "NPCLookStudioPreviewView", {
            display_name = loc("view_preview_name"),
            game_world_blur = 0.7,
            package = VIEW_CONFIG.preview_package,
            levels = { VIEW_CONFIG.studio_level },
        },
    },
    {
        VIEW_CONFIG.studio_name, VIEW_CONFIG.studio_module_path, "NPCLookStudioView", {
            display_name = loc("view_studio_name"),
            game_world_blur = 0,
            package = VIEW_CONFIG.studio_package,
        },
    },
}

-- A view file that does not load is reported; the Studio stays closed
function INTERNAL.ensure_studio_view_registered()
    if _studio_view_registered then
        return true
    end

    for _, view in ipairs(INTERNAL.STUDIO_VIEWS) do
        local view_name, module_path, class_name, settings = view[1], view[2], view[3], view[4]

        settings.init_view_function = function()
            return true
        end
        settings.class = class_name
        settings.path = module_path
        settings.disable_game_world = false
        settings.load_always = true
        settings.load_in_hub = true
        settings.state_bound = true
        settings.use_transition_ui = false
        settings.allow_hud = false

        local ok, err = xpcall(INTERNAL.register_studio_view, util.traceback, view_name, module_path, class_name, settings)

        if not ok then
            mod:error("Studio view registration failed: %s", tostring(err))
            return false
        end
    end

    _studio_view_registered = true

    return true
end

function INTERNAL.close_studio_views(ui_manager)
    for _, view_name in ipairs({ VIEW_CONFIG.preview_name, VIEW_CONFIG.studio_name }) do
        if ui_manager:view_active(view_name) then
            ui_manager:close_view(view_name)
        end
    end
end

function INTERNAL.open_studio_views(ui_manager, player)
    if not mod.npclook_view_api.begin(player) then
        error("the session could not start")
    end

    local context = {
        player = player,
        preview_view_name = VIEW_CONFIG.preview_name,
    }

    for _, view_name in ipairs({ VIEW_CONFIG.preview_name, VIEW_CONFIG.studio_name }) do
        if not ui_manager:open_view(view_name, nil, false, false, nil, context) then
            error(string.format("%s is unavailable", view_name))
        end
    end
end

-- A view that fails while it opens would leave the session and its input lock behind: both go with it
function INTERNAL.open_studio()
    local player = get_local_player()
    local ui_manager = Managers.ui

    if not player or not ui_manager or not INTERNAL.ensure_studio_view_registered() then
        return false
    end

    if ui_manager:view_active(VIEW_CONFIG.studio_name) or ui_manager:view_active(VIEW_CONFIG.preview_name) then
        INTERNAL.close_studio_views(ui_manager)
        return true
    end

    local ok, err = xpcall(INTERNAL.open_studio_views, util.traceback, ui_manager, player)

    if not ok then
        INTERNAL.close_studio_views(ui_manager)
        INTERNAL.finish_studio_session(true)
        mod:error("Studio failed to open: %s", tostring(err))
    end

    return ok
end

mod.npclook_open_studio = INTERNAL.open_studio

mod:command("npclook_ui", loc("command_open"), function()
    if not get_local_player() then
        mod:echo(loc("error_local_player_not_ready"))
        return
    end

    INTERNAL.open_studio()
end)

-- What the runtime calls
local Studio = {}

function Studio.input_locked(player)
    return _studio_session ~= nil and _studio_session.closing ~= true and player == get_local_player()
end

Studio.finish_session = INTERNAL.finish_studio_session
Studio.close_views = INTERNAL.close_studio_views
Studio.refresh_localized_names = INTERNAL.refresh_localized_names

return Studio
