local mod = get_mod("NPCLook")
local util = mod.npclook_module("npclook_util")
local SLOTS = mod.npclook_module("npclook_slots")
local STATE = mod.npclook_module("npclook_state")
local BODY = mod.npclook_module("npclook_body")
local RAW_UNITS = mod.npclook_module("npclook_raw_units")
local MASKS = mod.npclook_module("npclook_masks")
local MESHES = mod.npclook_module("npclook_meshes")
local MATERIALS = mod.npclook_module("npclook_materials")
local TRANSFORMS = mod.npclook_module("npclook_transforms")
local loc = util.localize

-- Look codes: "NPCL|<kind>:<payload>|...", one entry per slot setting
local Codes = {}

local PREFIX = "NPCL"

Codes.METADATA_FIELDS = {
    "archetype",
    "breed",
    "gender",
    "body_type",
    "selected_voice",
    "height",
}

local METADATA_FIELD_SET = table.set(Codes.METADATA_FIELDS)

function Codes.has_prefix(value)
    return value == PREFIX or string.sub(value, 1, #PREFIX + 1) == PREFIX .. "|"
end

-- Who made the code, informational only
function Codes.metadata(profile)
    local archetype = profile and type(profile.archetype) == "table" and profile.archetype or {}
    local values = {
        archetype = archetype.name,
        breed = archetype.breed,
        gender = profile and profile.gender,
        body_type = profile and profile.body_type,
        selected_voice = profile and profile.selected_voice,
        height = profile and profile.height,
    }
    local metadata = {}

    for _, key in ipairs(Codes.METADATA_FIELDS) do
        local value_type = type(values[key])

        if value_type == "string" or value_type == "number" or value_type == "boolean" then
            metadata[key] = tostring(values[key])
        end
    end

    return metadata
end

local function encode_token(value)
    return (tostring(value or ""):gsub("([^%w_./%-])", function(character)
        return string.format("%%%02X", string.byte(character))
    end))
end

-- Nil when a percent sign is not followed by two hex digits
local function decode_token(value)
    if type(value) ~= "string" or string.find(value, "%%[^%x]") or string.find(value, "%%%x[^%x]")
        or string.find(value, "%%%x?$") then
        return nil
    end

    return (string.gsub(value, "%%(%x%x)", function(hex)
        return string.char(tonumber(hex, 16))
    end))
end

-- Codes pasted with the old chat commands or in quotes still load
local function clean_code(value)
    value = type(value) == "string" and value or ""
    value = string.gsub(value, "^%s+", "")
    value = string.gsub(value, "%s+$", "")
    value = string.gsub(value, "^/npclook_load%s+", "")
    value = string.gsub(value, "^/npclook_import%s+", "")

    if string.sub(value, 1, 1) == '"' and string.sub(value, -1) == '"' then
        value = string.sub(value, 2, -2)
    end

    return value
end

local function sorted_keys(map)
    local keys = table.keys(map)

    table.sort(keys)

    return keys
end

-- Encode

local function transform_fields(transform)
    local fields = {
        transform.enabled and "1" or "0",
        transform.deform and "1" or "0",
        TRANSFORMS.format_number(transform.px),
        TRANSFORMS.format_number(transform.py),
        TRANSFORMS.format_number(transform.pz),
        TRANSFORMS.format_number(transform.rx),
        TRANSFORMS.format_number(transform.ry),
        TRANSFORMS.format_number(transform.rz),
        TRANSFORMS.format_number(transform.scale),
    }

    if transform.first_person then
        fields[#fields + 1] = "@1p:1"
    end

    if transform.animate_first_person then
        fields[#fields + 1] = "@1pa:1"
    end

    if transform.xyz_scale then
        fields[#fields + 1] = "@xyz:" .. TRANSFORMS.format_number(transform.scale_x)
            .. ":" .. TRANSFORMS.format_number(transform.scale_y)
            .. ":" .. TRANSFORMS.format_number(transform.scale_z)
    end

    if transform.attach_node then
        fields[#fields + 1] = "@node:" .. encode_token(transform.attach_node)
    end

    if transform.pivot and transform.enabled and not transform.deform then
        fields[#fields + 1] = "@pivot:1"
    end

    for i = 1, #transform.materials do
        fields[#fields + 1] = encode_token(transform.materials[i])
    end

    return table.concat(fields, ",")
end

-- Masks and variants belong to the worn item, meshes may also sit on a profile piece
function Codes.encode(state, metadata)
    local segments = { PREFIX }
    local applied = state.applied

    for _, key in ipairs(sorted_keys(metadata or {})) do
        segments[#segments + 1] = "M:" .. encode_token(key) .. "=" .. encode_token(metadata[key])
    end

    for _, slot_name in ipairs(SLOTS.ORDER) do
        local item_name = applied[slot_name]

        if state.suppressed[slot_name] then
            segments[#segments + 1] = "H:" .. encode_token(slot_name)
        elseif type(item_name) == "string" and item_name ~= "" and not state.empty[slot_name] then
            segments[#segments + 1] = "I:" .. encode_token(slot_name) .. "=" .. encode_token(item_name)
        else
            segments[#segments + 1] = "E:" .. encode_token(slot_name)
        end
    end

    for _, slot_name in ipairs(SLOTS.ORDER) do
        local materials = MATERIALS.normalize_materials(state.materials[slot_name])

        if #materials > 0 then
            local tokens = {}

            for i = 1, #materials do
                tokens[i] = encode_token(materials[i])
            end

            segments[#segments + 1] = "Y:" .. encode_token(slot_name) .. "=" .. table.concat(tokens, ",")
        end
    end

    for _, id in ipairs(STATE.extra_ids(state)) do
        local item_name = type(applied[id]) == "string" and applied[id] or ""
        local kind = state.suppressed[id] and "H" or state.empty[id] and "E" or item_name ~= "" and "I" or "E"

        segments[#segments + 1] = "X:" .. encode_token(id) .. "=" .. encode_token(state.extra_anchors[id])
            .. "," .. kind .. "," .. encode_token(item_name)
            .. "," .. transform_fields(TRANSFORMS.normalize(state.extra_transforms[id]))
    end

    for _, slot_name in ipairs(sorted_keys(state.opacity)) do
        local value = util.normalize_opacity(state.opacity[slot_name])

        if value ~= util.opacity_default and STATE.valid_slot(state, slot_name) then
            segments[#segments + 1] = "O:" .. encode_token(slot_name) .. "=" .. tostring(value)
        end
    end

    for _, slot_name in ipairs(sorted_keys(state.variants)) do
        local item_name = type(applied[slot_name]) == "string" and applied[slot_name] or nil
        local value = item_name and STATE.valid_slot(state, slot_name)
            and RAW_UNITS.normalize_variant_state(state.variants[slot_name], item_name)

        if value then
            local prefix = encode_token(slot_name) .. "=" .. encode_token(item_name) .. ","

            for _, family in ipairs(sorted_keys(value.families)) do
                segments[#segments + 1] = "F:" .. prefix .. encode_token(family) .. "," .. encode_token(value.families[family])
            end

            for _, group in ipairs(sorted_keys(value.visibility)) do
                segments[#segments + 1] = "G:" .. prefix .. encode_token(group) .. "," .. (value.visibility[group] and "1" or "0")
            end
        end
    end

    for _, slot_name in ipairs(sorted_keys(state.masks)) do
        local item_name = SLOTS.valid(slot_name) and type(applied[slot_name]) == "string" and applied[slot_name] or nil
        local value = item_name and MASKS.normalize_state(state.masks[slot_name], item_name)

        for _, field in ipairs(value and sorted_keys(value.fields) or {}) do
            local field_value = value.fields[field]
            local encoded = type(field_value) == "boolean" and (field_value and "b1" or "b0")
                or type(field_value) == "string" and field_value ~= "" and "s:" .. encode_token(field_value)

            if encoded then
                segments[#segments + 1] = "K:" .. encode_token(slot_name) .. "=" .. encode_token(item_name)
                    .. "," .. encode_token(field) .. "," .. encoded
            end
        end
    end

    for _, slot_name in ipairs(sorted_keys(state.meshes)) do
        local mesh_state = state.meshes[slot_name]
        local item_name = type(applied[slot_name]) == "string" and applied[slot_name]
            or SLOTS.valid(slot_name) and type(mesh_state) == "table" and mesh_state.item_name or nil
        local value = item_name and STATE.valid_slot(state, slot_name) and MESHES.normalize_state(mesh_state, item_name)

        if value then
            local prefix = "W:" .. encode_token(slot_name) .. "=" .. encode_token(item_name)
            local hidden = sorted_keys(value.hidden)

            -- Hidden meshes share one entry per slot
            if #hidden > 0 then
                for i = 1, #hidden do
                    hidden[i] = encode_token(hidden[i])
                end

                segments[#segments + 1] = prefix .. ",h," .. table.concat(hidden, ",")
            end

            for _, key in ipairs(sorted_keys(value.materials)) do
                local tokens = { prefix, "m", encode_token(key) }

                for _, entry in ipairs(value.materials[key]) do
                    tokens[#tokens + 1] = encode_token(entry)
                end

                segments[#segments + 1] = table.concat(tokens, ",")
            end
        end
    end

    local body_type = BODY.normalize(state.body_type)

    if body_type then
        segments[#segments + 1] = "B:" .. body_type
    end

    -- if type(state.footstep) == "string" and string.match(state.footstep, "^[%w_/]+$") then
    --     segments[#segments + 1] = "S:" .. state.footstep
    -- end

    return table.concat(segments, "|")
end

-- Decode

local function split_fields(value)
    local fields = {}

    for field in string.gmatch(value .. ",", "(.-),") do
        fields[#fields + 1] = field
    end

    return fields
end

-- "<slot>=<field>,<field>..." with the slot decoded and the fields raw
local function split_entry(payload)
    local equals = string.find(payload, "=", 1, true)

    if not equals then
        return nil
    end

    return decode_token(string.sub(payload, 1, equals - 1)), split_fields(string.sub(payload, equals + 1))
end

local function item_definition(item_name)
    return mod.npclook_item_definition(item_name)
end

local function decode_material(ctx, token)
    local entry = decode_token(token)
    local item_name, target = MATERIALS.material_entry_parts(entry)
    local item = item_name and MATERIALS.material_override_item(ctx.cache, item_name)

    if not item or not MATERIALS.is_material_override_item(item) then
        return nil, loc("error_code_missing_item", tostring(item_name or loc("error_code_invalid_encoding")))
    end

    return MATERIALS.material_entry(item_name, target)
end

-- Slot or extra id; extras are known once their X entry was read, entries without anchors only check the id form
local function loose_slot(slot_name)
    return slot_name and (SLOTS.valid(slot_name) or STATE.is_extra_id(slot_name))
end

local function decode_transform(ctx, fields)
    local count = #fields

    if count >= 12 then
        if fields[4] ~= "0" and fields[4] ~= "1" or fields[5] ~= "0" and fields[5] ~= "1" then
            return nil
        end

        for i = 6, 12 do
            if TRANSFORMS.finite(fields[i], nil) == nil then
                return nil
            end
        end

        local value = {
            enabled = fields[4] == "1",
            deform = fields[5] == "1",
            pivot = false,
            px = fields[6], py = fields[7], pz = fields[8],
            rx = fields[9], ry = fields[10], rz = fields[11],
            scale = fields[12],
            scale_x = fields[12], scale_y = fields[12], scale_z = fields[12],
            materials = {},
        }

        for i = 13, count do
            local field = fields[i]

            if field == "@1p:1" then
                value.first_person = true
            elseif field == "@1pa:1" then
                value.animate_first_person = true
            elseif field == "@pivot:1" then
                value.pivot = true
            elseif string.sub(field, 1, 5) == "@xyz:" then
                local x, y, z = string.match(field, "^@xyz:([^:]+):([^:]+):([^:]+)$")

                if value.xyz_scale or TRANSFORMS.finite(x, nil) == nil or TRANSFORMS.finite(y, nil) == nil
                    or TRANSFORMS.finite(z, nil) == nil then
                    return nil
                end

                value.xyz_scale = true
                value.scale_x, value.scale_y, value.scale_z = x, y, z
            elseif string.sub(field, 1, 6) == "@node:" then
                value.attach_node = value.attach_node == nil
                    and TRANSFORMS.normalize_attach_node(decode_token(string.sub(field, 7)))

                if not value.attach_node then
                    return nil
                end
            else
                local entry, err = decode_material(ctx, field)

                if not entry then
                    return nil, err
                end

                value.materials[#value.materials + 1] = entry
            end
        end

        return TRANSFORMS.normalize(value)
    elseif count == 11 or count == 10 then
        -- Older codes: 11 fields carry the enabled flag, 10 fields were always on; both were rigid
        local first = count == 11 and 5 or 4

        if count == 11 and fields[4] ~= "0" and fields[4] ~= "1" then
            return nil
        end

        for i = first, count do
            if TRANSFORMS.finite(fields[i], nil) == nil then
                return nil
            end
        end

        return TRANSFORMS.normalize({
            enabled = count == 10 or fields[4] == "1",
            deform = false,
            px = fields[first], py = fields[first + 1], pz = fields[first + 2],
            rx = fields[first + 3], ry = fields[first + 4], rz = fields[first + 5],
            scale = fields[first + 6],
        })
    end

    return TRANSFORMS.normalize(nil)
end

local DECODERS = {}

DECODERS["M:"] = function(ctx, payload)
    local equals = string.find(payload, "=", 1, true)

    if not equals then
        return loc("error_code_metadata")
    end

    local key = decode_token(string.sub(payload, 1, equals - 1))
    local value = decode_token(string.sub(payload, equals + 1))

    if not key or not METADATA_FIELD_SET[key] or value == nil then
        return loc("error_code_metadata_invalid")
    elseif ctx.metadata[key] then
        return loc("error_code_duplicate", key)
    end

    ctx.metadata[key] = value
end

local function claim_slot(ctx, slot_name)
    if ctx.seen_slots[slot_name] then
        return loc("error_code_duplicate", slot_name)
    end

    ctx.seen_slots[slot_name] = true
    ctx.count = ctx.count + 1
end

local function decode_slot_flag(field)
    return function(ctx, payload)
        local slot_name = decode_token(payload)

        if not slot_name or not SLOTS.valid(slot_name) then
            return loc("error_code_slot")
        end

        ctx.state[field][slot_name] = true

        return claim_slot(ctx, slot_name)
    end
end

DECODERS["H:"] = decode_slot_flag("suppressed")
DECODERS["E:"] = decode_slot_flag("empty")

DECODERS["I:"] = function(ctx, payload)
    local equals = string.find(payload, "=", 1, true)

    if not equals then
        return loc("error_code_item_entry")
    end

    local slot_name = decode_token(string.sub(payload, 1, equals - 1))
    local item_name = decode_token(string.sub(payload, equals + 1))
    local item, normalized = item_definition(item_name)

    if not slot_name or not SLOTS.valid(slot_name) then
        return loc("error_code_slot")
    elseif not item then
        return loc("error_code_missing_item", tostring(item_name or loc("error_code_invalid_encoding")))
    end

    ctx.state.applied[slot_name] = normalized or item_name

    return claim_slot(ctx, slot_name)
end

DECODERS["Y:"] = function(ctx, payload)
    local slot_name, fields = split_entry(payload)

    if not fields then
        return loc("error_code_item_entry")
    elseif not slot_name or not SLOTS.valid(slot_name) then
        return loc("error_code_slot")
    elseif ctx.state.materials[slot_name] then
        return loc("error_code_duplicate", slot_name)
    elseif #fields > 32 then
        return loc("error_code_item_entry")
    end

    local materials = {}

    for i = 1, #fields do
        local entry, err = decode_material(ctx, fields[i])

        if not entry then
            return err
        end

        materials[i] = entry
    end

    ctx.state.materials[slot_name] = MATERIALS.normalize_materials(materials)
end

DECODERS["X:"] = function(ctx, payload)
    local id, fields = split_entry(payload)
    local count = fields and #fields or 0

    if not fields or count ~= 3 and count ~= 10 and count ~= 11 and count < 12 then
        return loc("error_code_item_entry")
    elseif count > 45 then
        return loc("error_code_too_many")
    end

    local transform, transform_error = decode_transform(ctx, fields)

    if not transform then
        return transform_error or loc("error_code_item_entry")
    end

    local anchor = decode_token(fields[1])
    local kind = fields[2]
    local item_name = decode_token(fields[3])
    local item, normalized

    if item_name and item_name ~= "" then
        item, normalized = item_definition(item_name)
    end

    if not STATE.is_extra_id(id) or not SLOTS.valid(anchor) then
        return loc("error_code_slot")
    elseif ctx.seen_slots[id] then
        return loc("error_code_duplicate", id)
    elseif kind ~= "I" and kind ~= "H" and kind ~= "E" then
        return loc("error_code_item_entry")
    elseif item_name == nil or item_name ~= "" and not item then
        return loc("error_code_missing_item", tostring(item_name or loc("error_code_invalid_encoding")))
    elseif (kind == "I") ~= (item_name ~= "") then
        return loc("error_code_item_entry")
    end

    local state = ctx.state

    state.extra_anchors[id] = anchor
    state.extra_transforms[id] = transform

    if kind == "I" then
        state.applied[id] = normalized or item_name
    elseif kind == "H" then
        state.suppressed[id] = true
    else
        state.empty[id] = true
    end

    return claim_slot(ctx, id)
end

DECODERS["O:"] = function(ctx, payload)
    local equals = string.find(payload, "=", 1, true)

    if not equals then
        return loc("error_code_item_entry")
    end

    local slot_name = decode_token(string.sub(payload, 1, equals - 1))
    local value = tonumber(string.sub(payload, equals + 1))

    if not loose_slot(slot_name) or value == nil or value ~= math.floor(value)
        or value < 0 or value > util.opacity_default then
        return loc("error_code_item_entry")
    elseif ctx.seen_opacity[slot_name] then
        return loc("error_code_duplicate", slot_name)
    end

    ctx.seen_opacity[slot_name] = true

    if value ~= util.opacity_default then
        ctx.state.opacity[slot_name] = value
    end
end

local function named_option(value)
    return tostring(type(value) == "table" and value.name or value)
end

local function family_has_option(item, family_name, option_name)
    for _, family in ipairs(item.npclook_raw_variant_families or {}) do
        if tostring(family.name or "") == family_name then
            for _, option in ipairs(family.options or {}) do
                if named_option(option) == option_name then
                    return true
                end
            end

            return false
        end
    end

    return false
end

local function has_visibility_group(item, group_name)
    for _, group in ipairs(item.npclook_raw_visibility_groups or {}) do
        if named_option(group) == group_name then
            return true
        end
    end

    return false
end

local function decode_variant(kind)
    return function(ctx, payload)
        local slot_name, fields = split_entry(payload)

        if not fields then
            return loc("error_code_item_entry")
        elseif #fields ~= 3 then
            return loc("error_code_item_entry")
        end

        local item_name = decode_token(fields[1])
        local key = decode_token(fields[2])
        local value = kind == "F:" and decode_token(fields[3]) or fields[3]
        local item, normalized = item_definition(item_name)

        if not loose_slot(slot_name) or not item or item.npclook_raw_unit ~= true
            or not key or key == "" or value == nil then
            return loc("error_code_item_entry")
        end

        item_name = normalized or item_name

        local variants = ctx.state.variants
        local variant = variants[slot_name]

        if not variant then
            variant = RAW_UNITS.normalize_variant_state(nil, item_name)
            variants[slot_name] = variant
        elseif variant.item_name ~= item_name then
            return loc("error_code_item_entry")
        end

        local duplicate_key = kind .. slot_name .. "\31" .. key

        if ctx.seen_variants[duplicate_key] then
            return kind == "F:" and loc("error_code_duplicate", key) or loc("error_code_item_entry")
        end

        ctx.seen_variants[duplicate_key] = true

        if kind == "F:" then
            if not family_has_option(item, key, value) then
                return loc("error_code_item_entry")
            end

            variant.families[key] = value
        else
            if value ~= "0" and value ~= "1" or not has_visibility_group(item, key) then
                return loc("error_code_item_entry")
            end

            variant.visibility[key] = value == "1"
        end
    end
end

DECODERS["F:"] = decode_variant("F:")
DECODERS["G:"] = decode_variant("G:")

local function decode_mask_value(value)
    if value == "0" or value == "b0" then
        return false
    elseif value == "1" then
        -- The item's own value, kept as no override
        return nil, true
    elseif value == "b1" then
        return true
    elseif string.sub(value, 1, 2) == "s:" then
        return decode_token(string.sub(value, 3))
    end
end

DECODERS["K:"] = function(ctx, payload)
    local slot_name, fields = split_entry(payload)

    if not fields or #fields ~= 2 and #fields ~= 3 then
        return loc("error_code_item_entry")
    elseif STATE.is_extra(ctx.state, slot_name) then
        -- Extras never take masks
        return
    end

    local item_name = decode_token(fields[1])
    local field = decode_token(fields[2])
    local value, authored = decode_mask_value(fields[3] or "0")
    local item, normalized = item_definition(item_name)
    local available = item and MASKS.available_fields(item, ctx.cache, slot_name) or {}
    local duplicate_key = tostring(slot_name) .. "\31" .. tostring(field)

    if value == nil and not authored then
        return loc("error_code_item_entry")
    elseif not SLOTS.valid(slot_name) or not item or not table.contains(available, field)
        or ctx.seen_masks[duplicate_key]
        or not authored and not MASKS.option_matches(field, value, item, ctx.cache, slot_name) then
        return loc("error_code_item_entry")
    end

    item_name = normalized or item_name

    local masks = ctx.state.masks
    local mask = masks[slot_name]

    if mask and mask.item_name ~= item_name then
        return loc("error_code_item_entry")
    end

    mask = mask or MASKS.normalize_state(nil, item_name, available)
    mask.fields[field] = value
    masks[slot_name] = next(mask.fields) and mask or nil
    ctx.seen_masks[duplicate_key] = true
end

DECODERS["W:"] = function(ctx, payload)
    local slot_name, fields = split_entry(payload)

    if not fields then
        return loc("error_code_item_entry")
    end

    local item_name = decode_token(fields[1])
    local mode = fields[2]
    local key = decode_token(fields[3])
    local item, normalized = item_definition(item_name)
    local duplicate_key = tostring(slot_name) .. "\31" .. tostring(mode) .. (mode == "m" and "\31" .. tostring(key) or "")

    if not loose_slot(slot_name) or not item or not MESHES.valid_key(key) or ctx.seen_meshes[duplicate_key]
        or mode == "h" and #fields > 258 or mode == "m" and (#fields < 4 or #fields > 35)
        or mode ~= "h" and mode ~= "m" then
        return loc("error_code_item_entry")
    end

    item_name = normalized or item_name

    local meshes = ctx.state.meshes
    local mesh = meshes[slot_name]

    if mesh and mesh.item_name ~= item_name then
        return loc("error_code_item_entry")
    end

    mesh = mesh or { item_name = item_name, hidden = {}, materials = {} }

    if mode == "h" then
        for i = 3, #fields do
            local hidden_key = decode_token(fields[i])

            if not MESHES.valid_key(hidden_key) then
                return loc("error_code_item_entry")
            end

            mesh.hidden[hidden_key] = true
        end
    else
        local entries = {}

        for i = 4, #fields do
            local entry, err = decode_material(ctx, fields[i])

            if not entry then
                return err
            end

            entries[#entries + 1] = entry
        end

        mesh.materials[key] = entries
    end

    ctx.seen_meshes[duplicate_key] = true
    meshes[slot_name] = mesh
end

DECODERS["B:"] = function(ctx, payload)
    if ctx.state.body_type then
        return loc("error_code_duplicate", "B")
    end

    ctx.state.body_type = BODY.normalize(payload)

    if not ctx.state.body_type then
        return loc("error_code_unknown_entry")
    end
end

-- -- Checked against the archetype when the look is validated
-- DECODERS["S:"] = function(ctx, payload)
--     if ctx.state.footstep then
--         return loc("error_code_duplicate", "S")
--     elseif not string.match(payload, "^[%w_/]+$") then
--         return loc("error_code_unknown_entry")
--     end
--
--     ctx.state.footstep = payload
-- end

-- Per-slot settings must belong to the item the code wears in that slot
local function check_slot_items(state)
    local function known(slot_name)
        return SLOTS.valid(slot_name) or state.extra_anchors[slot_name] ~= nil
    end

    for slot_name, value in pairs(state.variants) do
        if not known(slot_name) then
            return loc("error_code_slot")
        elseif state.applied[slot_name] ~= value.item_name then
            return loc("error_code_item_entry")
        end
    end

    for slot_name, value in pairs(state.masks) do
        if not known(slot_name) then
            return loc("error_code_slot")
        elseif state.applied[slot_name] ~= value.item_name then
            return loc("error_code_item_entry")
        end
    end

    for slot_name in pairs(state.opacity) do
        if not known(slot_name) then
            return loc("error_code_slot")
        end
    end

    -- Mesh edits may sit on the profile piece of a normal slot
    for slot_name, value in pairs(state.meshes) do
        local applied = state.applied[slot_name]

        if not known(slot_name) then
            return loc("error_code_slot")
        elseif applied ~= value.item_name and (applied ~= nil or not SLOTS.valid(slot_name)) then
            return loc("error_code_item_entry")
        end

        state.meshes[slot_name] = MESHES.normalize_state(value, value.item_name)
    end
end

-- Returns the look, the number of slots it sets and its metadata, or nil and an error
function Codes.decode(value)
    local code = clean_code(value)

    if code == "" then
        return nil, loc("error_code_empty")
    elseif string.find(code, "||", 1, true) or string.sub(code, -1) == "|" then
        return nil, loc("error_code_malformed")
    end

    local cache = mod.npclook_item_cache()

    if not cache then
        return nil, loc("error_master_cache_not_ready")
    end

    local segment_limit = 1 + #SLOTS.ORDER * 2 + #Codes.METADATA_FIELDS + 4096
    local count_limit = #SLOTS.ORDER + STATE.EXTRA_LIMIT
    local ctx = {
        cache = cache,
        state = STATE.new(),
        metadata = {},
        count = 0,
        seen_slots = {},
        seen_opacity = {},
        seen_variants = {},
        seen_masks = {},
        seen_meshes = {},
    }
    local segments = 0

    for segment in string.gmatch(code, "[^|]+") do
        segments = segments + 1

        if segments > segment_limit then
            return nil, loc("error_code_too_many")
        elseif segments == 1 then
            if segment ~= PREFIX then
                return nil, loc("error_code_version")
            end
        else
            local decoder = DECODERS[string.sub(segment, 1, 2)]

            if not decoder then
                return nil, loc("error_code_unknown_entry")
            end

            local err = decoder(ctx, string.sub(segment, 3))

            if err then
                return nil, err
            elseif ctx.count > count_limit then
                return nil, loc("error_code_too_many")
            end
        end
    end

    if segments == 0 then
        return nil, loc("error_code_empty")
    end

    local err = check_slot_items(ctx.state)

    if err then
        return nil, err
    end

    return ctx.state, ctx.count, ctx.metadata
end

return Codes
