return {
	run = function()
		fassert(rawget(_G, "new_mod"), "`WeaponStatSeeker` encountered an error loading the Darktide Mod Framework.")

		new_mod("WeaponStatSeeker", {
			mod_script       = "WeaponStatSeeker/scripts/mods/WeaponStatSeeker/WeaponStatSeeker",
			mod_data         = "WeaponStatSeeker/scripts/mods/WeaponStatSeeker/WeaponStatSeeker_data",
			mod_localization = "WeaponStatSeeker/scripts/mods/WeaponStatSeeker/WeaponStatSeeker_localization",
		})
	end,
	packages = {},
}

