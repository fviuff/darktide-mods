local mod = get_mod("BloodStains")

local mod_data = {
	name = mod:localize("mod_name"),
	description = mod:localize("mod_description"),
	is_togglable = true,
}

mod_data.options = {
	widgets = {
		{
			setting_id = "replay_length",
			type = "numeric",
			default_value = 8,
			range = { 3, 12 },
		},
		{
			setting_id = "max_stains",
			type = "numeric",
			default_value = 5,
			range = { 1, 200 },
		},
		{
			setting_id = "knockdowns",
			type = "checkbox",
			default_value = false,
		},
		{
			setting_id = "stack_ghosts",
			type = "checkbox",
			default_value = false,
		},
	},
}

return mod_data
