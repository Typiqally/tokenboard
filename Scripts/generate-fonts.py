#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.10"
# dependencies = ["fonttools==4.69.1"]
# ///
"""Cuts the fonts of the Linux and Windows apps out of Inter's variable font into Resources/Fonts.

Usage: Scripts/generate-fonts.py InterVariable.ttf

The source is InterVariable.ttf of Inter 4.1, https://github.com/rsms/inter/releases/tag/v4.1. macOS has its own font and
bundles none. Each file has one weight and the letters of European languages; for anything else, such as a project's
name in Japanese, both systems take a font of their own. The family has a name of its own, so that another version of
Inter on the computer never takes its place.
"""
import hashlib
import os
import sys
from pathlib import Path

# Before fontTools: the same source gives the same files on any day.
os.environ["SOURCE_DATE_EPOCH"] = "1731628800"

from fontTools import subset
from fontTools.ttLib import TTFont
from fontTools.varLib import instancer

SOURCE = "4989b125924991b90d05b2d16e0e388c48f7d5bb8b30539bbf9c755278d0ccaf"
OUTPUT = Path(__file__).resolve().parent.parent / "Resources" / "Fonts"
# File, family, weight, and the size the letters are drawn for.
CUTS = [
    ("TokenboardSans-Regular", "Tokenboard Sans", "Regular", 400, 14),
    ("TokenboardSans-Medium", "Tokenboard Sans", "Medium", 500, 14),
    ("TokenboardSans-SemiBold", "Tokenboard Sans", "SemiBold", 600, 14),
    ("TokenboardDisplay-SemiBold", "Tokenboard Display", "SemiBold", 600, 32),
]
LETTERS = [
    (0x20, 0x17F), (0x18F, 0x18F), (0x192, 0x192), (0x1A0, 0x1B0), (0x218, 0x21B), (0x2B0, 0x2FF), (0x300, 0x33F),
    (0x370, 0x45F), (0x490, 0x491), (0x1E00, 0x1EFF), (0x2000, 0x206F), (0x2070, 0x209F), (0x20A0, 0x20C0),
    (0x2100, 0x214F), (0x2190, 0x2199), (0x2200, 0x22FF), (0x25A0, 0x25FF), (0x2713, 0x2717), (0xFB00, 0xFB06),
]
FEATURES = ["calt", "case", "ccmp", "kern", "liga", "locl", "mark", "mkmk", "tnum"]


def cut(source: str, file: str, family: str, style: str, weight: int, size: int) -> None:
    font = instancer.instantiateVariableFont(TTFont(source), {"wght": weight, "opsz": size})
    options = subset.Options(layout_features=FEATURES, name_IDs=[0, 1, 2, 3, 4, 5, 6, 13, 14, 16, 17], notdef_outline=True)
    subsetter = subset.Subsetter(options)
    subsetter.populate(unicodes=[letter for first, last in LETTERS for letter in range(first, last + 1)])
    subsetter.subset(font)
    # The oldest name fields know only regular and bold, so another weight is a family of its own there.
    is_regular = style == "Regular"
    names = {
        1: family if is_regular else f"{family} {style}", 2: "Regular", 3: f"{file};Inter {font['name'].getDebugName(5)}",
        4: family if is_regular else f"{family} {style}", 6: file, 16: family, 17: style,
    }
    for number, text in names.items():
        font["name"].setName(text, number, 3, 1, 0x409)
    font["OS/2"].usWeightClass = weight
    font["OS/2"].fsSelection = font["OS/2"].fsSelection & ~0b100001 | 0b1000000
    font["head"].macStyle = 0
    if "STAT" in font:
        del font["STAT"]
    path = OUTPUT / f"{file}.ttf"
    font.save(path)
    print(f"{path.name}: {path.stat().st_size // 1024} KB, {len(font.getGlyphOrder())} glyphs")


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    found = hashlib.sha256(Path(sys.argv[1]).read_bytes()).hexdigest()
    if found != SOURCE:
        sys.exit(f"{sys.argv[1]} is not the InterVariable.ttf of Inter 4.1: {found}")
    for values in CUTS:
        cut(sys.argv[1], *values)


main()
