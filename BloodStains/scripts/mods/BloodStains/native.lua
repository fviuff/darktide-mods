local ffi = Mods.lua.ffi

-- The cdef survives mod reloads and cant be declared twice
pcall(ffi.cdef, [[
        int bloodstains_start(void);
        const char *bloodstains_error(void);
        void bloodstains_follow(uint32_t handle, float seconds);
        int bloodstains_frame(double now, float *you);
        void bloodstains_watch(uint32_t handle, float distance);
        int bloodstains_keep(double from, double to, const float *reach, uint32_t killer, double killer_from, const float *killer_reach);
        int bloodstains_save(int kept, const char *path);
        void bloodstains_drop(int kept);
        void bloodstains_forget(void);
        void bloodstains_reset(void);
        int bloodstains_load(const char *path);
        int bloodstains_clip(int loaded, int which, float *out);
        int bloodstains_play(int loaded, int which, uint32_t handle, double start);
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
local you = ffi.new("float[3]")
local read_out = ffi.new("const char *[1]")

-- A lua unit is a light userdata holding handle x 4 + 1
function native.handle(unit)
    return unit and math.floor(tonumber(ffi.cast("uintptr_t", unit)) / 4) or 0
end

function native.follow(unit, seconds)
    lib.bloodstains_follow(native.handle(unit), seconds)
end

function native.frame(now)
    if lib.bloodstains_frame(now, you) ~= 0 then
        return you[0], you[1], you[2]
    end
end

function native.watch(unit, distance)
    lib.bloodstains_watch(native.handle(unit), distance)
end

-- How far everything hanging on a bone reaches, turning it wrong moves all of that. 0 leaves it out
local function reach_of(unit)
    local nodes = Unit.num_scene_graph_items(unit)
    local reach, hidden = ffi.new("float[?]", nodes), {}

    for i = 0, nodes - 1 do
        reach[i] = BONE_SIZE
    end

    for _, name in ipairs(HANDS) do
        if Unit.has_node(unit, name) then
            reach[Unit.node(unit, name) - 1] = WEAPON_SIZE
        end
    end

    for _, name in ipairs(HELPERS) do
        if Unit.has_node(unit, name) then
            hidden[Unit.node(unit, name)] = true
        end
    end

    -- Parents come before their children
    for node = 2, nodes do
        hidden[node] = hidden[node] or hidden[Unit.scene_graph_parent(unit, node)]
    end

    for node = nodes, 2, -1 do
        local parent = Unit.scene_graph_parent(unit, node)

        if hidden[node] then
            reach[node - 1] = 0
        elseif parent then
            local along = reach[node - 1] + Vector3.distance(Unit.world_position(unit, node), Unit.world_position(unit, parent))

            reach[parent - 1] = math.max(reach[parent - 1], along)
        end
    end

    return reach
end

function native.keep(from, to, unit, killer, killer_from)
    local kept = lib.bloodstains_keep(from, to, reach_of(unit), native.handle(killer), killer_from, killer and reach_of(killer))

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
    local playing = lib.bloodstains_play(loaded, which, native.handle(unit), start)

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
