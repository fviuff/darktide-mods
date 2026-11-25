local ffi = Mods.lua.ffi
local LibDeflate = get_mod("Spray"):io_dofile("Spray/scripts/mods/Spray/LibDeflate")

local band, rshift, lshift = bit.band, bit.rshift, bit.lshift
local floor, max, min = math.floor, math.max, math.min

local VERSION = 1
local MAX_SIDE = 256
local MAX_SOURCE_PIXELS = 4096 * 4096
local PNG_SIGNATURE = "\137PNG\r\n\26\n"
local CHANNELS = { [0] = 1, [2] = 3, [3] = 1, [4] = 2, [6] = 4 }
local ADAM7 = {
    { 0, 0, 8, 8 }, { 4, 0, 8, 8 }, { 0, 4, 4, 8 }, { 2, 0, 4, 4 }, { 0, 2, 2, 4 }, { 1, 0, 2, 2 }, { 0, 1, 1, 2 },
}
local WHOLE = { { 0, 0, 1, 1 } }

local image = {
    VERSION = VERSION,
    MAX_SIDE = MAX_SIDE,
}

local function u32_big(data, at)
    local a, b, c, d = data:byte(at, at + 3)

    return ((a * 256 + b) * 256 + c) * 256 + d
end

local function u16_little(value)
    return string.char(value % 256, floor(value / 256))
end

local function u32_little(value)
    return string.char(value % 256, floor(value / 256) % 256, floor(value / 65536) % 256, floor(value / 16777216) % 256)
end

local function u32_at(data, at)
    local a, b, c, d = data:byte(at, at + 3)

    return ((d * 256 + c) * 256 + b) * 256 + a
end

-- one mip of 8 bit a8r8g8b8, the uncompressed layout the engine loader takes
local function dds_header(side)
    return table.concat({
        "DDS ", u32_little(124), u32_little(0x100f), u32_little(side), u32_little(side), u32_little(side * 4),
        u32_little(0), u32_little(1), string.rep("\0", 44),
        u32_little(32), u32_little(0x41), u32_little(0), u32_little(32),
        u32_little(0x00ff0000), u32_little(0x0000ff00), u32_little(0x000000ff), u32_little(0xff000000),
        u32_little(0x1000), string.rep("\0", 16),
    })
end

local function passes(width, height, interlaced)
    local list = {}

    for _, pass in ipairs(interlaced and ADAM7 or WHOLE) do
        local x0, y0, dx, dy = pass[1], pass[2], pass[3], pass[4]
        local pass_width = width > x0 and floor((width - x0 + dx - 1) / dx) or 0
        local pass_height = height > y0 and floor((height - y0 + dy - 1) / dy) or 0

        if pass_width > 0 and pass_height > 0 then
            list[#list + 1] = { x0 = x0, y0 = y0, dx = dx, dy = dy, width = pass_width, height = pass_height }
        end
    end

    return list
end

local function paeth(a, b, c)
    local p = a + b - c
    local pa, pb, pc = math.abs(p - a), math.abs(p - b), math.abs(p - c)

    if pa <= pb and pa <= pc then
        return a
    elseif pb <= pc then
        return b
    end

    return c
end

local function unfilter(buffer, at, row_bytes, rows, step)
    local previous = nil

    for _ = 1, rows do
        local kind = buffer[at]
        local row = at + 1

        if kind == 1 then
            for i = step, row_bytes - 1 do
                buffer[row + i] = band(buffer[row + i] + buffer[row + i - step], 255)
            end
        elseif kind == 2 and previous then
            for i = 0, row_bytes - 1 do
                buffer[row + i] = band(buffer[row + i] + buffer[previous + i], 255)
            end
        elseif kind == 3 then
            for i = 0, row_bytes - 1 do
                local left = i >= step and buffer[row + i - step] or 0
                local up = previous and buffer[previous + i] or 0
                buffer[row + i] = band(buffer[row + i] + floor((left + up) / 2), 255)
            end
        elseif kind == 4 then
            for i = 0, row_bytes - 1 do
                local left = i >= step and buffer[row + i - step] or 0
                local up = previous and buffer[previous + i] or 0
                local corner = (previous and i >= step) and buffer[previous + i - step] or 0
                buffer[row + i] = band(buffer[row + i] + paeth(left, up, corner), 255)
            end
        elseif kind > 4 then
            return false
        end

        previous = row
        at = row + row_bytes
    end

    return true
end

-- Png, only ever the players own files

function image.decode_png(data)
    if data:sub(1, 8) ~= PNG_SIGNATURE then
        return nil, "not a png"
    end

    local at = 9
    local width, height, depth, kind, interlaced
    local palette, transparency
    local parts = {}

    while at + 7 <= #data do
        local length = u32_big(data, at)
        local name = data:sub(at + 4, at + 7)
        local body = data:sub(at + 8, at + 7 + length)

        if #body ~= length then
            return nil, "cut off"
        end

        if name == "IHDR" then
            if length < 13 then
                return nil, "cut off"
            end

            width, height = u32_big(body, 1), u32_big(body, 5)
            depth, kind, interlaced = body:byte(9), body:byte(10), body:byte(13) == 1
        elseif name == "PLTE" then
            palette = body
        elseif name == "tRNS" then
            transparency = body
        elseif name == "IDAT" then
            parts[#parts + 1] = body
        elseif name == "IEND" then
            break
        end

        at = at + 12 + length
    end

    local channels = kind and CHANNELS[kind]

    if not channels or width < 1 or height < 1 or width * height > MAX_SOURCE_PIXELS then
        return nil, "unsupported png"
    end

    if not (depth == 8 or depth == 16 or (depth < 8 and (kind == 0 or kind == 3) and (depth == 1 or depth == 2 or depth == 4))) then
        return nil, "unsupported png"
    end

    if kind == 3 and not palette then
        return nil, "png without palette"
    end

    local bits = channels * depth
    local step = max(1, bits / 8)
    local list = passes(width, height, interlaced)
    local expected = 0

    for _, pass in ipairs(list) do
        pass.row_bytes = floor((pass.width * bits + 7) / 8)
        expected = expected + pass.height * (pass.row_bytes + 1)
    end

    local raw = LibDeflate:DecompressZlib(table.concat(parts), expected)

    if not raw or #raw ~= expected then
        return nil, "broken png data"
    end

    local buffer = ffi.new("uint8_t[?]", expected)
    ffi.copy(buffer, raw, expected)
    raw = nil

    local pixels = ffi.new("uint8_t[?]", width * height * 4)
    local peak = lshift(1, depth) - 1
    local key = transparency and (kind == 0 or kind == 2) and {}

    if key then
        for i = 1, kind == 0 and 1 or 3 do
            local high, low = transparency:byte(i * 2 - 1, i * 2)

            key[i] = (high or 0) * 256 + (low or 0)
        end
    end

    local at_pass = 0
    local samples = {}

    for _, pass in ipairs(list) do
        if not unfilter(buffer, at_pass, pass.row_bytes, pass.height, step) then
            return nil, "broken png filter"
        end

        for y = 0, pass.height - 1 do
            local row = at_pass + y * (pass.row_bytes + 1) + 1
            local out_y = pass.y0 + y * pass.dy

            for x = 0, pass.width - 1 do
                for c = 1, channels do
                    local index = x * channels + c - 1

                    if depth == 16 then
                        samples[c] = buffer[row + index * 2] * 256 + buffer[row + index * 2 + 1]
                    elseif depth == 8 then
                        samples[c] = buffer[row + index]
                    else
                        local bit_at = index * depth
                        local shift = 8 - depth - bit_at % 8

                        samples[c] = band(rshift(buffer[row + floor(bit_at / 8)], shift), peak)
                    end
                end

                local r, g, b, a

                if kind == 3 then
                    local entry = samples[1]

                    r, g, b = palette:byte(entry * 3 + 1, entry * 3 + 3)
                    a = transparency and transparency:byte(entry + 1) or 255
                    r, g, b = r or 0, g or 0, b or 0
                else
                    local scale = depth == 16 and 1 / 257 or 255 / peak

                    if kind == 0 or kind == 4 then
                        r = floor(samples[1] * scale + 0.5)
                        g, b = r, r
                        a = kind == 4 and floor(samples[2] * scale + 0.5) or 255
                    else
                        r, g, b = floor(samples[1] * scale + 0.5), floor(samples[2] * scale + 0.5), floor(samples[3] * scale + 0.5)
                        a = kind == 6 and floor(samples[4] * scale + 0.5) or 255
                    end

                    if key and samples[1] == key[1] and (kind == 0 or (samples[2] == key[2] and samples[3] == key[3])) then
                        a = 0
                    end
                end

                local out = ((out_y * width) + pass.x0 + x * pass.dx) * 4

                pixels[out], pixels[out + 1], pixels[out + 2], pixels[out + 3] = r, g, b, a
            end
        end

        at_pass = at_pass + pass.height * (pass.row_bytes + 1)
    end

    return width, height, pixels
end

local function opaque_box(width, height, pixels)
    local left, top, right, bottom = width, height, -1, -1

    for y = 0, height - 1 do
        local row = y * width * 4

        for x = 0, width - 1 do
            if pixels[row + x * 4 + 3] > 0 then
                left, right = min(left, x), max(right, x)
                top, bottom = min(top, y), max(bottom, y)
            end
        end
    end

    if right < 0 then
        return 0, 0, width, height
    end

    return left, top, right - left + 1, bottom - top + 1
end

-- Trims transparent borders, shrinks to fit MAX_SIDE and centres it on a transparent square, colours averaged by alpha so edges dont darken
function image.fit(full_width, height, pixels)
    local offset_x, offset_y, width
    offset_x, offset_y, width, height = opaque_box(full_width, height, pixels)

    local longest = max(width, height)
    local side = min(longest, MAX_SIDE)
    local scaled_width = max(1, floor(width * side / longest + 0.5))
    local scaled_height = max(1, floor(height * side / longest + 0.5))
    local left, top = floor((side - scaled_width) / 2), floor((side - scaled_height) / 2)
    local out = ffi.new("uint8_t[?]", side * side * 4)

    for y = 0, scaled_height - 1 do
        local y0 = floor(y * height / scaled_height)
        local y1 = max(y0 + 1, floor((y + 1) * height / scaled_height))

        for x = 0, scaled_width - 1 do
            local x0 = floor(x * width / scaled_width)
            local x1 = max(x0 + 1, floor((x + 1) * width / scaled_width))
            local r, g, b, a = 0, 0, 0, 0

            for sy = y0, y1 - 1 do
                for sx = x0, x1 - 1 do
                    local at = ((offset_y + sy) * full_width + offset_x + sx) * 4
                    local alpha = pixels[at + 3]

                    r, g, b, a = r + pixels[at] * alpha, g + pixels[at + 1] * alpha, b + pixels[at + 2] * alpha, a + alpha
                end
            end

            local at = ((top + y) * side + left + x) * 4

            if a > 0 then
                out[at], out[at + 1], out[at + 2] = floor(r / a + 0.5), floor(g / a + 0.5), floor(b / a + 0.5)
                out[at + 3] = floor(a / ((x1 - x0) * (y1 - y0)) + 0.5)
            end
        end
    end

    return side, ffi.string(out, side * side * 4)
end

-- Records, what goes over the wire: version, side, deflated rgba rows

function image.pack(side, rgba)
    return string.char(VERSION) .. u16_little(side) .. LibDeflate:CompressDeflate(rgba, { level = 6 })
end

function image.unpack(record)
    if #record < 4 or record:byte(1) ~= VERSION then
        return nil
    end

    local low, high = record:byte(2, 3)
    local side = low + high * 256

    if side < 1 or side > MAX_SIDE then
        return nil
    end

    local size = side * side * 4
    local rgba = LibDeflate:DecompressDeflate(record:sub(4), size)

    if not rgba or #rgba ~= size then
        return nil
    end

    return side, rgba
end

function image.key(record)
    return string.format("%08x%08x", LibDeflate:Adler32(record), #record)
end

-- A8R8G8B8 dds, the engines loader turns the bgra bytes into rgba, one mip
function image.dds(side, rgba)
    local size = side * side * 4
    local pixels = ffi.new("uint8_t[?]", size)

    ffi.copy(pixels, rgba, size)

    for at = 0, size - 4, 4 do
        pixels[at], pixels[at + 2] = pixels[at + 2], pixels[at]
    end

    return dds_header(side) .. ffi.string(pixels, size)
end

-- the engine loads cache files as they are, so only a whole file of the exact layout written above goes to it
function image.dds_ok(data)
    if type(data) ~= "string" or #data < 128 then
        return false
    end

    local side = u32_at(data, 13)

    return side >= 1 and side <= MAX_SIDE and #data == 128 + side * side * 4 and data:sub(1, 128) == dds_header(side)
end

return image
