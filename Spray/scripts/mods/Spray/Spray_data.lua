local mod = get_mod("Spray")
local files = mod:io_dofile("Spray/scripts/mods/Spray/files")

-- Dmf keeps this table and an open menu draws straight from it, so a rescan refills it in place
local image_options = { localize = false }

mod.image_options = image_options

local function add_option(text, value)
	local index = #image_options + 1

	-- display_name and id are what dmf adds when it builds the menu, an open menu needs them on new entries too
	image_options[index] = { text = text, value = value, display_name = text, id = index - 1 }
end

function mod.fill_image_options()
	for i = #image_options, 1, -1 do
		image_options[i] = nil
	end

	add_option("None", "")

	for _, file in ipairs(files.list("../mods/Spray/sprays", ".png")) do
		add_option(file.name:sub(1, -5), file.name)
	end

	-- a dropdown needs two entries
	if #image_options < 2 then
		add_option("-", "-")
	end
end

mod.fill_image_options()

local mod_data = {
	name = mod:localize("mod_name"),
	description = mod:localize("mod_description"),
	is_togglable = true,
}

mod_data.options = {
	widgets = {
		{
			setting_id = "image",
			type = "dropdown",
			default_value = "",
			options = image_options,
		},
		{
			setting_id = "rescan",
			type = "button",
			button_text = "rescan_button",
			function_name = "rescan",
		},
		{
			setting_id = "spray_key",
			type = "keybind",
			default_value = {},
			keybind_trigger = "pressed",
			keybind_type = "function_call",
			function_name = "spray",
		},
		{
			setting_id = "size",
			type = "numeric",
			default_value = 1,
			range = { 0.5, 2 },
			decimals_number = 1,
		},
		{
			setting_id = "others_size",
			type = "numeric",
			default_value = 100,
			range = { 10, 500 },
			unit_text = "percent",
		},
		{
			setting_id = "max_sprays",
			type = "numeric",
			default_value = 4,
			range = { 1, 8 },
		},
		{
			setting_id = "show_others",
			type = "checkbox",
			default_value = true,
		},
		{
			setting_id = "play_sound",
			type = "checkbox",
			default_value = true,
		},
	},
}

return mod_data
