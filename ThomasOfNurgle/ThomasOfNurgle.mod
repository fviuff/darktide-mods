return {
	run = function()
		fassert(rawget(_G, "new_mod"), "`ThomasOfNurgle` encountered an error loading the Darktide Mod Framework.")

		new_mod("ThomasOfNurgle", {
			mod_script       = "ThomasOfNurgle/scripts/mods/ThomasOfNurgle/ThomasOfNurgle",
			mod_data         = "ThomasOfNurgle/scripts/mods/ThomasOfNurgle/ThomasOfNurgle_data",
			mod_localization = "ThomasOfNurgle/scripts/mods/ThomasOfNurgle/ThomasOfNurgle_localization",
		})
	end,
	require = { "CustomAssets" },
	load_after = { "CustomAssets" },
	packages = {},
}
