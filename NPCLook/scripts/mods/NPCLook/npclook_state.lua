local mod = get_mod("NPCLook")
local util = mod.npclook_module("npclook_util")
local SLOTS = mod.npclook_module("npclook_slots")
local RAW_UNITS = mod.npclook_module("npclook_raw_units")
local MASKS = mod.npclook_module("npclook_masks")
local MESHES = mod.npclook_module("npclook_meshes")
local MATERIALS = mod.npclook_module("npclook_materials")
local TRANSFORMS = mod.npclook_module("npclook_transforms")

-- A look: per-slot maps plus the body type. Everything that copies, compares or clears a look goes through here
local State = {}

State.EXTRA_LIMIT = 512

function State.is_extra_id(slot_name)
    return type(slot_name) == "string" and string.match(slot_name, "^extra_%d+$") ~= nil
end

-- Extra slots are numbered ids that carry a normal slot as their anchor
function State.is_extra(state, slot_name)
    return State.is_extra_id(slot_name) and SLOTS.valid(state.extra_anchors[slot_name])
end

function State.valid_slot(state, slot_name)
    return SLOTS.valid(slot_name) or State.is_extra(state, slot_name)
end

function State.anchor(state, slot_name)
    return State.is_extra(state, slot_name) and state.extra_anchors[slot_name] or slot_name
end

local function extra_number(id)
    return tonumber(string.match(id, "(%d+)$"))
end

local function by_extra_number(left, right)
    return extra_number(left) < extra_number(right)
end

function State.extra_ids(state)
    local ids = {}

    for id in pairs(state.extra_anchors) do
        if State.is_extra(state, id) then
            ids[#ids + 1] = id
        end
    end

    table.sort(ids, by_extra_number)

    return ids
end

function State.next_extra_id(state)
    local highest = 0

    for id in pairs(state.extra_anchors) do
        if State.is_extra_id(id) then
            highest = math.max(highest, extra_number(id))
        end
    end

    return string.format("extra_%06d", highest + 1)
end

-- Normal slots first, then the extras in the order they were added
function State.slot_order(state)
    local order = table.clone(SLOTS.ORDER)

    for _, id in ipairs(State.extra_ids(state)) do
        order[#order + 1] = id
    end

    return order
end

local function copy_map(source)
    local result = {}

    for key, value in pairs(source or {}) do
        result[key] = value
    end

    return result
end

local function clone_transforms(source, state)
    local result = {}

    for id in pairs(state.extra_anchors or {}) do
        result[id] = TRANSFORMS.normalize(source and source[id])
    end

    return result
end

local function same(value)
    return value
end

local function copy_materials(value)
    local materials = MATERIALS.normalize_materials(value)

    return #materials > 0 and materials or nil
end

local function copy_opacity(value)
    value = util.normalize_opacity(value)

    return value ~= util.opacity_default and value or nil
end

local function opacity_signature(value)
    value = util.normalize_opacity(value)

    return value ~= util.opacity_default and tostring(value) or ""
end

-- clone copies a whole map, copy one slot value
State.FIELDS = {
    { key = "applied", clone = copy_map, copy = same, signature = tostring },
    { key = "suppressed", clone = copy_map, copy = same, signature = tostring },
    { key = "empty", clone = copy_map, copy = same, signature = tostring },
    { key = "extra_anchors", clone = copy_map, copy = same, signature = tostring },
    { key = "extra_transforms", clone = clone_transforms, copy = TRANSFORMS.normalize, signature = TRANSFORMS.signature },
    { key = "materials", clone = MATERIALS.clone_material_map, copy = copy_materials, signature = MATERIALS.material_list_signature },
    { key = "variants", clone = RAW_UNITS.clone_variant_map, copy = RAW_UNITS.normalize_variant_state, signature = RAW_UNITS.variant_signature },
    { key = "masks", clone = MASKS.clone_map, copy = MASKS.clone_state, signature = MASKS.signature },
    { key = "opacity", clone = util.clone_opacity_map, copy = copy_opacity, signature = opacity_signature },
    { key = "meshes", clone = MESHES.clone_map, copy = MESHES.clone_state, signature = MESHES.signature },
}

function State.new()
    local state = {}

    for _, field in ipairs(State.FIELDS) do
        state[field.key] = {}
    end

    return state
end

-- Look-wide settings that belong to no slot
State.CHARACTER_FIELDS = { "body_type" } -- , "footstep"

function State.clone(source)
    local state = {}

    -- Anchors first, the transforms are kept per anchor
    for _, field in ipairs(State.FIELDS) do
        state[field.key] = field.clone(source[field.key], state)
    end

    for _, key in ipairs(State.CHARACTER_FIELDS) do
        state[key] = source[key]
    end

    return state
end

-- Copies into the existing tables, other code holds references to them
function State.restore(destination, source)
    local copy = State.clone(source)

    for _, field in ipairs(State.FIELDS) do
        local map = destination[field.key]

        table.clear(map)

        for key, value in pairs(copy[field.key]) do
            map[key] = value
        end
    end

    for _, key in ipairs(State.CHARACTER_FIELDS) do
        destination[key] = copy[key]
    end
end

function State.clear(state)
    for _, field in ipairs(State.FIELDS) do
        table.clear(state[field.key])
    end

    for _, key in ipairs(State.CHARACTER_FIELDS) do
        state[key] = nil
    end
end

function State.is_empty(state)
    for _, field in ipairs(State.FIELDS) do
        if next(state[field.key]) ~= nil then
            return false
        end
    end

    for _, key in ipairs(State.CHARACTER_FIELDS) do
        if state[key] ~= nil then
            return false
        end
    end

    return true
end

-- A slot the look changes in any way, against the profile piece it would otherwise show
function State.overrides_slot(state, slot_name)
    for _, field in ipairs(State.FIELDS) do
        if state[field.key][slot_name] ~= nil then
            return true
        end
    end

    return false
end

function State.drop_slot(state, slot_name)
    for _, field in ipairs(State.FIELDS) do
        state[field.key][slot_name] = nil
    end
end

function State.copy_slot(destination, source, slot_name)
    for _, field in ipairs(State.FIELDS) do
        local value = source[field.key][slot_name]

        destination[field.key][slot_name] = value ~= nil and field.copy(value) or nil
    end
end

function State.slot_signature(state, slot_name)
    local parts = {}

    for i, field in ipairs(State.FIELDS) do
        local value = state[field.key][slot_name]
        parts[i] = value == nil and "" or field.signature(value)
    end

    return table.concat(parts, "\30")
end

function State.slots(left, right)
    local slots = {}

    for _, state in ipairs({ left, right }) do
        for _, field in ipairs(State.FIELDS) do
            for slot_name in pairs(state[field.key]) do
                slots[slot_name] = true
            end
        end
    end

    return slots
end

local function character_differences(left, right)
    local count = 0

    for _, key in ipairs(State.CHARACTER_FIELDS) do
        if left[key] ~= right[key] then
            count = count + 1
        end
    end

    return count
end

function State.same(left, right)
    if character_differences(left, right) > 0 then
        return false
    end

    for slot_name in pairs(State.slots(left, right)) do
        if State.slot_signature(left, slot_name) ~= State.slot_signature(right, slot_name) then
            return false
        end
    end

    return true
end

-- Slots and character settings that differ, used for the staged change count
function State.difference_count(left, right)
    local count = character_differences(left, right)

    for slot_name in pairs(State.slots(left, right)) do
        if State.slot_signature(left, slot_name) ~= State.slot_signature(right, slot_name) then
            count = count + 1
        end
    end

    return count
end

function State.signature(state)
    local slots = table.keys(State.slots(state, state))
    local parts = {}

    for _, key in ipairs(State.CHARACTER_FIELDS) do
        parts[#parts + 1] = key .. ":" .. tostring(state[key] or "")
    end

    table.sort(slots)

    for _, slot_name in ipairs(slots) do
        parts[#parts + 1] = slot_name .. "=" .. State.slot_signature(state, slot_name)
    end

    return table.concat(parts, "\31")
end

return State
