> This project uses AI-generated code

<p align="left">
  <img src="https://github.com/user-attachments/assets/4dc256a6-8795-4c1b-885c-addf341d66eb" width="150" />
</p>

Path tracing for Source games, powered by [OpenRemix](https://github.com/OpenRenderCollective/OpenRemix).

---

> [!IMPORTANT]  
> **Supported** games are titles that are verified to be fully playable with little to no issues. **Tested** games run but are either not fully verified or have substantial issues.
### Supported Games
* Garry's Mod
* Portal 2

### Tested Games
* INFRA
* Left 4 Dead 2
* SFM
* Half-Life 2 RTX
* Portal with RTX
* Fistful of Frags
* Source SDK 2013 Multiplayer (x64 and x32)
  * Team Fortress 2 (x64)
* Source SDK 2013 Singleplayer (x32) (`upcoming` branch only)
  * Entropy: Zero 2
  * TWHL Tower: Source
  * SWELTER
  * Eye Candy 2

---
### Extra Features
- **ToPBR**: Automatically converts Source Engine materials to PBR at runtime
- **Shader Passthrough**: Original DX9 shader-based effects are passed to the Path Traced image
- Full mounting support for **Half-Life 2: RTX** and **Portal with RTX** for **Garry's Mod**, requires [RTXLauncher](https://github.com/Xenthio/RTXLauncher/releases)
- [SheepyLord's Workshop PBR mods for Garry's Mod](https://github.com/SheepyLord/Gmod-Workshop-RTX-Remix/blob/main/docs/PACKAGE_FORMAT.md)
- [Workshop and local models](gmod/addon/README.md#workshop-characters-and-props) in single-player Sandbox. Spawn props, ragdolls and friendly NPCs, wear a player model, or import models with PBR maps. Uses optional Model Hotloader files.

---
## Other Source Game Instructions
1. Download the latest [nightly-bundle](https://github.com/sambow23/SourcePT/releases/tag/nightly-bundle)
2. Depending on what architecture the game is, rename the original `shaderapidx9.dll` in `./bin` (or ./bin/win64 or ./bin/x64) to `shaderapidx9_orig.dll`.
3. Copy the binaries from either the `x86` or `x64` folders in the archive to the aforementioned `bin` folder.
4. Copy the `openremix` folder in the archive to the corresponding `bin` folder.
5. Set `-window` (and/or `-noborder`) and `-w 1920 -h 1080` (replace with your desired resolution) in the Steam Launch Options.
6. Run the game.

---
## Garry's Mod Installation Instructions
- Ensure you're on the `main` branch of Garry's Mod on Steam (not `x86-64`)
- Run the vanilla game at least once, especially if you switched branches.
- Download [RTXLauncher](https://github.com/Xenthio/RTXLauncher/releases) (Use the newer nightly if available).
- **Windows**
   - Run the launcher (**as an Administrator**)
- **Linux**
   - Ensure Steam Play is forced for Garry's Mod with either Proton Experimental or another recent Proton build.
   - Run [GModPatchTool](https://github.com/solsticegamestudios/GModPatchTool)
   - Make sure it's marked as executable `chmod +x ./RTXLauncher.Avalonia.Linux`, and run it.
- Select `Start Quick Install` on the main screen and follow the prompts when asked.
- Once it's finished, press `Launch Game` at the bottom of the launcher.

### Workshop PBR packs
On Garry's Mod x64, SourcePT checks subscribed [content packs](https://github.com/SheepyLord/Gmod-Workshop-RTX-Remix/blob/main/docs/PACKAGE_FORMAT.md)
at startup. With an OpenRemix build that provides `remixapi_SetTextureReaderEXT`, it can read
DDS textures straight from the downloaded GMA, including textures stored inside numbered
`textures-*.usdz` packs. This saves close to half the combined download and installed size for
texture-heavy packs. Mod stages and Lua add-ons still unpack normally.

The first start verifies the texture data and removes matching copies previously installed by
SourcePT. Loose texture edits take priority. Older runtimes and `OPENREMIX_PROXY_WORKSHOP_TEXTURES=0`
restore the loose copies at the next start, so allow disk space for them. Check
`bin/win64/shaderapi_proxy_diag.log` for which packs were read in place.

## Building
See [building.md](https://github.com/sambow23/SourcePT/blob/main/building.md)

## Credits
* Jane for helping me make the logo.
* Xenthio for ToPBR, Foward+, and general guidance
