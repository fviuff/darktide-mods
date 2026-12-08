local mod = get_mod("WarpEffects")

local FX = "content/fx/particles/"
local PSYKER = "content/mods/warp_fx/psyker/"
local RED = "content/mods/warp_fx/red_lightning/"
local TRAUMA = "content/mods/warp_fx/trauma/"

local WEAPON_TEMPLATES = "scripts/settings/equipment/weapon_templates/weapon_templates"
local EXPLOSION_TEMPLATES = "scripts/settings/damage/explosion_templates"

-- Packs

-- packs with a key only load once the game loads that package
local PACKS = {
    warpfire = { settings = { "warpfire" } },
    bolt = { settings = { "void_bolt" } },
    assail = { settings = { "assail" } },
    red_lightning = { settings = { "red_lightning" } },
    smite = { settings = { "brain_burst", "kinetic_flayer" } },
    quell = { settings = { "quell" } },
    overload = { settings = { "overload_explosion" } },
    siphon = { settings = { "warp_siphon" } },
    trauma = { settings = { "trauma_marker", "trauma_explosion" },
               key = FX .. "weapons/force_staff/force_staff_explosion_indicator" },
    voidstrike = { settings = { "voidstrike", "voidstrike_explosion" },
                   key = FX .. "weapons/force_staff/force_staff_projectile_cast_02" },
    inferno = { settings = { "purgatus" },
                key = FX .. "weapons/flame_staff/psyker_flame_staff_code_control" },
    dome = { settings = { "shield" },
             key = "content/characters/player/human/attachments_combat/psyker_shield/shield_sphere_functional" },
}

local DROPDOWNS = { brain_burst = "ghost", shield_style = "hex" }

local settings = {}

local function on(setting, pack_name)
    local value = settings[setting]

    return mod:is_enabled() and value and value ~= "off" and PACKS[pack_name].state == "on"
end

-- Contexts

-- effects shared with other weapons are only swapped inside their context
local context = {}

local function within(name, value, func, ...)
    local previous = context[name]

    context[name] = value

    local ok, result = pcall(func, ...)

    context[name] = previous

    if not ok then
        error(result, 0)
    end

    return result
end

-- Effect swaps

local SWAPS = {}

local function swap(setting, pack, game_name, new_name, context_name)
    SWAPS[game_name] = SWAPS[game_name] or {}
    table.insert(SWAPS[game_name], { setting = setting, pack = pack, name = new_name, context = context_name })
end

local function new_name(name)
    for _, entry in ipairs(SWAPS[name] or {}) do
        if (not entry.context or context[entry.context]) and on(entry.setting, entry.pack) then
            return entry.name
        end
    end

    return name
end

-- trauma staff marker
for _, name in ipairs({ "force_staff_explosion_indicator", "3p_force_staff_explosion_indicator" }) do
    swap("trauma_marker", "trauma", FX .. "weapons/force_staff/" .. name, TRAUMA .. name)
end

-- staff base shot
swap("void_bolt", "bolt", FX .. "abilities/psyker_smite_projectile_01", PSYKER .. "psyker_smite_projectile_01")
for _, name in ipairs({ "force_impact_01", "force_impact_wall_01" }) do
    swap("void_bolt", "bolt", FX .. "impacts/weapons/force_staff/" .. name, PSYKER .. name)
end
swap("void_bolt", "bolt", FX .. "abilities/psyker_smite_projectile_impact_01", PSYKER .. "force_impact_01")

for _, name in ipairs({ "psyker_throwing_knife_idle", "psyker_throwing_knife_trail",
                        "psyker_throwing_knife_trail_critical_strike" }) do
    swap("assail", "assail", FX .. "abilities/" .. name, PSYKER .. name)
end

-- voidstrike
for _, name in ipairs({ "psyker_bfg_projectile_charge_01", "psyker_bfg_projectile_charge_done_01",
                        "psyker_bfg_projectile_01" }) do
    swap("voidstrike", "voidstrike", FX .. "weapons/bfg_staff/" .. name, PSYKER .. name)
end
swap("voidstrike", "voidstrike", FX .. "weapons/force_staff/force_staff_projectile_cast_02",
    PSYKER .. "force_staff_projectile_cast_02")
swap("voidstrike", "voidstrike", FX .. "abilities/psyker_smite_projectile_impact_01", PSYKER .. "force_impact_01")

-- purgatus
for _, name in ipairs({ "psyker_flame_staff_code_control", "psyker_flame_staff_code_control_3p",
                        "psyker_flame_staff_charge", "psyker_flame_staff_impact_delay" }) do
    swap("purgatus", "inferno", FX .. "weapons/flame_staff/" .. name, PSYKER .. name)
end

-- warpfire on enemies
swap("warpfire", "warpfire", FX .. "enemies/buff_warpfire", PSYKER .. "buff_warpfire")

-- brain burst
swap("brain_burst", "smite", FX .. "abilities/psyker_smite_chargeup_hands_01", PSYKER .. "psyker_smite_chargeup_hands_01")

for _, name in ipairs({ "psyker_venting", "psyker_venting_2" }) do
    swap("quell", "quell", FX .. "abilities/" .. name, PSYKER .. name)
end

-- warp siphon
swap("warp_siphon", "siphon", FX .. "abilities/biomancer_soul", PSYKER .. "biomancer_soul")
for _, name in ipairs({ "screen_biomancer_souls", "screen_biomancer_maxsouls" }) do
    swap("warp_siphon", "siphon", FX .. "screenspace/" .. name, PSYKER .. name)
end

-- telekine dome
swap("shield", "dome", FX .. "abilities/psyker_shield_block", PSYKER .. "psyker_shield_block")
for _, name in ipairs({ "protectorate_sphere_shield_init", "protectorate_sphere_shield_fade" }) do
    swap("shield", "dome", FX .. "abilities/" .. name, PSYKER .. name)
end

-- electrokinetic staff (the shared ones are also used by smite)
for _, name in ipairs({ "force_staff_chainlightning_charging_hands", "force_staff_chainlightning_attacking_hands",
                        "force_staff_chainlightning_attacking_link_01", "force_staff_chainlightning_attacking_link_02",
                        "force_staff_chainlightning_attacking_link_03", "force_staff_chainlightning_impact_looping" }) do
    swap("red_lightning", "red_lightning", FX .. "weapons/force_staff/" .. name, RED .. name)
end
for name, folder in pairs({
    buff_chainlightning = "enemies/",
    protectorate_chainlightning_attack_hands_fp = "abilities/chainlightning/",
    protectorate_chainlightning_gib_torso_small_01 = "impacts/flesh/",
    protectorate_chainlightning_gib_torso_small_02 = "impacts/flesh/",
    protectorate_chainlightning_gib_torso_small_03 = "impacts/flesh/",
    gib_splatter_protectorate_chainlightning_01 = "impacts/flesh/",
}) do
    swap("red_lightning", "red_lightning", FX .. folder .. name, RED .. name, "staff")
end

local SKIN_GRADIENT = "effect_gradient"
local SKINS = { staff = { ["content/fx/textures/ramps/thunder_ramp"] = RED .. "red_lightning_skin" } }

-- Game settings

-- game table values replaced while their setting is on
local PATCHES = {}

local function patch(setting, pack, where, value)
    table.insert(PATCHES, { setting = setting, pack = pack, where = where, value = value })
end

local function apply_patches()
    for _, entry in ipairs(PATCHES) do
        local tbl, key = entry.where()

        if tbl then
            if entry.original == nil then
                entry.original = tbl[key]
            end

            tbl[key] = on(entry.setting, entry.pack) and entry.value(entry.original) or entry.original
        end
    end
end

local function restore_patches()
    for _, entry in ipairs(PATCHES) do
        local tbl, key = entry.where()

        if tbl and entry.original ~= nil then
            tbl[key] = entry.original
        end
    end
end

local function replaced(list, from, to)
    local out = table.clone(list)

    for i, value in ipairs(out) do
        if value == from then
            out[i] = to
        end
    end

    return out
end

local GAME_EXPLOSION = FX .. "weapons/force_staff/force_staff_explosion"
local RIFT_EXPLOSION = TRAUMA .. "rift_explosion"

for template_name, entry in pairs({ default_force_staff_demolition = { "trauma_explosion", "trauma" },
                                    force_staff_p4_demolition = { "voidstrike_explosion", "voidstrike" } }) do
    patch(entry[1], entry[2], function()
        return require(EXPLOSION_TEMPLATES)[template_name], "scalable_vfx"
    end, function(original)
        local vfx = table.clone(original)

        for i, vfx_data in ipairs(vfx) do
            vfx[i] = table.clone(vfx_data)
            vfx[i].effects = replaced(vfx_data.effects, GAME_EXPLOSION, RIFT_EXPLOSION)
        end

        return vfx
    end)
end

-- peril explosion (plasma gun overheat uses the same effect)
patch("overload_explosion", "overload", function()
    return require(EXPLOSION_TEMPLATES).warp_charge_overload, "vfx"
end, function(original)
    return replaced(original, FX .. "impacts/weapons/plasma_gun/plasma_gun_impact_large", PSYKER .. "warp_charge_overload")
end)

patch("warpfire", "warpfire", function()
    local AilmentSettings = require("scripts/settings/ailments/ailment_settings")

    for _, data in ipairs(AilmentSettings.effect_templates[AilmentSettings.effects.warpfire].material_textures) do
        if data.slot == SKIN_GRADIENT then
            return data, "resource"
        end
    end
end, function()
    return PSYKER .. "warpfire_skin"
end)

-- brain burst target highlight, other players keep the husk effect
local SMITE_TARGET = PSYKER .. "smite_target"

for _, action in pairs(require(WEAPON_TEMPLATES).psyker_smite.actions) do
    patch("brain_burst", "smite", function()
        return action.targeting_fx and action, "targeting_fx"
    end, function(original)
        local own = table.clone(original)

        own.effect_name = SMITE_TARGET

        return own
    end)
end

-- Loading

local custom_assets
local packs_by_key = {}
local forget_level

local function wanted(pack)
    if not mod:is_enabled() then
        return false
    end

    for _, setting in ipairs(pack.settings) do
        local value = settings[setting]

        if value and value ~= "off" then
            return true
        end
    end

    return false
end

local function game_has_key(pack)
    return pack.key == nil or Managers.package:reference_count(pack.key) > 0
end

local function load_pack(name)
    local pack = PACKS[name]

    if pack.state or not custom_assets or not wanted(pack) then
        return
    end

    pack.state = "loading"

    local ticket, err = custom_assets.acquire(mod, "WarpEffects:" .. name, function(loaded_ticket, asset, load_error)
        if pack.ticket ~= loaded_ticket then
            return
        end

        if load_error or not asset then
            mod:error("%s didnt load (%s), see the CustomAssets log", name, tostring(load_error))
            pack.state, pack.ticket = "failed", nil
            return
        end

        pack.state = "on"
        apply_patches()
    end)

    if not ticket then
        mod:error("%s isnt installed (%s), run the patcher", name, tostring(err))
        pack.state = "failed"
        return
    end

    pack.ticket = ticket
end

local function load_wanted()
    if not custom_assets or not Managers.package then
        return
    end

    for name, pack in pairs(PACKS) do
        if game_has_key(pack) then
            load_pack(name)
        end
    end
end

local function read_settings()
    for _, pack in pairs(PACKS) do
        for _, setting in ipairs(pack.settings) do
            if not DROPDOWNS[setting] then
                settings[setting] = mod:get(setting) ~= false
            end
        end
    end

    for setting, default in pairs(DROPDOWNS) do
        settings[setting] = mod:get(setting) or default
    end

    apply_patches()
    load_wanted()
end

read_settings()

mod:hook_safe("PackageManager", "load", function(_, package_name)
    local name = packs_by_key[package_name]

    if name then
        load_pack(name)
    end
end)

mod.on_game_state_changed = function(status, state_name)
    if not (status == "exit" and state_name == "StateGameplay") then
        return
    end

    forget_level()

    if not custom_assets then
        return
    end

    for _, pack in pairs(PACKS) do
        if pack.state == "on" and not (wanted(pack) and game_has_key(pack)) then
            custom_assets.release(pack.ticket)
            pack.state, pack.ticket = nil, nil
        end
    end

    apply_patches()
end

mod.on_all_mods_loaded = function()
    custom_assets = get_mod("CustomAssets")

    if not custom_assets or not custom_assets.is_api_compatible(2) then
        mod:error("needs CustomAssets")
        custom_assets = nil
        return
    end

    for name, pack in pairs(PACKS) do
        if pack.key then
            packs_by_key[pack.key] = name
        end
    end

    load_wanted()
end

mod.on_setting_changed = read_settings

mod.on_enabled = function()
    apply_patches()
    load_wanted()
end

mod.on_disabled = apply_patches

mod.on_unload = function()
    restore_patches()

    if custom_assets then
        custom_assets.release_owner(mod)
    end
end

-- Swapping

local DISCHARGE = FX .. "impacts/weapons/force_staff/force_staff_channeling_discharge_01"
local SMITE_RIFT = PSYKER .. "smite_rift"

mod:hook(World, "create_particles", function(func, world, name, ...)
    local smite_hit = context.smite_hit

    if smite_hit and name == DISCHARGE then
        smite_hit.effect = func(world, SMITE_RIFT, ...)

        return smite_hit.effect
    end

    return func(world, new_name(name), ...)
end)

mod:hook(World, "find_particles_variable", function(func, world, name, ...)
    return func(world, new_name(name), ...)
end)

-- chain lightning scripts use a local World.create_particles
mod:hook("FxData", "spawn_vfx", function(func, self, world, name, ...)
    return func(self, world, new_name(name), ...)
end)

mod:hook("FxData", "spawn_vfx_world_position", function(func, self, world, source_unit, source_node, target_pos, target_normal, name, ...)
    return func(self, world, source_unit, source_node, target_pos, target_normal, new_name(name), ...)
end)

mod:hook(Unit, "set_texture_for_materials", function(func, unit, slot, resource, ...)
    if slot == SKIN_GRADIENT and context.skin then
        resource = SKINS[context.skin][resource] or resource
    end

    return func(unit, slot, resource, ...)
end)

-- Electrokinetic staff

local STAFF_TEMPLATE = "forcestaff_p3_m1"
local STAFF_SHOCK = "chain_lightning_interval"
local SHOCK = "shock_effect"
local STAFF_DAMAGE = { default_chain_lighting_attack = true, default_chain_lighting_interval = true }

local function staff_on()
    return on("red_lightning", "red_lightning")
end

local function staff_scripts(func, self, ...)
    if staff_on() and self._weapon_actions == require(WEAPON_TEMPLATES)[STAFF_TEMPLATE].actions then
        return within("staff", true, func, self, ...)
    end

    return func(self, ...)
end

mod:hook("ChainLightningTargetEffects", "_create_effect", staff_scripts)
mod:hook("ChainLightningLinkEffects", "update_unit_position", staff_scripts)

-- shock_effect doesn't know its source, so check for the staff buff
mod:hook("MinionBuffExtension", "_start_fx", function(func, self, index, template, ...)
    local name = template and template.name

    if staff_on() and (name == STAFF_SHOCK or name == SHOCK and self:has_buff_using_buff_template(STAFF_SHOCK)) then
        return within("staff", true, within, "skin", "staff", func, self, index, template, ...)
    end

    return func(self, index, template, ...)
end)

local function staff_gibs(func, self, ...)
    return within("staff", true, within, "skin", "staff", func, self, ...)
end

mod:hook("MinionGibbing", "gib", function(func, self, hit_zone, attack_direction, damage_profile, ...)
    if staff_on() and damage_profile and STAFF_DAMAGE[damage_profile.name] then
        return staff_gibs(func, self, hit_zone, attack_direction, damage_profile, ...)
    end

    return func(self, hit_zone, attack_direction, damage_profile, ...)
end)

mod:hook("MinionGibbing", "spawn_gib_from_queue", function(func, self, unit, gib_settings, gib_position, gib_rotation,
                                                           hit_zone_name, attack_direction, damage_profile, ...)
    if staff_on() and damage_profile and STAFF_DAMAGE[damage_profile.name] then
        return staff_gibs(func, self, unit, gib_settings, gib_position, gib_rotation, hit_zone_name, attack_direction,
            damage_profile, ...)
    end

    return func(self, unit, gib_settings, gib_position, gib_rotation, hit_zone_name, attack_direction, damage_profile, ...)
end)

-- Trauma staff marker, assail shards

local GAME_MARKERS = {
    ["content/fx/units/weapons/decal_force_staff_explosion_marker"] = true,
    ["content/fx/units/weapons/decal_force_staff_explosion_marker_3p"] = true,
}

local SHARD_UNIT = "content/weapons/player/ranged/throwing_shard/wpn_throwing_shard_01"
local SHARD_COLOURS = {
    tint_color = { 0.4, 0.04, 0.68 },
    depth_color = { 0.05, 0, 0.08 },
    spot_color = { 0.95, 0.3, 1 },
    edge_color = { 0.12, 0.06, 0.16 },
}

mod:hook(World, "spawn_unit_ex", function(func, world, unit_name, ...)
    local unit = func(world, unit_name, ...)

    if not unit then
        return unit
    end

    if GAME_MARKERS[unit_name] and on("trauma_marker", "trauma") then
        Unit.set_unit_visibility(unit, false, true)
    elseif unit_name == SHARD_UNIT and on("assail", "assail") then
        for variable, colour in pairs(SHARD_COLOURS) do
            Unit.set_vector3_for_materials(unit, variable, Vector3(colour[1], colour[2], colour[3]), true)
        end
    end

    return unit
end)

-- Telekine dome

-- the game's dome stays for physics, only its mesh is hidden
local HEX_DOME = PSYKER .. "shield_hex"
local BRIGHTNESS_VARIABLE = "particle_color"
local PLATES = 162
local LIFT = 0.3
local FACE, FACE_LIT = 0.12, 1.8
local RIM, RIM_LIT = 0.45, 2.5
local CLEAR = 0.4

local domes = {}

local function remove_dome(extension)
    local entry = domes[extension]

    domes[extension] = nil

    if entry and Unit.alive(entry.unit) then
        local world = Unit.world(entry.unit)

        World.unlink_unit(world, entry.unit)
        World.destroy_unit(world, entry.unit)
    end
end

local function update_dome(entry)
    local dome = entry.unit
    local brightness = settings.shield_style == "clear" and CLEAR or 1

    for i = 1, PLATES do
        local lift = math.min(Vector3.length(Unit.local_position(dome, entry.nodes[i])) / LIFT, 1)
        local face = (FACE * entry.shades[i] + FACE_LIT * lift) * brightness
        local level = entry.levels[i]

        if not level or math.abs(level - face) > 0.01 then
            local rim = (RIM + RIM_LIT * lift) * brightness

            entry.levels[i] = face
            Material.set_vector4(entry.faces[i], BRIGHTNESS_VARIABLE, Color(face, face, face, face))
            Material.set_vector4(entry.rims[i], BRIGHTNESS_VARIABLE, Color(rim, rim, rim, rim))
        end
    end
end

mod:hook_safe("PsykerForceFieldUnitExtension", "init", function(self, extension_init_context, unit)
    if not (self._sphere_shield and on("shield", "dome")) then
        return
    end

    local world = extension_init_context.world
    local dome = World.spawn_unit_ex(world, HEX_DOME, nil, Unit.world_pose(unit, 1))

    World.link_unit(world, dome, 1, unit, 1)

    for i = 1, Unit.num_meshes(unit) do
        Unit.set_mesh_visibility(unit, i, false)
    end

    local entry = { unit = dome, faces = {}, rims = {}, nodes = {}, shades = {}, levels = {} }

    for i = 1, PLATES do
        entry.faces[i] = Mesh.material(Unit.mesh(dome, "hex_" .. i .. "_p0"), 1)
        entry.rims[i] = Mesh.material(Unit.mesh(dome, "hex_" .. i .. "_rim_p0"), 1)
        entry.nodes[i] = Unit.node(dome, "plate_" .. i)
        entry.shades[i] = 0.8 + math.random() * 0.4
    end

    Unit.enable_animation_state_machine(dome)

    domes[self] = entry
end)

mod:hook_safe("PsykerForceFieldUnitExtension", "_update_effects", function(self)
    local entry = domes[self]

    if entry and not self.is_expired and Unit.alive(entry.unit) then
        update_dome(entry)
    end
end)

mod:hook_safe("PsykerForceFieldUnitExtension", "on_death", function(self)
    local entry = domes[self]

    if entry and Unit.alive(entry.unit) then
        Unit.set_unit_visibility(entry.unit, false, true)
    end
end)

mod:hook("PsykerForceFieldUnitExtension", "destroy", function(func, self, ...)
    remove_dome(self)

    return func(self, ...)
end)

-- Brain Burst

local SMITE_FLARE = PSYKER .. "smite_flare"
local SMITE_GHOST = PSYKER .. "smite_ghost"
local SMITE_WARP = PSYKER .. "smite_warp"
local SMITE_BURST = PSYKER .. "smite_burst"
local RIFT_HOLD = 0.15
local SOUNDS = "wwise/events/warp_fx/"
local RIFT_SOUNDS = {}
for i = 1, 5 do
    RIFT_SOUNDS[i] = SOUNDS .. "play_warp_fx_rift_explosion_0" .. i
end
local CHARGE_LOOP = SOUNDS .. "play_warp_fx_smite_charge_loop"
local HEARTBEAT = "wwise/events/weapon/play_psyker_headpop_hands"
local HEARTBEAT_STOP = "wwise/events/weapon/stop_psyker_headpop_hands"

local GHOST_DARK = { "ghost_body_p0", "ghost_eyeball_p0", "ghost_lid_p0", "ghost_lens_p0" }
local GHOST_LENS = "ghost_lens_glow_p0"
local GHOST_RISE, GHOST_BACK = 1.21, 0.6
local GHOST_SCALE_FROM, GHOST_SCALE_TO = 0.63, 0.9
local GHOST_EYE_FROM, GHOST_EYE_TO = 0.5, 4
local GHOST_FADE = 4
local GHOST_SEEN = 0.15
local BURST_FLASH, BURST_TIME = 3, 0.3

local DAMAGE_SMITE = require("scripts/settings/damage/damage_settings").damage_types.smite

local clock = 0
local ghost
local rifts = {}
local RIFT_KEPT = 1   -- keeps a late duplicate from opening a second rift
local charge_loop
local sting = {}

forget_level = function()
    ghost, rifts, charge_loop, sting = nil, {}, nil, {}
end

local function smite_style()
    return on("brain_burst", "smite") and settings.brain_burst
end

local function local_player_unit()
    local player = Managers.player:local_player(1)

    return player and player.player_unit
end

local function head_position(unit)
    local node = Unit.has_node(unit, "j_head") and Unit.node(unit, "j_head") or 1

    return Unit.world_position(unit, node)
end

local function mesh_material(unit, mesh)
    return Unit.has_mesh(unit, mesh) and Mesh.material(Unit.mesh(unit, mesh), 1) or nil
end

local function remove_ghost()
    if ghost and ghost.unit and Unit.alive(ghost.unit) then
        World.destroy_unit(ghost.world, ghost.unit)
    end

    if ghost and ghost.warp then
        World.stop_spawning_particles(ghost.world, ghost.warp)
    end

    ghost = nil
end

local function spawn_ghost(world, position, rotation)
    local unit = World.spawn_unit_ex(world, SMITE_GHOST, nil, Matrix4x4.from_quaternion_position(rotation, position))
    local dark = {}

    for _, mesh in ipairs(GHOST_DARK) do
        dark[#dark + 1] = mesh_material(unit, mesh)
    end

    Unit.set_scalar_for_materials(unit, "psyker_sphere_shield_life", 1, true)
    Unit.enable_animation_state_machine(unit)

    return unit, dark, mesh_material(unit, GHOST_LENS), World.create_particles(world, SMITE_WARP, position)
end

local function update_ghost(dt)
    local target = ghost.target

    if not Unit.alive(target) then
        ghost.target, target = nil, nil
    end

    local showing = target and not ghost.burst and clock - ghost.seen < GHOST_SEEN
    local charge = ghost.charge
    local alpha = math.clamp(ghost.alpha + (showing and dt or -dt) * GHOST_FADE, 0, 1)
    local flash = 1

    if ghost.burst then
        ghost.burst = ghost.burst + dt
        flash = 1 + BURST_FLASH * math.max(1 - ghost.burst / BURST_TIME, 0)
        alpha = math.max(1 - ghost.burst / BURST_TIME, 0)
    end

    ghost.alpha = alpha

    if alpha <= 0 and not showing then
        remove_ghost()

        return
    end

    local player_unit = local_player_unit()

    if target and player_unit then
        local eye = Unit.world_position(player_unit, 1) + Vector3(0, 0, 1.6)
        local head = head_position(target)
        local away = Vector3.flat(head - eye)

        away = Vector3.length(away) > 0.01 and Vector3.normalize(away) or Vector3(0, 1, 0)

        local position = head + Vector3(0, 0, GHOST_RISE) + away * GHOST_BACK

        ghost.position = Vector3Box(position)
        ghost.rotation = QuaternionBox(Quaternion.look(eye - position, Vector3.up()))
    end

    if not ghost.position then
        return
    end

    if not ghost.unit then
        if not showing then
            remove_ghost()

            return
        end

        ghost.unit, ghost.dark, ghost.lens, ghost.warp = spawn_ghost(ghost.world, ghost.position:unbox(),
            ghost.rotation:unbox())
    end

    local unit = ghost.unit
    local scale = GHOST_SCALE_FROM + (GHOST_SCALE_TO - GHOST_SCALE_FROM) * charge

    Unit.set_local_position(unit, 1, ghost.position:unbox())
    Unit.set_local_rotation(unit, 1, ghost.rotation:unbox())
    Unit.set_local_scale(unit, 1, Vector3(scale, scale, scale))

    if ghost.warp then
        World.move_particles(ghost.world, ghost.warp, ghost.position:unbox())
    end

    for _, material in ipairs(ghost.dark) do
        Material.set_scalar(material, "opacity_amount", alpha)
    end

    if ghost.lens then
        local eye = (GHOST_EYE_FROM + (GHOST_EYE_TO - GHOST_EYE_FROM) * charge * charge) * alpha * flash

        Material.set_vector4(ghost.lens, "particle_color", Color(eye, eye, eye, eye))
    end
end

local function update_rifts()
    for i = #rifts, 1, -1 do
        local rift = rifts[i]

        if rift.exploded then
            if clock >= rift.explode_t + RIFT_KEPT then
                table.remove(rifts, i)
            end
        elseif clock >= rift.explode_t then
            rift.exploded = true

            local position = rift.position:unbox()

            if rift.effect and World.are_particles_playing(rift.world, rift.effect) then
                World.destroy_particles(rift.world, rift.effect)
            end

            World.create_particles(rift.world, SMITE_BURST, position)
            WwiseWorld.trigger_resource_event(Wwise.wwise_world(rift.world), RIFT_SOUNDS[math.random(#RIFT_SOUNDS)],
                position)
        end
    end
end

mod.update = function(dt)
    clock = clock + dt

    if #rifts > 0 then
        update_rifts()
    end

    if ghost then
        if ghost.unit and not Unit.alive(ghost.unit) then
            ghost = nil
        else
            update_ghost(dt)
        end
    end
end

-- the game only starts the sting when targeting starts, so restart it on each new target
local function restart_sting(self, target)
    local wwise_world, source_id = self._wwise_world, self._targeting_source_id
    local action_settings = require("scripts/utilities/action/action").current_action_settings_from_component(
        self._weapon_action_component, self._weapon_actions)
    local targeting_fx = action_settings and action_settings.targeting_fx
    local start_event = targeting_fx and targeting_fx.wwise_event_start

    if not (start_event and source_id) then
        return
    end

    WwiseWorld.stop_event(wwise_world, self._targeting_playing_id)
    WwiseWorld.set_source_position(wwise_world, source_id, head_position(target))

    if targeting_fx.wwise_parameter_name then
        WwiseWorld.set_source_parameter(wwise_world, source_id, targeting_fx.wwise_parameter_name, self:_charge_level())
    end

    self._targeting_playing_id = WwiseWorld.trigger_resource_event(wwise_world, start_event, source_id)
end

mod:hook_safe("PsykerSingleTargetEffects", "_update_targeting_effects", function(self)
    if not self._is_local_unit or self._is_husk or self._weapon_actions ~= require(WEAPON_TEMPLATES).psyker_smite.actions then
        return
    end

    local style = smite_style()
    local target = style and self._targeting_effect_id and self._action_module_target_finder_component.target_unit_1

    if not target then
        sting = {}

        return
    end

    if self._targeting_playing_id and (target ~= sting.target or self._targeting_playing_id ~= sting.id) then
        restart_sting(self, target)
        sting = { target = target, id = self._targeting_playing_id }
    end

    if style ~= "ghost" then
        return
    end

    if ghost and (ghost.burst or ghost.target ~= target) then
        remove_ghost()
    end

    ghost = ghost or { world = self._world, alpha = 0 }
    ghost.target, ghost.charge, ghost.seen = target, self:_charge_level(), clock
end)

mod:hook(WwiseWorld, "trigger_resource_event", function(func, wwise_world, name, ...)
    if name == HEARTBEAT and smite_style() then
        if charge_loop then
            WwiseWorld.stop_event(charge_loop.wwise_world, charge_loop.id)
        end

        local id, source = func(wwise_world, CHARGE_LOOP, ...)

        charge_loop = { wwise_world = wwise_world, id = id }

        return id, source
    elseif name == HEARTBEAT_STOP and charge_loop then
        WwiseWorld.stop_event(charge_loop.wwise_world, charge_loop.id)
        charge_loop = nil

        return
    end

    return func(wwise_world, name, ...)
end)

local brain_burst_hit

local RIFT_SAME = 1

local function open_rift(world, position, effect)
    for _, rift in ipairs(rifts) do
        if rift.world == world and Vector3.distance(rift.position:unbox(), position) < RIFT_SAME then
            if effect and World.are_particles_playing(world, effect) then
                World.destroy_particles(world, effect)
            end

            return
        end
    end

    rifts[#rifts + 1] = { world = world, effect = effect, position = Vector3Box(position), explode_t = clock + RIFT_HOLD }

    if brain_burst_hit then
        brain_burst_hit.opened = true

        if brain_burst_hit.style == "ghost" then
            World.create_particles(world, SMITE_FLARE, position)

            if ghost then
                ghost.burst = 0
            end
        end
    end
end

mod:hook("FxSystem", "play_impact_fx", function(func, self, impact_fx, hit_position, attack_direction, source_parameters,
                                                attacking_unit, ...)
    if not (attacking_unit and attacking_unit == local_player_unit() and
        (brain_burst_hit or on("kinetic_flayer", "smite"))) then
        return func(self, impact_fx, hit_position, attack_direction, source_parameters, attacking_unit, ...)
    end

    local hit = {}
    local result = within("smite_hit", hit, func, self, impact_fx, hit_position, attack_direction, source_parameters,
        attacking_unit, ...)

    if hit.effect then
        open_rift(self._world, hit_position, hit.effect)
    end

    return result
end)

mod:hook("ActionDamageTarget", "_deal_damage", function(func, self, charge_level)
    local style = smite_style()

    if not style or self._action_settings.damage_type ~= DAMAGE_SMITE or self._player ~= Managers.player:local_player(1) then
        return func(self, charge_level)
    end

    local world = self._world
    local target = self._action_module_target_finder_component.target_unit_1
    local head = target and Unit.alive(target) and head_position(target)

    brain_burst_hit = { style = style }

    local ok, dealt = pcall(func, self, charge_level)
    local hit = brain_burst_hit

    brain_burst_hit = nil

    if not ok then
        error(dealt, 0)
    end

    if dealt and head and not hit.opened then
        -- blocked hits play no discharge
        brain_burst_hit = hit
        open_rift(world, head, World.create_particles(world, SMITE_RIFT, head))
        brain_burst_hit = nil
    end

    return dealt
end)
