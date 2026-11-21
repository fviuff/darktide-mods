local mod = get_mod("MikuIdols")
local DestructibleExtension = require("scripts/extension_systems/destructible/destructible_extension")

local ASSET_ID = "MikuIdols:miku"

local miku_unit_name = nil
local idols = {}

mod.on_all_mods_loaded = function()
    local custom_assets = get_mod("CustomAssets")

    if not custom_assets or not custom_assets.is_api_compatible(1) then
        mod:error("needs CustomAssets")
        return
    end

    custom_assets.acquire(mod, ASSET_ID, function(_, asset, err)
        if err or not asset or not asset.primary then
            mod:error("miku didnt load (%s)", tostring(err))
            return
        end

        miku_unit_name = asset.primary.name
    end)
end

mod:hook_safe(DestructibleExtension, "setup_from_component", function(self)
    if self._collectible_data then
        idols[self._unit] = { extension = self, visible = false, miku = nil }
    end
end)

-- the games intact mesh is the main group, the debris still shows when shot
mod:hook_safe(DestructibleExtension, "set_visibility", function(self, is_visible)
    local idol = idols[self._unit]

    if idol then
        idol.visible = is_visible
        Unit.set_visibility(self._unit, "main", false)
    end
end)

local function spawn(unit)
    local world = Unit.world(unit)
    local position = Unit.world_position(unit, 1)
    local miku = World.spawn_unit_ex(world, miku_unit_name, nil, position, Unit.world_rotation(unit, 1))
    local idol_pose, idol_extents = Unit.box(unit)
    local miku_pose, miku_extents = Unit.box(miku)
    local scale = idol_extents.z / miku_extents.z
    local idol_bottom = Matrix4x4.translation(idol_pose).z - idol_extents.z
    local miku_bottom = Matrix4x4.translation(miku_pose).z - miku_extents.z - position.z

    -- scaled about its origin, so its feet go to the bottom of the idol
    Unit.set_local_scale(miku, 1, Vector3(scale, scale, scale))
    Unit.set_local_position(miku, 1, Vector3(position.x, position.y, idol_bottom - miku_bottom * scale))

    return miku
end

local function remove(idol)
    if idol.miku and Unit.alive(idol.miku) then
        World.destroy_unit(Unit.world(idol.miku), idol.miku)
    end

    idol.miku = nil
end

mod.update = function()
    for unit, idol in pairs(idols) do
        if not Unit.alive(unit) then
            remove(idol)
            idols[unit] = nil
        else
            local info = idol.extension._destruction_info
            local intact = idol.visible and info ~= nil and info.current_stage_index > 0

            if intact and not idol.miku and miku_unit_name then
                idol.miku = spawn(unit)
            elseif not intact and idol.miku then
                remove(idol)
            end
        end
    end
end
