return function(steam)
    -- platform lookups open a backend presence stream, so each account is resolved once and kept
    local resolved = {}

    local function steam_key(info, account_id)
        local key = resolved[account_id]

        if key == nil then
            local platform = info:platform()

            if platform == "steam" then
                key = steam.key(info:platform_user_id())
            elseif platform ~= "" and platform ~= "Unknown" then
                key = false
            end

            resolved[account_id] = key
        end

        return key
    end

    local function add(found, own_key, social, account_id, name, in_party)
        if not account_id then
            return
        end

        local info = social:get_player_info_by_account_id(account_id)

        if info:is_blocked() then
            return
        end

        local key = steam_key(info, account_id)

        if not key or key == own_key then
            return
        end

        local entry = found[key]

        if not entry then
            entry = {
                steam_id = key,
                account_id = account_id,
                in_party = false,
                in_game = false,
            }
            found[key] = entry
        end

        entry.name = name

        if in_party then
            entry.in_party = true
        else
            entry.in_game = true
        end
    end

    return function(own_key)
        local found = {}
        local social = Managers.data_service and Managers.data_service.social

        if not social then
            return found
        end

        local party = Managers.party_immaterium

        if party then
            local members = party:other_members()

            for i = 1, #members do
                local member = members[i]

                add(found, own_key, social, member:account_id(), member:name(), true)
            end
        end

        local players = Managers.player and Managers.player:human_players()

        if players then
            for _, player in pairs(players) do
                add(found, own_key, social, player:account_id(), player:name(), false)
            end
        end

        return found
    end
end
