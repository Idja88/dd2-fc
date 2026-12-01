# Fish Cooking

Every fish you posses in the inventory shows up in the camp cooking menu next to your meat, plays its own cooking video and grants an equal meat buff.

## Features

- Shorefish, Tideswimmer, Dried Fish, Exquisite Dried Fish and Norgan Salmon can be cooked at camp, aged and rotten variants too.
- Each kind of fish has its own cooking video.
- No game files are replaced.

## Requirements

- [REFramework](https://github.com/praydog/REFramework) (tested with v1.5.9.1).
- **Loose File Loader must be enabled** in the REFramework menu. Without it the game cannot find the fish videos and shows the meat cooking videos instead.

## Installation

Unpack the archive into the game folder.

To check that it works, open the REFramework menu and expand **Fish Cooking**: it should say `files: all present`.

## Uninstallation

Delete these from the game folder:

- `reframework/autorun/fish_cooking.lua`
- `reframework/autorun/fish_cooking/`
- `natives/STM/Movie/mv/fc0101` … `fc0105`
- `natives/STM/streaming/Movie/mv/fc0101` … `fc0105`

## Which fish gives which buff

| Fish | Meat |
|---|---|
| Shorefish / Aged / Rotten | Scrag of Beast / Aged / Rotten |
| Tideswimmer / Aged / Rotten | Beast-Steak / Aged / Rotten |
| Dried Fish | Dried Meat |
| Exquisite Dried Fish | Exquisite Dried Meat |
| Norgan Salmon / Aged / Rotten | Alpine Hare Meat / Aged / Rotten |


## Plans

In progress:

- Fish-specific buffs: each fish gets its own buff values instead of copying the matching meat, and you can tune them in a config file.

Long-term ideas:

- A fuller camp cooking system: recipes that combine fish, meat and other ingredients into meals with their own effects, in the spirit of Monster Hunter's meals.

No release dates: these are plans, not promises.

## Bug reports

Open the REFramework menu → **Fish Cooking** → **Copy report to clipboard** and paste the text into your report, together with what you cooked and what you saw.

## Credits

- [REFramework](https://github.com/praydog/REFramework) by praydog
- [REE.PAK.Tool](https://github.com/Ekey/REE.PAK.Tool) by Ekey
- Cooking videos: [Pexels](https://www.pexels.com).