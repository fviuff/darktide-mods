local mod = get_mod("BloodStains")
local ItemSlotSettings = require("scripts/settings/item/item_slot_settings")

local os = Mods.lua.os

local INDEX = "stains.json"
local SAVED = { "clip", "position", "breed", "slots", "killer" }
local LOOKS = { "archetype", "gender", "body_build", "character_height" }
-- Item overrides that dont show
local HIDDEN = { traits = true, perks = true, base_stats = true, expertise_stat_increases = true }

local store = {}

local native
local folder
local count = 0

function store.init(native_module)
    native = native_module
end

local function path(file)
    return folder .. "\\" .. file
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

function store.write(stains)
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

    if not native.write(path(INDEX), cjson.encode({ looks = looks, stains = list })) then
        mod:error("cant write %s", INDEX)
    end
end

function store.load(level)
    folder = native.folder(level)

    local text = native.read(path(INDEX))
    local index = text and cjson.decode(text) or { looks = {}, stains = {} }

    for _, stain in ipairs(index.stains) do
        stain.look = index.looks[stain.look]
    end

    return index.stains
end

function store.load_clip(stain)
    return native.load(path(stain.clip))
end

function store.save_clip(stain)
    count = count + 1
    stain.clip = os.time() .. "_" .. count .. ".bin"
    native.save(stain.kept, path(stain.clip))
    stain.kept = nil
end

function store.remove_clip(stain)
    native.remove(path(stain.clip))
end

return store
