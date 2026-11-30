# Fish Cooking

Every fish you catch shows up in the camp cooking menu next to your meat, plays its own cooking video and grants an equal meat buff.

## Features

- Shorefish, Tideswimmer, Dried Fish, Exquisite Dried Fish and Norgan Salmon (with their aged and rotten forms) can be cooked at camp.
- Each kind of fish has its own cooking video, day and night.
- Meat works exactly as before, including its videos.
- No game files are replaced: the mod adds new files only.

## Requirements

- [REFramework](https://github.com/praydog/REFramework) (tested with v1.5.9.1).
- **Loose File Loader must be enabled** in the REFramework menu. Without it the game cannot find the fish videos and shows the meat cooking videos instead.

## Installation

Unpack the archive into the game folder (the one with `DD2.exe`), so that `reframework` and `natives` merge with the existing folders.

To check that it works, open the REFramework menu and expand **Fish Cooking**: it should say `files: all present`.

## Uninstallation

Delete these from the game folder:

- `reframework/autorun/fish_cooking.lua`
- `reframework/autorun/fish_cooking/`
- `natives/STM/Movie/mv/fc0101` … `fc0105`
- `natives/STM/streaming/Movie/mv/fc0101` … `fc0105`

## Which fish gives which buff

Each fish gives the buff of a meat:

| Fish | Cooks like |
|---|---|
| Shorefish / Aged / Rotten | Scrag of Beast / Aged / Rotten |
| Tideswimmer / Aged / Rotten | Beast-Steak / Aged / Rotten |
| Dried Fish | Dried Meat |
| Exquisite Dried Fish | Exquisite Dried Meat |
| Norgan Salmon / Aged / Rotten | Alpine Hare Meat / Aged / Rotten |


## Bug reports

Open the REFramework menu → **Fish Cooking** → **Copy report to clipboard** and paste the text into your report, together with what you cooked and what you saw.

## Credits

- [REFramework](https://github.com/praydog/REFramework) by praydog
- [REE.PAK.Tool](https://github.com/Ekey/REE.PAK.Tool) by Ekey
- Cooking videos: [Pexels](https://www.pexels.com).