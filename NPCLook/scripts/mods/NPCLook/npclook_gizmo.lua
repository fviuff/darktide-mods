local Gizmo = {}

local HANDLE_PIXELS = 110
local GRAB_PIXELS = 10
local RING_SEGMENTS = 32
local MIN_SCALE = 0.01
local MAX_SCALE = 30

local AXIS_COLORS = {
    { 255, 230, 70, 70 },
    { 255, 90, 210, 90 },
    { 255, 80, 140, 255 },
}
local ACTIVE_COLOR = { 255, 255, 215, 40 }
local SCALE_FIELDS = { "scale_x", "scale_y", "scale_z" }

Gizmo.FIELDS = {
    px = true, py = true, pz = true,
    rx = true, ry = true, rz = true,
    scale = true, scale_x = true, scale_y = true, scale_z = true,
}
local OFFSET_FIELDS = { "px", "py", "pz" }

local function unit_axis(index)
    return index == 1 and Vector3(1, 0, 0) or index == 2 and Vector3(0, 1, 0) or Vector3(0, 0, 1)
end

local function color(values)
    return Color(values[1], values[2], values[3], values[4])
end

local function segment_distance(x, y, x0, y0, x1, y1)
    local dx, dy = x1 - x0, y1 - y0
    local length_squared = dx * dx + dy * dy
    local t = length_squared > 0 and math.clamp(((x - x0) * dx + (y - y0) * dy) / length_squared, 0, 1) or 0
    local gx, gy = x0 + dx * t - x, y0 + dy * t - y

    return math.sqrt(gx * gx + gy * gy)
end

-- Camera

function Gizmo.camera_frame(camera, rect)
    if not camera then
        return nil
    end

    local position, rotation, fov = Camera.world_position(camera), Camera.world_rotation(camera), Camera.vertical_fov(camera)

    local width = rect.width * RESOLUTION_LOOKUP.width
    local height = rect.height * RESOLUTION_LOOKUP.height

    return {
        position = position,
        forward = Quaternion.forward(rotation),
        right = Quaternion.right(rotation),
        up = Quaternion.up(rotation),
        tan_half = math.tan(fov * 0.5),
        aspect = width / math.max(height, 1),
        x = rect.x * RESOLUTION_LOOKUP.width,
        y = rect.y * RESOLUTION_LOOKUP.height,
        width = width,
        height = height,
    }
end

function Gizmo.project(frame, point)
    local offset = point - frame.position
    local depth = Vector3.dot(offset, frame.forward)

    if depth <= 0.01 then
        return nil
    end

    local nx = Vector3.dot(offset, frame.right) / (depth * frame.tan_half * frame.aspect)
    local ny = Vector3.dot(offset, frame.up) / (depth * frame.tan_half)

    return frame.x + (nx + 1) * 0.5 * frame.width, frame.y + (1 - ny) * 0.5 * frame.height, depth
end

local function cursor_ray(frame, x, y)
    local nx = (x - frame.x) / frame.width * 2 - 1
    local ny = 1 - (y - frame.y) / frame.height * 2
    local direction = frame.forward
        + frame.right * (nx * frame.tan_half * frame.aspect)
        + frame.up * (ny * frame.tan_half)

    return frame.position, Vector3.normalize(direction)
end

-- Distance along the axis line to the point closest to the cursor ray
local function axis_parameter(frame, origin, axis, x, y)
    local ray_origin, ray_direction = cursor_ray(frame, x, y)
    local alignment = Vector3.dot(axis, ray_direction)
    local denominator = 1 - alignment * alignment

    if denominator < 0.02 then
        return nil
    end

    local between = origin - ray_origin

    return (alignment * Vector3.dot(ray_direction, between) - Vector3.dot(axis, between)) / denominator
end

-- Handles

local function axis_direction(target, mode, index)
    local rotation = mode == "move" and target.parent_rotation or target.item_rotation

    return Vector3.normalize(Quaternion.rotate(rotation, unit_axis(index)))
end

function Gizmo.layout(frame, target, mode)
    local cx, cy, depth = Gizmo.project(frame, target.center)

    if not cx then
        return nil
    end

    local length = HANDLE_PIXELS * depth * frame.tan_half * 2 / frame.height
    local layout = {
        mode = mode,
        cx = cx,
        cy = cy,
        length = length,
        handles = {},
    }

    for index = 1, 3 do
        local axis = axis_direction(target, mode, index)
        local points = {}

        if mode == "rotate" then
            local u = axis_direction(target, mode, index % 3 + 1)
            local v = axis_direction(target, mode, (index + 1) % 3 + 1)

            for step = 0, RING_SEGMENTS do
                local angle = step / RING_SEGMENTS * math.pi * 2
                points[#points + 1] = target.center + (u * math.cos(angle) + v * math.sin(angle)) * (length * 0.8)
            end
        else
            points[1] = target.center + axis * (length * 0.15)
            points[2] = target.center + axis * length
        end

        local screen = {}

        for i = 1, #points do
            local x, y = Gizmo.project(frame, points[i])
            screen[i] = x and { x, y } or false
        end

        layout.handles[index] = {
            axis = axis,
            points = points,
            screen = screen,
        }
    end

    return layout
end

function Gizmo.hit(layout, x, y)
    local best, best_distance = nil, GRAB_PIXELS

    for index = 1, 3 do
        local screen = layout.handles[index].screen

        for i = 1, #screen - 1 do
            local a, b = screen[i], screen[i + 1]

            if a and b then
                local distance = segment_distance(x, y, a[1], a[2], b[1], b[2])

                if distance < best_distance then
                    best, best_distance = index, distance
                end
            end
        end
    end

    return best
end

function Gizmo.draw(line_object, layout, highlighted)
    for index = 1, 3 do
        local handle = layout.handles[index]
        local tint = color(index == highlighted and ACTIVE_COLOR or AXIS_COLORS[index])
        local points = handle.points

        for i = 1, #points - 1 do
            LineObject.add_line(line_object, tint, points[i], points[i + 1])
        end

        if layout.mode ~= "rotate" then
            LineObject.add_sphere(line_object, tint, points[2], layout.length * (layout.mode == "scale" and 0.07 or 0.04))
        end
    end
end

-- Dragging

function Gizmo.begin_drag(frame, layout, target, index, x, y)
    local handle = layout.handles[index]
    local transform = target.transform
    local drag = {
        mode = layout.mode,
        index = index,
        center = Vector3Box(target.center),
        axis = Vector3Box(handle.axis),
        start = table.clone(transform),
    }

    if layout.mode == "rotate" then
        drag.last_angle = math.atan2(y - layout.cy, x - layout.cx)
        drag.sweep = 0
        drag.sign = Vector3.dot(handle.axis, frame.forward) < 0 and -1 or 1
    else
        drag.t0 = axis_parameter(frame, target.center, handle.axis, x, y)

        if not drag.t0 or layout.mode == "scale" and math.abs(drag.t0) < 1e-04 then
            return nil
        end
    end

    return drag
end

function Gizmo.drag_transform(frame, layout, drag, x, y)
    local transform = table.clone(drag.start)

    if drag.mode == "rotate" then
        local angle = math.atan2(y - layout.cy, x - layout.cx)
        local step = angle - drag.last_angle

        if step > math.pi then
            step = step - math.pi * 2
        elseif step < -math.pi then
            step = step + math.pi * 2
        end

        drag.last_angle = angle
        drag.sweep = drag.sweep + step

        local rotation = Quaternion.multiply(
            Quaternion.from_euler_angles_xyz(drag.start.rx, drag.start.ry, drag.start.rz),
            Quaternion.axis_angle(unit_axis(drag.index), drag.sign * drag.sweep)
        )

        transform.rx, transform.ry, transform.rz = Quaternion.to_euler_angles_xyz(rotation)

        return transform
    end

    local t = axis_parameter(frame, drag.center:unbox(), drag.axis:unbox(), x, y)

    if not t then
        return nil
    end

    if drag.mode == "move" then
        local field = OFFSET_FIELDS[drag.index]
        transform[field] = drag.start[field] + (t - drag.t0)

        return transform
    end

    local factor = math.max(t / drag.t0, MIN_SCALE)

    local function scaled(value)
        local magnitude = math.clamp(math.abs(value) * factor, MIN_SCALE, MAX_SCALE)

        return value < 0 and -magnitude or magnitude
    end

    if transform.xyz_scale then
        local field = SCALE_FIELDS[drag.index]
        transform[field] = scaled(drag.start[field])
    else
        transform.scale = scaled(drag.start.scale)
        transform.scale_x = transform.scale
        transform.scale_y = transform.scale
        transform.scale_z = transform.scale
    end

    return transform
end

return Gizmo
