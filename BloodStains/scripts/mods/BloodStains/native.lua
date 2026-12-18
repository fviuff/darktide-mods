local ffi = Mods.lua.ffi

-- The cdef survives mod reloads and cant be declared twice
pcall(ffi.cdef, [[
        int bloodstains_start(void);
        const char *bloodstains_error(void);
        void bloodstains_follow(const void *unit, float seconds);
        double bloodstains_frame(double now, float *you);
        void bloodstains_watch(const void **units, int count);
        int bloodstains_recorded(const void *unit);
        int bloodstains_keep(double from, double to, const float *radius, const void *killer, double killer_from, const float *killer_radius);
        int bloodstains_save(int kept, const char *path);
        void bloodstains_drop(int kept);
        void bloodstains_forget(void);
        void bloodstains_reset(void);
        int bloodstains_load(const char *path);
        int bloodstains_clip(int loaded, int which, float *out);
        int bloodstains_play(int loaded, int which, const void *unit, double start);
        void bloodstains_stop(int playing);
        void bloodstains_unload(int loaded);
        const char *bloodstains_folder(const char *name);
        int bloodstains_write(const char *path, const char *bytes, int length);
        int bloodstains_read(const char *path, const char **out);
        int bloodstains_remove(const char *path);
]])

local lib = ffi.load("..\\mods\\BloodStains\\bin\\bloodstains.dll")

if lib.bloodstains_start() == 0 then
    return { error = ffi.string(lib.bloodstains_error()) }
end

local bloodstains_frame = lib.bloodstains_frame
local bloodstains_watch = lib.bloodstains_watch

local BONE_SIZE = 0.04
local WEAPON_SIZE = 0.5
local HANDS = { "j_leftweaponattach", "j_rightweaponattach" }
-- Aim and foot placement targets, nothing is skinned to them
local HELPERS = {
    "j_right_hand_ik_transform", "j_left_hand_ik_transform", "j_right_foot_ik_transform", "j_left_foot_ik_transform",
    "j_right_foot_pv", "j_left_foot_pv", "j_foot_grounded", "j_aim_target", "j_hub_torso_aim", "j_hub_head_aim",
    "j_trail_01", "j_trail_02", "j_trail_03", "j_trail_04",
    "j_trail_01_offhand", "j_trail_02_offhand", "j_trail_03_offhand", "j_trail_04_offhand",
}

local native = {}
local clip_info = ffi.new("float[8]")
local you = ffi.new("float[4]")
local read_out = ffi.new("const char *[1]")
local watched, watched_size = ffi.new("const void *[16]"), 16
-- A breed always has the same skeleton
local radius_by_breed = {}

function native.follow(unit, seconds)
    lib.bloodstains_follow(unit, seconds)
end

function native.frame(now)
    local wake = bloodstains_frame(now, you)

    if you[3] ~= 0 then
        return wake, you[0], you[1], you[2]
    end

    return wake
end

function native.watch(units, count)
    if count > watched_size then
        watched, watched_size = ffi.new("const void *[?]", count), count
    end

    for i = 1, count do
        watched[i - 1] = units[i]
    end

    bloodstains_watch(watched, count)
end

function native.recorded(unit)
    return lib.bloodstains_recorded(unit) ~= 0
end

-- Radius of everything attached to a bone, its rotation error moves all of that. 0 skips the bone
local function radius_of(unit, breed)
    local radius = radius_by_breed[breed]

    if radius then
        return radius
    end

    local nodes = Unit.num_scene_graph_items(unit)
    local parents, hidden = {}, {}

    radius = ffi.new("float[?]", nodes)

    for i = 0, nodes - 1 do
        radius[i] = BONE_SIZE
    end

    for i = 1, #HANDS do
        if Unit.has_node(unit, HANDS[i]) then
            radius[Unit.node(unit, HANDS[i]) - 1] = WEAPON_SIZE
        end
    end

    for i = 1, #HELPERS do
        if Unit.has_node(unit, HELPERS[i]) then
            hidden[Unit.node(unit, HELPERS[i])] = true
        end
    end

    -- Parents come before their children
    for node = 2, nodes do
        local parent = Unit.scene_graph_parent(unit, node)

        parents[node] = parent
        hidden[node] = hidden[node] or hidden[parent]
    end

    for node = nodes, 2, -1 do
        local parent = parents[node]

        if hidden[node] then
            radius[node - 1] = 0
        elseif parent then
            local along = radius[node - 1] + Vector3.distance(Unit.world_position(unit, node), Unit.world_position(unit, parent))

            if along > radius[parent - 1] then
                radius[parent - 1] = along
            end
        end
    end

    radius_by_breed[breed] = radius

    return radius
end

function native.keep(from, to, unit, breed, killer, killer_breed, killer_from)
    local kept = lib.bloodstains_keep(from, to, radius_of(unit, breed), killer, killer_from, killer and radius_of(killer, killer_breed))

    return kept >= 0 and kept or nil
end

function native.save(kept, path)
    return lib.bloodstains_save(kept, path) ~= 0
end

function native.drop(kept)
    lib.bloodstains_drop(kept)
end

function native.forget()
    lib.bloodstains_forget()
end

function native.reset()
    lib.bloodstains_reset()
end

function native.load(path)
    local loaded = lib.bloodstains_load(path)

    return loaded >= 0 and loaded or nil
end

function native.clip(loaded, which)
    if lib.bloodstains_clip(loaded, which, clip_info) == 0 then
        return nil
    end

    local c = clip_info

    return c[0], Vector3(c[1], c[2], c[3]), Quaternion.from_elements(c[4], c[5], c[6], c[7])
end

function native.play(loaded, which, unit, start)
    local playing = lib.bloodstains_play(loaded, which, unit, start)

    return playing >= 0 and playing or nil
end

function native.stop(playing)
    lib.bloodstains_stop(playing)
end

function native.unload(loaded)
    lib.bloodstains_unload(loaded)
end

function native.folder(name)
    local path = lib.bloodstains_folder(name)

    return path ~= nil and ffi.string(path) or nil
end

function native.write(path, text)
    return lib.bloodstains_write(path, text, #text) ~= 0
end

function native.read(path)
    local length = lib.bloodstains_read(path, read_out)

    return length >= 0 and ffi.string(read_out[0], length) or nil
end

function native.remove(path)
    lib.bloodstains_remove(path)
end

return native
