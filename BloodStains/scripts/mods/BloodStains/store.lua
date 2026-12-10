local INDEX = "stains.json"
local SAVED = { "clip", "position", "normal", "breed", "archetype", "character", "profile", "slots", "killer", "mission", "date", "replay_length" }

local store = {}

local native
local count = 0

function store.init(native_module)
    native = native_module
end

local function path(level, file)
    return native.folder(level) .. "\\" .. file
end

local function write_index(level, stains)
    local list = {}

    for _, stain in ipairs(stains) do
        local saved = {}

        for _, key in ipairs(SAVED) do
            saved[key] = stain[key]
        end

        list[#list + 1] = saved
    end

    native.write(path(level, INDEX), cjson.encode(list))
end

function store.load(level)
    local text = native.read(path(level, INDEX))
    local stains = {}

    for _, stain in ipairs(text and cjson.decode(text) or {}) do
        stain.loaded = native.load(path(level, stain.clip))

        if stain.loaded then
            stains[#stains + 1] = stain
        end
    end

    return stains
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
