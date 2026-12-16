local mod = get_mod("NPCLook")
local util = mod.npclook_module("npclook_util")
local COSMETICS = mod.npclook_module("npclook_cosmetics")
local BONES = mod.npclook_module("npclook_bones")
local MESHES = mod.npclook_module("npclook_meshes")
local GIZMO = mod.npclook_module("npclook_gizmo")
local UIWorkspaceSettings = require("scripts/settings/ui/ui_workspace_settings")
local UIWorldSpawner = require("scripts/managers/ui/ui_world_spawner")
local UIProfileSpawner = require("scripts/managers/ui/ui_profile_spawner")
local Breeds = require("scripts/settings/breed/breeds")
local ItemSlotSettings = require("scripts/settings/item/item_slot_settings")
local InventoryCosmeticsViewSettings = require("scripts/ui/views/inventory_cosmetics_view/inventory_cosmetics_view_settings")

-- Preview layout and camera tuning

local STUDIO_VIEW_NAME = "npclook_studio_view"
local PREVIEW_VIEW_NAME = "npclook_studio_preview_view"
local PREVIEW_WORLD_NAME = "ui_npclook_studio_preview"
local PREVIEW_VIEWPORT_NAME = "ui_npclook_studio_preview_viewport"
local PREVIEW_WORLD_LAYER = 10

local CAMERA_FOCUS_SLOT = {
    full = false,
    head = "slot_gear_head",
    torso = "slot_gear_upperbody",
    legs = "slot_gear_lowerbody",
}

local NORMAL_VIEWPORT = {
    x = 0.226,
    y = 0,
    width = 0.548,
    height = 1,
}

local INSPECT_VIEWPORT = {
    x = 0.025,
    y = 0,
    width = 0.95,
    height = 1,
}

local REGION_FILL = {
    normal = {
        full = 0.58,
        detail = 0.56,
    },
    inspect = {
        full = 0.76,
        detail = 0.72,
    },
}

local FRAMING = {
    -- Fall back while the skeleton is still streaming.
    fallback_head_height = 1.7,
    minimum_character_height = 1.35,

    head_center_drop = 0.10,
    head_height_ratio = 0.40,
    head_minimum_height = 0.72,

    torso_center_drop = 0.02,
    legs_center_lift = 0.02,
    detail_height_ratio = 0.58,
    detail_minimum_height = 1.0,

    full_center_lift = 0.035,
    full_height_padding = 0.34,

    minimum_fov_degrees = 20,
    -- Keep the distance calculation bounded.
    projection_floor = 0.05,
    zoom_step = 0.88,
    minimum_distance = 1.25,
    maximum_distance = 7.5,

    transition_time = 0.24,
    retry_transition_time = 0.22,
    fallback_transition_time = 0.25,
    fallback_normal_blend = 0.42,
    fallback_inspect_blend = 0.62,

    scroll_deadzone = 0.001,
    scroll_sensitivity = 0.75,
    minimum_zoom_steps = -4,
    maximum_zoom_steps = 5,
}


local function selected_region(slot_name)
    slot_name = tostring(slot_name or "")

    if slot_name == "" then
        return "full"
    end

    if string.find(slot_name, "head", 1, true)
        or string.find(slot_name, "face", 1, true)
        or string.find(slot_name, "hair", 1, true)
        or string.find(slot_name, "eye", 1, true)
        or string.find(slot_name, "makeup", 1, true)
        or string.find(slot_name, "scar", 1, true) then
        return "head"
    end

    if string.find(slot_name, "upperbody", 1, true)
        or string.find(slot_name, "torso", 1, true)
        or string.find(slot_name, "arms", 1, true)
        or string.find(slot_name, "extra", 1, true)
        or string.find(slot_name, "decal", 1, true) then
        return "torso"
    end

    if string.find(slot_name, "lowerbody", 1, true)
        or string.find(slot_name, "legs", 1, true)
        or string.find(slot_name, "boots", 1, true) then
        return "legs"
    end

    return "full"
end

local Definitions = {
    scenegraph_definition = {
        screen = UIWorkspaceSettings.screen,
    },
    widget_definitions = {},
}

local function player_profile(player)
    return player and player:profile()
end

local safe_unit_alive = util.safe_unit_alive

-- Returns has_spawner, loading, spawned (with its streaming done)
local function profile_spawner_state(spawner)
    if not spawner then
        return false, false, false
    end

    return true, spawner:loading(), spawner:spawned() == true
end

local function spawned_character_unit(spawner)
    return spawner and spawner:spawned_character_unit()
end

local function spawner_node_world_position(spawner, node_name)
    return spawner and spawner:spawned_character_unit() and spawner:node_world_position(node_name)
end

local NPCLookStudioPreviewView = class("NPCLookStudioPreviewView", "BaseView")

NPCLookStudioPreviewView.init = function(self, settings, context)
    NPCLookStudioPreviewView.super.init(self, Definitions, settings, context)

    self._pass_draw = true
    self._pass_input = true
    self._context = context or {}
    self._preview_player = self._context.player
    self._item_camera_by_slot_id = {}
    self._preview_revision = -1
    self._preview_item_names = {}
    self._selected_slot = nil
    self._camera_focus = nil
    self._inspect_mode = false
    self._camera_reset_revision = -1
    self._player_spawned = false
    self._frame_pending = true
    self._frame_retry = util.new_retry()
    self._world_setup_pending = false
    self._user_zoom = 0
    self._node_skeleton_visible = false
    self._preview_attach_node = nil
    self._skeleton_line_object = nil
    self._skeleton_nodes_unit = nil
    self._skeleton_nodes = nil
    self._native_preview_hidden = false
    self._session_attached = false
    self._last_preview_snapshot = nil
    self._gizmo_mode = nil
    self._gizmo_line_object = nil
    self._gizmo_hover = nil
    self._gizmo_drag = nil
    self._gizmo_transform = nil
    self._reported_pivot = {}
end

NPCLookStudioPreviewView._api = function(self)
    return mod.npclook_view_api
end

NPCLookStudioPreviewView._attach_session = function(self)
    local api = self:_api()

    if api.closing() then
        return false
    end

    self._session_attached = self._session_attached or api.attach_view(PREVIEW_VIEW_NAME) == true

    return self._session_attached
end

-- A failed snapshot keeps the preview on the last one
NPCLookStudioPreviewView._preview_snapshot = function(self)
    local api = self:_api()

    if not api.available() then
        return self._last_preview_snapshot
    end

    local snapshot, err = api.preview_snapshot()

    util.report_once(self, "_preview_snapshot_error", not snapshot and tostring(err) or nil, function(message)
        mod:error("Studio preview snapshot failed: %s", message)
    end)

    self._last_preview_snapshot = snapshot or self._last_preview_snapshot

    return self._last_preview_snapshot
end

NPCLookStudioPreviewView._set_native_preview_hidden = function(self, hidden)
    local spawner = self._profile_spawner

    if spawner and self._native_preview_hidden ~= hidden then
        spawner:set_visibility(not hidden)
        self._native_preview_hidden = hidden
    end
end

NPCLookStudioPreviewView._clear_skeleton_draw = function(self)
    local line_object = self._skeleton_line_object

    if line_object then
        LineObject.reset(line_object)
        LineObject.dispatch(self._world_spawner:world(), line_object)
    end
end

NPCLookStudioPreviewView._destroy_skeleton_drawer = function(self)
    local line_object = self._skeleton_line_object

    if line_object and self._world_spawner then
        World.destroy_line_object(self._world_spawner:world(), line_object)
    end

    self._skeleton_line_object = nil
    self._skeleton_nodes_unit = nil
    self._skeleton_nodes = nil
end

-- The rig's bones with their parents, read once per character unit
NPCLookStudioPreviewView._skeleton_node_rows = function(self, unit)
    if self._skeleton_nodes_unit ~= unit then
        local rows = BONES.read(unit)

        for _, row in ipairs(rows) do
            row.parent = Unit.scene_graph_parent(unit, row.node)
        end

        self._skeleton_nodes_unit = unit
        self._skeleton_nodes = rows
    end

    return self._skeleton_nodes
end

local SKELETON_COLOR = { 230, 235, 235, 235 }
local SELECTED_COLOR = { 255, 255, 205, 32 }

NPCLookStudioPreviewView._update_node_skeleton = function(self)
    local spawner = self._profile_spawner
    local state_ok, loading, spawned = profile_spawner_state(spawner)
    local unit = self._node_skeleton_visible and state_ok and not loading and spawned and spawned_character_unit(spawner)

    if not unit or not Unit.alive(unit) then
        self:_set_native_preview_hidden(false)
        self:_clear_skeleton_draw()
        return
    end

    local world = self._world_spawner:world()
    local line_object = self._skeleton_line_object or World.create_line_object(world)

    self._skeleton_line_object = line_object
    self:_set_native_preview_hidden(true)
    LineObject.reset(line_object)

    local normal = Color(unpack(SKELETON_COLOR))
    local highlight = Color(unpack(SELECTED_COLOR))
    local selected_name = self._preview_attach_node

    for _, row in ipairs(self:_skeleton_node_rows(unit)) do
        local selected = row.name == selected_name or row.node == selected_name
        local tint = selected and highlight or normal
        local position = Unit.world_position(unit, row.node)

        LineObject.add_sphere(line_object, tint, position, selected and 0.045 or 0.012)

        if row.parent and row.parent >= 1 and row.parent ~= row.node then
            LineObject.add_line(line_object, tint, Unit.world_position(unit, row.parent), position)
        end
    end

    LineObject.dispatch(world, line_object)
end

-- Slots to look a selected piece up in: the look's pieces first, then the character's own slots
local function search_slots(spawner)
    local spawn_data = spawner._character_spawn_data
    local slots = {}

    for key, slot in pairs(COSMETICS.piece_equipment(spawner) or {}) do
        slots["piece:" .. key] = slot
    end

    for key, slot in pairs(spawn_data and spawn_data.slots or {}) do
        slots[key] = slot
    end

    return slots
end

-- The spawned slot holding the selected piece: its own piece, a raw prop piece, else whatever slot spawned its item
local function selected_spawned_slot(spawner, slot_name, item_name)
    local piece = COSMETICS.piece(spawner, slot_name) or COSMETICS.piece(spawner, "raw_slot:" .. tostring(slot_name))

    if piece then
        return piece.slot
    end

    for _, candidate in pairs(search_slots(spawner)) do
        for _, names in pairs({ candidate.item_name_by_unit_3p, candidate.item_name_by_unit_1p }) do
            for unit, mapped_name in pairs(names or {}) do
                if mapped_name == item_name and safe_unit_alive(unit) then
                    return candidate
                end
            end
        end
    end
end

NPCLookStudioPreviewView._report_material_slots = function(self)
    local api = self:_api()
    local slot_name = self._selected_slot
    local item_name = slot_name and self._preview_item_names[slot_name]
    local slot = item_name and selected_spawned_slot(self._profile_spawner, slot_name, item_name)
    local maps, attachment_maps = {}, {}

    if slot then
        maps[#maps + 1] = slot.item_name_by_unit_3p
        maps[#maps + 1] = slot.item_name_by_unit_1p
        attachment_maps[#attachment_maps + 1] = slot.attachments_by_unit_3p
        attachment_maps[#attachment_maps + 1] = slot.attachments_by_unit_1p
    end

    if #maps == 0 then
        api.report_material_slots(slot_name, {}, false)

        return
    end

    api.report_material_slots(slot_name, api.material_targets_from_item_maps(maps, { [item_name] = true }, attachment_maps), true)
end

-- Mesh rows are only scanned while the Meshes tab is open; listed by the item that owns each unit (hair and beard spawn inside the face)
NPCLookStudioPreviewView._report_mesh_inventory = function(self)
    local slot_name = self._selected_slot

    if not self._mesh_tab or not slot_name then
        return true
    end

    local item_name = self._preview_item_names[slot_name]
    local scoped_units = {}

    if item_name then
        local other_names = {}

        for other_slot, other_name in pairs(self._preview_item_names) do
            if other_slot ~= slot_name and other_name ~= item_name then
                other_names[other_name] = true
            end
        end

        scoped_units = MESHES.owned_units(search_slots(self._profile_spawner), item_name, other_names)
    end

    self:_api().report_mesh_inventory(slot_name, MESHES.inventory(scoped_units))

    return not item_name or #scoped_units > 0
end

NPCLookStudioPreviewView._sync_preview = function(self, force)
    local snapshot = self:_preview_snapshot()

    if not snapshot then
        return false
    end

    local player = snapshot.player or self._preview_player
    local profile = player_profile(player)
    local revision = tonumber(snapshot.preview_revision) or 0
    local revision_changed = revision ~= self._preview_revision

    if not profile then
        return false
    end

    self._preview_player = player
    self._node_skeleton_visible = snapshot.node_skeleton_visible == true
    self._gizmo_mode = snapshot.gizmo_mode
    self._preview_attach_node = snapshot.preview_attach_node

    if self._mesh_tab ~= (snapshot.mesh_tab == true) then
        self._mesh_tab = snapshot.mesh_tab == true
        self._scan_key = nil
    end

    -- The character itself is the profile; the look goes on through the cosmetic component like on any UI character
    if not self._presentation_profile then
        local presentation_profile = table.clone_instance(profile)

        presentation_profile.character_id = "npclook_studio_preview"
        self._presentation_profile = presentation_profile
    end

    if force or revision_changed then
        self._preview_revision = revision
        self._preview_item_names = snapshot.preview_item_names
        self._presentation_profile.npclook_plan = snapshot.preview_plan
    end

    local selected_slot = snapshot.selected_slot
    local camera_focus = snapshot.camera_focus
    local inspect_mode = snapshot.inspect_mode == true
    local camera_reset_revision = tonumber(snapshot.camera_reset_revision) or 0
    local framing_changed = selected_slot ~= self._selected_slot
        or camera_focus ~= self._camera_focus
        or inspect_mode ~= self._inspect_mode

    self._selected_slot = selected_slot
    self._camera_focus = camera_focus

    if inspect_mode ~= self._inspect_mode then
        self._inspect_mode = inspect_mode
        self:_apply_viewport_rect()
    end

    if camera_reset_revision ~= self._camera_reset_revision then
        self._camera_reset_revision = camera_reset_revision
        self._user_zoom = 0
        framing_changed = true
    end

    if framing_changed then
        self:_request_frame()
    end

    return true
end

NPCLookStudioPreviewView._apply_viewport_rect = function(self)
    local world_spawner = self._world_spawner

    if not world_spawner or not world_spawner._viewport then
        return false
    end

    local rect = self._inspect_mode and INSPECT_VIEWPORT or NORMAL_VIEWPORT
    world_spawner:set_viewport_position(rect.x, rect.y)
    world_spawner:set_viewport_size(rect.width, rect.height)

    return true
end

NPCLookStudioPreviewView._request_frame = function(self)
    self._frame_pending = true
    util.reset_retry(self._frame_retry)
    util.report_once(self, "_frame_timeout", nil)
end

local function node_position(profile_spawner, node_name)
    return spawner_node_world_position(profile_spawner, node_name)
end

local function average_position(a, b)
    if a and b then
        return (a + b) * 0.5
    end

    return a or b
end

NPCLookStudioPreviewView._framing_target = function(self, region)
    local spawner = self._profile_spawner
    local head = node_position(spawner, "j_head")
    local hips = node_position(spawner, "j_hips")
    local left_foot = node_position(spawner, "j_leftfoot")
    local right_foot = node_position(spawner, "j_rightfoot")
    local feet = average_position(left_foot, right_foot)
    local root = spawned_character_unit(spawner)
    local root_position

    if safe_unit_alive(root) then
        root_position = Unit.world_position(root, 1)
    end

    hips = hips or root_position
    feet = feet or root_position
    head = head or (root_position and root_position + Vector3(0, 0, FRAMING.fallback_head_height))

    if not head or not feet then
        return nil
    end

    local total_height = math.max(math.abs(head.z - feet.z), FRAMING.minimum_character_height)
    local up = Vector3(0, 0, 1)
    local center
    local visible_height

    if region == "head" then
        center = head - up * (total_height * FRAMING.head_center_drop)
        visible_height = math.max(total_height * FRAMING.head_height_ratio, FRAMING.head_minimum_height)
    elseif region == "torso" then
        center = average_position(head, hips or feet) - up * (total_height * FRAMING.torso_center_drop)
        visible_height = math.max(total_height * FRAMING.detail_height_ratio, FRAMING.detail_minimum_height)
    elseif region == "legs" then
        center = average_position(hips or head, feet) + up * (total_height * FRAMING.legs_center_lift)
        visible_height = math.max(total_height * FRAMING.detail_height_ratio, FRAMING.detail_minimum_height)
    else
        center = average_position(head, feet) + up * (total_height * FRAMING.full_center_lift)
        visible_height = total_height + FRAMING.full_height_padding
    end

    return center, visible_height
end

NPCLookStudioPreviewView._frame_region = function(self)
    local explicit = self._camera_focus

    if explicit == "full" or explicit == "head" or explicit == "torso" or explicit == "legs" then
        return explicit
    end

    return selected_region(self._selected_slot)
end

NPCLookStudioPreviewView._frame_character = function(self, animation_time)
    local world_spawner = self._world_spawner
    local profile_spawner = self._profile_spawner

    if not world_spawner or not profile_spawner or not self._default_camera_unit then
        return false
    end

    local state_ok, loading, spawned = profile_spawner_state(profile_spawner)

    if not state_ok or loading or not spawned then
        return false
    end

    local region = self:_frame_region()
    local center, visible_height = self:_framing_target(region)

    if not center or not visible_height then
        return false
    end

    local focus_slot = CAMERA_FOCUS_SLOT[region]
    local reference_camera_unit = focus_slot and self._item_camera_by_slot_id[focus_slot] or self._default_camera_unit
    reference_camera_unit = reference_camera_unit or self._default_camera_unit

    -- The UI world can go before its camera event
    if not reference_camera_unit or not Unit.alive(reference_camera_unit) then
        return false
    end

    local rotation = Unit.world_rotation(reference_camera_unit, 1)

    local camera = world_spawner:camera()

    if not camera then
        return false
    end

    local reference_camera = Unit.camera(reference_camera_unit, "camera")
    local fov_radians = math.max(Camera.vertical_fov(reference_camera or camera), math.rad(FRAMING.minimum_fov_degrees))
    local mode = self._inspect_mode and "inspect" or "normal"
    local fill_key = region == "full" and "full" or "detail"
    local fill = REGION_FILL[mode][fill_key]
    local half_height = visible_height * 0.5
    local projection = math.tan(fov_radians * 0.5) * fill
    local distance = half_height / math.max(projection, FRAMING.projection_floor)
    distance = distance * math.pow(FRAMING.zoom_step, self._user_zoom or 0)
    distance = math.clamp(distance, FRAMING.minimum_distance, FRAMING.maximum_distance)

    local forward = Quaternion.forward(rotation)

    local target_position = center - forward * distance
    local duration = animation_time == nil and FRAMING.transition_time or animation_time
    local easing = math.easeCubic
    world_spawner:set_target_camera_rotation(rotation, duration, easing)
    world_spawner:set_target_camera_position(target_position.x, target_position.y, target_position.z, duration, easing)
    world_spawner:set_target_camera_fov(math.deg(fov_radians), duration, easing)
    self._frame_pending = false
    util.reset_retry(self._frame_retry)

    return true
end

NPCLookStudioPreviewView._fallback_frame = function(self)
    if not self._world_spawner or not self._default_camera_unit then
        return false
    end

    local region = self:_frame_region()
    local focus_slot = CAMERA_FOCUS_SLOT[region]
    local camera_unit = focus_slot and self._item_camera_by_slot_id[focus_slot] or self._default_camera_unit
    local percent = self._inspect_mode and FRAMING.fallback_inspect_blend or FRAMING.fallback_normal_blend
    self._world_spawner:interpolate_to_camera(
        camera_unit or self._default_camera_unit,
        percent,
        FRAMING.fallback_transition_time,
        math.easeCubic
    )
    self._frame_pending = false
    util.reset_retry(self._frame_retry)

    return true
end

NPCLookStudioPreviewView._update_preview_input = function(self)
    local input_service, pointer_blocked = self:_api().preview_input()

    local gizmo_busy = self:_update_gizmo(input_service, pointer_blocked)

    -- Outside inspect mode the mouse only drives the gizmo
    if not input_service or not self._inspect_mode or gizmo_busy then
        return nil
    end

    local scroll_delta = input_service:get("scroll_axis")[2]

    if math.abs(scroll_delta) > FRAMING.scroll_deadzone then
        self._user_zoom = math.clamp(
            self._user_zoom + scroll_delta * FRAMING.scroll_sensitivity,
            FRAMING.minimum_zoom_steps,
            FRAMING.maximum_zoom_steps
        )
        self:_request_frame()
    end

    return input_service
end

-- Gizmo

NPCLookStudioPreviewView._clear_gizmo_draw = function(self)
    local world = self._world_spawner and self._world_spawner:world()
    local line_object = self._gizmo_line_object

    if world and line_object then
        LineObject.reset(line_object)
        LineObject.dispatch(world, line_object)
    end
end

NPCLookStudioPreviewView._destroy_gizmo = function(self)
    local world = self._world_spawner and self._world_spawner:world()

    if world and self._gizmo_line_object then
        self:_clear_gizmo_draw()
        World.destroy_line_object(world, self._gizmo_line_object)
    end

    self._gizmo_line_object = nil
    self._gizmo_drag = nil
    self._gizmo_hover = nil
end

-- Drag values go straight to the preview copy, the look only takes them on release
NPCLookStudioPreviewView._commit_gizmo = function(self)
    local transform = self._gizmo_transform

    self._gizmo_drag = nil
    self._gizmo_transform = nil

    if not transform then
        return
    end

    local values = {}

    for field in pairs(GIZMO.FIELDS) do
        values[field] = transform[field]
    end

    self:_api().action({ kind = "set_extra_transform_values", values = values })
end

NPCLookStudioPreviewView._report_pivot_offset = function(self, slot, target)
    local offset = target and target.pivot_offset
    local reported = self._reported_pivot
    local x, y, z = offset and offset.x, offset and offset.y, offset and offset.z

    if reported.slot == slot and reported[1] == x and reported[2] == y and reported[3] == z then
        return
    end

    reported.slot, reported[1], reported[2], reported[3] = slot, x, y, z
    self:_api().report_pivot_offset(slot, offset and { x, y, z } or nil)
end

NPCLookStudioPreviewView._update_gizmo = function(self, input_service, pointer_blocked)
    local slot = self._selected_slot
    local target = slot and COSMETICS.gizmo_target(self._profile_spawner, slot) or nil
    local drag = self._gizmo_drag

    if slot then
        self:_report_pivot_offset(slot, target)
    end

    if drag and drag.slot ~= slot then
        drag = nil
        self._gizmo_drag = nil
        self._gizmo_transform = nil
    end

    local mode = drag and drag.mode or self._gizmo_mode
    local camera = target and mode and self._world_spawner and self._world_spawner:camera()
    local frame = camera and GIZMO.camera_frame(camera, self._inspect_mode and INSPECT_VIEWPORT or NORMAL_VIEWPORT)
    local layout = frame and GIZMO.layout(frame, target, mode)
    local world = self._world_spawner and self._world_spawner:world()

    if not layout or not world then
        if drag then
            self:_commit_gizmo()
        end

        self._gizmo_hover = nil
        self:_clear_gizmo_draw()

        return false
    end

    local cursor = input_service and input_service:get("cursor")

    if drag then
        if cursor and input_service:get("left_hold") then
            local transform = GIZMO.drag_transform(frame, layout, drag, cursor.x, cursor.y)

            if transform then
                self._gizmo_transform = transform
                COSMETICS.move(self._profile_spawner, slot, transform)
            end
        else
            self:_commit_gizmo()
        end
    elseif cursor and not pointer_blocked then
        self._gizmo_hover = GIZMO.hit(layout, cursor.x, cursor.y)

        if self._gizmo_hover and input_service:get("left_pressed") then
            self._gizmo_drag = GIZMO.begin_drag(frame, layout, target, self._gizmo_hover, cursor.x, cursor.y)

            if self._gizmo_drag then
                self._gizmo_drag.slot = slot
            end
        end
    else
        self._gizmo_hover = nil
    end

    if not self._gizmo_line_object then
        self._gizmo_line_object = World.create_line_object(world, true)
    end

    LineObject.reset(self._gizmo_line_object)
    GIZMO.draw(self._gizmo_line_object, layout, self._gizmo_drag and self._gizmo_drag.index or self._gizmo_hover)
    LineObject.dispatch(world, self._gizmo_line_object)

    return self._gizmo_drag ~= nil or self._gizmo_hover ~= nil
end

-- Preview world and profile

-- Darktide: scripts/managers/ui/ui_world_spawner.lua
NPCLookStudioPreviewView._setup_background_world = function(self)
    local profile = player_profile(self._preview_player)

    if not profile then
        return false
    end

    local archetype = profile.archetype
    local breed_name = archetype and (archetype.breed or "human") or "human"
    local breed = Breeds[breed_name]
    local body_size = breed and breed.body_size or "medium"
    local default_camera_event_id = string.format("event_register_%s_cosmetics_preview_default_camera", body_size)

    self[default_camera_event_id] = function(instance, camera_unit)
        -- First camera event is where the viewport actually comes online.
        local ok, err = xpcall(function()
            instance._default_camera_unit = camera_unit

            if not instance._world_spawner then
                error("Preview world disappeared during setup")
            end

            instance._world_spawner:create_viewport(
                camera_unit,
                PREVIEW_VIEWPORT_NAME,
                InventoryCosmeticsViewSettings.viewport_type or "default",
                InventoryCosmeticsViewSettings.viewport_layer or 1,
                InventoryCosmeticsViewSettings.shading_environment or "content/shading_environments/ui/inventory"
            )
            instance:_apply_viewport_rect()
            instance:_request_frame()
        end, util.traceback)

        instance:_unregister_event(default_camera_event_id)

        if not ok then
            mod:error("Preview viewport setup failed: %s", tostring(err))
        end
    end

    self:_register_event(default_camera_event_id)

    for slot_name, slot in pairs(ItemSlotSettings) do
        local slot_type = type(slot) == "table" and slot.slot_type
        local visual = slot_type == "gear" or slot_type == "body" or slot_type == "material"
        local companion = string.find(tostring(slot_name), "slot_companion_", 1, true) == 1

        if visual and not companion then
            local registered_slot_name = slot_name
            local event_id = string.format(
                "event_register_%s_%s_cosmetics_preview_item_camera",
                body_size,
                registered_slot_name
            )
            local registered_event_id = event_id

            self[registered_event_id] = function(instance, camera_unit)
                instance._item_camera_by_slot_id[registered_slot_name] = camera_unit
                instance:_unregister_event(registered_event_id)
            end

            self:_register_event(registered_event_id)
        end
    end

    self:_register_event("event_register_cosmetics_preview_character_spawn_point")

    self._world_spawner = UIWorldSpawner:new(
        PREVIEW_WORLD_NAME,
        PREVIEW_WORLD_LAYER,
        InventoryCosmeticsViewSettings.timer_name or "ui",
        self.view_name
    )
    self._world_spawner:spawn_level(
        InventoryCosmeticsViewSettings.level_name or "content/levels/ui/cosmetics_preview/cosmetics_preview"
    )

    return true
end

NPCLookStudioPreviewView.event_register_cosmetics_preview_character_spawn_point = function(self, spawn_point_unit)
    self:_unregister_event("event_register_cosmetics_preview_character_spawn_point")
    self._spawn_point_unit = spawn_point_unit
end

NPCLookStudioPreviewView._profile_spawn_transform = function(self)
    if not safe_unit_alive(self._spawn_point_unit) then
        return nil, nil
    end

    local spawn_position = Unit.world_position(self._spawn_point_unit, 1)
    local spawn_rotation = Unit.world_rotation(self._spawn_point_unit, 1)

    local profile_spawner = self._profile_spawner

    if self._player_spawned and profile_spawner then
        local unit = spawned_character_unit(profile_spawner)

        if safe_unit_alive(unit) then
            spawn_position = Unit.world_position(unit, 1)
        end
    end

    return spawn_position, spawn_rotation
end

-- Darktide: scripts/managers/ui/ui_profile_spawner.lua
NPCLookStudioPreviewView._submit_profile = function(self)
    if not self._presentation_profile or not self._world_spawner or not self._spawn_point_unit or not self._default_camera_unit then
        return false
    end

    if not self._profile_spawner then
        local world = self._world_spawner:world()
        local camera = self._world_spawner:camera()
        local unit_spawner = self._world_spawner:unit_spawner()
        self._profile_spawner = UIProfileSpawner:new("NPCLookStudioPreviewView", world, camera, unit_spawner)
    end

    local spawn_position, spawn_rotation = self:_profile_spawn_transform()

    if not spawn_position or not spawn_rotation then
        return false
    end

    local profile = self._presentation_profile
    local archetype = profile.archetype
    local archetype_name = archetype and archetype.name
    local animations_per_archetype = InventoryCosmeticsViewSettings.animations_per_archetype or {}
    local animations = type(animations_per_archetype) == "table" and archetype_name and animations_per_archetype[archetype_name]
    local animation_event = animations and animations.initial_event or "character_cosmetics_idle"
    local state_machine = archetype and archetype.character_appearance_state_machine

    self:_set_native_preview_hidden(false)
    self:_clear_skeleton_draw()

    -- Do this in one spawn. Splitting it makes dependent slots pop.
    local spawned_ok, spawn_error = pcall(
        self._profile_spawner.spawn_profile,
        self._profile_spawner,
        profile,
        spawn_position,
        spawn_rotation,
        nil,
        state_machine,
        animation_event,
        nil,
        nil,
        nil,
        nil,
        nil,
        nil,
        {
            ignore = true,
            position = spawn_position,
            rotation = spawn_rotation,
        }
    )

    if not spawned_ok then
        util.report_once(self, "_profile_spawn_error", tostring(spawn_error), function(message)
            mod:error("Studio profile spawn failed: %s", message)
        end)
        return false
    end

    util.report_once(self, "_profile_spawn_error", nil)
    self._player_spawned = true
    self._skeleton_nodes_unit = nil
    self._skeleton_nodes = nil
    self:_request_frame()

    return true
end

NPCLookStudioPreviewView.on_enter = function(self)
    NPCLookStudioPreviewView.super.on_enter(self)

    if self:_attach_session() then
        self:_sync_preview(true)
    end

    self._world_setup_pending = true
    self:_try_setup_world()
end

-- A world that fails to set up is reported once and not retried
NPCLookStudioPreviewView._try_setup_world = function(self)
    local ok, ready_or_error = xpcall(self._setup_background_world, util.traceback, self)

    if not ok then
        mod:error("Preview world setup failed: %s", tostring(ready_or_error))
    end

    self._world_setup_pending = ok and not ready_or_error
end

NPCLookStudioPreviewView.update = function(self, dt, t, input_service)
    if self:_attach_session() then
        self:_sync_preview(false)
    end

    if self._world_setup_pending and player_profile(self._preview_player) then
        self:_try_setup_world()
    end

    if not self._player_spawned and self._spawn_point_unit and self._default_camera_unit and self._presentation_profile then
        self:_submit_profile()
    end

    local preview_input = self:_update_preview_input()

    if self._profile_spawner then
        self._profile_spawner:update(dt, t, preview_input)

        -- Material targets and meshes are read again only when what the preview shows changed; spawned waits for the look as well
        local spawner = self._profile_spawner
        local scan_key = spawner:spawned() and string.format("%s|%s|%s|%s", tostring(self._preview_revision),
            tostring(self._selected_slot), tostring(self._mesh_tab), tostring(spawner:spawned_character_unit()))

        if scan_key and scan_key ~= self._scan_key then
            self:_report_material_slots()

            -- Units of a slot can spawn a frame after the character reports ready
            self._scan_key = self:_report_mesh_inventory() and scan_key or nil
        end

        self:_update_node_skeleton()
    end

    if self._frame_pending and util.retry_due(self._frame_retry, dt) then
        local framed = self:_frame_character(FRAMING.retry_transition_time)

        if not framed and util.record_attempt(self._frame_retry) then
            self:_fallback_frame()
            self._frame_pending = false
            util.report_once(self, "_frame_timeout", "Preview rig did not become ready in time", function(message)
                mod:error(message)
            end)
        end
    end

    if self._world_spawner then
        self._world_spawner:update(dt, t)
    end

    return NPCLookStudioPreviewView.super.update(self, dt, t, input_service)
end

NPCLookStudioPreviewView.on_exit = function(self)
    local function cleanup(label, fn, ...)
        if type(fn) ~= "function" then
            return true
        end

        local ok, err = pcall(fn, ...)

        if not ok then
            mod:warning("Studio preview cleanup failed (%s): %s", tostring(label), tostring(err))
        end

        return ok
    end

    cleanup("restore native visibility", self._set_native_preview_hidden, self, false)
    cleanup("destroy skeleton", self._destroy_skeleton_drawer, self)
    cleanup("destroy gizmo", self._destroy_gizmo, self)

    local profile_spawner = self._profile_spawner
    self._profile_spawner = nil

    if profile_spawner then
        cleanup("destroy profile spawner", profile_spawner.destroy, profile_spawner)
    end

    local world_spawner = self._world_spawner
    self._world_spawner = nil

    if world_spawner then
        cleanup("destroy world spawner", world_spawner.destroy, world_spawner)
    end

    local api = self:_api()

    if self._session_attached then
        cleanup("detach preview session", api.detach_view, PREVIEW_VIEW_NAME)
        self._session_attached = false
    end

    -- The preview closing on its own (game state change) ends the session the Studio would have ended
    if not api.view_attached(STUDIO_VIEW_NAME) then
        cleanup("finish orphaned session", api.finish)
    end

    NPCLookStudioPreviewView.super.on_exit(self)
end

return NPCLookStudioPreviewView
