return {
	run = function()
		fassert(rawget(_G, "new_mod"), "`TF2ExampleMod` encountered an error loading the Darktide Mod Framework.")

		new_mod("TF2ExampleMod", {
			mod_script       = "TF2ExampleMod/scripts/mods/TF2ExampleMod/TF2ExampleMod",
			mod_data         = "TF2ExampleMod/scripts/mods/TF2ExampleMod/TF2ExampleMod_data",
			mod_localization = "TF2ExampleMod/scripts/mods/TF2ExampleMod/TF2ExampleMod_localization",
		})
	end,
	require = { "CustomAssets" },
	load_after = { "CustomAssets" },
	packages = {},
}
