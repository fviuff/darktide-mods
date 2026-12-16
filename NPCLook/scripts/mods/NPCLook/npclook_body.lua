local PlayerCharacterBody = require("scripts/utilities/player_character_body")

local Body = {}

local PROFILE_FIELDS = {
    male = { gender = "male", body_build = "standard" },
    female = { gender = "female", body_build = "standard" },
    muscular = { gender = "female", body_build = "muscular" },
}

function Body.normalize(value)
    return PROFILE_FIELDS[value] and value or nil
end

-- The game only has a muscular gear deform for dauntless, other archetypes get the nearest female one
function Body.wrap_deform_item_name(archetype, body_type)
    local fields = PROFILE_FIELDS[body_type]

    if not fields then
        return nil
    end

    return PlayerCharacterBody.body_wrap_deform_item_name({
        archetype = archetype,
        gender = fields.gender,
        body_build = fields.body_build,
    }) or body_type == "muscular" and PlayerCharacterBody.body_wrap_deform_item_name({
        archetype = archetype,
        gender = "female",
        body_build = "standard",
    }) or nil
end

-- Every archetype with body types has a muscular deform
function Body.available(archetype)
    return Body.wrap_deform_item_name(archetype, "muscular") ~= nil
end

return Body
