local mod = get_mod("Spray")
local files = mod:io_dofile("Spray/scripts/mods/Spray/files")
local image = mod:io_dofile("Spray/scripts/mods/Spray/image")
local os = Mods.lua.os

local CHANNEL_ID = "fviuff.spray"
local STATE_VERSION = 1
local MESSAGE_REQUEST = 1
local MESSAGE_IMAGE = 2
local MAX_RECORD = 300 * 1024
local MAX_SPRAYS = 8
local MAX_LEVEL_NAME = 128
local KEY_LENGTH = 16
local FOLDER = "../mods/Spray/sprays"
local CACHE = "../mods/Spray/cache"
local OWN_CACHE = CACHE .. "/own.spray"
local CACHE_LIMIT = 200
local DECAL_ASSET = "Spray:spray_decal"
local SOUND_ASSET = "Spray:spray_sound"
local SOUND_EVENT = "wwise/events/spray/play_spray"
local CUSTOM_ASSETS_API = 2
local REACH = 6
-- one spray a second, receivers hold each players new sprays to the same pace
local COOLDOWN = 1
-- sprays a player already had up when joining show together, at most this often per player
local JOIN_WINDOW = 5
local BURST_INTERVAL = 10
local REQUEST_RETRY = 10
local SERVE_INTERVAL = 5
local CHECK_INTERVAL = 1
-- same bounds as the size slider, a size from someone else outside them is pulled in
local MIN_SIZE = 0.5
local MAX_SIZE = 2
local MAX_COORDINATE = 100000

local astropath
local channel
local ready = false
local own = {}
local own_sprays = {}
local records = {}
local others = {}
local textures = {}
local incoming = {}
local served = {}
local bursts = {}
local counter = 0
local world, level
local decal_unit, decal_ticket, decal_loading, decal_failed
local sound_ticket, sound_ready, sound_loading
local textures_broken
local due_at
local unloaded = false
local clock = 0
local last_spray = -math.huge
local check_timer = 0

local function alive(unit)
    if not unit then
        return false
    end

    local ok, value = pcall(Unit.alive, unit)

    return ok and value == true
end

local function finite(value)
    return type(value) == "number" and value == value and value > -MAX_COORDINATE and value < MAX_COORDINATE
end

-- with dmfs developer console open the game formats every log line again, so a % in a file name or error would be a script error
local function plain(text)
    return (tostring(text):gsub("%%", ""))
end

local function current_world()
    local manager = Managers.world

    if manager and manager:has_world("level_world") then
        return manager:world("level_world")
    end
end

local function current_level()
    local mission = Managers.state and Managers.state.mission

    return mission and mission:mission_name() or nil
end

-- Decal asset

local function unit_resource(asset)
    if asset.primary and asset.primary.engine_type == "unit" then
        return asset.primary.name
    end

    for _, resource in ipairs(asset.resources or {}) do
        if resource.engine_type == "unit" then
            return resource.name
        end
    end
end

local sync

local function ensure_decal()
    if decal_unit or decal_loading or decal_failed then
        return
    end

    local custom_assets = get_mod("CustomAssets")

    if not custom_assets or type(custom_assets.is_api_compatible) ~= "function" or not custom_assets.is_api_compatible(CUSTOM_ASSETS_API) then
        decal_failed = true
        mod:error("Custom Assets api %d is missing", CUSTOM_ASSETS_API)
        return
    end

    decal_loading = true

    local ticket, err = custom_assets.acquire(mod, DECAL_ASSET, function(loaded_ticket, asset, load_error)
        decal_loading = false

        -- a dmf reload while loading, this copy of the mod is gone
        if unloaded then
            custom_assets.release(loaded_ticket)
            return
        end

        local name = not load_error and asset and unit_resource(asset)

        if not name then
            decal_failed = true
            custom_assets.release(loaded_ticket)
            mod:error("cant load %s: %s", DECAL_ASSET, plain(load_error))
            return
        end

        decal_ticket = loaded_ticket
        decal_unit = name
        sync()
    end)

    if not ticket then
        decal_loading = false
        decal_failed = true
        mod:error("cant load %s: %s", DECAL_ASSET, plain(err))
    end
end

-- Sound

local function ensure_sound()
    if sound_ticket ~= nil or sound_loading then
        return
    end

    local custom_assets = get_mod("CustomAssets")

    if not custom_assets or type(custom_assets.is_api_compatible) ~= "function" or not custom_assets.is_api_compatible(CUSTOM_ASSETS_API) then
        return
    end

    sound_loading = true

    local ticket, err = custom_assets.acquire(mod, SOUND_ASSET, function(loaded_ticket, _, load_error)
        sound_loading = false

        if unloaded then
            custom_assets.release(loaded_ticket)
            return
        end

        -- false keeps a failed sound from loading again every spray
        if load_error then
            sound_ticket = false
            custom_assets.release(loaded_ticket)
            mod:error("cant load %s: %s", SOUND_ASSET, plain(load_error))
            return
        end

        sound_ticket = loaded_ticket
        sound_ready = true
    end)

    if not ticket then
        sound_loading = false
        sound_ticket = false
        mod:error("cant load %s: %s", SOUND_ASSET, plain(err))
    end
end

local function play_sound(position)
    if not sound_ready or not world or not mod:get("play_sound") then
        return
    end

    local wwise_world = Wwise.wwise_world(world)

    if wwise_world then
        WwiseWorld.trigger_resource_event(wwise_world, SOUND_EVENT, Vector3(position[1], position[2], position[3]))
    end
end

-- Textures

local function load_texture(id, path)
    local texture = textures[id]

    if texture then
        return texture
    end

    if textures_broken or not files.exists(path) then
        return nil
    end

    -- a damaged cache file goes, a player image is then asked for again
    if not image.dds_ok(files.read(path)) then
        os.remove(path)
        return nil
    end

    local full_path = files.full_path(path)

    if not full_path then
        return nil
    end

    local ok, resource = pcall(Renderer.create_resource_from_file, full_path, "spray_" .. id, false, false)

    -- no retries, a failing loader would fail every second
    if not ok or not resource then
        textures_broken = true
        mod:error("cant load %s: %s", plain(full_path), plain(resource))
        return nil
    end

    textures[id] = resource

    return resource
end

local function trim_textures()
    local used = {}

    for _, spray in ipairs(own_sprays) do
        used[spray.texture] = true
    end

    for _, data in pairs(others) do
        for _, spray in ipairs(data.sprays) do
            used[spray.texture] = true
        end
    end

    for id, resource in pairs(textures) do
        if not used[id] then
            Renderer.destroy_resource(resource)
            textures[id] = nil
        end
    end
end

-- Decals

local function hide(spray)
    if alive(spray.unit) then
        World.destroy_unit(spray.world, spray.unit)
    end

    spray.unit = nil
    spray.world = nil
end

local function show(spray)
    if alive(spray.unit) then
        return true
    end

    spray.unit = nil

    if not world or not decal_unit then
        return false
    end

    local resource = load_texture(spray.texture, spray.path)

    if not resource then
        return false
    end

    local y, z = spray.y, spray.z
    local y_axis, z_axis = Vector3(y[1], y[2], y[3]), Vector3(z[1], z[2], z[3])
    local position = Vector3(spray.position[1], spray.position[2], spray.position[3])
    local pose = Matrix4x4.from_axes(Vector3.cross(y_axis, z_axis), y_axis, z_axis, position)
    local unit = World.spawn_unit_ex(world, decal_unit, nil, pose)
    local material = Mesh.material(Unit.mesh(unit, 1), 1)
    local size = spray.other and spray.size * mod:get("others_size") / 100 or spray.size

    Unit.set_local_scale(unit, 1, Vector3(size, size, size))
    Material.set_resource(material, "color", resource)
    Material.set_scalar(material, "decode", 1)
    spray.unit = unit
    spray.world = world

    return true
end

local function hide_all()
    for _, spray in ipairs(own_sprays) do
        hide(spray)
    end

    for _, data in pairs(others) do
        for _, spray in ipairs(data.sprays) do
            hide(spray)
        end
    end
end

-- Own sprays

local function publish()
    if not channel then
        return
    end

    if #own_sprays == 0 then
        channel:set_state(nil)
        return
    end

    local writer = astropath.writer():u8(STATE_VERSION):string(level or ""):u8(#own_sprays)

    for _, spray in ipairs(own_sprays) do
        local p, y, z = spray.position, spray.y, spray.z

        writer:u32(spray.id):string(spray.key)
        writer:f32(p[1]):f32(p[2]):f32(p[3]):f32(y[1]):f32(y[2]):f32(y[3]):f32(z[1]):f32(z[2]):f32(z[3]):f32(spray.size)
    end

    local data = writer:finish()

    channel:set_state(data)
end

-- records stay served while a spray of this session still shows them
local function trim_own()
    local limit = mod:get("max_sprays")

    while #own_sprays > limit do
        hide(table.remove(own_sprays, 1))
    end

    local kept = {}

    if own.key then
        kept[own.key] = own.record
    end

    for _, spray in ipairs(own_sprays) do
        kept[spray.key] = records[spray.key]
    end

    records = kept
end

local function clear_own()
    for _, spray in ipairs(own_sprays) do
        hide(spray)
    end

    own_sprays = {}
    trim_own()
    publish()
    trim_textures()
end

local function own_texture(key)
    return "self_" .. key, CACHE .. "/self_" .. key .. ".dds"
end

local function choose(name)
    own.key, own.record = nil, nil

    local entry

    for _, file in ipairs(files.list(FOLDER, ".png")) do
        if file.name == name then
            entry = file
        end
    end

    if not entry then
        trim_own()
        return
    end

    local stamp = string.format("%s|%d|%d", name, entry.size, entry.written)
    local cached = files.read(OWN_CACHE)
    local split = cached and cached:find("\n", 1, true)
    local record = split and cached:sub(1, split - 1) == stamp and cached:sub(split + 1)
    local side, rgba

    if record then
        side, rgba = image.unpack(record)
    end

    -- a damaged cache is made again from the png
    if not side then
        local width, height, pixels = image.decode_png(files.read(FOLDER .. "/" .. name) or "")

        if not width then
            mod:echo("%s %s", plain(name), height)
            trim_own()
            return
        end

        record = image.pack(image.fit(width, height, pixels))
        side, rgba = image.unpack(record)
        files.write(OWN_CACHE, stamp .. "\n" .. record)
    end

    if #record > MAX_RECORD then
        mod:echo("%s is too detailed, try a simpler image", plain(name))
        trim_own()
        return
    end

    local key = image.key(record)
    local _, path = own_texture(key)

    if not image.dds_ok(files.read(path)) then
        files.write(path, image.dds(side, rgba))
    end

    own.key, own.record = key, record
    trim_own()
end

local function aim()
    local player = Managers.player and Managers.player:local_player_safe(1)
    local camera = Managers.state and Managers.state.camera

    if not player or not camera or not player.viewport_name then
        return nil
    end

    local from = camera:camera_position(player.viewport_name)
    local rotation = camera:camera_rotation(player.viewport_name)
    local direction = Quaternion.forward(rotation)
    local hit, position, _, normal = PhysicsWorld.raycast(World.physics_world(world), from, direction, REACH, "closest",
        "types", "statics", "collision_filter", "filter_player_character_shooting_raycast_statics")

    if not hit then
        return nil
    end

    -- projects along y into the surface, z as upright as the surface allows, on floors the view direction is up
    local y = -normal
    local up = math.abs(normal.z) > 0.9 and direction or Vector3.up()
    local across = Vector3.cross(y, up)

    -- looking straight down or up the view direction is the normal itself, the cameras up is level then
    if Vector3.length(across) < 0.01 then
        across = Vector3.cross(y, Quaternion.up(rotation))
    end

    local x = Vector3.normalize(across)
    local z = Vector3.cross(x, y)

    return { position.x, position.y, position.z }, { y.x, y.y, y.z }, { z.x, z.y, z.z }
end

-- Other players

local function make_spray(id, key, position, y, z, size)
    if not key:match("^%x+$") or #key ~= KEY_LENGTH or not finite(size) then
        return nil
    end

    for i = 1, 3 do
        if not finite(position[i]) or not finite(y[i]) or not finite(z[i]) then
            return nil
        end
    end

    local y_axis = Vector3(y[1], y[2], y[3])
    local z_axis = Vector3(z[1], z[2], z[3])

    if Vector3.length(y_axis) < 0.01 then
        return nil
    end

    y_axis = Vector3.normalize(y_axis)
    z_axis = z_axis - y_axis * Vector3.dot(y_axis, z_axis)

    if Vector3.length(z_axis) < 0.01 then
        return nil
    end

    z_axis = Vector3.normalize(z_axis)

    return {
        id = id,
        key = key,
        position = position,
        y = { y_axis.x, y_axis.y, y_axis.z },
        z = { z_axis.x, z_axis.y, z_axis.z },
        size = math.min(math.max(size, MIN_SIZE), MAX_SIZE),
    }
end

local function read_state(data)
    local reader = astropath.reader(data)

    if reader:u8() ~= STATE_VERSION then
        return nil
    end

    local level_name = reader:string()
    local count = reader:u8()

    if not reader:ok() or #level_name > MAX_LEVEL_NAME or count > MAX_SPRAYS then
        return nil
    end

    local sprays = {}

    for _ = 1, count do
        local id, key = reader:u32(), reader:string()
        local position = { reader:f32(), reader:f32(), reader:f32() }
        local y = { reader:f32(), reader:f32(), reader:f32() }
        local z = { reader:f32(), reader:f32(), reader:f32() }
        local size = reader:f32()

        if not reader:ok() then
            return nil
        end

        local spray = make_spray(id, key, position, y, z, size)

        if spray then
            sprays[#sprays + 1] = spray
        end
    end

    return level_name, sprays
end

local function visible(peer, data)
    return world ~= nil and mod:get("show_others") and peer.in_game and data.level == level
end

local function request(peer, data, spray)
    if textures[spray.texture] or files.exists(spray.path) or data.bad[spray.key] then
        return
    end

    local asked = data.requested[spray.key]

    if asked and clock - asked < REQUEST_RETRY then
        return
    end

    data.requested[spray.key] = clock

    channel:send(peer, string.char(MESSAGE_REQUEST) .. spray.key)
end

local function new_entry()
    return { requested = {}, bad = {}, sprays = {}, next_at = -math.huge }
end

local function on_state(peer, data)
    local previous = others[peer]
    local level_name, sprays

    if data then
        level_name, sprays = read_state(data)
    end

    local kept = {}

    if previous then
        for _, spray in ipairs(previous.sprays) do
            kept[spray.id] = spray
        end
    end

    local entry = previous or new_entry()

    -- the first state after joining holds what the player sprayed before, it shows at once without a sound
    local arriving = entry.arrive_until ~= nil and clock < entry.arrive_until

    if level_name then
        entry.arrive_until = nil
    end

    entry.level = level_name
    entry.sprays = {}

    for _, spray in ipairs(sprays or {}) do
        local old = kept[spray.id]

        -- same spray as before, its decal stays
        if old and old.key == spray.key and old.position[1] == spray.position[1] and old.position[2] == spray.position[2]
            and old.position[3] == spray.position[3] then
            kept[spray.id] = nil
            spray = old
        else
            spray.texture = peer.steam_id .. "_" .. spray.key
            spray.path = CACHE .. "/" .. spray.texture .. ".dds"
            spray.other = true

            -- new sprays come in at most one a second whatever the sender does
            if arriving then
                spray.due = clock
            else
                spray.due = math.max(clock, entry.next_at)
                spray.fresh = true
                entry.next_at = spray.due + COOLDOWN
            end
        end

        entry.sprays[#entry.sprays + 1] = spray
    end

    for _, spray in pairs(kept) do
        hide(spray)
    end

    others[peer] = entry
    trim_textures()
    sync()
end

local function on_peer(peer, joined)
    if joined then
        local entry = others[peer] or new_entry()

        -- astropath sends a joining players state right after this, reconnecting cant be used for bursts
        if clock >= (bursts[peer.steam_id] or -math.huge) then
            entry.arrive_until = clock + JOIN_WINDOW
            bursts[peer.steam_id] = clock + BURST_INTERVAL
        end

        others[peer] = entry
        return
    end

    local data = others[peer]

    if data then
        for _, spray in ipairs(data.sprays) do
            hide(spray)
        end
    end

    others[peer] = nil
    served[peer] = nil
    trim_textures()
end

local function on_message(peer, data)
    local kind = data:byte(1)

    if kind == MESSAGE_REQUEST then
        local key = data:sub(2)
        local record = records[key]
        local times = served[peer] or {}

        served[peer] = times

        if record and (not times[key] or clock - times[key] >= SERVE_INTERVAL) then
            times[key] = clock
            channel:send(peer, string.char(MESSAGE_IMAGE) .. record)
        end
    elseif kind == MESSAGE_IMAGE then
        local entry = others[peer]
        local record = data:sub(2)
        local key = image.key(record)

        -- only images that were asked for
        if entry and entry.requested[key] and not entry.bad[key] then
            entry.requested[key] = nil
            incoming[#incoming + 1] = { peer = peer, key = key, record = record }
        end
    end
end

-- one received image per frame, unpacking runs in lua
local function take_incoming()
    local item = table.remove(incoming, 1)
    local entry = others[item.peer]

    if not entry then
        return
    end

    local side, rgba = image.unpack(item.record)

    if not side then
        entry.bad[item.key] = true
        return
    end

    files.write(CACHE .. "/" .. item.peer.steam_id .. "_" .. item.key .. ".dds", image.dds(side, rgba))
    sync()
end

-- Sync

sync = function()
    if not world or not mod:is_enabled() then
        return
    end

    local limit = mod:get("max_sprays")
    local wanted = #own_sprays > 0

    due_at = nil

    for peer, data in pairs(others) do
        local shown = visible(peer, data)
        local placed = {}

        for _, spray in ipairs(data.sprays) do
            if spray.due <= clock then
                placed[#placed + 1] = spray
            else
                spray.on = false
                hide(spray)
                due_at = math.min(due_at or spray.due, spray.due)
            end
        end

        local first = #placed - limit + 1

        for i, spray in ipairs(placed) do
            spray.on = shown and i >= first

            if spray.on then
                wanted = true
                request(peer, data, spray)
            else
                hide(spray)
            end

            -- heard once, when it comes in, and only where it shows
            if spray.fresh then
                spray.fresh = nil

                if spray.on then
                    play_sound(spray.position)
                end
            end
        end
    end

    if not wanted then
        return
    end

    ensure_decal()

    for _, spray in ipairs(own_sprays) do
        show(spray)
    end

    for _, data in pairs(others) do
        for _, spray in ipairs(data.sprays) do
            if spray.on then
                show(spray)
            end
        end
    end
end

local function prune_cache()
    files.make_directory(CACHE)

    -- left by a crash mid write
    for _, file in ipairs(files.list(CACHE, ".part")) do
        os.remove(CACHE .. "/" .. file.name)
    end

    -- own images stay, they are only made when the image is picked
    local cached = {}

    for _, file in ipairs(files.list(CACHE, ".dds")) do
        if file.name:sub(1, 5) ~= "self_" then
            cached[#cached + 1] = file
        end
    end

    if #cached <= CACHE_LIMIT then
        return
    end

    table.sort(cached, function(a, b)
        return a.written < b.written
    end)

    for i = 1, #cached - CACHE_LIMIT do
        os.remove(CACHE .. "/" .. cached[i].name)
    end
end

-- Keybind functions

mod.spray = function()
    if not mod:is_enabled() or not ready or not world then
        return
    end

    if not own.key then
        mod:echo("Pick an image in the mod options first")
        return
    end

    if clock - last_spray < COOLDOWN then
        return
    end

    local position, y, z = aim()

    if not position then
        return
    end

    last_spray = clock
    counter = counter + 1

    local texture, path = own_texture(own.key)

    own_sprays[#own_sprays + 1] = {
        id = counter,
        key = own.key,
        texture = texture,
        path = path,
        position = position,
        y = y,
        z = z,
        size = math.min(math.max(mod:get("size"), MIN_SIZE), MAX_SIZE),
    }
    trim_own()
    publish()
    trim_textures()
    sync()
    play_sound(position)
end

mod.rescan = function()
    mod.fill_image_options()
    choose(mod:get("image"))
end

-- Callbacks

mod.on_all_mods_loaded = function()
    prune_cache()
    choose(mod:get("image"))
    ready = true

    -- without astropath sprays stay local, an old one has no byte writer
    local library = get_mod("Astropath")

    astropath = library and library.api

    if not astropath or not astropath.writer then
        if astropath then
            mod:warning("Astropath is too old, other players sprays stay hidden")
        end

        astropath = nil
        return
    end

    local err

    channel, err = astropath.register(CHANNEL_ID, mod, { max_size = MAX_RECORD + 1 })

    if not channel then
        mod:error("%s", plain(err))
        return
    end

    channel:on_state(on_state)
    channel:on_peer(on_peer)
    channel:on_message(on_message)
end

mod.on_setting_changed = function(setting_id)
    if not ready then
        return
    end

    if setting_id == "image" then
        choose(mod:get("image"))
    elseif setting_id == "max_sprays" then
        trim_own()
        publish()
        trim_textures()
        sync()
    elseif setting_id == "show_others" then
        sync()
    elseif setting_id == "others_size" then
        for _, data in pairs(others) do
            for _, spray in ipairs(data.sprays) do
                hide(spray)
            end
        end

        sync()
    end
end

-- other players send their state again when the channel comes back
mod.on_disabled = function()
    if ready then
        hide_all()
        others = {}
        incoming = {}
        clear_own()
    end
end

mod.update = function(dt)
    if not ready or not mod:is_enabled() then
        return
    end

    clock = clock + dt

    local new_world = current_world()
    local new_level = new_world and current_level()

    -- the old worlds units went with it
    if new_world ~= world or new_level ~= level then
        hide_all()
        world, level = new_world, new_level
        clear_own()
        prune_cache()

        if world then
            ensure_sound()
        end

        sync()
    end

    if incoming[1] then
        take_incoming()
    end

    check_timer = check_timer - dt

    if check_timer <= 0 or due_at and clock >= due_at then
        check_timer = CHECK_INTERVAL
        sync()
    end
end

mod.on_unload = function()
    unloaded = true
    hide_all()

    for id, resource in pairs(textures) do
        Renderer.destroy_resource(resource)
        textures[id] = nil
    end

    if decal_ticket then
        get_mod("CustomAssets").release(decal_ticket)
        decal_ticket = nil
    end

    if sound_ticket then
        get_mod("CustomAssets").release(sound_ticket)
        sound_ticket = nil
    end
end
