local mod = get_mod("WeaponStatSeeker")

local function loc(key, ...)
	return mod:localize(key, ...)
end

local MasterItems     = mod:original_require("scripts/backend/master_items")
local WeaponStats     = mod:original_require("scripts/utilities/weapon_stats")
local ItemUtils       = mod:original_require("scripts/utilities/items")
local WeaponTemplates = mod:original_require("scripts/settings/equipment/weapon_templates/weapon_templates")
local WeaponPatterns  = mod:original_require("scripts/settings/ui/ui_weapon_pattern_settings")

-- Weapon modifier values
local STAT_SLIDER_MIN    = 0
local STAT_DEFAULT       = 60
local STAT_MAX           = math.floor((ItemUtils.get_max_weapon_preview and ItemUtils.get_max_weapon_preview() or 0.8) * 100 + 0.5)
local MAX_EXPERTISE      = ItemUtils.max_expertise_level()
local DEFAULT_BUY_AMOUNT = 20

local WIN_W = 900
local WIN_H = 640

-- Runtime
mod._is_open       = false
mod._pushed_cursor = false
mod._screen        = "loading"
mod._tabs          = {}
mod._active_tab    = 1
mod._selected      = nil
mod._buy_amount    = DEFAULT_BUY_AMOUNT
mod._minimum_or_better = true
mod._check_maximum_stats = true
mod._running       = false
mod._stop_requested = false
mod._close_after_stop = false
mod._auto_scrap    = false

mod._stat_names      = {}
mod._stat_labels     = {}
mod._stat_thresholds = {}
mod._stat_name_cache = {}
mod._localized_stats = {}

mod._proc_total        = 0
mod._proc_done         = 0
mod._proc_scrapped     = 0
mod._proc_scrap_failed = 0
mod._proc_errors       = {}
mod._proc_best         = nil
mod._proc_match        = nil
mod._proc_status       = ""
mod._proc_cur_text     = ""
mod._done_header       = ""
mod._done_body         = ""
mod._store_request_id  = 0

local function format_integer(value)
	return tostring(math.max(math.floor(tonumber(value) or 0), 0))
end

local function safe_tostring(value)
	if type(value) == "table" and table.tostring then
		return table.tostring(value)
	end

	return tostring(value)
end

local function loc_stat(display_name)
	local cached = mod._localized_stats[display_name]

	if cached then
		return cached
	end

	local ok, text = pcall(Localize, display_name)

	if not ok or not text or text == "" or text == display_name then
		text = tostring(display_name)
			:gsub("^loc_stats_display_", "")
			:gsub("_stat$", "")
			:gsub("_", " ")
			:gsub("^%l", string.upper)
	end

	mod._localized_stats[display_name] = text

	return text
end

local function add_unique_stat(out, seen, stat)
	local display_name = stat and stat.display_name

	if display_name and not seen[display_name] then
		seen[display_name] = true
		out[#out + 1] = display_name
	end
end

local function get_stat_names_for_item(item)
	if not item then
		return {}
	end

	local pattern = item.parent_pattern or item.name
	local cached = pattern and mod._stat_name_cache[pattern]

	if cached then
		return table.clone(cached)
	end

	local out = {}
	local seen = {}
	local pattern_settings = pattern and WeaponPatterns[pattern]
	local marks = pattern_settings and pattern_settings.marks

	if marks then
		for i = 1, #marks do
			local mark = marks[i]
			local template = mark.name and WeaponTemplates[mark.name]
			local base_stats = template and template.base_stats

			if base_stats then
				for _, stat in pairs(base_stats) do
					add_unique_stat(out, seen, stat)
				end

				if #out > 0 then
					break
				end
			end
		end
	end

	-- Fallback
	if #out == 0 and pattern then
		for template_name, template in pairs(WeaponTemplates) do
			if string.find(template_name, pattern, 1, true) and template.base_stats then
				for _, stat in pairs(template.base_stats) do
					add_unique_stat(out, seen, stat)
				end

				if #out > 0 then
					break
				end
			end
		end
	end

	if #out == 0 then
		local ok = pcall(function()
			local weapon_stats = WeaponStats:new(item)
			local comparing_stats = weapon_stats:get_comparing_stats()

			for i = 1, #comparing_stats do
				add_unique_stat(out, seen, comparing_stats[i])
			end
		end)

		if not ok then
			out = {}
		end
	end

	table.sort(out, function(a, b)
		return loc_stat(a) < loc_stat(b)
	end)

	if pattern and #out > 0 then
		mod._stat_name_cache[pattern] = table.clone(out)
	end

	return out
end

local function validate_evaluated_stats(result)
	if (table.is_empty and table.is_empty(result)) or next(result) == nil then
		return nil, loc("error_weapon_stats_empty")
	end

	for i = 1, #mod._stat_names do
		local display_name = mod._stat_names[i]

		if result[display_name] == nil then
			return nil, loc("error_missing_modifier_stat", tostring(display_name))
		end
	end

	return result
end

local function get_actual_stats(item)
	local result = {}
	local ok, err = pcall(function()
		local weapon_stats = WeaponStats:new(item)
		local comparing_stats = weapon_stats:get_comparing_stats()

		for i = 1, #comparing_stats do
			local data = comparing_stats[i]
			local display_name = data and data.display_name
			local value = data and (data.current ~= nil and data.current or data.fraction)

			if display_name and value ~= nil then
				result[display_name] = math.floor(value * 100 + 0.5)
			end
		end
	end)

	if not ok then
		return nil, safe_tostring(err)
	end

	return validate_evaluated_stats(result)
end

local function get_max_stats(item)
	local result = {}
	local ok, err = pcall(function()
		local weapon_stats = WeaponStats:new(item)
		local comparing_stats = weapon_stats:get_comparing_stats()
		local max_stats = ItemUtils.preview_stats_change(item, MAX_EXPERTISE, comparing_stats)

		for key, data in pairs(max_stats or {}) do
			local display_name

			if type(key) == "string" then
				display_name = key
			elseif data then
				display_name = data.display_name
			end

			if display_name and data and data.value ~= nil then
				result[display_name] = math.floor(data.value + 0.5)
			end
		end
	end)

	if not ok then
		return nil, safe_tostring(err)
	end

	return validate_evaluated_stats(result)
end

local function get_evaluation_stats(item)
	if mod._check_maximum_stats then
		return get_max_stats(item)
	end

	return get_actual_stats(item)
end

local function item_display_name(item, fallback)
	local ok, name = pcall(ItemUtils.weapon_card_display_name, item)

	if ok and name and name ~= "" and name ~= "n/a" then
		return name
	end

	local display_name = item and item.display_name

	if display_name then
		local loc_ok, localized = pcall(Localize, display_name)

		if loc_ok and localized and localized ~= "" then
			return localized
		end
	end

	return fallback or loc("generic_unknown_weapon")
end

local function offer_price(offer)
	local price = offer and offer.price
	local amount = price and price.amount

	if not amount then
		return 0
	end

	return tonumber(amount.discounted_price or amount.amount) or 0
end

local function load_store()
	mod._screen = "loading"
	mod._tabs = {}
	mod._selected = nil
	mod._store_request_id = mod._store_request_id + 1

	local request_id = mod._store_request_id
	local data_service = Managers.data_service
	local store_service = data_service and data_service.store

	if not store_service or not store_service.get_credits_goods_store then
		mod._screen = "error"
		mod._error_msg = loc("error_store_service_unavailable")
		return
	end

	local ok, promise = pcall(store_service.get_credits_goods_store, store_service, true)

	if not ok or not promise or not promise.next then
		mod._screen = "error"
		mod._error_msg = loc("error_credits_store_unavailable")
		return
	end

	promise:next(function(data)
		if not mod._is_open or request_id ~= mod._store_request_id then
			return
		end

		local ok, err = pcall(function()
			local offers = data and data.offers or {}
			local melee = { name = loc("tab_melee"), weapons = {} }
			local ranged = { name = loc("tab_ranged"), weapons = {} }
			local all_items = MasterItems.get_cached()
			local seen_melee = {}
			local seen_ranged = {}

			for i = 1, #offers do
				local offer = offers[i]
				local description = offer.description
				local loot_choices = description and description.lootChoices
				local item_id = loot_choices and loot_choices[1] or description and description.id
				local item = item_id and all_items[item_id]

				if item and item_id ~= "random-item" then
					local slot = item.slots and item.slots[1]
					local target
					local seen

					if slot == "slot_primary" then
						target = melee
						seen = seen_melee
					elseif slot == "slot_secondary" then
						target = ranged
						seen = seen_ranged
					end

					if target then
						local key = item.parent_pattern or item_id

						if not seen[key] then
							seen[key] = true
							target.weapons[#target.weapons + 1] = {
								item = item,
								item_id = item_id,
								offer = offer,
								price = offer_price(offer),
								display_name = item_display_name(item, item_id),
							}
						end
					end
				end
			end

			local sort_by_name = function(a, b)
				return string.lower(a.display_name or "") < string.lower(b.display_name or "")
			end

			table.sort(melee.weapons, sort_by_name)
			table.sort(ranged.weapons, sort_by_name)

			if #melee.weapons > 0 then
				mod._tabs[#mod._tabs + 1] = melee
			end

			if #ranged.weapons > 0 then
				mod._tabs[#mod._tabs + 1] = ranged
			end

			if #mod._tabs == 0 then
				mod._screen = "empty"
			else
				mod._screen = "select"
				mod._active_tab = math.clamp(mod._active_tab, 1, #mod._tabs)
			end
		end)

		if not ok then
			mod._screen = "error"
			mod._error_msg = loc("error_processing_store_data", safe_tostring(err))
		end
	end):catch(function(err)
		if not mod._is_open or request_id ~= mod._store_request_id then
			return
		end

		mod._screen = "error"
		mod._error_msg = loc("error_store_unavailable_hub", safe_tostring(err))
	end)
end

local function configure_selected_weapon()
	local selected = mod._selected

	if not selected or not selected.item then
		return false
	end

	mod._stat_names = get_stat_names_for_item(selected.item)
	mod._stat_labels = {}
	mod._stat_thresholds = {}

	for i = 1, #mod._stat_names do
		mod._stat_labels[i] = loc_stat(mod._stat_names[i])
		mod._stat_thresholds[i] = STAT_DEFAULT
	end

	mod._minimum_or_better = true
	mod._screen = "configure"

	return true
end

local function criteria_summary(max_stats)
	local passed = 0
	local active = #mod._stat_names
	local deficit = 0
	local total_value = 0

	for i = 1, #mod._stat_names do
		local display_name = mod._stat_names[i]
		local value = max_stats[display_name]
		local target = mod._stat_thresholds[i] or STAT_DEFAULT

		total_value = total_value + value

		if mod._minimum_or_better then
			if value >= target then
				passed = passed + 1
			else
				deficit = deficit + target - value
			end
		elseif value == target then
			passed = passed + 1
		else
			deficit = deficit + math.abs(target - value)
		end
	end

	return active > 0 and passed == active, passed, active, deficit, total_value
end

local function is_better_candidate(candidate, current_best)
	if not current_best then
		return true
	end

	if candidate.passed ~= current_best.passed then
		return candidate.passed > current_best.passed
	end

	if candidate.deficit ~= current_best.deficit then
		return candidate.deficit < current_best.deficit
	end

	return candidate.total_value > current_best.total_value
end

local function fmt_stats(max_stats, show_criteria)
	local lines = {}

	for i = 1, #mod._stat_names do
		local display_name = mod._stat_names[i]
		local value = max_stats[display_name]
		local suffix = ""

		if show_criteria then
			local target = mod._stat_thresholds[i] or STAT_DEFAULT

			if mod._minimum_or_better then
				suffix = value >= target and loc("stat_suffix_ok") or loc("stat_suffix_need", target)
			else
				suffix = value == target and loc("stat_suffix_ok") or loc("stat_suffix_target", target)
			end
		end

		lines[#lines + 1] = loc("stat_row", mod._stat_labels[i] or loc_stat(display_name), value, suffix)
	end

	return table.concat(lines, "\n")
end

local close_ui

local function finish_search(reason)
	mod._running = false
	mod._stop_requested = false
	mod._screen = "done"

	local kept = math.max(mod._proc_done - mod._proc_scrapped, 0)
	local body = loc(
		"result_summary",
		mod._proc_done,
		mod._proc_scrapped,
		kept,
		#mod._proc_errors
	)

	if mod._proc_match then
		body = body .. loc("result_matched_header") .. fmt_stats(mod._proc_match, true)
		body = body .. loc("result_match_kept")
	elseif mod._proc_best then
		body = body .. loc(
			"result_best_non_matching",
			mod._proc_best.idx,
			mod._proc_best.passed,
			mod._proc_best.active
		) .. fmt_stats(mod._proc_best.stats, true)

		if mod._auto_scrap then
			body = body .. loc("result_auto_scrap_note")
		else
			body = body .. loc("result_kept_note")
		end
	else
		body = body .. loc("result_no_evaluation")
	end

	if mod._proc_scrap_failed > 0 then
		body = body .. loc("result_scrap_failed_kept", mod._proc_scrap_failed)
	end

	if #mod._proc_errors > 0 then
		body = body .. loc("result_errors_header") .. table.concat(mod._proc_errors, "\n")
	end

	mod._done_header = reason
	mod._done_body = body

	if mod._close_after_stop and close_ui then
		mod._close_after_stop = false
		close_ui()
	end
end

local buy_weapon

local function continue_search(idx)
	if not mod._running then
		return
	end

	if mod._stop_requested then
		finish_search(loc("reason_stopped_by_user"))
	else
		buy_weapon(idx + 1)
	end
end

local function scrap_weapon(gear_id, idx)
	local gear_service = Managers.data_service and Managers.data_service.gear

	if not gear_service or not gear_service.delete_gear then
		mod._proc_scrap_failed = mod._proc_scrap_failed + 1
		mod._proc_errors[#mod._proc_errors + 1] = loc("error_gear_deletion_unavailable", idx)
		finish_search(loc("reason_auto_scrap_unavailable"))
		return
	end

	mod._proc_status = loc("status_scrapping_purchase", idx)

	local ok, promise = pcall(gear_service.delete_gear, gear_service, gear_id)

	if not ok or not promise or not promise.next then
		mod._proc_scrap_failed = mod._proc_scrap_failed + 1
		mod._proc_errors[#mod._proc_errors + 1] = loc("error_scrap_request_not_started", idx)
		finish_search(loc("reason_auto_scrap_not_started"))
		return
	end

	promise:next(function()
		mod._proc_scrapped = mod._proc_scrapped + 1
		pcall(ItemUtils.unmark_item_id_as_new, gear_id)
		continue_search(idx)
	end):catch(function(err)
		mod._proc_scrap_failed = mod._proc_scrap_failed + 1
		mod._proc_errors[#mod._proc_errors + 1] = loc("error_scrap_failed", idx, safe_tostring(err))
		finish_search(loc("reason_non_matching_scrap_failed"))
	end)
end

local function evaluate_weapon(item, gear_id, idx)
	if not mod._running then
		return
	end

	local evaluated_stats, stats_error = get_evaluation_stats(item)

	if not evaluated_stats then
		mod._proc_errors[#mod._proc_errors + 1] = loc("error_stat_evaluation_failed", idx, stats_error)
		finish_search(loc("reason_stat_evaluation_failed"))
		return
	end

	mod._proc_cur_text = loc("status_purchase_stats", idx, fmt_stats(evaluated_stats, true))

	local matched, passed, active, deficit, total_value = criteria_summary(evaluated_stats)
	local candidate = {
		stats = evaluated_stats,
		idx = idx,
		passed = passed,
		active = active,
		deficit = deficit,
		total_value = total_value,
	}

	if is_better_candidate(candidate, mod._proc_best) then
		mod._proc_best = candidate
	end

	if matched then
		local favorite_ok, favorite_error = pcall(ItemUtils.set_item_id_as_favorite, gear_id, true)

		if not favorite_ok then
			mod._proc_errors[#mod._proc_errors + 1] = loc("error_favorite_failed", idx, safe_tostring(favorite_error))
		end

		mod._proc_match = evaluated_stats
		finish_search(loc("reason_match", idx))
	elseif mod._auto_scrap then
		scrap_weapon(gear_id, idx)
	else
		continue_search(idx)
	end
end

local function find_item_in_inventory(gear_id, idx)
	local player_manager = Managers.player
	local player = player_manager and player_manager:local_player(1)
	local data_service = Managers.data_service
	local gear_service = data_service and data_service.gear

	if not player then
		mod._proc_errors[#mod._proc_errors + 1] = loc("error_no_local_player", idx)
		finish_search(loc("reason_local_character_unavailable"))
		return
	end

	if not gear_service or not gear_service.fetch_inventory then
		mod._proc_errors[#mod._proc_errors + 1] = loc("error_inventory_service_unavailable", idx)
		finish_search(loc("reason_inventory_fallback_unavailable"))
		return
	end

	local ok, promise = pcall(gear_service.fetch_inventory, gear_service, player:character_id())

	if not ok or not promise or not promise.next then
		mod._proc_errors[#mod._proc_errors + 1] = loc("error_inventory_request_not_started", idx)
		finish_search(loc("reason_inventory_fallback_not_started"))
		return
	end

	promise:next(function(items)
		if not mod._running then
			return
		end

		local item = items and (items[gear_id] or nil)

		if not item and items then
			for _, candidate in pairs(items) do
				if candidate.gear_id == gear_id then
					item = candidate
					break
				end
			end
		end

		if item then
			evaluate_weapon(item, gear_id, idx)
		else
			mod._proc_errors[#mod._proc_errors + 1] = loc("error_purchased_item_not_found", idx)
			finish_search(loc("reason_purchased_weapon_not_found"))
		end
	end):catch(function(err)
		if not mod._running then
			return
		end

		mod._proc_errors[#mod._proc_errors + 1] = loc("error_inventory_fallback_failed", idx, safe_tostring(err))
		finish_search(loc("reason_inventory_refresh_failed"))
	end)
end

local function item_from_purchase_result(result)
	if not result then
		return nil, nil
	end

	local item_data = result.items and result.items[1] or result.item
	local gear_id = item_data and (item_data.uuid or item_data.gear_id or item_data.gearId) or result.gear_id

	if item_data and item_data.gear_id and item_data.gear then
		return item_data, gear_id or item_data.gear_id
	end

	if item_data and gear_id then
		local ok, item = pcall(MasterItems.get_item_instance, item_data, gear_id)

		if ok and item then
			return item, gear_id
		end
	end

	return nil, gear_id
end

buy_weapon = function(idx)
	if not mod._running then
		return
	end

	if mod._stop_requested then
		finish_search(loc("reason_stopped_by_user"))
		return
	end

	if idx > mod._proc_total then
		finish_search(loc("reason_buy_amount_complete"))
		return
	end

	local offer = mod._selected and mod._selected.offer
	local data_service = Managers.data_service
	local store_service = data_service and data_service.store

	if not offer then
		finish_search(loc("reason_offer_unavailable"))
		return
	end

	if not store_service or not store_service.purchase_item then
		finish_search(loc("reason_purchase_service_unavailable"))
		return
	end

	mod._proc_status = loc(
		"status_purchasing_weapon",
		idx,
		mod._proc_total,
		mod._proc_scrapped,
		#mod._proc_errors
	)

	local ok, promise = pcall(store_service.purchase_item, store_service, offer)

	if not ok or not promise or not promise.next then
		mod._proc_errors[#mod._proc_errors + 1] = loc("error_purchase_request_not_started", idx)
		finish_search(loc("reason_purchase_not_started"))
		return
	end

	promise:next(function(result)
		if not mod._running then
			return
		end

		mod._proc_done = mod._proc_done + 1

		local item, gear_id = item_from_purchase_result(result)

		if item and gear_id then
			evaluate_weapon(item, gear_id, idx)
		elseif gear_id then
			-- Compatibility fallback for unexpected backend response shapes.
			find_item_in_inventory(gear_id, idx)
		else
			mod._proc_errors[#mod._proc_errors + 1] = loc("error_purchase_no_gear_id", idx)
			finish_search(loc("reason_purchase_response_incomplete"))
		end
	end):catch(function(err)
		if not mod._running then
			return
		end

		mod._proc_errors[#mod._proc_errors + 1] = loc("error_purchase_failed", idx, safe_tostring(err))
		finish_search(loc("reason_purchase_failed"))
	end)
end

local function start_search()
	if #mod._stat_names == 0 then
		return
	end

	mod._screen = "processing"
	mod._running = true
	mod._stop_requested = false
	mod._close_after_stop = false
	mod._proc_total = math.max(math.floor(tonumber(mod._buy_amount) or DEFAULT_BUY_AMOUNT), 1)
	mod._proc_done = 0
	mod._proc_scrapped = 0
	mod._proc_scrap_failed = 0
	mod._proc_errors = {}
	mod._proc_best = nil
	mod._proc_match = nil
	mod._proc_status = ""
	mod._proc_cur_text = ""
	buy_weapon(1)
end

close_ui = function()
	mod._store_request_id = mod._store_request_id + 1
	mod._running = false
	mod._stop_requested = false
	mod._close_after_stop = false
	mod._is_open = false

	-- The DMF checkbox is an action-style launcher. Reset it when the window
	-- closes so checking it again can reopen the UI without extra clicks.
	if mod.get and mod.set and mod:get("wss_open_ui_checkbox") then
		mod:set("wss_open_ui_checkbox", false)
	end

	if mod._pushed_cursor and Managers.input then
		pcall(Managers.input.pop_cursor, Managers.input, "WeaponStatSeeker")
		mod._pushed_cursor = false
	end

	if rawget(_G, "Imgui") and Imgui.close_imgui then
		pcall(Imgui.close_imgui)
	end
end

local function request_close()
	if mod._running then
		mod._stop_requested = true
		mod._close_after_stop = true
		mod._proc_status = loc("status_stopping_after_operation")
	else
		close_ui()
	end
end

local function draw_loading()
	Imgui.spacing()
	Imgui.text(loc("ui_loading_catalogue"))
end

local function draw_error()
	Imgui.spacing()
	Imgui.text_colored(255, 100, 100, 255, mod._error_msg or loc("generic_unknown_error"))
	Imgui.spacing()
	Imgui.text_colored(150, 150, 150, 255, loc("ui_reopen_after_requisitorium"))
end

local function draw_empty()
	Imgui.spacing()
	Imgui.text(loc("ui_no_purchasable_weapons"))
	Imgui.spacing()
	Imgui.text_colored(150, 150, 150, 255, loc("ui_reopen_after_store_change"))
end

local function draw_select()
	Imgui.text(loc("ui_step_select_weapon_type"))
	Imgui.separator()

	if Imgui.begin_tab_bar("wss_tabs") then
		for i = 1, #mod._tabs do
			local tab = mod._tabs[i]

			if Imgui.begin_tab_item(string.format("%s##wss_tab_%d", tab.name, i)) then
				if mod._active_tab ~= i then
					mod._active_tab = i
					mod._selected = nil
				end

				Imgui.end_tab_item()
			end
		end

		Imgui.end_tab_bar()
	end

	local tab = mod._tabs[mod._active_tab]
	local weapons = tab and tab.weapons or {}

	Imgui.begin_child_window("wss_weapon_list", 0, WIN_H - 150, true)

	for i = 1, #weapons do
		local entry = weapons[i]
		local selected = mod._selected == entry
		local label = loc("ui_weapon_row", entry.display_name or loc("generic_unknown"), format_integer(entry.price)) .. string.format("##wss_weapon_%d", i)

		if Imgui.selectable(label, selected) then
			mod._selected = entry
		end
	end

	Imgui.end_child_window()
	Imgui.spacing()

	if mod._selected then
		Imgui.text_colored(200, 180, 100, 255, loc("ui_selected_weapon", mod._selected.display_name, format_integer(mod._selected.price)))

		if Imgui.button(loc("ui_next_set_stats"), 160, 28) then
			configure_selected_weapon()
		end
	else
		Imgui.text_colored(150, 150, 150, 255, loc("ui_select_weapon_to_continue"))
	end
end

local function draw_configure()
	local entry = mod._selected

	if not entry then
		mod._screen = "select"
		return
	end

	Imgui.text(loc("ui_step_set_targets"))
	Imgui.separator()
	Imgui.text(entry.display_name or loc("generic_unknown_weapon"))
	Imgui.text_colored(200, 180, 100, 255, loc("ui_credits_per_purchase", format_integer(entry.price)))
	Imgui.spacing()

	if #mod._stat_names == 0 then
		Imgui.text_colored(255, 160, 80, 255, loc("ui_no_modifier_stats"))
	else
		local updated_mode = Imgui.checkbox(loc("ui_accept_minimums_or_better"), mod._minimum_or_better)

		if updated_mode ~= mod._minimum_or_better then
			mod._minimum_or_better = updated_mode
		end

		if mod._minimum_or_better then
			Imgui.text_colored(150, 150, 150, 255, loc("ui_minimums_help"))
		else
			Imgui.text_colored(150, 150, 150, 255, loc("ui_exact_help"))
		end

		Imgui.spacing()

		local updated_stat_mode = Imgui.checkbox(loc("ui_check_maximum_stats"), mod._check_maximum_stats)

		if updated_stat_mode ~= mod._check_maximum_stats then
			mod._check_maximum_stats = updated_stat_mode
		end

		if mod._check_maximum_stats then
			Imgui.text_colored(150, 150, 150, 255, loc("ui_check_maximum_stats_help"))
		else
			Imgui.text_colored(150, 150, 150, 255, loc("ui_check_actual_stats_help"))
		end

		Imgui.spacing()

		for i = 1, #mod._stat_names do
			Imgui.text(string.format("%-22s", mod._stat_labels[i] or loc_stat(mod._stat_names[i])))
			Imgui.same_line()
			Imgui.push_item_width(360)

			local value = mod._stat_thresholds[i] or STAT_DEFAULT
			local updated_value = Imgui.slider_int(string.format("##wss_threshold_%d", i), value, STAT_SLIDER_MIN, STAT_MAX)

			Imgui.pop_item_width()

			if updated_value ~= nil then
				mod._stat_thresholds[i] = math.clamp(updated_value, STAT_SLIDER_MIN, STAT_MAX)
			end

			Imgui.same_line()
			Imgui.text(string.format("%d%%", mod._stat_thresholds[i]))
		end
	end

	Imgui.spacing()
	Imgui.separator()
	Imgui.text(loc("ui_buy_amount"))
	Imgui.push_item_width(130)

	local updated_buy_amount = Imgui.input_int("##wss_buy_amount", mod._buy_amount)

	Imgui.pop_item_width()

	if updated_buy_amount ~= nil then
		mod._buy_amount = math.max(math.floor(tonumber(updated_buy_amount) or DEFAULT_BUY_AMOUNT), 1)
	end

	Imgui.same_line()
	Imgui.text(loc("ui_estimated_spend", mod._buy_amount, format_integer(mod._buy_amount * entry.price)))
	Imgui.text_colored(150, 150, 150, 255, loc("ui_one_at_a_time_help"))

	Imgui.spacing()
	local updated_auto_scrap = Imgui.checkbox(loc("ui_auto_scrap"), mod._auto_scrap)

	if updated_auto_scrap ~= mod._auto_scrap then
		mod._auto_scrap = updated_auto_scrap
	end

	if mod._auto_scrap then
		Imgui.text_colored(255, 110, 90, 255, loc("ui_auto_scrap_warning"))
	else
		Imgui.text_colored(150, 150, 150, 255, loc("ui_keep_non_matches"))
	end

	Imgui.spacing()

	if Imgui.button(loc("ui_back"), 90, 28) then
		mod._screen = "select"
		return
	end

	Imgui.same_line()

	if #mod._stat_names > 0 then
		if Imgui.button(loc("ui_start"), 120, 28) then
			start_search()
		end
	else
		Imgui.text_colored(150, 150, 150, 255, loc("ui_no_readable_modifier_stats"))
	end
end

local function draw_processing()
	Imgui.text(loc("ui_step_buying_checking"))
	Imgui.separator()

	local fraction = mod._proc_total > 0 and mod._proc_done / mod._proc_total or 0
	Imgui.progress_bar(fraction, WIN_W - 50, 20, loc("ui_progress_purchased", mod._proc_done, mod._proc_total))
	Imgui.spacing()
	Imgui.text(mod._proc_status or "")
	Imgui.spacing()

	Imgui.begin_child_window("wss_processing_detail", 0, WIN_H - 220, true)

	if mod._proc_cur_text ~= "" then
		Imgui.text(mod._proc_cur_text)
	end

	if mod._proc_best then
		Imgui.spacing()
		Imgui.separator()
		Imgui.text_colored(100, 210, 120, 255, loc(
			"ui_best_so_far",
			mod._proc_best.idx,
			mod._proc_best.passed,
			mod._proc_best.active,
			mod._proc_best.total_value
		))
		Imgui.text(fmt_stats(mod._proc_best.stats, true))
	end

	if #mod._proc_errors > 0 then
		Imgui.spacing()
		Imgui.text_colored(220, 120, 120, 255, loc("ui_errors_recorded", #mod._proc_errors))
	end

	Imgui.end_child_window()
	Imgui.spacing()

	if mod._stop_requested then
		Imgui.text_colored(255, 180, 80, 255, loc("status_stopping_after_operation"))
	elseif Imgui.button(loc("ui_stop_after_current"), 210, 28) then
		mod._stop_requested = true
		mod._proc_status = loc("status_stopping_after_operation")
	end
end

local function draw_done()
	local header = mod._done_header or loc("ui_done")

	if mod._proc_match then
		Imgui.text_colored(100, 255, 120, 255, header)
	else
		Imgui.text(header)
	end

	Imgui.separator()
	Imgui.begin_child_window("wss_done_body", 0, WIN_H - 150, true)
	Imgui.text(mod._done_body or "")
	Imgui.end_child_window()
	Imgui.spacing()

	if Imgui.button(loc("ui_new_search"), 110, 28) then
		mod._screen = "select"
		mod._selected = nil
	end

	Imgui.same_line()

	if Imgui.button(loc("ui_close"), 90, 28) then
		close_ui()
	end
end

local first_open = true

local function draw_window()
	if first_open then
		Imgui.set_next_window_size(WIN_W, WIN_H)
		Imgui.set_next_window_pos(70, 70)
		first_open = false
	end

	local _, do_close = Imgui.begin_window(loc("mod_name"), "horizontal_scrollbar")

	if do_close then
		request_close()
		Imgui.end_window()
		return
	end

	local screen = mod._screen

	if screen == "loading" then
		draw_loading()
	elseif screen == "error" then
		draw_error()
	elseif screen == "empty" then
		draw_empty()
	elseif screen == "select" then
		draw_select()
	elseif screen == "configure" then
		draw_configure()
	elseif screen == "processing" then
		draw_processing()
	elseif screen == "done" then
		draw_done()
	end

	Imgui.end_window()
end

local function open_ui()
	if mod._is_open then
		return
	end

	if not rawget(_G, "Imgui") or not Imgui.open_imgui then
		mod:error(loc("error_imgui_unavailable"))
		return
	end

	if Managers.input and not Managers.input:cursor_active() then
		Managers.input:push_cursor("WeaponStatSeeker")
		mod._pushed_cursor = true
	end

	mod._is_open = true
	first_open = true
	Imgui.open_imgui()
	load_store()
end

mod.open_ui = open_ui
mod.close_ui = close_ui

mod.on_setting_changed = function(setting_id)
	if setting_id == "wss_open_ui_checkbox" and mod:get(setting_id) then
		open_ui()
	end
end

mod.on_disabled = function()
	if mod._is_open then
		request_close()
	end
end

mod.on_unload = function()
	if mod._is_open then
		close_ui()
	end
end

mod.update = function(dt)
	if mod._is_open then
		draw_window()
	end
end
