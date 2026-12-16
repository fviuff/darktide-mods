local mod = get_mod("NPCLook")

local Bones = {}

-- Bone names are gone from the game since 1.14, known names are looked up on the unit and other bones keep their node number
function Bones.read(unit)
    local known = {}
    local bones = {}

    for _, name in ipairs(mod.npclook_module("npclook_bone_names")) do
        if Unit.has_node(unit, name) then
            known[Unit.node(unit, name)] = name
        end
    end

    for i, node in ipairs(Unit.bones_node_indices(unit)) do
        bones[i] = { name = known[node] or node, node = node }
    end

    return bones
end

return Bones
