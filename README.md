# FAF rebuild updater

These scripts install or update [RTS Core Engine](https://github.com/ThomasMonkman/rts-core-engine) (the Forged Alliance engine rebuild) and the [FAF game code](https://github.com/FAForever/fa) it runs. There is one script for each of Windows, macOS and Linux.

## Before you start

- You need your own copy of Supreme Commander: Forged Alliance (Steam or GOG).
- Close the game if it is running.

## Get the files

Download the [latest release](https://github.com/david1alvarez/faf-rebuild-updater/releases/latest). Take the `.zip` on Windows or the `.tar.gz` on macOS and Linux, and unpack it anywhere.

If you use git, you can clone it instead:

```bash
git clone https://github.com/david1alvarez/faf-rebuild-updater.git
```

## Run it

Open a terminal in that folder and run the script for your system.

Windows (PowerShell):

```powershell
powershell -ExecutionPolicy Bypass -File .\update-faf-rebuild-windows.ps1
```

macOS:

```bash
bash update-faf-rebuild-macos.sh
```

Linux:

```bash
bash update-faf-rebuild-linux.sh
```

This installs the latest release of both. The game goes in `C:\Games\rts-core-engine` on Windows and `~/Games/rts-core-engine` on macOS and Linux.

## Play

Start the game with the Play FAF file in the install folder (`Play FAF.bat`, `Play FAF.command` or `Play FAF.sh`). If it cannot find Forged Alliance on the first start, it asks you for the folder.

On macOS, leave the app in the install folder. Do not move it to Applications.

## Playing together

Everyone in a game needs the same engine version and the same FAF version. Agree on both and have everyone run the same line.

Windows:

```powershell
powershell -ExecutionPolicy Bypass -File .\update-faf-rebuild-windows.ps1 -EngineVersion v0.5.5 -FafVersion 3841
```

macOS and Linux (use the script for your system):

```bash
bash update-faf-rebuild-linux.sh --engine-version v0.5.5 --faf-version 3841
```

The script ends with a line like this:

```
You are running: 0.5.5+3e5a1504, FAF 3841, Lua 90e36caa
```

Compare it with your friends. If the lines match, you can join each other. If the game says "Different versions", someone has a different line.

## Useful options

| Windows | macOS and Linux | What it does |
| --- | --- | --- |
| `-DryRun` | `--dry-run` | Shows what would happen and changes nothing |
| `-InstallDir <folder>` | `--install-dir <folder>` | Uses a different install folder |
| `-EngineVersion <tag>` | `--engine-version <tag>` | Picks an engine release (for example `v0.5.5`) |
| `-FafVersion <tag>` | `--faf-version <tag>` | Picks a FAF release (for example `3841`) |

The top of each script lists the rest.

## What it leaves alone

Your settings, replays, maps and mods are not touched. Only the engine files and the `fa` folder inside the install folder are replaced.
