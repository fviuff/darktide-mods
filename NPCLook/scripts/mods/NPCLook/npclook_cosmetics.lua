local mod = get_mod("NPCLook")
local PACKAGES = mod.npclook_module("npclook_packages")
-- local FOOTSTEPS = mod.npclook_module("npclook_footsteps")
local VISUALS = mod.npclook_module("npclook_visuals")
local EXTRAS = mod.npclook_module("npclook_extras")
local POSE = mod.npclook_module("npclook_pose")
local EquipmentComponent = require("scripts/extension_systems/visual_loadout/equipment_component")
local PlayerCharacterBody = require("scripts/utilities/player_character_body")
local PlayerCharacterConstants = require("scripts/settings/player_character/player_character_constants")
local Breeds = require("scripts/settings/breed/breeds")

-- The slots of the character are never written, look pieces live in a private equipment and replaced profile pieces stay spawned but hidden

local Cosmetics = {}
Cosmetics.__index = Cosmetics

local CONTROL_KEY = "npclook_control"
local SLOT_CONFIGURATION = PlayerCharacterConstants.slot_configuration
local SLOT_ORDER = PlayerCharacterConstants.slot_equip_order
local NO_TABLE = {}
local unit_alive = Unit.alive
local unit_set_unit_visibility = Unit.set_unit_visibility

-- Keyed on the owner (visual loadout extension or UI profile spawner) and on the host equipment
local by_owner = rawget(mod, "npclook_cosmetics")

if type(by_owner) ~= "table" then
    by_owner = {}
    rawset(mod, "npclook_cosmetics", by_owner)
end

local by_equipment = setmetatable({}, { __mode = "k" })
-- Cosmetics with pieces on a deform driver, updated before their world renders
local driven = {}

-- Hosts

function Cosmetics.extension_host(ext)
    return {
        unit_3p = ext._unit,
        unit_1p = ext._first_person_unit,
        equipment = ext._equipment,
        component = ext._equipment_component,
        item_definitions = ext._item_definitions,
        mission = ext._mission,
        breed_name = ext._unit_data_extension:breed().name,
        profile = ext._player:profile(),
        ext = ext,
        refresh = function()
            ext:force_update_item_visibility()
        end,
    }
end

function Cosmetics.ui_host(profile_spawner)
    local spawn_data = profile_spawner._character_spawn_data

    return {
        unit_3p = spawn_data.unit_3p,
        unit_1p = spawn_data.unit_1p,
        equipment = spawn_data.slots,
        component = spawn_data.equipment_component,
        item_definitions = profile_spawner._item_definitions,
        mission = profile_spawner._mission_template,
        breed_name = spawn_data.breed_name,
        profile = spawn_data.profile,
        refresh = function()
            profile_spawner:_update_items_visibility()
        end,
    }
end

-- Raw units keep a LOD of their own: their LOD objects need not fit the character's groups, and the engine throws on one that does not cast shadows like its group
local function fill_attach_settings_3p(component, owner_unit, attach_settings, slot)
    EquipmentComponent._fill_attach_settings_3p(component, owner_unit, attach_settings, slot)

    if slot.item.npclook_raw_unit == true then
        attach_settings.lod_group = nil
        attach_settings.lod_shadow_group = nil
    end
end

local function new(owner, host)
    local real_component = host.component
    local control_item = { hide_slots = NO_TABLE }
    local self = setmetatable({
        owner = owner,
        host = host,
        world = real_component._world,
        -- Same world and spawner as the character's own component, no extension manager like UI pieces
        component = EquipmentComponent:new(real_component._world, host.item_definitions, real_component._unit_spawner, host.unit_3p, nil, nil, nil, true),
        equipment = EquipmentComponent.initialize_equipment(SLOT_CONFIGURATION, { name = host.breed_name }),
        pieces = {},
        pending = {},
        hidden = {},
        drivers = {},
        effective = {},
        neck_locked = false,
        -- footstep = nil,
        -- footstep_husk = false,
        -- footstep_lease = nil,
        head_mesh_source = nil,
        control_item = control_item,
        control = { name = CONTROL_KEY, equipped = true, item = control_item },
    }, Cosmetics)

    self.component._fill_attach_settings_3p = fill_attach_settings_3p
    by_owner[owner] = self
    by_equipment[host.equipment] = self

    return self
end

function Cosmetics.for_owner(owner)
    return by_owner[owner]
end

-- Pieces

local function piece_units(slot, side, units)
    local root = slot["unit_" .. side]

    if root then
        units[#units + 1] = root

        local attachments = slot["attachments_by_unit_" .. side]

        for _, unit in ipairs(attachments and attachments[root] or NO_TABLE) do
            units[#units + 1] = unit
        end
    end

    return units
end

local function all_units(slot)
    return piece_units(slot, "1p", piece_units(slot, "3p", {}))
end

local function profile_slot(self, slot_name)
    local slot = self.host.equipment[slot_name]

    return slot and slot.equipped and slot.unit_3p and slot or nil
end

-- The deform list of PlayerUnitVisualLoadoutExtension._equip_item_to_slot, with the look's body and shown hat
local function deform_list(self, item)
    local deforms = { PlayerCharacterBody.body_wrap_deform_item_name(item.npclook_body_profile or self.host.profile) }
    local face_deform_items = PlayerCharacterBody.face_wrap_deform_item_names(item, {
        loadout = { slot_gear_head = { deform_mesh_source = self.head_mesh_source } },
    })

    for i = 1, #(face_deform_items or NO_TABLE) do
        deforms[#deforms + 1] = face_deform_items[i]
    end

    return deforms
end

-- Extras spawn under the configuration of their anchor slot, named after themselves
local function piece_slot(self, key, anchor)
    local slot = self.equipment[key]

    if not slot then
        slot = EquipmentComponent.initialize_equipment({ [key] = SLOT_CONFIGURATION[anchor] or { name = key } }, { name = self.host.breed_name })[key]
        slot.name = key
        self.equipment[key] = slot
    end

    -- Opacity and fade belong to the character even when the piece hangs from something else
    slot.npclook_character = self.host.unit_3p

    return slot
end

local function release_piece(self, key)
    local piece = self.pieces[key]

    if not piece then
        return
    end

    self.pieces[key] = nil

    VISUALS.remove(self.host.unit_3p, piece.slot)

    if piece.slot.equipped then
        PACKAGES.bind(piece.lease, all_units(piece.slot))
        self.component:unequip_item(piece.slot)
    end

    if piece.drivers then
        self.drivers[key] = nil

        for _, driver in pairs(piece.drivers) do
            POSE.destroy_driver(driver)
        end

        if next(self.drivers) == nil then
            driven[self] = nil
        end
    end

    if piece.extra then
        self.equipment[key] = nil
    end

    PACKAGES.retire(piece.lease)
end

-- Raw units bring actors and physics of their own; a cosmetic never collides or simulates
local function neutralize_physics(units)
    for i = 1, #units do
        local unit = units[i]

        Unit.disable_physics(unit)

        for actor_index = Unit.num_actors(unit), 1, -1 do
            Unit.destroy_actor(unit, actor_index)
        end
    end
end

-- Rigid extras hang from their node with their own offset, on both perspectives
local function place_rigid(self, piece)
    local slot = piece.slot

    for _, side in ipairs({ "3p", "1p" }) do
        local units = piece_units(slot, side, {})

        if units[1] then
            local baseline = piece.baselines[side]

            if not baseline then
                World.update_unit(self.world, units[1])
                baseline = POSE.baseline(units[1])
                piece.baselines[side] = baseline
            end

            POSE.apply_rigid(units, piece.transform, baseline)
        end
    end
end

-- A hidden copy of the rig, or the rig itself when the breed has no copy that matches it
local function driver_parent(self, piece, side, rig, skeleton)
    local driver = rig and skeleton and POSE.spawn_driver(self.world, self.component._unit_spawner, rig, skeleton)

    if not driver then
        return rig
    end

    POSE.set_driver_transform(driver, piece.transform)
    POSE.update_driver(driver)
    piece.drivers[side] = driver

    return driver.unit
end

local function spawn_extra(self, key, piece)
    local host = self.host
    local transform = piece.transform
    local parent_3p, parent_1p = host.unit_3p, host.unit_1p

    if transform.enabled and transform.deform then
        local breed = Breeds[host.breed_name]

        piece.drivers = {}
        parent_3p = driver_parent(self, piece, "3p", host.unit_3p, breed and breed.base_unit)

        if piece.item.show_in_1p then
            parent_1p = driver_parent(self, piece, "1p", host.unit_1p, breed and breed.first_person_unit)
        end
    elseif transform.enabled then
        piece.item.attach_node = EXTRAS.anchor_node(host.unit_3p, piece.anchor, piece.attach_node)
    end

    self.component:equip_item(parent_3p, parent_1p, piece.slot, piece.item, nil, piece.deforms, host.breed_name, host.mission, self.equipment)

    if piece.drivers and next(piece.drivers) then
        self.drivers[key] = piece.drivers
        driven[self] = true
    elseif transform.enabled and not transform.deform then
        place_rigid(self, piece)
    end
end

local function spawn_slot_piece(self, key, piece)
    local host = self.host

    self.component:equip_item(host.unit_3p, host.unit_1p, piece.slot, piece.item, nil, piece.deforms, host.breed_name, host.mission, self.equipment)
end

-- Everything linked below a unit, children before their parent
local function linked_units(parent, units)
    for _, child in pairs(Unit.get_child_units(parent) or NO_TABLE) do
        linked_units(child, units)
        units[#units + 1] = child
    end

    return units
end

local function character_linked_units(self)
    local units = linked_units(self.host.unit_3p, {})

    return self.host.unit_1p and linked_units(self.host.unit_1p, units) or units
end

-- A throw leaves the units spawned so far linked in the world without a slot that knows them
local function delete_stray_units(self, piece, linked_before)
    local known = {}

    for _, unit in ipairs(all_units(piece.slot)) do
        known[unit] = true
    end

    for _, driver in pairs(piece.drivers or NO_TABLE) do
        known[driver.unit] = true
    end

    for _, unit in ipairs(character_linked_units(self)) do
        if not linked_before[unit] and not known[unit] then
            self.component._unit_spawner:mark_for_deletion(unit)
        end
    end
end

-- Item data comes from anywhere; a piece that throws while spawning leaves nothing behind
local function spawn_piece(self, key, piece)
    self.pieces[key] = piece

    local linked_before = {}

    for _, unit in ipairs(character_linked_units(self)) do
        linked_before[unit] = true
    end

    local ok, err = pcall(piece.extra and spawn_extra or spawn_slot_piece, self, key, piece)

    if ok and unit_alive(piece.slot.unit_3p) then
        local units = all_units(piece.slot)

        if piece.item.npclook_raw_unit == true then
            neutralize_physics(units)
        end

        PACKAGES.bind(piece.lease, units)

        return true
    end

    -- Deletion is queued, the packages stay until the character is gone
    delete_stray_units(self, piece, linked_before)
    PACKAGES.bind(piece.lease, { self.host.unit_3p })
    release_piece(self, key)

    return false, ok and "no unit was spawned" or tostring(err)
end

local function retire_pending(self, key)
    local pending = self.pending[key]

    if pending then
        self.pending[key] = nil
        PACKAGES.retire(pending)
    end
end

-- The lease once every package of the item is in; nil, still loading and an error otherwise
local function ready_lease(self, key, item, signature)
    local pending = self.pending[key]

    if pending and (pending.package_manager ~= Managers.package or pending.signature ~= signature) then
        retire_pending(self, key)
        pending = nil
    end

    if not pending then
        local package_names, dependency_error = PACKAGES.item_dependencies(item, self.host.item_definitions, self.host.mission)

        if not package_names then
            return nil, false, tostring(dependency_error)
        end

        local lease, lease_error = PACKAGES.acquire(package_names, "Look")

        if not lease then
            return nil, false, tostring(lease_error)
        end

        lease.signature = signature

        if item.npclook_raw_unit == true or item.material_override_apply_to_parent == true then
            PACKAGES.use_world_rule(lease)
        end

        self.pending[key] = lease
        pending = lease
    end

    local ready, waiting_package = PACKAGES.ready(pending)

    if not ready then
        return nil, true, string.format("%s is still loading", tostring(waiting_package))
    end

    self.pending[key] = nil

    return pending
end

-- -- Look-wide settings
--
-- -- Footsteps switch once their sound is loaded; returns still loading and an error. Only gameplay characters have sounds
-- local function sync_footstep(self, footstep)
--     if not self.host.ext then
--         return false
--     end
--
--     local lease = self.footstep_lease
--
--     if lease and lease.footstep ~= footstep then
--         PACKAGES.retire(lease)
--         lease = nil
--         self.footstep_lease = nil
--     end
--
--     if footstep and not lease then
--         local lease_error
--
--         lease, lease_error = PACKAGES.acquire(FOOTSTEPS.packages(footstep), "Footsteps")
--
--         if not lease then
--             return false, lease_error
--         end
--
--         lease.footstep = footstep
--         self.footstep_lease = lease
--     end
--
--     if footstep and not PACKAGES.ready(lease) then
--         return true
--     end
--
--     if self.footstep ~= footstep then
--         self.footstep = footstep
--         self.footstep_husk = footstep ~= nil and FOOTSTEPS.has_husk_event(footstep)
--     end
--
--     return false
-- end

local function shown_head_mesh_source(self, desired, hidden)
    local head = desired.slot_gear_head

    if not head and not hidden.slot_gear_head then
        local slot = self.host.equipment.slot_gear_head

        head = slot and slot.equipped and slot.item
    end

    return head and head.deform_mesh_source
end

local function destroy(self)
    for key in pairs(self.pieces) do
        release_piece(self, key)
    end

    for key in pairs(self.pending) do
        retire_pending(self, key)
    end

    -- if self.footstep_lease then
    --     PACKAGES.retire(self.footstep_lease)
    --     self.footstep_lease = nil
    -- end
    --
    -- self.footstep = nil

    driven[self] = nil
    by_owner[self.owner] = nil
    by_equipment[self.host.equipment] = nil
end

-- Sync

local function new_piece(self, key, wanted, lease)
    return {
        wanted = wanted,
        slot = piece_slot(self, key, wanted.anchor or key),
        item = wanted.item,
        deforms = deform_list(self, wanted.item),
        signature = wanted.signature,
        pose_signature = wanted.pose_signature,
        lease = lease,
        extra = wanted.extra,
        auto = wanted.auto,
        anchor = wanted.anchor,
        attach_node = wanted.attach_node,
        transform = wanted.transform,
        baselines = {},
    }
end

-- One wanted piece: item, signature (respawn), pose_signature and placement for extras
local function sync_piece(self, key, wanted, result)
    local piece = self.pieces[key]

    if piece and piece.signature == wanted.signature then
        retire_pending(self, key)

        -- A moved extra only takes its new place
        if piece.extra and piece.pose_signature ~= wanted.pose_signature then
            piece.wanted = wanted
            piece.transform = wanted.transform
            piece.pose_signature = wanted.pose_signature

            if piece.drivers then
                for _, driver in pairs(piece.drivers) do
                    POSE.set_driver_transform(driver, wanted.transform)
                end
            else
                place_rigid(self, piece)
            end
        end

        return
    end

    local lease, loading, lease_error = ready_lease(self, key, wanted.item, wanted.signature)

    if not lease then
        if loading then
            result.loading = true
        else
            result.failed = result.failed + 1
            result.error = result.error or string.format("%s: %s", key, lease_error)
        end

        return
    end

    release_piece(self, key)

    local spawned, spawn_error = spawn_piece(self, key, new_piece(self, key, wanted, lease))

    if spawned then
        result.changed = result.changed + 1
    else
        result.failed = result.failed + 1
        result.error = result.error or string.format("%s: %s", key, spawn_error)
    end
end

local function head_signature(item, head_mesh_source)
    return item.headgear_deform_items and head_mesh_source and ("|head:" .. tostring(head_mesh_source)) or ""
end

-- The face takes its hat deform when it spawns; under another hat than the profile's the profile face comes back as a look piece shaped for the shown hat
local function reshaped_face(self, desired, hidden)
    if desired.slot_body_face or hidden.slot_body_face then
        return nil
    end

    local face = profile_slot(self, "slot_body_face")
    local item = face and face.item
    local head = self.host.equipment.slot_gear_head
    local profile_source = head and head.equipped and head.item and head.item.deform_mesh_source

    if not item or not item.headgear_deform_items or profile_source == self.head_mesh_source then
        return nil
    end

    return {
        item = item,
        auto = true,
        signature = "profile:" .. tostring(item.name) .. head_signature(item, self.head_mesh_source),
    }
end

function Cosmetics.sync(owner, host, plan)
    local self = by_owner[owner]
    local desired, hidden, extras = plan.desired, plan.hidden, plan.extras
    -- local footstep = plan.character and plan.character.footstep

    if not self and next(desired) == nil and next(hidden) == nil and #extras == 0 then
        return true, 0, 0, nil, false
    end

    self = self or new(owner, host)

    -- local footstep_loading, footstep_error = sync_footstep(self, footstep)
    local result = { changed = 0, failed = 0, error = nil, loading = false }
    local wanted = {}

    self.head_mesh_source = shown_head_mesh_source(self, desired, hidden)

    for slot_name, item in pairs(desired) do
        wanted[slot_name] = {
            item = item,
            signature = item.npclook_visual_signature .. head_signature(item, self.head_mesh_source),
        }
    end

    wanted.slot_body_face = wanted.slot_body_face or reshaped_face(self, desired, hidden)

    for i = 1, #extras do
        wanted[extras[i].id] = extras[i]
    end

    for key in pairs(self.pieces) do
        if not wanted[key] then
            release_piece(self, key)
            result.changed = result.changed + 1
        end
    end

    for key in pairs(self.pending) do
        if not wanted[key] then
            retire_pending(self, key)
        end
    end

    -- Profile order first so the pieces others nest in are there before them
    for i = 1, #SLOT_ORDER do
        local key = SLOT_ORDER[i]

        if wanted[key] then
            sync_piece(self, key, wanted[key], result)
        end
    end

    for i = 1, #extras do
        sync_piece(self, extras[i].id, extras[i], result)
    end

    table.clear(self.hidden)

    -- The profile piece stays until its replacement is in
    for slot_name in pairs(hidden) do
        if not desired[slot_name] or self.pieces[slot_name] then
            self.hidden[slot_name] = true
        end
    end

    local face = self.pieces.slot_body_face

    if face and face.auto then
        self.hidden.slot_body_face = true
    end

    if next(self.pieces) == nil and next(self.hidden) == nil and next(self.pending) == nil then
        destroy(self)
    end

    if unit_alive(host.unit_3p) then
        host.refresh()
    end

    return result.failed == 0 and not result.loading, result.changed, result.failed, result.error, result.loading
end

-- Whether the spawned look is the plan; the key that differs otherwise
function Cosmetics.matches(owner, plan)
    local self = by_owner[owner]
    local pieces = self and self.pieces or NO_TABLE

    -- if (self and self.footstep) ~= (plan.character and plan.character.footstep) then
    --     return false, "footstep"
    -- end

    local count = 0

    for slot_name, item in pairs(plan.desired) do
        local piece = pieces[slot_name]

        if not piece or piece.item.npclook_visual_signature ~= item.npclook_visual_signature then
            return false, slot_name
        end

        count = count + 1
    end

    for i = 1, #plan.extras do
        local entry = plan.extras[i]
        local piece = pieces[entry.id]

        if not piece or piece.signature ~= entry.signature or piece.pose_signature ~= entry.pose_signature then
            return false, entry.id
        end

        count = count + 1
    end

    for _, piece in pairs(pieces) do
        if not piece.auto then
            count = count - 1
        end
    end

    if count ~= 0 then
        return false, "pieces"
    end

    for slot_name in pairs(plan.hidden) do
        if not (self and self.hidden[slot_name]) then
            return false, slot_name
        end
    end

    return true
end

-- restore shows the profile pieces again; off when the character itself is going away
function Cosmetics.clear(owner, restore)
    local self = by_owner[owner]

    if not self then
        return
    end

    destroy(self)

    if restore and unit_alive(self.host.unit_3p) then
        self.host.refresh()
    end
end

function Cosmetics.clear_all(restore)
    for owner in pairs(by_owner) do
        Cosmetics.clear(owner, restore)
    end
end

-- Characters gone without their owner being destroyed (world teardown)
function Cosmetics.prune()
    for _, self in pairs(by_owner) do
        if not unit_alive(self.host.unit_3p) then
            destroy(self)
        end
    end
end

-- Game hooks

-- The unit shown for a slot: the look's piece, else nil for the profile's own
function Cosmetics.shown_unit(owner, slot_name)
    local self = by_owner[owner]
    local piece = self and self.pieces[slot_name]
    local unit = piece and piece.slot.unit_3p

    return unit and unit_alive(unit) and unit or nil
end

-- The control entry releases the neck lock once no shown piece holds it
local function effective_equipment(self, first_person_mode)
    local effective = self.effective

    table.clear(effective)

    for slot_name, slot in pairs(self.host.equipment) do
        if not self.hidden[slot_name] then
            effective[slot_name] = slot
        end
    end

    local neck = false

    for key, piece in pairs(self.pieces) do
        effective[key] = piece.slot
        neck = neck or (tonumber(piece.item.stabilize_neck) or 0) > 0
    end

    self.neck_locked = self.neck_locked or neck
    self.control_item.stabilize_neck = self.neck_locked and 0 or nil

    local control = self.control

    control.unit_3p = self.host.unit_3p
    control.unit_1p = self.host.unit_3p
    control.hidden_3p = first_person_mode == true
    control.hidden_1p = first_person_mode ~= true
    effective[CONTROL_KEY] = control

    return effective
end

-- Profile units the pass showed again with the character
local function hide_profile_units(self)
    for slot_name in pairs(self.hidden) do
        local slot = self.host.equipment[slot_name]

        if slot and slot.equipped then
            for _, side in ipairs({ "3p", "1p" }) do
                local root = slot["unit_" .. side]

                if root and unit_alive(root) then
                    unit_set_unit_visibility(root, false, true)
                end
            end
        end
    end
end

-- Visibility pass hook: the equipment to run the pass on, and the cosmetics to finish it with
function Cosmetics.begin_pass(equipment, first_person_mode)
    local self = by_equipment[equipment]

    if not self then
        return equipment, nil
    end

    return effective_equipment(self, first_person_mode), self
end

function Cosmetics.end_pass(self)
    hide_profile_units(self)
end

-- -- The look's footstep event for a player sound alias and whether it has a husk event; nil for the character's own
-- function Cosmetics.footstep_event(owner, sound_alias)
--     local self = by_owner[owner]
--
--     if self and self.footstep and FOOTSTEPS.is_footstep(sound_alias) then
--         return self.footstep, self.footstep_husk
--     end
-- end

-- Before a world renders: moved pieces that bend with the body take the character's pose
function Cosmetics.update_drivers(world)
    for self in pairs(driven) do
        if self.world == world then
            for _, drivers in pairs(self.drivers) do
                for _, driver in pairs(drivers) do
                    POSE.update_driver(driver)
                end
            end
        end
    end
end

function Cosmetics.has_drivers()
    return next(driven) ~= nil
end

-- Studio queries

function Cosmetics.piece(owner, key)
    local self = by_owner[owner]

    return self and self.pieces[key] or nil
end

-- The private equipment holding the pieces, for lookups by item
function Cosmetics.piece_equipment(owner)
    local self = by_owner[owner]

    return self and self.equipment or nil
end

-- A rigid extra follows a gizmo drag before the session takes the values
function Cosmetics.move(owner, key, transform)
    local self = by_owner[owner]
    local piece = self and self.pieces[key]

    if piece and piece.extra and not piece.drivers and transform.enabled and not transform.deform then
        piece.transform = transform
        piece.pose_signature = nil
        place_rigid(self, piece)
    end
end

-- Where the gizmo of a rigid extra sits and turns
function Cosmetics.gizmo_target(owner, key)
    local piece = Cosmetics.piece(owner, key)
    local transform = piece and piece.extra and piece.transform
    local baseline = transform and transform.enabled and not transform.deform and piece.baselines["3p"]
    local root = baseline and piece.slot.unit_3p

    if not root or not unit_alive(root) then
        return nil
    end

    local local_pose = Unit.local_pose(root, 1)
    local world_rotation = Unit.world_rotation(root, 1)
    local pivot = POSE.pivot(piece_units(piece.slot, "3p", {}), baseline)

    return {
        center = Matrix4x4.transform(Unit.world_pose(root, 1), transform.pivot and pivot or Vector3.zero()),
        parent_rotation = Quaternion.multiply(world_rotation, Quaternion.inverse(Unit.local_rotation(root, 1))),
        item_rotation = world_rotation,
        transform = transform,
        -- Root to pivot in parent space, lets a pivot switch keep the item in place
        pivot_offset = pivot and Matrix4x4.transform(local_pose, pivot) - Matrix4x4.translation(local_pose) or Vector3.zero(),
    }
end

return Cosmetics
