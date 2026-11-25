local ffi = Mods.lua.ffi
local io = Mods.lua.io
local os = Mods.lua.os

local DIRECTORY = 0x10
local PATH_SIZE = 1024

-- cdef survives mod reloads and cant be declared twice, the asm names keep other mods declarations of the same functions apart
if not pcall(ffi.typeof, "SprayFindData") then
    ffi.cdef([[
        typedef struct {
            uint32_t attributes;
            uint32_t created_low, created_high;
            uint32_t accessed_low, accessed_high;
            uint32_t written_low, written_high;
            uint32_t size_high, size_low;
            uint32_t reserved0, reserved1;
            char name[260];
            char short_name[14];
        } SprayFindData;

        void *spray_find_first(const char *pattern, SprayFindData *data) __asm__("FindFirstFileA");
        int spray_find_next(void *handle, SprayFindData *data) __asm__("FindNextFileA");
        int spray_find_close(void *handle) __asm__("FindClose");
        uint32_t spray_full_path(const char *path, uint32_t size, char *out, char **file) __asm__("GetFullPathNameA");
        int spray_make_directory(const char *path, void *security) __asm__("CreateDirectoryA");
    ]])
end

local files = {}

local find_data = ffi.new("SprayFindData")
local path_buffer = ffi.new("char[?]", PATH_SIZE)

function files.list(folder, extension)
    local found = {}
    local handle = ffi.C.spray_find_first(folder .. "/*" .. extension, find_data)

    if ffi.cast("intptr_t", handle) == -1 then
        return found
    end

    repeat
        local name = ffi.string(find_data.name)

        if bit.band(find_data.attributes, DIRECTORY) == 0 and name:lower():sub(-#extension) == extension then
            found[#found + 1] = {
                name = name,
                size = find_data.size_high * 4294967296 + find_data.size_low,
                written = find_data.written_high * 4294967296 + find_data.written_low,
            }
        end
    until ffi.C.spray_find_next(handle, find_data) == 0

    ffi.C.spray_find_close(handle)
    table.sort(found, function(a, b)
        return a.name:lower() < b.name:lower()
    end)

    return found
end

function files.full_path(path)
    local length = ffi.C.spray_full_path(path, PATH_SIZE, path_buffer, nil)

    if length == 0 or length >= PATH_SIZE then
        return nil
    end

    return ffi.string(path_buffer, length)
end

function files.make_directory(path)
    ffi.C.spray_make_directory(path, nil)
end

function files.read(path)
    local file = io.open(path, "rb")

    if not file then
        return nil
    end

    local data = file:read("*a")
    file:close()

    return data
end

-- written next to the target and renamed over it, so a crash mid write never leaves half a file
function files.write(path, data)
    local part = path .. ".part"
    local file = io.open(part, "wb")

    if not file then
        return false
    end

    local ok = file:write(data)
    file:close()

    if ok == nil then
        os.remove(part)
        return false
    end

    os.remove(path)

    return os.rename(part, path) == true
end

function files.exists(path)
    local file = io.open(path, "rb")

    if file then
        file:close()
    end

    return file ~= nil
end

return files
