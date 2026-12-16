local mod = get_mod("NPCLook")
local Items = require("scripts/utilities/items")

local util = {}
local ITEM_2D_PREFIX = "content/items/2d/"

-- Retry timing for streamed UI work.
util.RETRY_INTERVAL = 0.1
util.RETRY_LIMIT = 60

util.localize = function(key, ...)
    return mod:localize(key, ...)
end

-- Unit.alive takes destroyed handles; unit fields can also hold false
util.safe_unit_alive = function(unit)
    return unit and Unit.alive(unit) == true or false
end

util.opacity_default = 100

util.normalize_opacity = function(value)
    value = tonumber(value)

    if not value or value ~= value or value == math.huge or value == -math.huge then
        return util.opacity_default
    end

    return math.floor(math.clamp(value, 0, util.opacity_default) + 0.5)
end

util.clone_opacity_map = function(source)
    local result = {}

    for slot_name, value in pairs(source or {}) do
        local opacity = util.normalize_opacity(value)

        if opacity ~= util.opacity_default then
            result[slot_name] = opacity
        end
    end

    return result
end

-- fade is the character fade of the engine, the stronger of the two dithers wins
util.apply_opacity_to_unit = function(unit, value, fade)
    if not util.safe_unit_alive(unit) then
        return false
    end

    local opacity = util.normalize_opacity(value) / util.opacity_default
    local dither = math.max(1 - opacity, fade or 0)

    Unit.set_shader_pass_flag_for_meshes(unit, "one_bit_alpha", dither > 0.001, false)
    Unit.set_scalar_for_materials(unit, "inv_jitter_alpha", dither, false)
    Unit.set_scalar_for_materials(unit, "alpha_multiplier", opacity, false)

    if opacity <= 0 then
        Unit.set_unit_visibility(unit, false, false)
    end

    return true
end

util.item_base_unit = function(item, breed_name)
    if type(item) ~= "table" or item.only_show_in_1p == true then
        return nil
    end

    local ok, base_unit = pcall(Items.base_unit, item, breed_name, false)

    if not ok or type(base_unit) ~= "string" or base_unit == "" then
        return nil
    end

    return base_unit
end

util.item_has_visual_base = function(item, breed_name)
    return util.item_base_unit(item, breed_name) ~= nil
end

util.item_is_2d = function(item, item_name)
    local name = item_name

    if type(name) ~= "string" and type(item) == "table" then
        name = item.name

        if type(name) ~= "string" and type(item.__master_item) == "table" then
            name = item.__master_item.name
        end
    end

    return type(name) == "string"
        and string.sub(string.lower(name), 1, #ITEM_2D_PREFIX) == ITEM_2D_PREFIX
end

util.traceback = function(err)
    return debug.traceback(tostring(err), 2)
end

util.report_once = function(state, key, message, report)
    if message == nil then
        state[key] = nil
        return false
    end

    message = tostring(message)

    if state[key] == message then
        return false
    end

    state[key] = message
    if report then
        report(message)
    end

    return true
end

util.new_retry = function(interval, maximum_interval, backoff)
    interval = math.max(tonumber(interval) or util.RETRY_INTERVAL, 0.001)

    return {
        elapsed = 0,
        attempts = 0,
        interval = interval,
        initial_interval = interval,
        maximum_interval = math.max(tonumber(maximum_interval) or interval, interval),
        backoff = math.max(tonumber(backoff) or 1, 1),
    }
end

util.reset_retry = function(retry)
    retry.elapsed = 0
    retry.attempts = 0
    retry.interval = retry.initial_interval or util.RETRY_INTERVAL
end

util.retry_due = function(retry, dt)
    retry.elapsed = retry.elapsed + math.max(tonumber(dt) or 0, 0)

    local interval = retry.interval or util.RETRY_INTERVAL

    if retry.elapsed < interval then
        return false
    end

    retry.elapsed = retry.elapsed - interval

    return true
end

util.record_attempt = function(retry)
    retry.attempts = retry.attempts + 1

    local interval = retry.interval or util.RETRY_INTERVAL
    local maximum = retry.maximum_interval or interval
    retry.interval = math.min(interval * (retry.backoff or 1), maximum)

    return retry.attempts >= util.RETRY_LIMIT
end

return util
