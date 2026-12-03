"""Builds the release archive dist/FishCooking-<version>.zip.

usage: python tools/package.py

The archive mirrors the game folder: reframework/ and natives/ unpack straight into it.
Development files (recon_*.lua, video sources, previews) are left out.
"""
import os
import re
import sys
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPTS = [
    "reframework/autorun/fish_cooking.lua",
    "reframework/autorun/fish_cooking/main.lua",
    "reframework/autorun/fish_cooking/camp.lua",
    "reframework/autorun/fish_cooking/movies.lua",
    "reframework/autorun/fish_cooking/memory.lua",
]
MOVIES = ["fc0101", "fc0102", "fc0103", "fc0104", "fc0105"]
HEADER_SIZE = 38


def main():
    main_lua = open(os.path.join(ROOT, SCRIPTS[1]), encoding="utf-8").read()
    version = re.search(r'^local VERSION = "([^"]+)"', main_lua, re.M).group(1)
    if not re.search(r"^local DEV = false$", main_lua, re.M):
        sys.exit("main.lua: set DEV = false before packaging")
    if not re.search(r"^local BUFFS_ENABLED = false$", main_lua, re.M):
        sys.exit("main.lua: buffs.lua is not packaged; set BUFFS_ENABLED = false or add it to SCRIPTS")

    files = list(SCRIPTS)
    for name in MOVIES:
        # Each movie comes in two variants, like the game's: 1080p and 4K ("_00").
        for variant in (name, name + "_00"):
            header = f"natives/STM/Movie/mv/{name}/{variant}.mov.1.X64"
            stream = f"natives/STM/streaming/Movie/mv/{name}/{variant}.mov.1.X64"
            if os.path.getsize(os.path.join(ROOT, header)) != HEADER_SIZE:
                sys.exit(f"{header}: unexpected size")
            files += [header, stream]

    os.makedirs(os.path.join(ROOT, "dist"), exist_ok=True)
    target = os.path.join(ROOT, "dist", f"FishCooking-{version}.zip")
    with zipfile.ZipFile(target, "w") as archive:
        for path in files:
            # Videos are already compressed; storing them keeps packaging fast.
            method = zipfile.ZIP_STORED if path.startswith("natives/STM/streaming") else zipfile.ZIP_DEFLATED
            archive.write(os.path.join(ROOT, path), path, compress_type=method)
    print(f"{target}: {len(files)} files, {os.path.getsize(target) / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
