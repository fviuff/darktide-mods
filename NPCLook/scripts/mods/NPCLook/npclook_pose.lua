-- Pieces that bend with the body cant take an offset on a node, so they follow a hidden copy of the skeleton with the offset on its root

local Pose = {}

local unit_local_pose = Unit.local_pose
local unit_set_local_pose = Unit.set_local_pose

-- Local root pose right after the link, the transform is applied on top of it
function Pose.baseline(unit)
    return {
        position = Vector3Box(Unit.local_position(unit, 1)),
        rotation = QuaternionBox(Unit.local_rotation(unit, 1)),
        scale = Vector3Box(Unit.local_scale(unit, 1)),
    }
end

-- Mesh centre in root space over the piece and its attachments, bind pose bounds since a rigid link never animates
local function item_pivot(unit, units)
    local inverse = Matrix4x4.inverse(Unit.world_pose(unit, 1))
    local low, high

    for i = 1, #units do
        local current = units[i]

        if Unit.num_meshes(current) > 0 then
            local box_pose, half = Unit.box(current)

            for corner = 0, 7 do
                local point = Matrix4x4.transform(inverse, Matrix4x4.transform(box_pose, Vector3(
                    corner % 2 == 0 and -half.x or half.x,
                    corner % 4 < 2 and -half.y or half.y,
                    corner < 4 and -half.z or half.z
                )))

                low = low and Vector3.min(low, point) or point
                high = high and Vector3.max(high, point) or point
            end
        end
    end

    return low and Vector3Box((low + high) * 0.5) or false
end

-- Mesh centre in root space, measured once per baseline
function Pose.pivot(units, baseline)
    if baseline.pivot == nil then
        baseline.pivot = item_pivot(units[1], units)
    end

    return baseline.pivot and baseline.pivot:unbox() or nil
end

-- units: the piece root first, then its attachments
function Pose.apply_rigid(units, transform, baseline)
    local unit = units[1]
    local base_scale = baseline.scale:unbox()
    local rotation = Quaternion.multiply(baseline.rotation:unbox(), Quaternion.from_euler_angles_xyz(transform.rx, transform.ry, transform.rz))
    local scale = Vector3(
        base_scale.x * (transform.xyz_scale and transform.scale_x or transform.scale),
        base_scale.y * (transform.xyz_scale and transform.scale_y or transform.scale),
        base_scale.z * (transform.xyz_scale and transform.scale_z or transform.scale)
    )
    local position = baseline.position:unbox() + Vector3(transform.px, transform.py, transform.pz)

    -- The item pivot puts the mesh centre on the node, older looks keep the authored root as pivot
    local pivot = transform.pivot and Pose.pivot(units, baseline)

    if pivot then
        position = position - Quaternion.rotate(rotation, Vector3.multiply_elements(scale, pivot))
    end

    Unit.set_local_position(unit, 1, position)
    Unit.set_local_rotation(unit, 1, rotation)
    Unit.set_local_scale(unit, 1, scale)
end

-- Node pairs by index, only when the driver and the character share their scene graph
local function node_count(driver, character)
    local count = Unit.num_scene_graph_items(driver)

    if count < 2 or count ~= Unit.num_scene_graph_items(character) then
        return nil
    end

    for node = 2, count do
        if Unit.scene_graph_parent(driver, node) ~= Unit.scene_graph_parent(character, node) then
            return nil
        end
    end

    return count
end

-- skeleton: the unit the character's rig was spawned from. Returns nil when it does not match the rig
function Pose.spawn_driver(world, unit_spawner, character, skeleton)
    local driver_unit = unit_spawner:spawn_unit(skeleton, Unit.world_pose(character, 1))
    local count = node_count(driver_unit, character)

    if not count then
        unit_spawner:mark_for_deletion(driver_unit)

        return nil
    end

    Unit.disable_physics(driver_unit)
    Unit.disable_animation_state_machine(driver_unit)

    -- The game shows, hides and fades a character together with everything linked to it
    World.link_unit(world, driver_unit, 1, character, 1, World.LINK_MODE_NONE)

    return {
        unit = driver_unit,
        unit_spawner = unit_spawner,
        character = character,
        world = world,
        count = count,
    }
end

function Pose.set_driver_transform(driver, transform)
    local unit = driver.unit

    Unit.set_local_position(unit, 1, Vector3(transform.px, transform.py, transform.pz))
    Unit.set_local_rotation(unit, 1, Quaternion.from_euler_angles_xyz(transform.rx, transform.ry, transform.rz))
    Unit.set_local_scale(unit, 1, Vector3(
        transform.xyz_scale and transform.scale_x or transform.scale,
        transform.xyz_scale and transform.scale_y or transform.scale,
        transform.xyz_scale and transform.scale_z or transform.scale
    ))
end

function Pose.update_driver(driver)
    local unit, character = driver.unit, driver.character

    for node = 2, driver.count do
        unit_set_local_pose(unit, node, unit_local_pose(character, node))
    end

    World.update_unit_and_children(driver.world, unit)
end

function Pose.destroy_driver(driver)
    if Unit.alive(driver.unit) then
        driver.unit_spawner:mark_for_deletion(driver.unit)
    end
end

return Pose
