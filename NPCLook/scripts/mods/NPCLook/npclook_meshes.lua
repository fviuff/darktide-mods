local mod = get_mod("NPCLook")
local MATERIALS = mod.npclook_module("npclook_materials")

-- Mesh keys are "<scope>#<index>", the scope is the item that owns the unit or "root"
local Meshes = {}

local ROOT_SCOPE = "root"
local HIDDEN_LIMIT = 256
local MATERIAL_LIMIT = 32
local reported_errors = {}


local safe_unit_alive = mod.npclook_module("npclook_util").safe_unit_alive

function Meshes.key(scope, index)
    return tostring(scope or ROOT_SCOPE) .. "#" .. tostring(index)
end

function Meshes.key_parts(key)
    if type(key) ~= "string" then
        return nil, nil
    end

    local scope, index = string.match(key, "^(.+)#(%d+)$")
    index = tonumber(index)

    if not scope or not index or index < 1 then
        return nil, nil
    end

    return scope, index
end

function Meshes.valid_key(key)
    return Meshes.key_parts(key) ~= nil and #key <= 512
end

-- normalize_materials is provided by the material schema so entries stay comparable.
function Meshes.normalize_state(value, item_name)
    if type(value) ~= "table" then
        return nil
    end

    if type(item_name) == "string" and type(value.item_name) == "string" and value.item_name ~= item_name then
        return nil
    end

    local result = {
        item_name = type(item_name) == "string" and item_name or type(value.item_name) == "string" and value.item_name or nil,
        hidden = {},
        materials = {},
    }
    local hidden_count = 0

    for key, hidden in pairs(type(value.hidden) == "table" and value.hidden or {}) do
        if hidden == true and Meshes.valid_key(key) and hidden_count < HIDDEN_LIMIT then
            result.hidden[key] = true
            hidden_count = hidden_count + 1
        end
    end

    local material_count = 0

    for key, entries in pairs(type(value.materials) == "table" and value.materials or {}) do
        if Meshes.valid_key(key) and material_count < HIDDEN_LIMIT then
            local normalized = MATERIALS.normalize_materials(entries)

            while #normalized > MATERIAL_LIMIT do
                table.remove(normalized)
            end

            if #normalized > 0 then
                result.materials[key] = normalized
                material_count = material_count + 1
            end
        end
    end

    if not result.item_name or next(result.hidden) == nil and next(result.materials) == nil then
        return nil
    end

    return result
end

function Meshes.clone_state(value)
    return Meshes.normalize_state(value)
end

function Meshes.clone_map(values)
    local result = {}

    for slot_name, value in pairs(type(values) == "table" and values or {}) do
        local state = type(slot_name) == "string" and Meshes.normalize_state(value) or nil

        if state then
            result[slot_name] = state
        end
    end

    return result
end

function Meshes.signature(value)
    local state = Meshes.normalize_state(value)

    if not state then
        return ""
    end

    local hidden = table.keys(state.hidden)
    local material_keys = table.keys(state.materials)
    local parts = { state.item_name }

    table.sort(hidden)
    table.sort(material_keys)

    for i = 1, #hidden do
        parts[#parts + 1] = "h:" .. hidden[i]
    end

    for i = 1, #material_keys do
        local key = material_keys[i]
        parts[#parts + 1] = "m:" .. key .. "=" .. table.concat(state.materials[key], "\30")
    end

    return table.concat(parts, "\31")
end

function Meshes.same_maps(left, right)
    local seen = {}

    for slot_name, value in pairs(type(left) == "table" and left or {}) do
        seen[slot_name] = true

        if Meshes.signature(value) ~= Meshes.signature(type(right) == "table" and right[slot_name]) then
            return false
        end
    end

    for slot_name, value in pairs(type(right) == "table" and right or {}) do
        if not seen[slot_name] and Meshes.signature(value) ~= "" then
            return false
        end
    end

    return true
end

-- Units

function Meshes.mesh_count(unit)
    return safe_unit_alive(unit) and Unit.num_meshes(unit) or 0
end

function Meshes.material_count(unit, index)
    return Mesh.num_materials(Unit.mesh(unit, index))
end

-- Item names are the same in the Studio preview, extra slots and the live character
function Meshes.scoped_units(roots, attachment_maps, item_name_maps, root_item_name)
    local result = {}
    local seen = {}

    local function scope_for(unit)
        for i = 1, #(item_name_maps or {}) do
            local name = item_name_maps[i] and item_name_maps[i][unit]

            if type(name) == "string" and name ~= "" and name ~= root_item_name then
                return name
            end
        end

        return ROOT_SCOPE
    end

    local function add(unit)
        if not unit or seen[unit] or not safe_unit_alive(unit) then
            return
        end

        seen[unit] = true
        result[#result + 1] = {
            unit = unit,
            scope = scope_for(unit),
        }
    end

    for i = 1, #(roots or {}) do
        add(roots[i])
    end

    for i = 1, #(attachment_maps or {}) do
        for parent, children in pairs(attachment_maps[i] or {}) do
            add(parent)

            for _, child in pairs(type(children) == "table" and children or {}) do
                add(child)
            end
        end
    end

    return result
end

local detail_names

-- Mesh indices of a unit that are lower detail levels of its other meshes
local function detail_meshes(unit)
    local result = {}

    if Unit.num_lod_objects(unit) == 0 then
        return result
    end

    local data = mod.npclook_module("npclook_detail_meshes")

    if not detail_names then
        detail_names = {}

        for name in string.gmatch(data.names, "%x+") do
            detail_names[name] = true
        end
    end

    local node_names = Unit.debug_get_node_names(unit)
    local names = {}
    local present = {}

    for index = 1, Unit.num_meshes(unit) do
        local name = string.match(node_names[Mesh.node(Unit.mesh(unit, index))] or "", "^#ID%[(%x+)%]$")

        if name then
            names[index] = name
            present[name] = true
        end
    end

    for index, name in pairs(names) do
        local is_detail = detail_names[name]

        -- A name real meshes use too only counts next to a mesh they never come with
        for _, partner in ipairs(data.reused[name] or {}) do
            is_detail = is_detail or present[partner]
        end

        result[index] = is_detail
    end

    return result
end

function Meshes.inventory(scoped_units)
    local rows = {}
    local seen = {}

    for i = 1, #(scoped_units or {}) do
        local entry = scoped_units[i]
        local details = detail_meshes(entry.unit)

        for index = 1, Meshes.mesh_count(entry.unit) do
            local key = Meshes.key(entry.scope, index)

            if not seen[key] and not details[index] then
                seen[key] = true
                rows[#rows + 1] = {
                    key = key,
                    scope = entry.scope,
                    index = index,
                    material_count = Meshes.material_count(entry.unit, index),
                }
            end
        end
    end

    table.sort(rows, function(left, right)
        if left.scope ~= right.scope then
            return left.scope == ROOT_SCOPE or right.scope ~= ROOT_SCOPE and left.scope < right.scope
        end

        return left.index < right.index
    end)

    return rows
end

local function report_once(key, message)
    if reported_errors[key] then
        return
    end

    reported_errors[key] = true
    mod:error("Mesh override failed (%s): %s", tostring(key), tostring(message))
end

local function mesh_materials(unit, index, material_slot)
    local mesh = Unit.mesh(unit, index)

    if type(material_slot) == "string" and material_slot ~= "" then
        return Mesh.has_material(mesh, material_slot) and { Mesh.material(mesh, material_slot) } or {}
    end

    local materials = {}

    for material_index = 1, Mesh.num_materials(mesh) do
        materials[material_index] = Mesh.material(mesh, material_index)
    end

    return materials
end

local function apply_property(materials, setter, property_name, value)
    if type(property_name) ~= "string" then
        return 0
    end

    for i = 1, #materials do
        setter(materials[i], property_name, value)
    end

    return #materials
end

-- Mirrors VisualLoadoutCustomization._apply_material_override_item on one mesh.
local function apply_override_to_mesh(unit, index, override)
    local applied = 0
    local all_materials = mesh_materials(unit, index)

    for _, data in pairs(override.scalar_material_overrides or {}) do
        applied = applied + apply_property(all_materials, Material.set_scalar, data.property_name, data.value)
    end

    for _, data in pairs(override.vector2_material_overrides or {}) do
        local value = data.value or {}
        applied = applied + apply_property(all_materials, Material.set_vector2, data.property_name, Vector2(value[1] or 0, value[2] or 0))
    end

    for _, data in pairs(override.vector3_material_overrides or {}) do
        local value = data.value or {}
        applied = applied + apply_property(all_materials, Material.set_vector3, data.property_name, Vector3(value[1] or 0, value[2] or 0, value[3] or 0))
    end

    for _, data in pairs(override.vector4_material_overrides or {}) do
        local value = data.value or {}
        applied = applied + apply_property(all_materials, Material.set_vector4, data.property_name, Color(value[2] or 0, value[3] or 0, value[4] or 0, value[1] or 0))
    end

    for _, data in pairs(override.texture_material_overrides or {}) do
        local texture = data.texture

        if type(texture) == "string" and texture ~= "" then
            applied = applied + apply_property(
                mesh_materials(unit, index, data.material_slot),
                Material.set_texture,
                data.texture_slot,
                texture
            )
        end
    end

    return applied
end

local PER_MESH_FIELDS = {
    "scalar_material_overrides",
    "vector2_material_overrides",
    "vector3_material_overrides",
    "vector4_material_overrides",
    "texture_material_overrides",
}

-- Whole-material swaps cannot target one mesh.
function Meshes.supports_override(override)
    if type(override) ~= "table" then
        return false
    end

    for i = 1, #PER_MESH_FIELDS do
        local values = override[PER_MESH_FIELDS[i]]

        if type(values) == "table" and next(values) ~= nil then
            return true
        end
    end

    return false
end

-- Every detail level is a mesh of its own, so an edited unit stays on the level the Studio shows
local function hold_highest_detail(unit)
    for i = 1, Unit.num_lod_objects(unit) do
        local lod_object = Unit.lod_object(unit, i)
        local lod_group = LODObject.lod_group(lod_object)

        if lod_group then
            LODGroup.remove_lod_object(lod_group, lod_object)
        end

        LODObject.set_static_select(lod_object, 0)
    end

    Unit.set_unit_culling(unit, false)
end

function Meshes.apply(scoped_units, state, item_definitions)
    state = Meshes.normalize_state(state)

    if not state then
        return
    end

    for i = 1, #(scoped_units or {}) do
        local entry = scoped_units[i]
        local unit = entry.unit
        local edited = false

        for index = 1, Meshes.mesh_count(unit) do
            local key = Meshes.key(entry.scope, index)
            local entries = state.materials[key]

            edited = edited or state.hidden[key] or entries ~= nil

            if state.hidden[key] then
                Unit.set_mesh_visibility(unit, index, false)
            end

            for j = 1, #(entries or {}) do
                local item_name = MATERIALS.material_item_name(entries[j])
                local override = MATERIALS.material_override_item(item_definitions, item_name)

                if type(override) == "table" then
                    local ok, applied = pcall(apply_override_to_mesh, unit, index, override)

                    if not ok then
                        report_once(key .. "|" .. tostring(item_name), applied)
                    end
                end
            end
        end

        if edited then
            hold_highest_detail(unit)
        end
    end
end

-- Native visibility updates show every mesh again; only hidden meshes need reapplying.
function Meshes.apply_visibility(scoped_units, state)
    if type(state) ~= "table" or type(state.hidden) ~= "table" or next(state.hidden) == nil then
        return
    end

    for i = 1, #(scoped_units or {}) do
        local entry = scoped_units[i]

        for index = 1, Meshes.mesh_count(entry.unit) do
            if state.hidden[Meshes.key(entry.scope, index)] then
                Unit.set_mesh_visibility(entry.unit, index, false)
            end
        end
    end
end

-- A first-person unit from its own model (base_unit_1p) numbers its meshes differently
local function first_person_model_differs(item_name)
    local item = item_name and rawget(mod.npclook_item_cache() or {}, item_name)
    local base_unit_1p = type(item) == "table" and item.base_unit_1p

    return type(base_unit_1p) == "string" and base_unit_1p ~= "" and base_unit_1p ~= item.base_unit
end

-- The first-person units of a slot that share their model with third person
local function shared_first_person_units(slot)
    local names = slot.item_name_by_unit_1p or {}
    local kept = {}

    if slot.unit_1p and not first_person_model_differs(names[slot.unit_1p] or slot.item and slot.item.name) then
        kept[slot.unit_1p] = true
    end

    for unit, name in pairs(names) do
        if not first_person_model_differs(name) then
            kept[unit] = true
        end
    end

    return kept
end

local function filtered_map(attachment_map, kept)
    local result = {}

    for parent, children in pairs(attachment_map or {}) do
        if kept[parent] then
            local list = {}

            for _, child in ipairs(children) do
                if kept[child] then
                    list[#list + 1] = child
                end
            end

            result[parent] = list
        end
    end

    return result
end

-- Every unit the slot spawned, scoped by the item it belongs to
function Meshes.slot_scoped_units(slot, root_item_name)
    if type(slot) ~= "table" then
        return {}
    end

    local kept = shared_first_person_units(slot)

    return Meshes.scoped_units(
        { slot.unit_3p, kept[slot.unit_1p] and slot.unit_1p or nil },
        { slot.attachments_by_unit_3p, filtered_map(slot.attachments_by_unit_1p, kept) },
        { slot.item_name_by_unit_3p, slot.item_name_by_unit_1p },
        root_item_name
    )
end

-- Keys are scoped from this item, so it lists the same ones in every scene
function Meshes.owned_units(slots, owner_name, other_names)
    local result = {}
    local seen = {}

    local function add(unit, scope)
        if unit and not seen[unit] and safe_unit_alive(unit) then
            seen[unit] = true
            result[#result + 1] = { unit = unit, scope = scope }
        end
    end

    for _, slot in pairs(slots) do
        if type(slot) == "table" then
            local first_person_kept = shared_first_person_units(slot)

            for _, side in ipairs({ "3p", "1p" }) do
                local names = slot["item_name_by_unit_" .. side]
                local attachments = slot["attachments_by_unit_" .. side] or {}
                local root = slot["unit_" .. side]

                -- Slots spawned without attachments carry no name map
                if not names and root and slot.item and slot.item.name == owner_name then
                    names = { [root] = owner_name }
                end

                for unit, name in pairs(names or {}) do
                    if name == owner_name and (side == "3p" or first_person_kept[unit]) then
                        local excluded = {}

                        for _, child in ipairs(attachments[unit] or {}) do
                            if other_names[names[child]] and not excluded[child] then
                                excluded[child] = true

                                for _, below in ipairs(attachments[child] or {}) do
                                    excluded[below] = true
                                end
                            end
                        end

                        add(unit, ROOT_SCOPE)

                        for _, child in ipairs(attachments[unit] or {}) do
                            local child_name = names[child]

                            if not excluded[child] and (side == "3p" or first_person_kept[child]) then
                                add(child, child_name and child_name ~= owner_name and child_name or ROOT_SCOPE)
                            end
                        end
                    end
                end
            end
        end
    end

    return result
end


-- Mesh materials load with the item that carries them.
function Meshes.add_package_dependencies(item, state, item_definitions)
    if type(item) ~= "table" or type(state) ~= "table" or next(state.materials or {}) == nil then
        return
    end

    local dependencies = table.clone(type(item.resource_dependencies) == "table" and item.resource_dependencies or {})

    for _, entries in pairs(state.materials) do
        for i = 1, #entries do
            local override = MATERIALS.material_override_item(item_definitions, MATERIALS.material_item_name(entries[i]))

            for resource_name in pairs(type(override) == "table" and override.resource_dependencies or {}) do
                dependencies[resource_name] = true
            end
        end
    end

    item.resource_dependencies = dependencies
end

return Meshes
