# Astropath

Library mod that lets other mods send data to players in your party or game session who also have it. It goes over Steam networking, so no extra server and Valve relays everything, nobody sees anyones IP. Does nothing on its own.

## Who you can reach

Every Steam player in your Immaterium party and every human in your current game session (mission or hub), if they also have Astropath. Blocked players are left out. The list updates once a second.

Nobody is contacted until a mod registers a channel. A mod disabled in the mod options counts as not installed, its channel stops and comes back when the mod is enabled again.

A peer is a table:

```lua
peer.steam_id    -- decimal string
peer.account_id  -- Fatshark account id
peer.name        -- character name
peer.in_party    -- in your Immaterium party
peer.in_game     -- in your current game session
```

The table stays the same while the player is a peer, so it works as a key.

## Using it

In your `.mod` file:

```lua
load_after = { "Astropath" },
require = { "Astropath" },
```

Register a channel in `on_all_mods_loaded`. The id has to be the same on every machine, use `author.modname` so it doesnt clash with other mods:

```lua
mod.on_all_mods_loaded = function()
    local astropath = get_mod("Astropath").api
    local channel, err = astropath.register("author.modname", mod, { max_size = 72 * 1024 })

    if not channel then
        mod:error("%s", err)
        return
    end

    channel:on_message(function(peer, data) end)
end
```

`max_size` is the biggest message or state the channel ever sends, in bytes, up to 16 MB (default 512 KB). Anything bigger that arrives is dropped before your handlers see it, so keep it as low as you can.

Registering the same id again from the same mod gives the same channel back, another mod gets `nil` and an error. A mod can have several channels. A channel starts working within a second.

## Channel

Data is always a Lua string of bytes. Sending more than `max_size` is an error.

```lua
channel:send(peer, data, unreliable)   -- false if they dont have this channel or their queue is full
channel:broadcast(data, unreliable)    -- every peer with this channel
channel:on_message(function(peer, data) end)
```

Reliable (default) arrives once, in order and whole, any size. Unreliable goes out right away, up to about 512 KB, and can get lost or arrive before reliable ones. Use it for stuff thats resent often anyway (positions, aim).

```lua
channel:set_state(data)                -- nil clears it
channel:get_state(peer)                -- their last state or nil
channel:on_state(function(peer, data) end)  -- data is nil when cleared
```

State is the current value of something. Every peer gets your latest one, also players who join later or reload their mods. Only the latest counts, its not a queue. `on_state` only fires when it actually changes.

```lua
channel:peers()                        -- peers with this channel
channel:peer(id)                       -- peer by steam id or account id, or nil
channel:on_peer(function(peer, joined) end)
```

`on_peer` fires when a player with this channel shows up (`joined` true) and when they leave or stop running it (false). Peers that were already there before the handler was set are in `peers()`.

Each `on_` takes one handler, setting it again replaces it. An error in a handler is logged once per player under your mod and doesnt stop anything else.

## Bytes

LuaJIT has no `string.pack`, so theres a small writer and reader, little endian:

```lua
local data = astropath.writer():u8(1):u16(width):f32(x):string(name):finish()

local reader = astropath.reader(data)
local version, width, x, name = reader:u8(), reader:u16(), reader:f32(), reader:string()

if not reader:ok() then
    return
end
```

Types: `u8`, `u16`, `u32`, `i32`, `f32`, `f64`, `string` (u32 length then the bytes) and `bytes(count)` (the writer just takes the string). Reading past the end returns nil, and so does every read after it, so one `reader:ok()` at the end covers everything. `reader:remaining()` gives the bytes left.

## Received data

Steam makes sure `peer` really sent it, but the bytes can be anything, anyone can make a mod that uses your channel id. So:

- Put a version byte first and ignore versions you dont know, old and new copies of your mod will meet
- Check sizes against the data before using them (a 60000 x 60000 header shouldnt make you allocate that), floats too, they can be NaN or huge
- Never run received data (`loadstring`) or use it as a file path or resource name, map it to your own list instead
- Check sizes and offsets before they go into FFI or engine calls
- Trust `peer`, not what the data says about who its from
- Spread expensive work (decoding images, spawning) over frames and cache it by content

Example state handler for an image:

```lua
local VERSION = 1
local MAX_SIDE = 128

local pending = {}

channel:on_state(function(peer, data)
    pending[peer] = nil

    if not data then
        return
    end

    local reader = astropath.reader(data)

    if reader:u8() ~= VERSION then
        return
    end

    local width, height = reader:u16(), reader:u16()
    local pixels = reader:string()

    if not reader:ok() or width < 1 or height < 1 or width > MAX_SIDE or height > MAX_SIDE
        or #pixels ~= width * height * 4 then
        return
    end

    pending[peer] = { width = width, height = height, pixels = pixels }
end)

channel:on_peer(function(peer, joined)
    if not joined then
        pending[peer] = nil
    end
end)
```

## Sending

Astropath paces everything itself. Reliable data waits in a queue per player and goes out in pieces as fast as Steam sends to that player (about 256 KB per second). Channels take turns, so a big transfer gets the full rate when its alone and a small message on another channel doesnt wait behind it. Order within a channel stays as sent.

- Keep data small anyway, every player is a separate upload and it shares the line with the games own connection
- For big things that rarely change (images) put a small id or hash in the state and only send the data to players who ask for it
- Each player has a 16 MB queue across all channels, `send` returns false when its full
- A state that hasnt gone out yet gets replaced when you set a newer one

## What it does by itself

- A player sending more than 1 MB or 300 messages a second (bursts up to 4 MB and 1500 messages) is ignored until they leave, with a warning in the log
- Messages for channels you dont have, from players that arent peers or bigger than `max_size` are dropped before they get copied
- If the connection to a player breaks, states are sent again on both sides and a big message that was halfway starts over. Messages already handed to Steam when it broke can be lost
- Players who dont answer (still loading, or no Astropath) are tried again, less often each time, up to every 2 minutes. Once they load in it connects within a couple of seconds
- Messages sent in the first second after you (re)load mods can be missed, states never are
- At most 256 incoming messages are handled per frame, the rest wait for the next one
