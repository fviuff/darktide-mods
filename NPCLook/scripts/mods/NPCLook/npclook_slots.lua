local mod = get_mod("NPCLook")
local PlayerCharacterConstants = require("scripts/settings/player_character/player_character_constants")
local ItemSlotSettings = require("scripts/settings/item/item_slot_settings")

local SLOT_CONFIG = PlayerCharacterConstants.slot_configuration

local Slots = {
    ORDER = {},
    LABELS = {},
}

local PREFERRED_ORDER = {
    "slot_gear_head",
    "slot_body_face",
    "slot_body_hair",
    "slot_body_hair_color",
    "slot_body_hair_color_secondary",
    "slot_body_face_hair",
    "slot_body_face_hair_color",
    "slot_body_face_tattoo",
    "slot_body_face_scar",
    "slot_body_face_makeup",
    "slot_body_eye_color",
    "slot_body_eye_color_secondary",
    "slot_body_skin_color",
    "slot_body_skin_color_secondary",
    "slot_body_skin_discoloration",
    "slot_gear_upperbody",
    "slot_body_torso",
    "slot_body_arms",
    "slot_gear_lowerbody",
    "slot_body_legs",
    "slot_body_tattoo",
    "slot_gear_extra_cosmetic",
    "slot_gear_material_override_decal",
}

local LABEL_KEYS = {
    slot_gear_head = "slot_head",
    slot_body_face = "slot_face",
    slot_body_hair = "slot_hair",
    slot_body_hair_color = "slot_hair_color",
    slot_body_hair_color_secondary = "slot_secondary_hair_color",
    slot_body_face_hair = "slot_facial_hair",
    slot_body_face_hair_color = "slot_facial_hair_color",
    slot_body_face_tattoo = "slot_face_tattoo",
    slot_body_face_scar = "slot_face_scar",
    slot_body_face_makeup = "slot_makeup",
    slot_body_eye_color = "slot_eyes",
    slot_body_eye_color_secondary = "slot_secondary_eyes",
    slot_body_skin_color = "slot_skin",
    slot_body_skin_color_secondary = "slot_secondary_skin",
    slot_body_skin_discoloration = "slot_skin_detail",
    slot_gear_upperbody = "slot_upperbody",
    slot_body_torso = "slot_torso_base",
    slot_body_arms = "slot_arms",
    slot_gear_lowerbody = "slot_lowerbody",
    slot_body_legs = "slot_legs_base",
    slot_body_tattoo = "slot_body_aux",
    slot_gear_extra_cosmetic = "slot_gear_aux",
    slot_gear_material_override_decal = "slot_material_decal",
}

local known = {}

local function add(slot_name)
    if SLOT_CONFIG[slot_name] and not known[slot_name] then
        known[slot_name] = true
        Slots.ORDER[#Slots.ORDER + 1] = slot_name
        Slots.LABELS[slot_name] = LABEL_KEYS[slot_name] and mod:localize(LABEL_KEYS[slot_name])
            or mod:localize("slot_unmapped", slot_name)
    end
end

for _, slot_name in ipairs(PREFERRED_ORDER) do
    add(slot_name)
end

-- Slots added by later game updates show up after the known ones
local discovered = {}

for slot_name, config in pairs(ItemSlotSettings) do
    local slot_type = config.slot_type

    if (slot_type == "body" or slot_type == "gear" or slot_type == "material")
        and not config.ignore_character_spawning and string.find(slot_name, "slot_companion_", 1, true) ~= 1 then
        discovered[#discovered + 1] = slot_name
    end
end

table.sort(discovered)

for _, slot_name in ipairs(discovered) do
    add(slot_name)
end

function Slots.valid(slot_name)
    return known[slot_name] == true
end

return Slots
