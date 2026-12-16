local ItemSlotSettings = require("scripts/settings/item/item_slot_settings")

local INDEX = "stains.json"
local SAVED = { "clip", "position", "breed", "archetype", "character", "slots", "killer", "mission", "date", "replay_length" }
local LOOKS = { "archetype", "gender", "body_build", "character_height" }
-- Item overrides that dont show
local HIDDEN = { traits = true, perks = true, base_stats = true, expertise_stat_increases = true }

local store = {}

local native
local count = 0

function store.init(native_module)
    native = native_module
end

local function path(level, file)
    return native.folder(level) .. "\\" .. file
end

-- Json with sorted keys, so the same look is the same text
local function sorted_json(value)
    if type(value) ~= "table" then
        return cjson.encode(value)
    end

    local parts = {}

    if #value > 0 then
        for i, entry in ipairs(value) do
            parts[i] = sorted_json(entry)
        end

        return "[" .. table.concat(parts, ",") .. "]"
    end

    for key, entry in pairs(value) do
        parts[#parts + 1] = cjson.encode(tostring(key)) .. ":" .. sorted_json(entry)
    end

    table.sort(parts)

    return "{" .. table.concat(parts, ",") .. "}"
end

-- Only what a ghost shows, a whole profile is 17 kb
function store.look_of(profile)
    local look = { talents = {}, loadout_item_ids = {}, loadout_item_data = {} }

    for _, key in ipairs(LOOKS) do
        look[key] = profile[key]
    end

    look.archetype = profile.archetype.name

    for slot, item in pairs(profile.loadout_item_data) do
        if not ItemSlotSettings[slot].ignore_character_spawning then
            local overrides

            for key, value in pairs(item.overrides or {}) do
                if not HIDDEN[key] then
                    overrides = overrides or {}
                    overrides[key] = value
                end
            end

            look.loadout_item_data[slot] = { id = item.id, overrides = overrides }
            look.loadout_item_ids[slot] = profile.loadout_item_ids[slot]
        end
    end

    return sorted_json(look)
end

local function write_index(level, stains)
    local looks, places, list = {}, {}, {}

    for _, stain in ipairs(stains) do
        local saved = {}

        for _, key in ipairs(SAVED) do
            saved[key] = stain[key]
        end

        if not places[stain.look] then
            looks[#looks + 1] = stain.look
            places[stain.look] = #looks
        end

        saved.look = places[stain.look]
        list[#list + 1] = saved
    end

    native.write(path(level, INDEX), cjson.encode({ looks = looks, stains = list }))
end

function store.load(level)
    local text = native.read(path(level, INDEX))
    local index = text and cjson.decode(text) or { looks = {}, stains = {} }

    for _, stain in ipairs(index.stains) do
        stain.look = index.looks[stain.look]
    end

    return index.stains
end

function store.load_clip(level, stain)
    return native.load(path(level, stain.clip))
end

function store.save(level, stain, stains)
    count = count + 1
    stain.clip = stain.date .. "_" .. count .. ".bin"
    native.save(stain.kept, path(level, stain.clip))
    stain.kept = nil
    write_index(level, stains)
end

function store.remove(level, stain, stains)
    native.remove(path(level, stain.clip))
    write_index(level, stains)
end

return store
