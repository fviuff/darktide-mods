local ffi = Mods.lua.ffi

-- The cdef survives mod reloads and cant be declared twice
pcall(ffi.cdef, [[
        int bloodstains_start(void);
        const char *bloodstains_error(void);
        void bloodstains_follow(uint32_t handle, float seconds);
        int bloodstains_frame(double now, float *you);
        int bloodstains_keep(double from, double to, uint32_t killer, double killer_from);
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

function native.keep(from, to, killer, killer_from)
    local kept = lib.bloodstains_keep(from, to, native.handle(killer), killer_from)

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
