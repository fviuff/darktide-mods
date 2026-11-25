local ffi = Mods.lua.ffi

local CHANNEL = 7241
local BATCH = 32

local IDENTITY_STEAM_ID = 16
-- no auto restart, so a broken session shows up on the next send, as ConnectFailed once steam has unlinked the dead connection
local SEND_RELIABLE = 8
local SEND_UNRELIABLE = 1
local RESULT_OK = 1
local RESULT_NO_CONNECTION = 3
local RESULT_CONNECT_FAILED = 35
local STATE_CLOSED_BY_PEER = 4
local STATE_PROBLEM_DETECTED_LOCALLY = 5

-- SteamNetConnectionRealTimeStatus_t, send rate at 32 and pending byte counts at 36 and 40, the buffer is oversized for any sdk version
local STATUS_SIZE = 512
local STATUS_SEND_RATE = 8
local STATUS_PENDING_UNRELIABLE = 9
local STATUS_PENDING_RELIABLE = 10

local CONFIG_ICE_ENABLE = 104
local CONFIG_SCOPE_GLOBAL = 1
local CONFIG_TYPE_INT32 = 1
local ICE_DISABLE = 0
local ICE_DEFAULT = -1

-- cdef survives mod reloads and cant be declared twice
if not pcall(ffi.typeof, "AstropathIdentity") then
    ffi.cdef([[
        #pragma pack(push, 1)
        typedef struct {
            int type;
            int size;
            union {
                uint64_t steam_id;
                uint32_t reserved[32];
            };
        } AstropathIdentity;
        #pragma pack(pop)

        typedef struct AstropathMessage AstropathMessage;
        struct AstropathMessage {
            const char *data;
            int size;
            uint32_t connection;
            AstropathIdentity peer;
            int64_t connection_user_data;
            int64_t time_received;
            int64_t message_number;
            void (*free_data)(AstropathMessage *);
            void (*release)(AstropathMessage *);
            int channel;
            int flags;
            int64_t user_data;
            uint16_t lane;
            uint16_t padding;
        };
    ]])
end

-- one by one under own names, so a function added in a newer version still gets declared after a reload and other mods declarations of the same steam functions dont clash
local FUNCTIONS = {
    [[void *astropath_messages(void) __asm__("SteamAPI_SteamNetworkingMessages_SteamAPI_v002");]],
    [[int astropath_send(void *self, const AstropathIdentity *peer, const void *data, uint32_t size, int flags, int channel) __asm__("SteamAPI_ISteamNetworkingMessages_SendMessageToUser");]],
    [[int astropath_receive(void *self, int channel, AstropathMessage **out, int max) __asm__("SteamAPI_ISteamNetworkingMessages_ReceiveMessagesOnChannel");]],
    [[bool astropath_accept(void *self, const AstropathIdentity *peer) __asm__("SteamAPI_ISteamNetworkingMessages_AcceptSessionWithUser");]],
    [[bool astropath_close(void *self, const AstropathIdentity *peer) __asm__("SteamAPI_ISteamNetworkingMessages_CloseSessionWithUser");]],
    [[int astropath_connection_info(void *self, const AstropathIdentity *peer, void *info, void *status) __asm__("SteamAPI_ISteamNetworkingMessages_GetSessionConnectionInfo");]],
    [[void *astropath_utils(void) __asm__("SteamAPI_SteamNetworkingUtils_SteamAPI_v004");]],
    [[bool astropath_set_config(void *self, int value, int scope, intptr_t scope_object, int data_type, const void *arg) __asm__("SteamAPI_ISteamNetworkingUtils_SetConfigValue");]],
    [[int astropath_get_config(void *self, int value, int scope, intptr_t scope_object, int *data_type, void *result, size_t *result_size) __asm__("SteamAPI_ISteamNetworkingUtils_GetConfigValue");]],
    [[void astropath_init_relay(void *self) __asm__("SteamAPI_ISteamNetworkingUtils_InitRelayNetworkAccess");]],
}

for i = 1, #FUNCTIONS do
    pcall(ffi.cdef, FUNCTIONS[i])
end

local steam = {}

local lib, messages, utils
local saved_ice = ICE_DEFAULT
local batch = ffi.new("AstropathMessage *[?]", BATCH)
local config_value = ffi.new("int32_t[1]")
local config_size = ffi.new("size_t[1]")
local status = ffi.new("int32_t[?]", STATUS_SIZE / 4)

-- the games tostring turns any 64 bit number into "[cdata (deleted)]", so the digits are made by hand
local function key_of(value)
    local digits = {}

    value = value + 0ULL

    repeat
        digits[#digits + 1] = string.char(48 + tonumber(value % 10))
        value = value / 10
    until value == 0

    return string.reverse(table.concat(digits))
end

local function parse(text, base)
    if text == "" then
        return nil
    end

    local value = 0ULL

    for i = 1, #text do
        local digit = tonumber(string.sub(text, i, i), base)

        if not digit then
            return nil
        end

        value = value * base + digit
    end

    return value
end

local function set_ice(value)
    config_value[0] = value
    lib.astropath_set_config(utils, CONFIG_ICE_ENABLE, CONFIG_SCOPE_GLOBAL, 0, CONFIG_TYPE_INT32, config_value)
end

-- the microsoft store game has no steam_api64
function steam.init()
    local loaded = pcall(function()
        lib = ffi.load("steam_api64")
        messages = lib.astropath_messages()
        utils = lib.astropath_utils()
    end)

    if not loaded or messages == nil or utils == nil then
        return false
    end

    config_size[0] = 4

    if lib.astropath_get_config(utils, CONFIG_ICE_ENABLE, CONFIG_SCOPE_GLOBAL, 0, nil, config_value, config_size) > 0 then
        saved_ice = config_value[0]
    end

    -- relay only, so no peer ever learns anyones ip
    set_ice(ICE_DISABLE)
    lib.astropath_init_relay(utils)

    return true
end

function steam.shutdown()
    set_ice(saved_ice)
end

-- the game hands out steam ids as hex (steam, friends) or decimal (backend), decimal ones are 17 digits
function steam.key(text)
    local value = parse(text, #text > 16 and 10 or 16)

    return value and key_of(value)
end

function steam.identity(key)
    local identity = ffi.new("AstropathIdentity")

    identity.type = IDENTITY_STEAM_ID
    identity.size = 8
    identity.steam_id = parse(key, 10)

    return identity
end

function steam.send(identity, data, reliable)
    local flags = reliable and SEND_RELIABLE or SEND_UNRELIABLE
    local result = lib.astropath_send(messages, identity, data, #data, flags, CHANNEL)

    return result == RESULT_OK, result == RESULT_NO_CONNECTION or result == RESULT_CONNECT_FAILED
end

function steam.accept(identity)
    lib.astropath_accept(messages, identity)
end

function steam.close(identity)
    lib.astropath_close(messages, identity)
end

function steam.broken(identity)
    local state = lib.astropath_connection_info(messages, identity, nil, nil)

    return state == STATE_CLOSED_BY_PEER or state == STATE_PROBLEM_DETECTED_LOCALLY
end

-- bytes handed to steam that are not on the wire yet, and how fast steam sends to that peer
function steam.pending(identity)
    ffi.fill(status, STATUS_SIZE)
    lib.astropath_connection_info(messages, identity, nil, status)

    return status[STATUS_PENDING_UNRELIABLE] + status[STATUS_PENDING_RELIABLE], status[STATUS_SEND_RATE]
end

-- admit sees the raw bytes first, so junk is released without ever being copied into lua
function steam.receive(admit, senders, payloads, limit)
    local seen = 0
    local count = 0

    while seen < limit do
        local wanted = math.min(BATCH, limit - seen)
        local received = lib.astropath_receive(messages, CHANNEL, batch, wanted)

        for i = 0, received - 1 do
            local message = batch[i]
            local key = key_of(message.peer.steam_id)
            local data = ffi.cast("const uint8_t *", message.data)

            if admit(key, data, message.size) then
                count = count + 1
                senders[count] = key
                payloads[count] = ffi.string(data, message.size)
            end

            message.release(message)
        end

        seen = seen + received

        if received < wanted then
            break
        end
    end

    return count
end

return steam
