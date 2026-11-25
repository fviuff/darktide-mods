return {
	run = function()
		fassert(rawget(_G, "new_mod"), "`Spray` encountered an error loading the Darktide Mod Framework.")

		new_mod("Spray", {
			mod_script       = "Spray/scripts/mods/Spray/Spray",
			mod_data         = "Spray/scripts/mods/Spray/Spray_data",
			mod_localization = "Spray/scripts/mods/Spray/Spray_localization",
		})
	end,
	load_after = { "Astropath", "CustomAssets" },
	require = { "CustomAssets" },
	packages = {},
}
