local mod = get_mod("ThomasOfNurgle")
local custom_assets = get_mod("CustomAssets")

local BREED = "chaos_beast_of_nurgle"
local OPENING = "wwise/events/thomas_of_nurgle/play_thomas_opening"
local WHISTLE = "wwise/events/thomas_of_nurgle/play_thomas_whistle"
local SILENT = "wwise/events/thomas_of_nurgle/play_thomas_silent"
local TRAIN = "wwise/events/thomas_of_nurgle/play_thomas_train_loop"
local SPAWN_EVENT = "wwise/events/minions/play_beast_of_nurgle_spawn"
local MOVE_START = "wwise/events/minions/play_beast_of_nurgle_movement_loop"
local MOVE_STOP = "wwise/events/minions/stop_beast_of_nurgle_movement_loop" -- not fixing
local WHISTLE_GAP = 1
local OUTLINE_LAYERS = { "minion_outline", "minion_outline_reversed_depth" }
local OUTLINE_COLOR = { 1, 0.45, 0 }

local WHISTLE_EVENTS = {
	["wwise/events/minions/play_beast_of_nurgle_vce_attack"] = true,
	["wwise/events/minions/play_beast_of_nurgle_attack_movement_arm"] = true,
	["wwise/events/minions/play_beast_of_nurgle_attack_movement_tail_slam"] = true,
	["wwise/events/minions/play_beast_of_nurgle_attack_movement_tail_whip"] = true,
	["wwise/events/minions/play_beast_of_nurgle_tongue_out"] = true,
	["wwise/events/minions/play_beast_of_nurgle_vce_pre_vomit"] = true,
	["wwise/events/minions/play_beast_of_nurgle_vce_spit"] = true,
}

local units = {}
local sounds_ready = false
local beasts = {}
local last_whistle = -math.huge
local trains = {}

local function alive(unit)
	return unit ~= nil and Unit.alive(unit)
end

local function breed_of(unit)
	local unit_data = ScriptUnit.has_extension(unit, "unit_data_system")
	local breed = unit_data and unit_data:breed()
	return breed and breed.name
end

local function now()
	return Managers.time and Managers.time:has_timer("main") and Managers.time:time("main") or 0
end

local function body_units(unit)
	local found = { unit }
	local loadout = ScriptUnit.has_extension(unit, "visual_loadout_system")
	local slots = loadout and loadout._slots
	local inventory = loadout and loadout._inventory and loadout._inventory.slots
	for slot_name, slot in pairs(slots or {}) do
		local slot_data = inventory and inventory[slot_name]
		if slot_data and not slot_data.is_weapon and alive(slot.unit) then
			found[#found + 1] = slot.unit
		end
	end
	return found
end

local function set_body_visible(unit, visible)
	for _, part in ipairs(body_units(unit)) do
		Unit.set_unit_objects_visibility(part, visible, false)
	end
end

local function remove_weakspot(record)
	if alive(record.weakspot) then
		World.unlink_unit(record.world, record.weakspot)
		World.destroy_unit(record.world, record.weakspot)
	end
	record.weakspot = nil
end

local function add_weakspot(unit, record)
	if record.weakspot or not units.weakspot or not mod:get("show_weakspot") or not Unit.has_node(unit, "c_weakspot") then
		return
	end
	local node = Unit.node(unit, "c_weakspot")
	local marker = World.spawn_unit_ex(record.world, units.weakspot, nil, Unit.world_pose(unit, node))
	World.link_unit(record.world, marker, 1, unit, node)
	local color = Vector3(OUTLINE_COLOR[1], OUTLINE_COLOR[2], OUTLINE_COLOR[3])
	for _, layer in ipairs(OUTLINE_LAYERS) do
		Unit.set_material_layer(marker, layer, true)
		Unit.set_vector3_for_material(marker, layer, "outline_color", color)
	end
	Unit.set_unit_culling(marker, false, true)
	record.weakspot = marker
end

local function dress(unit)
	if beasts[unit] or not alive(unit) or not units.thomas then
		return
	end
	local world = Unit.world(unit)
	local thomas = World.spawn_unit_ex(world, units.thomas, nil, Unit.world_pose(unit, 1))
	World.link_unit(world, thomas, 1, unit, 1)
	local record = { world = world, thomas = thomas }
	beasts[unit] = record
	set_body_visible(unit, false)
	add_weakspot(unit, record)
end

local function undress(unit, restore)
	local record = beasts[unit]
	if not record then
		return
	end
	beasts[unit] = nil
	remove_weakspot(record)
	if alive(record.thomas) then
		World.unlink_unit(record.world, record.thomas)
		World.destroy_unit(record.world, record.thomas)
	end
	if restore and alive(unit) then
		set_body_visible(unit, true)
	end
end

local function dress_all()
	local spawner = Managers.state and Managers.state.minion_spawn
	for _, unit in ipairs(spawner and spawner:spawned_minions() or {}) do
		if breed_of(unit) == BREED then
			dress(unit)
		end
	end
end

local function undress_all(restore)
	for unit in pairs(beasts) do
		undress(unit, restore)
	end
end

mod:hook("MinionSpawnManager", "spawn_minion", function(func, self, breed_name, ...)
	local unit = func(self, breed_name, ...)
	if mod:is_enabled() and alive(unit) and breed_of(unit) == BREED then
		dress(unit)
	end
	return unit
end)

mod:hook_safe("UnitSpawnerManager", "spawn_husk_unit", function(self, game_object_id)
	local unit = self._network_units and self._network_units[game_object_id]
	if mod:is_enabled() and alive(unit) and breed_of(unit) == BREED then
		dress(unit)
	end
end)

mod:hook(World, "destroy_unit", function(func, world, unit, ...)
	if beasts[unit] then
		undress(unit, false)
	end
	return func(world, unit, ...)
end)

local function stop_trains(wwise_world, key)
	for train_key, playing_id in pairs(trains) do
		if key == nil or train_key == key then
			WwiseWorld.stop_event(wwise_world, playing_id)
			trains[train_key] = nil
		end
	end
end

mod:hook(WwiseWorld, "trigger_resource_event", function(func, wwise_world, event_name, ...)
	if not sounds_ready or type(event_name) ~= "string" or not mod:is_enabled() or not string.find(event_name, "beast_of_nurg", 1, true) then
		return func(wwise_world, event_name, ...)
	end
	local key = ...
	if event_name == SPAWN_EVENT then
		return func(wwise_world, OPENING, ...)
	end
	if event_name == MOVE_START then
		if key ~= nil then
			stop_trains(wwise_world, key)
		end
		local playing_id, source_id = func(wwise_world, TRAIN, ...)
		trains[key or playing_id] = playing_id
		return playing_id, source_id
	end
	if event_name == MOVE_STOP then
		stop_trains(wwise_world, trains[key] and key or nil)
		return func(wwise_world, SILENT, ...)
	end
	local t = now()
	if WHISTLE_EVENTS[event_name] and t - last_whistle >= WHISTLE_GAP then
		last_whistle = t
		return func(wwise_world, WHISTLE, ...)
	end
	return func(wwise_world, SILENT, ...)
end)

mod.on_setting_changed = function(setting_id)
	if setting_id ~= "show_weakspot" then
		return
	end
	for unit, record in pairs(beasts) do
		if mod:get("show_weakspot") then
			add_weakspot(unit, record)
		else
			remove_weakspot(record)
		end
	end
end

mod.on_game_state_changed = function(status)
	if status == "exit" then
		beasts = {}
		trains = {}
	end
end

mod.on_enabled = dress_all

mod.on_disabled = function()
	undress_all(true)
end

mod.on_all_mods_loaded = function()
	if not custom_assets or not custom_assets.is_api_compatible(2) then
		mod:error("Needs the Custom Assets mod")
		return
	end
	for _, name in ipairs({ "thomas", "weakspot" }) do
		custom_assets.acquire(mod, "ThomasOfNurgle:" .. name, function(_, asset, load_error)
			if load_error or not asset or not asset.primary then
				mod:error("Could not load %s: %s", name, tostring(load_error))
				return
			end
			units[name] = asset.primary.name
			if name == "thomas" then
				dress_all()
			end
		end)
	end
	custom_assets.acquire(mod, "ThomasOfNurgle:thomas_sounds", function(_, asset, load_error)
		if load_error or not asset then
			mod:error("Could not load thomas_sounds: %s", tostring(load_error))
			return
		end
		sounds_ready = true
	end)
end

mod.on_unload = function()
	undress_all(true)
	if custom_assets and type(custom_assets.release_owner) == "function" then
		custom_assets.release_owner(mod)
	end
end
