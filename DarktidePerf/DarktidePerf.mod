return {
	run = function()
		fassert(rawget(_G, "new_mod"), "`DarktidePerf` encountered an error loading the Darktide Mod Framework.")

		new_mod("DarktidePerf", {
			mod_script       = "DarktidePerf/scripts/mods/DarktidePerf/DarktidePerf",
			mod_data         = "DarktidePerf/scripts/mods/DarktidePerf/DarktidePerf_data",
			mod_localization = "DarktidePerf/scripts/mods/DarktidePerf/DarktidePerf_localization",
		})
	end,
	packages = {},
}
