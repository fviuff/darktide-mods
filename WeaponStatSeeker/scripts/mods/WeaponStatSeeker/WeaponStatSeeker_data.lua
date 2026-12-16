local mod = get_mod("WeaponStatSeeker")

return {
	name = mod:localize("mod_name"),
	description = mod:localize("mod_description"),
	is_togglable = true,
	options = {
		widgets = {
			{
				setting_id = "wss_open_ui_button",
				type = "button",
				button_text = "open",
				function_name = "open_ui",
			},
			{
				setting_id = "wss_open_ui",
				type = "keybind",
				default_value = {},
				keybind_trigger = "pressed",
				keybind_type = "function_call",
				function_name = "open_ui",
			},
		},
	},
}
