return {
	run = function()
		fassert(rawget(_G, "new_mod"), "`BloodStains` encountered an error loading the Darktide Mod Framework.")

		new_mod("BloodStains", {
			mod_script       = "BloodStains/scripts/mods/BloodStains/BloodStains",
			mod_data         = "BloodStains/scripts/mods/BloodStains/BloodStains_data",
			mod_localization = "BloodStains/scripts/mods/BloodStains/BloodStains_localization",
		})
	end,
	packages = {},
}
