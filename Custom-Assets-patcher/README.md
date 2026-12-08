https://www.nexusmods.com/warhammer40kdarktide/mods/1200
# Custom Assets

Puts custom cooked assets (units, materials, textures, animations, particles...) from mods into the game, so mods can load them like the game's own.

## Install

Download it from Nexus and copy whats inside into the game folder. It patches by itself when the game starts.

Put `CustomAssets` before mods that use it in `mod_load_order.txt`.

Coming from the old bat version: delete `mods/CustomAssets` first, then copy the new files in.

To check it worked, type `/custom_assets_list` in chat. It lists every installed asset, or says none are installed.

## Assets

Put assets in:

```text
mods/<YourMod>/Custom/<AssetName>/
```

`<YourMod>` is a mod folder with a `<YourMod>.mod` file. Each folder in `Custom` is one asset, and gets its own package. An asset folder can be one of two things:

### A folder with a build.json

`build.json` lists the resources in the folder. The Darktide asset compiler writes one, but you can also write it yourself. The smallest one:

```json
{
    "resources": [
        { "key": { "type": "unit", "name": "content/mods/my_mod/my_unit" }, "file": { "path": "my_unit.unit" } },
        { "key": { "type": "texture", "name": "content/mods/my_mod/my_texture" }, "file": { "path": "my_texture.texture" },
          "stream": { "file": { "path": "my_texture.texture.stream" } } }
    ]
}
```

- `key`: the resource's type and name, the name the game loads it by
- `file.path`: the cooked file, relative to the asset folder
- `stream.file.path`: its `.stream` file, if it has one

Optional fields:

- `roots`: a list of keys. The first one picks the asset's `primary` resource (otherwise a unit, then material, texture, animation, bones, state machine, particles, in that order)
- `external_resources`: resources the asset uses but doesnt carry, as `{ "key": {...}, "package_member": true }`. With `package_member` they go into the asset's package too, and if one belongs to another asset, that asset's resources come along. An asset that uses a `content/mods/custom_assets/...` resource no installed asset has is skipped
- `package`: `{ "key": { "type": "package", "name": "..." } }` to name the package yourself instead of the generated name

Any other field is ignored.

### Any folder of cooked resources

Without a build.json every file in the folder (and its subfolders) that is a cooked Darktide resource is used, for example files extracted from the game's bundles with their header. Each resource's name comes from its path in the folder: `content/mods/my_mod/my_unit.unit` in the folder is the unit `content/mods/my_mod/my_unit`. If the path doesnt match the name inside the file, the resource is only known by its hash, `#ID[0123456789abcdef]`. A resource that has a stream needs the stream file in the folder too, at the path the resource names or anywhere with that file name.

### What happens to them

A folder that can't be installed is skipped, the rest still go in. Ingame `/custom_assets_status` lists the skipped folders and why. The log is `tools/custom-assets-patch.log`.

If two folders have the same resource and the files are identical (like the same copy of a game shader), both folders are installed. If the files differ, the one that was installed first keeps it.

Empty folders are ignored.

## Without the Lua API

The Lua API is optional. Assets are patched and registered with the game either way, so a mod can load the package itself.

Every asset folder gets its own package:

```text
content/mods/custom_assets/packages/<hash>
```

`<hash>` is the murmur64 of `<YourMod>:<AssetName>` (mod folder and asset folder name) as 16 hex digits, so it stays the same as long as the folder names do. For example `SDKTestBench:sdk_flow` is `content/mods/custom_assets/packages/f921a30adb966ee7`.

The manifest `tools/custom-assets-manifest.json` lists every asset with its `package_name`.

When you load a package yourself and destroy units that use it, release the package a frame later, not in the same frame. Effects the units started still use it until the next world update. The API does this for you.

# Custom Assets API

Put `CustomAssets` before mods that use it in `mod_load_order.txt`.

```lua
local custom_assets = get_mod("CustomAssets")

if not custom_assets or not custom_assets.is_api_compatible(2) then
    return
end
```

Functions return their result, or `nil` and an error message.

## Example

Spawns the unit of `mods/MyMod/Custom/MyAsset/` 2 m from you with `/my_spawn`, and removes it again with `/my_clear`:

```lua
local mod = get_mod("MyMod")
local custom_assets = get_mod("CustomAssets")
local spawned = nil

mod:command("my_spawn", "spawn my unit", function()
    if spawned then return end
    local ticket, err = custom_assets.acquire(mod, "MyMod:MyAsset", function(ticket, asset, err)
        if err then
            mod:error(err)
            return
        end
        local world = Managers.world:world("level_world")
        local player_unit = Managers.player:local_player(1).player_unit
        local position = Unit.world_position(player_unit, 1) + Vector3(0, 2, 0)
        spawned = { ticket = ticket, unit = World.spawn_unit_ex(world, asset.primary.name, nil, position) }
    end)
    if not ticket then mod:error(err) end
end)

mod:command("my_clear", "remove my unit", function()
    if not spawned then return end
    World.destroy_unit(Managers.world:world("level_world"), spawned.unit)
    custom_assets.release(spawned.ticket)
    spawned = nil
end)

mod.on_unload = function()
    custom_assets.release_owner(mod)
end
```

## Find assets

Asset IDs are `<Mod>:<Folder>`.

```lua
local asset, err = custom_assets.get_asset("MyMod:MyAsset")
local all = custom_assets.list_assets()
local mine = custom_assets.list_assets("MyMod")
```

An asset is a table with:

- `logical_id`: `"MyMod:MyAsset"`, `owner`: `"MyMod"`, `id`: `"MyAsset"`
- `package_name`: the package the asset loads with
- `primary`: `{ engine_type, name }`, the main resource (a unit if it has one)
- `resources`: every resource as `{ engine_type, name, stream, loaded_bytes, streamed_bytes }` (`stream` only if it has one)
- `kind`: the primary resource's type, `unit_kind`: `static`, `rigged` or `animated` for units
- `loaded_bytes` / `streamed_bytes`: memory it takes when loaded, and texture detail streamed on top

## Find resources

```lua
local resource, err = custom_assets.resolve_resource(
    "unit",
    "content/mods/my_mod/my_unit"
)

local all = custom_assets.list_resources()
local textures = custom_assets.list_resources("texture")
local mine = custom_assets.list_resources(nil, "MyMod")
```

A resource is a table with `engine_type`, `name`, `stream` and `asset`, the asset that carries it.

Hash-only resources use `#ID[0123456789abcdef]`.

## Load

Load an asset:

```lua
local ticket, err = custom_assets.acquire(mod, "MyMod:MyAsset", function(ticket, asset, err)
    if err then
        mod:error(err)
        return
    end
    -- the asset's resources can be used now
end)
```

Load the package that owns a resource:

```lua
local ticket, err = custom_assets.acquire_resource(
    mod,
    "unit",
    "content/mods/my_mod/my_unit",
    function(ticket, resource, err)
        if err then
            mod:error(err)
            return
        end
        -- resource.name can be spawned now
    end
)
```

If you already have a Custom Assets package name:

```lua
local ticket, err = custom_assets.acquire_package(mod, asset.package_name, callback)
```

The callback always runs on a later frame (through `CustomAssets.update`), also when the package was already loaded.
Keep the ticket while you need the package.

Optional load options:

```lua
{
    prioritize = true,
    resident = false,
    reference_name = "MyMod:thing",
}
```

## Release

```lua
custom_assets.release(ticket)
custom_assets.release_owner(mod)
```

Typical cleanup:

```lua
mod.on_unload = function()
    custom_assets.release_owner(mod)
end
```

## Status

```lua
custom_assets.status(ticket)
custom_assets.can_get_resource("unit", "content/mods/my_mod/my_unit")
custom_assets.stats()
```

Ticket states: `pending`, `loaded`, `released`, `failed`, `stale`, `unknown`.

`stats()` also has `skipped_count`, the number of asset folders that couldnt be installed.

Chat commands: `/custom_assets_list` (installed assets), `/custom_assets_status` (counts, whats loaded now, skipped folders), `/custom_assets_check MyMod:MyAsset` (loads one asset and says if it worked).

## API

```lua
custom_assets.is_api_compatible(version)
custom_assets.get_asset(logical_id)
custom_assets.list_assets(owner)
custom_assets.resolve_resource(engine_type, name)
custom_assets.list_resources(engine_type, owner)
custom_assets.acquire(owner, logical_id, callback, options)
custom_assets.acquire_resource(owner, engine_type, name, callback, options)
custom_assets.acquire_package(owner, package_name, callback, options)
custom_assets.release(ticket)
custom_assets.release_owner(owner)
custom_assets.status(ticket)
custom_assets.can_get_resource(engine_type, name)
custom_assets.stats()
```

# Building

The folders are laid out like the install, with the code where the exe and dll go: `tools/` is the patcher, `binaries/plugins/` the game plugin that runs it at startup. With Visual Studio's C++ build tools:

```text
cmake -S tools -B build/tools -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build/tools
cmake -S binaries/plugins -B build/plugins -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build/plugins
```
