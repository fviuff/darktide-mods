local mod = get_mod("WeaponStatSeeker")

local MasterItems = mod:original_require("scripts/backend/master_items")
local WeaponStats = mod:original_require("scripts/utilities/weapon_stats")
local ItemUtils = mod:original_require("scripts/utilities/items")
local WeaponTemplates = mod:original_require("scripts/settings/equipment/weapon_templates/weapon_templates")
local WeaponPatterns = mod:original_require("scripts/settings/ui/ui_weapon_pattern_settings")

local STAT_MIN = 0
local STAT_MAX = math.floor(ItemUtils.get_max_weapon_preview() * 100 + 0.5)
local STAT_DEFAULT = 60
local MAX_EXPERTISE = ItemUtils.max_expertise_level()

local CURSOR_ID = "WeaponStatSeeker"
local WINDOW_WIDTH = 900
local WINDOW_HEIGHT = 640

local COLOR_HINT = { 150, 150, 150, 255 }
local COLOR_PRICE = { 200, 180, 100, 255 }
local COLOR_WARNING = { 255, 180, 80, 255 }
local COLOR_NO_STATS = { 255, 160, 80, 255 }
local COLOR_DANGER = { 255, 110, 90, 255 }
local COLOR_ERROR = { 255, 100, 100, 255 }
local COLOR_ERROR_COUNT = { 220, 120, 120, 255 }
local COLOR_BEST = { 100, 210, 120, 255 }
local COLOR_MATCH = { 100, 255, 120, 255 }

local ui = {
	is_open = false,
	pushed_cursor = false,
	place_window = false,
	screen = "loading",
	error_text = "",
	tabs = {},
	active_tab = 1,
	selected = nil,
	brunt_request_id = 0,
}

local options = {
	buy_amount = 20,
	minimum_or_better = true,
	check_maximum_stats = true,
	auto_scrap = false,
}

local criteria = {}

local search = {
	running = false,
}

local stat_labels = {}
local stat_names_by_pattern = {}

local function loc(key, ...)
	return mod:localize(key, ...)
end

local function error_to_string(err)
	return type(err) == "table" and table.tostring(err) or tostring(err)
end

local function get_service(name)
	local data_service = Managers.data_service

	return data_service and data_service[name]
end

local function start_request(service, method, ...)
	local ok, promise = pcall(service[method], service, ...)

	return ok and promise or nil
end

-- Stats

local function stat_label(display_name)
	local label = stat_labels[display_name]

	if label then
		return label
	end

	local ok, text = pcall(Localize, display_name)

	if not ok or not text or text == "" or text == display_name then
		text = display_name
			:gsub("^loc_stats_display_", "")
			:gsub("_stat$", "")
			:gsub("_", " ")
			:gsub("^%l", string.upper)
	end

	stat_labels[display_name] = text

	return text
end

local function unique_display_names(stats)
	local names = {}
	local seen = {}

	for _, stat in pairs(stats) do
		local name = stat.display_name

		if name and not seen[name] then
			seen[name] = true
			names[#names + 1] = name
		end
	end

	return names
end

local function find_stat_names(item, pattern)
	local pattern_settings = WeaponPatterns[pattern]
	local marks = pattern_settings and pattern_settings.marks or {}

	for i = 1, #marks do
		local template = WeaponTemplates[marks[i].name]
		local names = unique_display_names(template and template.base_stats or {})

		if #names > 0 then
			return names
		end
	end

	for template_name, template in pairs(WeaponTemplates) do
		if template.base_stats and string.find(template_name, pattern, 1, true) then
			local names = unique_display_names(template.base_stats)

			if #names > 0 then
				return names
			end
		end
	end

	local ok, names = pcall(function()
		return unique_display_names(WeaponStats:new(item):get_comparing_stats())
	end)

	return ok and names or {}
end

local function get_stat_names(item)
	local pattern = item.parent_pattern or item.name
	local names = stat_names_by_pattern[pattern]

	if names then
		return names
	end

	names = find_stat_names(item, pattern)

	table.sort(names, function(a, b)
		return stat_label(a) < stat_label(b)
	end)

	if #names > 0 then
		stat_names_by_pattern[pattern] = names
	end

	return names
end

local function read_stats(item)
	local comparing_stats = WeaponStats:new(item):get_comparing_stats()
	local values = {}

	if options.check_maximum_stats then
		local max_stats = ItemUtils.preview_stats_change(item, MAX_EXPERTISE, comparing_stats)

		for display_name, stat in pairs(max_stats) do
			values[display_name] = stat.value
		end
	else
		for i = 1, #comparing_stats do
			local stat = comparing_stats[i]

			values[stat.display_name] = math.floor(stat.fraction * 100 + 0.5)
		end
	end

	return values
end

local function evaluate_stats(item)
	local ok, values = pcall(read_stats, item)

	if not ok then
		return nil, error_to_string(values)
	end

	if not next(values) then
		return nil, loc("error_stats_empty")
	end

	for i = 1, #criteria do
		local name = criteria[i].name

		if not values[name] then
			return nil, loc("error_stat_missing", name)
		end
	end

	return values
end

local function meets_target(value, target)
	return value == target or options.minimum_or_better and value > target
end

local function rate_stats(values, idx)
	local passed = 0
	local deficit = 0
	local total = 0

	for i = 1, #criteria do
		local criterion = criteria[i]
		local value = values[criterion.name]

		total = total + value

		if meets_target(value, criterion.target) then
			passed = passed + 1
		else
			deficit = deficit + math.abs(criterion.target - value)
		end
	end

	return {
		idx = idx,
		values = values,
		passed = passed,
		deficit = deficit,
		total = total,
	}
end

local function is_better_roll(roll, best)
	if not best then
		return true
	end

	if roll.passed ~= best.passed then
		return roll.passed > best.passed
	end

	if roll.deficit ~= best.deficit then
		return roll.deficit < best.deficit
	end

	return roll.total > best.total
end

local function format_stats(values)
	local lines = {}
	local missed_key = options.minimum_or_better and "stat_suffix_need" or "stat_suffix_target"

	for i = 1, #criteria do
		local criterion = criteria[i]
		local value = values[criterion.name]
		local suffix = meets_target(value, criterion.target) and loc("stat_suffix_ok") or loc(missed_key, criterion.target)

		lines[i] = loc("stat_row", criterion.label, value, suffix)
	end

	return table.concat(lines, "\n")
end

-- Brunt

local function item_display_name(item, fallback)
	local ok, name = pcall(ItemUtils.weapon_card_display_name, item)

	if ok and name and name ~= "" and name ~= "n/a" then
		return name
	end

	if item.display_name then
		ok, name = pcall(Localize, item.display_name)

		if ok and name and name ~= "" then
			return name
		end
	end

	return fallback
end

local function offer_price(offer)
	local amount = offer.price and offer.price.amount

	return amount and tonumber(amount.discounted_price or amount.amount) or 0
end

local function offer_item_id(offer)
	local description = offer.description
	local loot_choices = description and description.lootChoices

	return loot_choices and loot_choices[1] or description and description.id
end

local function sort_by_display_name(a, b)
	return string.lower(a.display_name) < string.lower(b.display_name)
end

local function build_tabs(offers)
	local all_items = MasterItems.get_cached()
	local melee = { name = loc("tab_melee"), weapons = {}, seen = {} }
	local ranged = { name = loc("tab_ranged"), weapons = {}, seen = {} }
	local tabs_by_slot = {
		slot_primary = melee,
		slot_secondary = ranged,
	}

	for i = 1, #offers do
		local offer = offers[i]
		local item_id = offer_item_id(offer)
		local item = item_id and item_id ~= "random-item" and all_items[item_id]
		local slot = item and item.slots and item.slots[1]
		local tab = slot and tabs_by_slot[slot]

		if tab then
			local pattern = item.parent_pattern or item_id

			if not tab.seen[pattern] then
				tab.seen[pattern] = true
				tab.weapons[#tab.weapons + 1] = {
					item = item,
					offer = offer,
					price = offer_price(offer),
					display_name = item_display_name(item, item_id),
				}
			end
		end
	end

	local tabs = {}

	for _, tab in ipairs({ melee, ranged }) do
		if #tab.weapons > 0 then
			table.sort(tab.weapons, sort_by_display_name)

			tabs[#tabs + 1] = tab
		end
	end

	return tabs
end

local function show_error(text)
	ui.screen = "error"
	ui.error_text = text
end

local function load_brunt()
	ui.screen = "loading"
	ui.tabs = {}
	ui.selected = nil
	ui.brunt_request_id = ui.brunt_request_id + 1

	local request_id = ui.brunt_request_id
	local store_service = get_service("store")

	if not store_service then
		show_error(loc("error_brunt_not_loaded"))

		return
	end

	local promise = start_request(store_service, "get_credits_goods_store", true)

	if not promise then
		show_error(loc("error_brunt_not_loaded"))

		return
	end

	local function is_outdated()
		return not ui.is_open or request_id ~= ui.brunt_request_id
	end

	promise:next(function(data)
		if is_outdated() then
			return
		end

		local ok, tabs = pcall(build_tabs, data and data.offers or {})

		if not ok then
			show_error(loc("error_brunt_data", error_to_string(tabs)))
		elseif #tabs == 0 then
			ui.screen = "empty"
		else
			ui.tabs = tabs
			ui.active_tab = math.clamp(ui.active_tab, 1, #tabs)
			ui.screen = "select"
		end
	end):catch(function(err)
		if not is_outdated() then
			show_error(loc("error_brunt_load", error_to_string(err)))
		end
	end)
end

-- Search

local buy_weapon
local close_ui

local function add_error(key, ...)
	search.errors[#search.errors + 1] = loc(key, ...)
end

local function result_text()
	local parts = {
		loc("result_summary", search.purchased, search.scrapped, math.max(search.purchased - search.scrapped, 0), #search.errors),
	}

	local function add(text)
		parts[#parts + 1] = text
	end

	local best = search.best

	if search.match then
		add(loc("result_matched_header"))
		add(format_stats(search.match))
	elseif best then
		add(loc("result_best_non_matching", best.idx, best.passed, #criteria))
		add(format_stats(best.values))
	else
		add(loc("result_no_evaluation"))
	end

	if #search.errors > 0 then
		add(loc("result_errors_header"))
		add(table.concat(search.errors, "\n"))
	end

	return table.concat(parts)
end

local function finish_search(reason)
	search.running = false
	search.result_header = reason
	search.result_body = result_text()
	ui.screen = "done"

	if search.close_when_stopped then
		close_ui()
	end
end

local function fail_search(error_key, ...)
	add_error(error_key, ...)
	finish_search(loc("reason_failed"))
end

local function continue_search(idx)
	if search.running then
		buy_weapon(idx + 1)
	end
end

local function scrap_weapon(gear_id, idx)
	local gear_service = get_service("gear")

	if not gear_service then
		fail_search("error_scrap_not_started", idx)

		return
	end

	search.status = loc("status_scrapping_purchase", idx)

	local promise = start_request(gear_service, "delete_gear", gear_id)

	if not promise then
		fail_search("error_scrap_not_started", idx)

		return
	end

	promise:next(function()
		search.scrapped = search.scrapped + 1
		pcall(ItemUtils.unmark_item_id_as_new, gear_id)
		continue_search(idx)
	end):catch(function(err)
		fail_search("error_scrap_failed", idx, error_to_string(err))
	end)
end

local function evaluate_weapon(item, gear_id, idx)
	local values, stats_error = evaluate_stats(item)

	if not values then
		fail_search("error_stats_failed", idx, stats_error)

		return
	end

	search.last_roll_text = loc("status_purchase_stats", idx, format_stats(values))

	local roll = rate_stats(values, idx)

	if is_better_roll(roll, search.best) then
		search.best = roll
	end

	if roll.passed == #criteria then
		local ok, err = pcall(ItemUtils.set_item_id_as_favorite, gear_id, true)

		if not ok then
			add_error("error_favorite_failed", idx, error_to_string(err))
		end

		search.match = values
		finish_search(loc("reason_match", idx))
	elseif options.auto_scrap then
		scrap_weapon(gear_id, idx)
	else
		continue_search(idx)
	end
end

local function evaluate_from_inventory(gear_id, idx)
	local player = Managers.player and Managers.player:local_player(1)

	if not player then
		fail_search("error_no_player", idx)

		return
	end

	local gear_service = get_service("gear")

	if not gear_service then
		fail_search("error_inventory_not_loaded", idx)

		return
	end

	local promise = start_request(gear_service, "fetch_inventory", player:character_id())

	if not promise then
		fail_search("error_inventory_not_loaded", idx)

		return
	end

	promise:next(function(items)
		if not search.running then
			return
		end

		local item = items and items[gear_id]

		if item then
			evaluate_weapon(item, gear_id, idx)
		else
			fail_search("error_item_not_found", idx)
		end
	end):catch(function(err)
		if search.running then
			fail_search("error_inventory_failed", idx, error_to_string(err))
		end
	end)
end

buy_weapon = function(idx)
	if search.stop_requested then
		finish_search(loc("reason_stopped_by_user"))

		return
	end

	if idx > search.total then
		finish_search(loc("reason_buy_amount_complete"))

		return
	end

	local store_service = get_service("store")

	if not store_service then
		fail_search("error_purchase_not_started", idx)

		return
	end

	search.status = loc("status_purchasing_weapon", idx, search.total, search.scrapped, #search.errors)

	local promise = start_request(store_service, "purchase_item", ui.selected.offer)

	if not promise then
		fail_search("error_purchase_not_started", idx)

		return
	end

	promise:next(function(result)
		if not search.running then
			return
		end

		search.purchased = search.purchased + 1

		local gear = result and result.items and result.items[1]
		local gear_id = gear and gear.uuid

		if not gear_id then
			fail_search("error_purchase_no_item", idx)

			return
		end

		local ok, item = pcall(MasterItems.get_item_instance, gear, gear_id)

		if ok and item then
			evaluate_weapon(item, gear_id, idx)
		else
			evaluate_from_inventory(gear_id, idx)
		end
	end):catch(function(err)
		if search.running then
			fail_search("error_purchase_failed", idx, error_to_string(err))
		end
	end)
end

local function start_search()
	search = {
		running = true,
		stop_requested = false,
		close_when_stopped = false,
		total = options.buy_amount,
		purchased = 0,
		scrapped = 0,
		errors = {},
		best = nil,
		match = nil,
		status = "",
		last_roll_text = "",
		result_header = "",
		result_body = "",
	}
	ui.screen = "processing"

	buy_weapon(1)
end

local function request_stop()
	search.stop_requested = true
	search.status = loc("status_stopping_after_operation")
end

-- Window

close_ui = function()
	ui.brunt_request_id = ui.brunt_request_id + 1
	ui.is_open = false
	search.running = false

	if ui.pushed_cursor then
		ui.pushed_cursor = false

		if Managers.input then
			pcall(Managers.input.pop_cursor, Managers.input, CURSOR_ID)
		end
	end

	Imgui.close_imgui()
end

local function request_close()
	if search.running then
		search.close_when_stopped = true
		request_stop()
	else
		close_ui()
	end
end

local function configure_selected_weapon()
	local names = get_stat_names(ui.selected.item)

	criteria = {}

	for i = 1, #names do
		criteria[i] = {
			name = names[i],
			label = stat_label(names[i]),
			target = STAT_DEFAULT,
		}
	end

	options.minimum_or_better = true
	ui.screen = "configure"
end

local function colored_text(color, text)
	Imgui.text_colored(color[1], color[2], color[3], color[4], text)
end

local function draw_loading()
	Imgui.spacing()
	Imgui.text(loc("ui_loading_catalogue"))
end

local function draw_error()
	Imgui.spacing()
	colored_text(COLOR_ERROR, ui.error_text)
	Imgui.spacing()
	colored_text(COLOR_HINT, loc("ui_reopen"))
end

local function draw_empty()
	Imgui.spacing()
	Imgui.text(loc("ui_no_purchasable_weapons"))
end

local function draw_tab_bar()
	if not Imgui.begin_tab_bar("wss_tabs") then
		return
	end

	for i = 1, #ui.tabs do
		if Imgui.begin_tab_item(string.format("%s##wss_tab_%d", ui.tabs[i].name, i)) then
			if ui.active_tab ~= i then
				ui.active_tab = i
				ui.selected = nil
			end

			Imgui.end_tab_item()
		end
	end

	Imgui.end_tab_bar()
end

local function draw_select()
	Imgui.text(loc("ui_step_select_weapon_type"))
	Imgui.separator()
	draw_tab_bar()

	local weapons = ui.tabs[ui.active_tab].weapons

	Imgui.begin_child_window("wss_weapon_list", 0, WINDOW_HEIGHT - 150, true)

	for i = 1, #weapons do
		local weapon = weapons[i]
		local label = string.format("%s##wss_weapon_%d", loc("ui_weapon_row", weapon.display_name, weapon.price), i)

		if Imgui.selectable(label, ui.selected == weapon) then
			ui.selected = weapon
		end
	end

	Imgui.end_child_window()
	Imgui.spacing()

	local selected = ui.selected

	if not selected then
		colored_text(COLOR_HINT, loc("ui_select_weapon_to_continue"))

		return
	end

	colored_text(COLOR_PRICE, loc("ui_selected_weapon", selected.display_name, selected.price))

	if Imgui.button(loc("ui_next_set_stats"), 160, 28) then
		configure_selected_weapon()
	end
end

local function draw_criteria()
	options.minimum_or_better = Imgui.checkbox(loc("ui_accept_minimums_or_better"), options.minimum_or_better)
	colored_text(COLOR_HINT, loc(options.minimum_or_better and "ui_minimums_help" or "ui_exact_help"))
	Imgui.spacing()

	options.check_maximum_stats = Imgui.checkbox(loc("ui_check_maximum_stats"), options.check_maximum_stats)
	colored_text(COLOR_HINT, loc(options.check_maximum_stats and "ui_check_maximum_stats_help" or "ui_check_actual_stats_help"))
	Imgui.spacing()

	for i = 1, #criteria do
		local criterion = criteria[i]

		Imgui.text(string.format("%-22s", criterion.label))
		Imgui.same_line()
		Imgui.push_item_width(360)

		local target = Imgui.slider_int(string.format("##wss_threshold_%d", i), criterion.target, STAT_MIN, STAT_MAX)

		Imgui.pop_item_width()

		criterion.target = math.clamp(target or criterion.target, STAT_MIN, STAT_MAX)

		Imgui.same_line()
		Imgui.text(string.format("%d%%", criterion.target))
	end
end

local function draw_purchase_options(price)
	Imgui.text(loc("ui_buy_amount"))
	Imgui.push_item_width(130)

	local buy_amount = Imgui.input_int("##wss_buy_amount", options.buy_amount)

	Imgui.pop_item_width()

	options.buy_amount = math.max(buy_amount or options.buy_amount, 1)

	Imgui.same_line()
	Imgui.text(loc("ui_estimated_spend", options.buy_amount, options.buy_amount * price))
	Imgui.spacing()

	options.auto_scrap = Imgui.checkbox(loc("ui_auto_scrap"), options.auto_scrap)

	if options.auto_scrap then
		colored_text(COLOR_DANGER, loc("ui_auto_scrap_warning"))
	else
		colored_text(COLOR_HINT, loc("ui_keep_non_matches"))
	end
end

local function draw_configure()
	local selected = ui.selected
	local has_criteria = #criteria > 0

	Imgui.text(loc("ui_step_set_targets"))
	Imgui.separator()
	Imgui.text(selected.display_name)
	colored_text(COLOR_PRICE, loc("ui_credits_per_purchase", selected.price))
	Imgui.spacing()

	if has_criteria then
		draw_criteria()
	else
		colored_text(COLOR_NO_STATS, loc("ui_no_modifier_stats"))
	end

	Imgui.spacing()
	Imgui.separator()
	draw_purchase_options(selected.price)
	Imgui.spacing()

	if Imgui.button(loc("ui_back"), 90, 28) then
		ui.screen = "select"

		return
	end

	if has_criteria then
		Imgui.same_line()

		if Imgui.button(loc("ui_start"), 120, 28) then
			start_search()
		end
	end
end

local function draw_processing()
	Imgui.text(loc("ui_step_buying_checking"))
	Imgui.separator()
	Imgui.progress_bar(search.purchased / search.total, WINDOW_WIDTH - 50, 20, loc("ui_progress_purchased", search.purchased, search.total))
	Imgui.spacing()
	Imgui.text(search.status)
	Imgui.spacing()

	Imgui.begin_child_window("wss_processing_detail", 0, WINDOW_HEIGHT - 220, true)

	if search.last_roll_text ~= "" then
		Imgui.text(search.last_roll_text)
	end

	local best = search.best

	if best then
		Imgui.spacing()
		Imgui.separator()
		colored_text(COLOR_BEST, loc("ui_best_so_far", best.idx, best.passed, #criteria, best.total))
		Imgui.text(format_stats(best.values))
	end

	if #search.errors > 0 then
		Imgui.spacing()
		colored_text(COLOR_ERROR_COUNT, loc("ui_errors_recorded", #search.errors))
	end

	Imgui.end_child_window()
	Imgui.spacing()

	if search.stop_requested then
		colored_text(COLOR_WARNING, loc("status_stopping_after_operation"))
	elseif Imgui.button(loc("ui_stop_after_current"), 210, 28) then
		request_stop()
	end
end

local function draw_done()
	if search.match then
		colored_text(COLOR_MATCH, search.result_header)
	else
		Imgui.text(search.result_header)
	end

	Imgui.separator()
	Imgui.begin_child_window("wss_done_body", 0, WINDOW_HEIGHT - 150, true)
	Imgui.text(search.result_body)
	Imgui.end_child_window()
	Imgui.spacing()

	if Imgui.button(loc("ui_new_search"), 110, 28) then
		ui.screen = "select"
		ui.selected = nil
	end

	Imgui.same_line()

	if Imgui.button(loc("ui_close"), 90, 28) then
		close_ui()
	end
end

local draw_screen = {
	loading = draw_loading,
	error = draw_error,
	empty = draw_empty,
	select = draw_select,
	configure = draw_configure,
	processing = draw_processing,
	done = draw_done,
}

local function draw_window()
	if ui.place_window then
		Imgui.set_next_window_size(WINDOW_WIDTH, WINDOW_HEIGHT)
		Imgui.set_next_window_pos(70, 70)

		ui.place_window = false
	end

	local _, do_close = Imgui.begin_window(loc("mod_name"), "horizontal_scrollbar")

	if do_close then
		request_close()
	else
		draw_screen[ui.screen]()
	end

	Imgui.end_window()
end

mod.open_ui = function()
	if ui.is_open then
		return
	end

	if not rawget(_G, "Imgui") then
		mod:error(loc("error_imgui_unavailable"))

		return
	end

	if Managers.input and not Managers.input:cursor_active() then
		Managers.input:push_cursor(CURSOR_ID)

		ui.pushed_cursor = true
	end

	ui.is_open = true
	ui.place_window = true

	Imgui.open_imgui()
	load_brunt()
end

mod.on_disabled = function()
	if ui.is_open then
		request_close()
	end
end

mod.on_unload = function()
	if ui.is_open then
		close_ui()
	end
end

mod.update = function()
	if ui.is_open then
		draw_window()
	end
end
