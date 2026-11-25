return {
	run = function()
		fassert(rawget(_G, "new_mod"), "`Astropath` encountered an error loading the Darktide Mod Framework.")

		new_mod("Astropath", {
			mod_script       = "Astropath/scripts/mods/Astropath/Astropath",
			mod_data         = "Astropath/scripts/mods/Astropath/Astropath_data",
			mod_localization = "Astropath/scripts/mods/Astropath/Astropath_localization",
		})
	end,
	packages = {},
}
