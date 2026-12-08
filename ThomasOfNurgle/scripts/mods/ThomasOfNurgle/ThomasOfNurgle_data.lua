local mod = get_mod("ThomasOfNurgle")

return {
	name = "ThomasOfNurgle",
	description = mod:localize("mod_description"),
	is_togglable = true,
	options = {
		widgets = {
			{
				setting_id = "show_weakspot",
				type = "checkbox",
				default_value = true,
			},
		},
	},
}
