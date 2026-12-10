local mod = get_mod("DarktidePerf")
local ffi = Mods.lua.ffi

local IMPROVEMENTS = {
    { setting = "stall_warnings", flag = 1 },
    { setting = "instancer_diagnostics", flag = 2 },
    { setting = "engine_waits", flag = 4 },
    { setting = "allocator", flag = 8 },
    { setting = "deprecation_warnings", flag = 16 },
}

-- The cdef survives mod reloads and cant be declared twice
pcall(ffi.cdef, [[
    uint32_t darktideperf_apply(uint32_t wanted);
]])

local loaded, lib = pcall(ffi.load, "..\\mods\\DarktidePerf\\bin\\darktideperf.dll")
if not loaded then
    mod:error("bin/darktideperf.dll: %s", tostring(lib))
    return
end

local wanted = 0
for _, improvement in ipairs(IMPROVEMENTS) do
    if mod:get(improvement.setting) then
        wanted = wanted + improvement.flag
    end
end

local applied = tonumber(lib.darktideperf_apply(wanted))
for _, improvement in ipairs(IMPROVEMENTS) do
    local flag = improvement.flag
    if math.floor(wanted / flag) % 2 == 1 and math.floor(applied / flag) % 2 == 0 then
        mod:error("cant turn on %s", mod:localize(improvement.setting))
    end
end
