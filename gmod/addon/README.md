# SourcePT addon for Garry's Mod

Copy the `sourcept` folder into `garrysmod/addons`.

## Light tools

Six tools in the spawn menu's tool list under **SourcePT**, one for each kind of light the OpenRemix runtime
has: sphere (a spot light with a cone), rect, disk, cylinder, distant and dome.

- Left click makes a light where you aim, or applies the tool's settings to the light you aim at.
- Right click copies the settings of the light you aim at.
- A light is an entity (`sourcept_light`) that is never drawn itself. While you hold the physics gun or the tool
  gun, a gizmo is drawn over the view in its place: the light's shape, size, direction and cone in outline, in
  the light's colour, with its settings beneath (`sourcept_light_gizmos`: 0 never, 1 with those weapons, 2
  always). Grab it at the square in the middle, press Use on it to turn it on and off, or hold C and right-click
  it to edit its properties. It is undone, cleaned up, limited
  (`sbox_maxsourcept_lights`, 50) and duplicated like other tool entities.
- A dome light replaces the map's sky light while it is on; the last one made is the one that shows.

The lights exist only for players running SourcePT. On a server every such player sees them; others see the
handles and no light.

## Workshop characters

The character picker runs in **single-player Sandbox on Windows x64**. It uses the character data in
subscribed packs such as [Silver Palace](https://steamcommunity.com/sharedfiles/filedetails/?id=3842803164).
It can also import local character models and their PBR maps. It leaves out static props, custom joint
controllers, active ragdolls and damage effects. If you run the full Model Hotloader, use its **External Models** tab.

### One-time setup

1. Close the game. Download the [Model Hotloader 2.4.1 Windows OpenGL/Remix archive](https://github.com/SheepyLord/Gmod-Model-Hotloader-with-Vulkan/releases/download/2.4.1/Model-Hotloader-2.4.1-e5af17c8-win64-opengl-remix.zip).
2. In the archive's `GarrysMod` folder, copy the three files below into the **copy of Garry's Mod
   that runs SourcePT**, keeping the same paths. They work together as a set. If you already have the
   complete 2.4.1 native files, skip this step.

   ```text
   mmdhl_vanilla_runtime_win64.dll
   garrysmod/lua/bin/gmcl_mmdhl_vanilla_win64.dll
   garrysmod/lua/bin/gmsv_mmdhl_vanilla_win64.dll
   ```

3. **For local imports**, also copy the following two files from that same archive. The import worker
   runs in its own process and needs the runtime beside it. Workshop characters need only the three
   files above.

   ```text
   garrysmod/lua/bin/mmdhl_vanilla_worker.exe
   garrysmod/lua/bin/mmdhl_vanilla_runtime_win64.dll
   ```

4. Start a map with the matching SourcePT proxy and add-on. For a manual install, put the
   `sourcept` folder from this directory in `garrysmod/addons`. The launcher installs it with the proxy.

The game downloads no native code for this feature. The picker does not need Hotloader's Workshop
add-on, alternate renderer or active-ragdoll module. It uses the 2.4.1
[engine profiles](https://github.com/SheepyLord/Gmod-Model-Hotloader-with-Vulkan/blob/0b6c99aa678ab0b208a81ea83dd27f78be0493cf/addon/lua/mmdhl/compatibility_policy.lua).

### Using the picker

Aim at open ground and choose **Q → Utilities → SourcePT → Workshop characters → Choose or import a character**.
The console command is `sourcept_characters`. Search by pack or character, select a row, then choose
**Spawn ragdoll**, **Spawn NPC** or **Use as player model**. The NPC is a friendly Citizen.
The checkbox switches NPC and player animations between the game's female and male animation sets.

The first use verifies and prepares just that character under `garrysmod/data/mmd_hotloader`.
Leave room for decoded models and generated materials. Ragdolls and NPCs support Sandbox undo.
The player choice lasts through respawns on the current map. **Restore player model** switches back.
The picker leaves the normal first-person view alone.

### Importing local models and PBR maps

1. Choose **Import local model**. Use the Windows picker to select a PMX, PMD, VRM or a rigged FBX,
   glTF/GLB or DAE character. Keep its original textures with it. The worker uses automatic bone matching.
   Models that need manual bone assignment require the full Hotloader.
2. Find the new row under **Local imports** and choose **PBR maps**. The model supplies its own
   base textures. **Match a PBR folder** reads matching images directly inside the folder you choose.
   For `body_D.png` or `body_basecolor.png`, these are example filenames.

   | Map | Example | Channel |
   | --- | --- | --- |
   | Normal | `body_N.dds` or `body_normal.png` | DirectX by default. Use `body_normalGL.png` or tick OpenGL for +Y |
   | Roughness | `body_R.png` or `body_roughness.dds` | Red |
   | Metalness | `body_M.png` or `body_metallic.dds` | Red |
   | Emission | `body_E.png` or `body_emissive.png` | RGB |
   | Combined | `body_ORM.png` | Green roughness and blue metalness. The red occlusion channel is unused |

3. For different filenames or ambiguous matches, select a material and click a map type to pick
   that image. Separate roughness and metallic files take precedence during folder matching.
   A manual packed map replaces both. **Clear** removes that assignment.

The picker supports DDS, PNG, JPEG, BMP and true-colour TGA images up to 256 MiB each, subject to
OpenRemix's decoder limits. The player chooses the model and each folder or individual image.
Map copies and assignments stay under `garrysmod/data/sourcept/character_pbr`, so the source folder
does not have to remain available. The picker reads the local list under `garrysmod/data/sourcept/characters`.
Workshop PBR uses the pack's own USD files automatically, including when a local model shares a
texture that a mod replaces.

## For scripts

The wrapper puts a `sourcept` table in the client's Lua state (`src/gmod_lua.cpp` lists its fields):

```lua
if sourcept then
  sourcept.SetLight("my_light", {
    type = "rect",                 -- sphere, rect, disk, cylinder, distant, dome
    pos = Vector(0, 0, 100), angles = Angle(90, 0, 0),
    color = Color(255, 200, 150), brightness = 40,
    width = 32, height = 32,
  })
  sourcept.RemoveLight("my_light")
end
```

A light stays until it is removed or the map changes. The table appears once the first frame of a map has been
drawn, so look for it when you use it and not when your file loads.
