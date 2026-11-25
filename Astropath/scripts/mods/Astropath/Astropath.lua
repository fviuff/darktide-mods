local mod = get_mod("Astropath")
local ffi = Mods.lua.ffi

local steam = mod:io_dofile("Astropath/scripts/mods/Astropath/steam")
local collect_peers = mod:io_dofile("Astropath/scripts/mods/Astropath/peers")(steam)
local bytes = mod:io_dofile("Astropath/scripts/mods/Astropath/bytes")

local REFRESH_INTERVAL = 1
-- seconds between new tries at a player who never answered, doubling up to the max
local RETRY_START = 15
local RETRY_MAX = 120
local RECEIVE_LIMIT = 256
local MAX_ID_LENGTH = 255
local STEAM_MESSAGE_SIZE = 512 * 1024
local DEFAULT_MAX_SIZE = 512 * 1024
local MAX_SIZE = 16 * 1024 * 1024

-- big data goes out in pieces, and steam is only topped up to two frames of its send rate,
-- so a small message never waits long behind a big one and a lone transfer still uses the full rate
local PIECE_SIZE = 16 * 1024
local PENDING_TARGET = 32 * 1024
local PENDING_FRAMES = 2
local QUEUE_LIMIT = 16 * 1024 * 1024

-- far above anything a sane mod sends, a peer past this is flooding
local FLOOD_BYTES_PER_SECOND = 1024 * 1024
local FLOOD_BYTES_BURST = 4 * 1024 * 1024
local FLOOD_MESSAGES_PER_SECOND = 300
local FLOOD_MESSAGES_BURST = 1500

local HELLO = 1
local STATE = 2
local CLEAR = 3
local MESSAGE = 4
local START = 5
local MORE = 6

local online = steam.init()
local own_key = online and steam.key(Steam.user_id())

if not online then
    mod:error("Steam networking is not available, other mods cant reach anyone through Astropath")
end

local channels = {}
local records = {}
local any_active = false
local now = 0
local refresh_timer = 0
local senders = {}
local payloads = {}
local flooded = {}
local reset

-- with dmfs developer console open the game formats every log line again, so a % in a name or error would be a script error
local function plain(text)
    return (tostring(text):gsub("%%", ""))
end

-- Packets

local function packet(kind, id, data)
    return string.char(kind, #id) .. id .. (data or "")
end

local function hello_packet(fresh)
    local parts = { string.char(HELLO, fresh and 1 or 0) }

    for id, channel in pairs(channels) do
        if channel.active then
            parts[#parts + 1] = string.char(#id) .. id
        end
    end

    return table.concat(parts)
end

local function read_ids(data)
    local ids = {}
    local pos = 3

    while pos <= #data do
        local length = string.byte(data, pos)

        ids[string.sub(data, pos + 1, pos + length)] = true
        pos = pos + 1 + length
    end

    return ids
end

-- Sending

local function transmit(record, data, reliable)
    local ok, broken = steam.send(record.identity, data, reliable)

    if broken then
        reset(record)
        ok = steam.send(record.identity, data, reliable)
    end

    return ok
end

local function enqueue(record, id, kind, data, limited)
    local size = data and #data or 0

    if limited and record.queued + size > QUEUE_LIMIT then
        return false
    end

    local line = record.line_of[id]

    if not line then
        line = { id = id, entries = {}, first = 1, last = 0, offset = 0 }
        record.line_of[id] = line
        record.lines[#record.lines + 1] = line
    end

    line.last = line.last + 1
    line.entries[line.last] = { kind = kind, data = data }
    record.queued = record.queued + size

    return true
end

-- a state not on its way yet is replaced by the newer one, a peer only needs the latest
local function enqueue_state(record, channel)
    local state = channel.own_state
    local kind = state == nil and CLEAR or STATE
    local line = record.line_of[channel.id]
    local entry = line and line.entries[line.last]

    if entry and (entry.kind == STATE or entry.kind == CLEAR) and not (line.last == line.first and line.offset > 0) then
        record.queued = record.queued - #(entry.data or "") + #(state or "")
        entry.kind = kind
        entry.data = state

        return
    end

    enqueue(record, channel.id, kind, state, false)
end

local function drop_line(record, id)
    local line = record.line_of[id]

    if not line then
        return
    end

    record.line_of[id] = nil

    for i = line.first, line.last do
        record.queued = record.queued - #(line.entries[i].data or "")
    end

    for i = #record.lines, 1, -1 do
        if record.lines[i] == line then
            table.remove(record.lines, i)
        end
    end
end

local function clear_lines(record)
    record.lines = {}
    record.line_of = {}
    record.queued = 0
    record.turn = 0
end

-- a broken session or a reloaded peer loses half sent data on both ends, so it all starts over
local function rewind(record)
    for i = 1, #record.lines do
        record.lines[i].offset = 0
    end

    record.partial = {}
end

local function send_next(record, line)
    local entry = line.entries[line.first]
    local data = entry.data or ""
    local id = line.id
    local out, done

    if line.offset == 0 and #data <= PIECE_SIZE then
        out = packet(entry.kind, id, entry.data)
        done = #data
    elseif line.offset == 0 then
        out = string.char(START, #id) .. id .. string.char(entry.kind) .. bytes.writer():u32(#data):finish() .. string.sub(data, 1, PIECE_SIZE)
        done = PIECE_SIZE
    else
        done = math.min(line.offset + PIECE_SIZE, #data)
        out = string.char(MORE, #id) .. id .. string.sub(data, line.offset + 1, done)
    end

    local ok, broken = steam.send(record.identity, out, true)

    if broken then
        reset(record)

        return false
    end

    if not ok then
        return false
    end

    if done < #data then
        line.offset = done
    else
        line.entries[line.first] = nil
        line.first = line.first + 1
        line.offset = 0
        record.queued = record.queued - #data
    end

    return #out
end

-- channels take turns, one packet or piece each
local function pump(record, dt)
    local lines = record.lines

    if #lines == 0 then
        return
    end

    local pending, rate = steam.pending(record.identity)
    local budget = math.max(PENDING_TARGET, rate * dt * PENDING_FRAMES) - pending

    while budget > 0 and #lines > 0 do
        record.turn = record.turn % #lines + 1

        local line = lines[record.turn]
        local sent = send_next(record, line)

        if not sent then
            return
        end

        budget = budget - sent

        if line.first > line.last then
            table.remove(lines, record.turn)
            record.line_of[line.id] = nil
            record.turn = record.turn - 1
        end
    end
end

-- Peers

local function call(channel, handler, record, ...)
    if not handler then
        return
    end

    local ok, err = pcall(handler, record.peer, ...)
    local key = record.peer.steam_id

    -- once per peer, so a peer sending junk cant flood the log
    if not ok and not channel.failed[key] then
        channel.failed[key] = true
        channel.owner:error("%s", plain(err))
    end
end

local function clear_state(record, channel)
    if record.states[channel.id] ~= nil then
        record.states[channel.id] = nil
        call(channel, channel.state_handler, record, nil)
    end
end

-- whatever was in flight on a broken session is lost, so a fresh hello asks for every state again and all of the own go out
reset = function(record)
    steam.close(record.identity)
    rewind(record)
    steam.send(record.identity, hello_packet(true), true)

    for id, channel in pairs(channels) do
        if channel.active and record.mods[id] then
            enqueue_state(record, channel)
        end
    end
end

local function on_hello(record, data)
    local fresh = string.byte(data, 2) == 1
    local ids = read_ids(data)
    local old = record.mods

    record.mods = ids
    record.retry_delay = RETRY_START

    if fresh then
        rewind(record)
        transmit(record, hello_packet(false), true)
    end

    for id, channel in pairs(channels) do
        if channel.active then
            if old[id] and not ids[id] then
                drop_line(record, id)
                record.partial[id] = nil
                clear_state(record, channel)
                call(channel, channel.peer_handler, record, false)
            elseif ids[id] and (fresh or not old[id]) then
                enqueue_state(record, channel)

                if not old[id] then
                    call(channel, channel.peer_handler, record, true)
                end
            end
        end
    end
end

local function complete(record, channel, kind, data)
    if kind == MESSAGE then
        call(channel, channel.message_handler, record, data)
    elseif record.states[channel.id] ~= data then
        record.states[channel.id] = data
        call(channel, channel.state_handler, record, data)
    end
end

local function add_piece(record, channel, partial, chunk)
    partial.size = partial.size + #chunk
    partial.parts[#partial.parts + 1] = chunk

    if partial.size >= partial.total then
        record.partial[channel.id] = nil

        if partial.size == partial.total then
            complete(record, channel, partial.kind, table.concat(partial.parts))
        end
    end
end

local function handle(record, data)
    local kind, length = string.byte(data, 1, 2)

    if kind == HELLO then
        return on_hello(record, data)
    end

    local id = string.sub(data, 3, 2 + length)
    local channel = channels[id]

    if not channel or not channel.active or not record.mods[id] then
        return
    end

    if kind == MESSAGE or kind == STATE then
        complete(record, channel, kind, string.sub(data, 3 + length))
    elseif kind == CLEAR then
        clear_state(record, channel)
    elseif kind == START then
        local reader = bytes.reader(string.sub(data, 3 + length, 7 + length))
        local inner, total = reader:u8(), reader:u32()

        record.partial[id] = nil

        if reader:ok() and (inner == MESSAGE or inner == STATE) and total <= channel.max_size then
            local partial = { kind = inner, total = total, size = 0, parts = {} }

            record.partial[id] = partial
            add_piece(record, channel, partial, string.sub(data, 8 + length))
        end
    elseif kind == MORE then
        local partial = record.partial[id]

        if partial then
            add_piece(record, channel, partial, string.sub(data, 3 + length))
        end
    end
end

local function charge(record, size)
    local elapsed = now - record.charged_at

    record.charged_at = now
    record.byte_budget = math.min(FLOOD_BYTES_BURST, record.byte_budget + elapsed * FLOOD_BYTES_PER_SECOND) - size
    record.message_budget = math.min(FLOOD_MESSAGES_BURST, record.message_budget + elapsed * FLOOD_MESSAGES_PER_SECOND) - 1

    return record.byte_budget >= 0 and record.message_budget >= 0
end

local function admit(key, data, size)
    local record = records[key]

    if not record or record.muted then
        return false
    end

    if not charge(record, size) then
        record.muted = true
        flooded[#flooded + 1] = record

        return false
    end

    if size < 2 then
        return false
    end

    if data[0] == HELLO then
        return true
    end

    local length = data[1]

    if size < 2 + length then
        return false
    end

    local channel = channels[ffi.string(data + 2, length)]

    -- a first piece carries 5 bytes of kind and total on top
    return channel ~= nil and channel.active and size - 2 - length <= channel.max_size + 5
end

local function forget(record)
    for id, channel in pairs(channels) do
        if channel.active and record.mods[id] then
            clear_state(record, channel)
            call(channel, channel.peer_handler, record, false)
        end
    end

    record.mods = {}
    record.partial = {}
    clear_lines(record)
end

-- a muted peer stays ignored until it leaves the session, closing the session stops steam from delivering anything of it
local function mute(record)
    steam.close(record.identity)
    forget(record)
    mod:warning("ignoring %s until they leave, they sent more than the flood limit", plain(record.peer.name))
end

local function drop(key)
    local record = records[key]

    records[key] = nil
    steam.close(record.identity)

    if not record.muted then
        forget(record)
    end
end

local function update_channels()
    local changed = {}

    any_active = false

    for _, channel in pairs(channels) do
        local active = channel.owner:is_enabled()

        if active ~= channel.active then
            channel.active = active
            changed[#changed + 1] = channel
        end

        any_active = any_active or active
    end

    if #changed == 0 then
        return
    end

    local hello = hello_packet(false)

    for _, record in pairs(records) do
        if not record.muted then
            transmit(record, hello, true)

            for i = 1, #changed do
                local channel = changed[i]
                local id = channel.id

                if record.mods[id] then
                    if channel.active then
                        enqueue_state(record, channel)
                        call(channel, channel.peer_handler, record, true)
                    else
                        drop_line(record, id)
                        record.partial[id] = nil
                        record.states[id] = nil
                    end
                end
            end
        end
    end
end

local function new_record(key, entry)
    return {
        peer = entry,
        identity = steam.identity(key),
        mods = {},
        states = {},
        partial = {},
        lines = {},
        line_of = {},
        queued = 0,
        turn = 0,
        muted = false,
        retry_at = 0,
        retry_delay = RETRY_START,
        byte_budget = FLOOD_BYTES_BURST,
        message_budget = FLOOD_MESSAGES_BURST,
        charged_at = now,
    }
end

local function refresh()
    update_channels()

    -- with no mod using a channel nobody new is contacted
    if not any_active then
        return
    end

    local found = collect_peers(own_key)

    for key in pairs(records) do
        if not found[key] then
            drop(key)
        end
    end

    for key, entry in pairs(found) do
        local record = records[key]

        if not record then
            record = new_record(key, entry)
            records[key] = record

            -- sending also accepts their session, so both sides connect once both have seen each other
            transmit(record, hello_packet(true), true)
        elseif not record.muted then
            local peer = record.peer

            peer.name = entry.name
            peer.in_party = entry.in_party
            peer.in_game = entry.in_game

            -- a peer reopening a session after a reset or an idle timeout waits for the accept
            steam.accept(record.identity)

            -- steam drops a first try nobody accepted within 10 s (the other side still loading, or no astropath there)
            -- and keeps the dead session, so it is tried again, less often each time while that player never answered
            if steam.broken(record.identity) then
                if next(record.mods) then
                    reset(record)
                elseif now >= record.retry_at then
                    record.retry_at = now + record.retry_delay
                    record.retry_delay = math.min(record.retry_delay * 2, RETRY_MAX)
                    reset(record)
                end
            end
        end
    end
end

-- Channels

local Channel = {}
Channel.__index = Channel

local function record_for(channel, peer)
    local record = channel.active and records[peer.steam_id]

    if record and record.mods[channel.id] then
        return record
    end
end

local function check_size(channel, data, unreliable)
    local limit = unreliable and math.min(channel.max_size, STEAM_MESSAGE_SIZE - 2 - #channel.id) or channel.max_size

    if #data > limit then
        error(string.format("%d bytes is over the %d byte limit of channel %s", #data, limit, channel.id), 3)
    end
end

function Channel:peers()
    local list = {}

    if self.active then
        for _, record in pairs(records) do
            if record.mods[self.id] then
                list[#list + 1] = record.peer
            end
        end
    end

    return list
end

function Channel:peer(id)
    if not self.active then
        return nil
    end

    for _, record in pairs(records) do
        local peer = record.peer

        if record.mods[self.id] and (peer.steam_id == id or peer.account_id == id) then
            return peer
        end
    end
end

function Channel:send(peer, data, unreliable)
    check_size(self, data, unreliable)

    local record = record_for(self, peer)

    if not record then
        return false
    end

    if unreliable then
        return transmit(record, packet(MESSAGE, self.id, data), false)
    end

    return enqueue(record, self.id, MESSAGE, data, true)
end

function Channel:broadcast(data, unreliable)
    check_size(self, data, unreliable)

    if not self.active then
        return
    end

    local out = unreliable and packet(MESSAGE, self.id, data)

    for _, record in pairs(records) do
        if record.mods[self.id] then
            if unreliable then
                transmit(record, out, false)
            else
                enqueue(record, self.id, MESSAGE, data, true)
            end
        end
    end
end

function Channel:set_state(data)
    if data ~= nil then
        check_size(self, data)
    end

    self.own_state = data

    if not self.active then
        return
    end

    for _, record in pairs(records) do
        if record.mods[self.id] then
            enqueue_state(record, self)
        end
    end
end

function Channel:get_state(peer)
    local record = record_for(self, peer)

    return record and record.states[self.id]
end

function Channel:on_message(handler)
    self.message_handler = handler
end

function Channel:on_state(handler)
    self.state_handler = handler
end

function Channel:on_peer(handler)
    self.peer_handler = handler
end

-- Api

local api = {
    reader = bytes.reader,
    writer = bytes.writer,
}

function api.register(id, owner, options)
    if type(id) ~= "string" or #id == 0 or #id > MAX_ID_LENGTH then
        error("channel id must be a string of 1 to 255 bytes", 2)
    end

    local channel = channels[id]

    if channel then
        if channel.owner ~= owner then
            return nil, string.format("channel %s belongs to %s", id, channel.owner:get_name())
        end

        return channel
    end

    channel = setmetatable({
        id = id,
        owner = owner,
        active = false,
        failed = {},
        max_size = math.min(options and options.max_size or DEFAULT_MAX_SIZE, MAX_SIZE),
    }, Channel)
    channels[id] = channel

    return channel
end

mod.api = api

-- Callbacks

mod.update = function(dt)
    if not online then
        return
    end

    now = now + dt

    local count = steam.receive(admit, senders, payloads, RECEIVE_LIMIT)

    for i = 1, #flooded do
        mute(flooded[i])
        flooded[i] = nil
    end

    for i = 1, count do
        local record = records[senders[i]]

        if record and not record.muted then
            handle(record, payloads[i])
        end

        payloads[i] = nil
    end

    refresh_timer = refresh_timer - dt

    if refresh_timer <= 0 then
        refresh_timer = REFRESH_INTERVAL
        refresh()
    end

    for _, record in pairs(records) do
        pump(record, dt)
    end
end

-- peers drop every channel of this instance, a reload says hello again on its own
mod.on_unload = function()
    if not online then
        return
    end

    for _, channel in pairs(channels) do
        channel.active = false
    end

    local hello = hello_packet(false)

    for _, record in pairs(records) do
        if next(record.mods) then
            steam.send(record.identity, hello, true)
        end
    end

    steam.shutdown()
end
