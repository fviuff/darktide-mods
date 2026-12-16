local mod = get_mod("NPCLook")
local MATERIALS = mod.npclook_module("npclook_materials")

local Transforms = {}

Transforms.DEFAULT = {
    enabled = false,
    deform = true,
    first_person = false,
    animate_first_person = false,
    attach_node = nil,
    pivot = true,
    px = 0,
    py = 0,
    pz = 0,
    rx = 0,
    ry = 0,
    rz = 0,
    xyz_scale = false,
    scale = 1,
    scale_x = 1,
    scale_y = 1,
    scale_z = 1,
}

function Transforms.finite(value, fallback)
    value = tonumber(value)

    if not value or value ~= value or value == math.huge or value == -math.huge then
        return fallback
    end

    return value
end

-- A node is a bone name, or a scene graph index from codes made before names were stored
function Transforms.normalize_attach_node(value)
    if type(value) == "string" then
        value = string.gsub(value, "[%c]", "")
        value = string.gsub(value, "^%s+", "")
        value = string.gsub(value, "%s+$", "")
        value = value ~= "" and string.sub(value, 1, 96) or nil

        if value and string.match(value, "^%d+$") then
            value = tonumber(value)
        end
    end

    if type(value) == "number" then
        return value >= 1 and value == math.floor(value) and value ~= math.huge and value or nil
    end

    return type(value) == "string" and value or nil
end

function Transforms.normalize(value)
    value = type(value) == "table" and value or Transforms.DEFAULT

    local function number(field, fallback, minimum, maximum)
        return math.clamp(Transforms.finite(value[field], fallback), minimum, maximum)
    end

    local enabled = value.enabled == true
    local deform = value.deform ~= false
    local first_person = value.first_person == true
    local xyz_scale = value.xyz_scale == true
    local scale = number("scale", 1, -30, 30)

    return {
        enabled = enabled,
        deform = deform,
        first_person = first_person,
        animate_first_person = first_person and value.animate_first_person == true,
        attach_node = Transforms.normalize_attach_node(value.attach_node),
        -- Only rigid transforms keep the old root pivot, codes carry the flag for those alone
        pivot = value.pivot == true or not (enabled and not deform),
        px = number("px", 0, -5, 5),
        py = number("py", 0, -5, 5),
        pz = number("pz", 0, -5, 5),
        rx = number("rx", 0, -180, 180),
        ry = number("ry", 0, -180, 180),
        rz = number("rz", 0, -180, 180),
        xyz_scale = xyz_scale,
        scale = scale,
        scale_x = xyz_scale and number("scale_x", scale, -30, 30) or scale,
        scale_y = xyz_scale and number("scale_y", scale, -30, 30) or scale,
        scale_z = xyz_scale and number("scale_z", scale, -30, 30) or scale,
        materials = MATERIALS.normalize_materials(value),
    }
end

function Transforms.signature(value, already_normalized)
    local transform = already_normalized and value or Transforms.normalize(value)

    return string.format(
        "%s,%s,%s,%s,%s,%s,%s,%.4f,%.4f,%.4f,%.3f,%.3f,%.3f,%.4f,%.4f,%.4f,%.4f",
        transform.enabled and "1" or "0",
        transform.deform and "1" or "0",
        transform.first_person and "1" or "0",
        transform.animate_first_person and "1" or "0",
        transform.xyz_scale and "1" or "0",
        transform.pivot and "1" or "0",
        tostring(transform.attach_node or ""),
        transform.px, transform.py, transform.pz,
        transform.rx, transform.ry, transform.rz,
        transform.scale, transform.scale_x, transform.scale_y, transform.scale_z
    ) .. "|" .. table.concat(transform.materials, "|")
end

function Transforms.format_number(value)
    local formatted = string.format("%.4f", Transforms.finite(value, 0))
    formatted = string.gsub(formatted, "0+$", "")
    formatted = string.gsub(formatted, "%.$", "")

    return formatted == "-0" and "0" or formatted
end

return Transforms
