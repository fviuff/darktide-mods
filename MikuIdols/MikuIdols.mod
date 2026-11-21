return {
	run = function()
		fassert(rawget(_G, "new_mod"), "`MikuIdols` encountered an error loading the Darktide Mod Framework.")

		new_mod("MikuIdols", {
			mod_script       = "MikuIdols/scripts/mods/MikuIdols/MikuIdols",
			mod_data         = "MikuIdols/scripts/mods/MikuIdols/MikuIdols_data",
			mod_localization = "MikuIdols/scripts/mods/MikuIdols/MikuIdols_localization",
		})
	end,
	require = { "CustomAssets" },
	load_after = { "CustomAssets" },
	packages = {},
}
