local mod = get_mod("NPCLook")
local util = mod.npclook_module("npclook_util")
local MESHES = mod.npclook_module("npclook_meshes")

-- The visibility pass and the character fade both reset these, and the fade writes the same dither values as opacity

local Visuals = {}

local DEFAULT_MIN_DISTANCE = 0.5
local DEFAULT_MAX_DISTANCE = 0.7
local DEFAULT_MAX_HEIGHT_DIFFERENCE = 1
local DEFAULT_NODE_NAME = "j_spine"

-- On the mod object so a reload can still put back the old pieces' state
local characters = rawget(mod, "npclook_visual_characters")

if type(characters) ~= "table" then
    characters = {}
    rawset(mod, "npclook_visual_characters", characters)
end

local min_fades = {}

local function character_record(unit)
    local record = characters[unit]

    if not record then
        record = {
            pieces = {},
            fade = 0,
        }
        characters[unit] = record
    end

    return record
end

-- Third-person units fade with the character, first-person ones sit outside it
local function apply_opacity(piece, fade)
    local opacity = util.normalize_opacity(piece.opacity)

    if opacity == util.opacity_default and fade <= 0 then
        return
    end

    for _, unit in ipairs(piece.units_3p) do
        util.apply_opacity_to_unit(unit, opacity, fade)
    end

    for _, unit in ipairs(piece.units_1p) do
        util.apply_opacity_to_unit(unit, opacity, 0)
    end
end

local function apply_piece(piece, fade, item_definitions, visibility_only)
    apply_opacity(piece, fade)

    local mesh_state = piece.mesh_state

    if mesh_state and visibility_only then
        MESHES.apply_visibility(piece.mesh_units, mesh_state)
    elseif mesh_state then
        MESHES.apply(piece.mesh_units, mesh_state, item_definitions)
    end
end

-- piece: units_3p, units_1p, opacity, mesh_units, mesh_state. key is whatever the caller rebuilds the piece for
function Visuals.apply(character_unit, key, piece, item_definitions, visibility_only)
    if not character_unit then
        apply_piece(piece, 0, item_definitions, visibility_only)
        return
    end

    local record = character_record(character_unit)
    local default_piece = util.normalize_opacity(piece.opacity) == util.opacity_default and not piece.mesh_state

    record.pieces[key] = not default_piece and piece or nil
    apply_piece(piece, record.fade, item_definitions, visibility_only)
end

function Visuals.remove(character_unit, key)
    local record = characters[character_unit]

    if record then
        record.pieces[key] = nil
    end
end

-- After the game's visibility pass showed every unit of the character again; key limits it to one piece
function Visuals.reapply(character_unit, key)
    local record = characters[character_unit]

    if not record then
        return
    elseif key then
        local piece = record.pieces[key]

        if piece then
            apply_piece(piece, record.fade, nil, true)
        end

        return
    end

    for _, piece in pairs(record.pieces) do
        apply_piece(piece, record.fade, nil, true)
    end
end

-- Fade settings and node of a character, looked up once; false when the character has no fade
local function fade_source(unit, record)
    local source = record.fade_source

    if source == nil then
        local unit_data = ScriptUnit.has_extension(unit, "fade_system") and ScriptUnit.has_extension(unit, "unit_data_system")
        local settings = unit_data and unit_data:breed().fade or {}
        local node_name = settings.node_name or DEFAULT_NODE_NAME

        source = unit_data and {
            node = Unit.has_node(unit, node_name) and Unit.node(unit, node_name) or 1,
            min_distance = settings.min_distance or DEFAULT_MIN_DISTANCE,
            max_distance = settings.max_distance or DEFAULT_MAX_DISTANCE,
            max_height = settings.max_height_difference or DEFAULT_MAX_HEIGHT_DIFFERENCE,
        } or false
        record.fade_source = source
    end

    return source
end

-- Same as the engine's Fade.update for one registered unit
local function character_fade(unit, source, camera_position)
    local min_fade = min_fades[unit] or 0
    local min_distance, max_distance, max_height = source.min_distance, source.max_distance, source.max_height
    local position = Unit.world_position(unit, source.node)
    local dx = position.x - camera_position.x
    local dy = position.y - camera_position.y
    local dz = position.z - camera_position.z
    local distance_squared = dx * dx + dy * dy

    if distance_squared >= max_distance * max_distance or dz * dz >= max_height * max_height then
        return min_fade
    elseif distance_squared <= min_distance * min_distance then
        return 1
    end

    local fade = 1 - (math.sqrt(distance_squared) - min_distance) / (max_distance - min_distance)

    return math.max(math.clamp(fade, 0, 1), min_fade)
end

-- Called right after the fade system updated; pieces are put back only when a character's fade changed, which is when the engine rewrote them
function Visuals.update_fade(camera_position)
    for unit, record in pairs(characters) do
        local source = fade_source(unit, record)

        if source then
            local fade = character_fade(unit, source, camera_position)

            if fade ~= record.fade then
                record.fade = fade

                for _, piece in pairs(record.pieces) do
                    apply_opacity(piece, fade)
                end
            end
        end
    end
end

function Visuals.active()
    return next(characters) ~= nil
end

-- The character is being deleted
function Visuals.forget(unit)
    characters[unit] = nil
    min_fades[unit] = nil
end

function Visuals.set_min_fade(unit, min_fade)
    min_fades[unit] = min_fade
end

-- Characters gone without a cleanup call (world teardown)
function Visuals.prune()
    for unit in pairs(characters) do
        if not util.safe_unit_alive(unit) then
            characters[unit] = nil
            min_fades[unit] = nil
        end
    end
end

function Visuals.clear_all()
    table.clear(characters)
    table.clear(min_fades)
end

return Visuals
