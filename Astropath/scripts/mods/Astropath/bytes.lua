local ffi = Mods.lua.ffi

-- little endian throughout, a failed read moves past the end so every later read fails too
local float_box = ffi.new("float[1]")
local double_box = ffi.new("double[1]")

local Writer = {}
Writer.__index = Writer

function Writer:u8(value)
    self[#self + 1] = string.char(value % 256)

    return self
end

function Writer:u16(value)
    self[#self + 1] = string.char(value % 256, math.floor(value / 256) % 256)

    return self
end

function Writer:u32(value)
    self[#self + 1] = string.char(value % 256, math.floor(value / 256) % 256, math.floor(value / 65536) % 256, math.floor(value / 16777216) % 256)

    return self
end

function Writer:i32(value)
    return self:u32(value % 4294967296)
end

function Writer:f32(value)
    float_box[0] = value
    self[#self + 1] = ffi.string(float_box, 4)

    return self
end

function Writer:f64(value)
    double_box[0] = value
    self[#self + 1] = ffi.string(double_box, 8)

    return self
end

function Writer:string(value)
    self:u32(#value)
    self[#self + 1] = value

    return self
end

function Writer:bytes(value)
    self[#self + 1] = value

    return self
end

function Writer:finish()
    return table.concat(self)
end

local Reader = {}
Reader.__index = Reader

local function take(reader, count)
    local pos = reader.pos

    if not (count >= 0) or pos + count - 1 > #reader.data then
        reader.pos = #reader.data + 1
        reader.failed = true

        return nil
    end

    reader.pos = pos + count

    return pos
end

function Reader:u8()
    local pos = take(self, 1)

    return pos and string.byte(self.data, pos)
end

function Reader:u16()
    local pos = take(self, 2)

    if pos then
        local a, b = string.byte(self.data, pos, pos + 1)

        return a + b * 256
    end
end

function Reader:u32()
    local pos = take(self, 4)

    if pos then
        local a, b, c, d = string.byte(self.data, pos, pos + 3)

        return a + b * 256 + c * 65536 + d * 16777216
    end
end

function Reader:i32()
    local value = self:u32()

    return value and (value >= 2147483648 and value - 4294967296 or value)
end

function Reader:f32()
    local pos = take(self, 4)

    if pos then
        ffi.copy(float_box, ffi.cast("const char *", self.data) + pos - 1, 4)

        return float_box[0]
    end
end

function Reader:f64()
    local pos = take(self, 8)

    if pos then
        ffi.copy(double_box, ffi.cast("const char *", self.data) + pos - 1, 8)

        return double_box[0]
    end
end

function Reader:string()
    local length = self:u32()

    return length and self:bytes(length)
end

function Reader:bytes(count)
    local pos = take(self, count)

    return pos and string.sub(self.data, pos, pos + count - 1)
end

function Reader:remaining()
    return #self.data - self.pos + 1
end

function Reader:ok()
    return not self.failed
end

local bytes = {}

function bytes.writer()
    return setmetatable({}, Writer)
end

function bytes.reader(data)
    return setmetatable({ data = data, pos = 1, failed = false }, Reader)
end

return bytes
