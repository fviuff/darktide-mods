local mod = get_mod("DarktidePerf")

local mod_data = {
	name = mod:localize("mod_name"),
	description = mod:localize("mod_description"),
	is_togglable = false,
}

mod_data.options = {
	widgets = {
		{ setting_id = "stall_warnings", type = "checkbox", default_value = true },
		{ setting_id = "instancer_diagnostics", type = "checkbox", default_value = true },
		{ setting_id = "engine_waits", type = "checkbox", default_value = true },
		{ setting_id = "allocator", type = "checkbox", default_value = true },
		{ setting_id = "deprecation_warnings", type = "checkbox", default_value = true },	},
}

return mod_data
