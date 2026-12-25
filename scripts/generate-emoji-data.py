#!/usr/bin/env python3
"""Writes the emoji catalog of the Domain package from the official Unicode and CLDR files (#371).

Usage: scripts/generate-emoji-data.py [--source DIR]
Downloads the pinned files, or reads them from DIR, and fails when one differs from its recorded SHA-256.
The output depends only on those files. To upgrade: change the versions, run with --print-checksums, record them.
"""

import argparse
import hashlib
import pathlib
import re
import sys
import unicodedata
import urllib.request
import xml.etree.ElementTree as ElementTree

EMOJI_VERSION = "18.0.0"
CLDR_TAG = "release-49-1"
LANGUAGES = ["en", "fr", "vi"]

UNICODE_URL = f"https://unicode.org/Public/{EMOJI_VERSION}/emoji/emoji-test.txt"
LICENSE_URL = f"https://raw.githubusercontent.com/unicode-org/cldr/{CLDR_TAG}/LICENSE"
CLDR_URL = f"https://raw.githubusercontent.com/unicode-org/cldr/{CLDR_TAG}/common"

SOURCES = {"emoji-test.txt": UNICODE_URL, "LICENSE": LICENSE_URL}
for language in LANGUAGES:
    for folder in ["annotations", "annotationsDerived"]:
        SOURCES[f"{folder}-{language}.xml"] = f"{CLDR_URL}/{folder}/{language}.xml"

CHECKSUMS = {
    "emoji-test.txt": "8f3735cda1f92a779d78af67cf86066bb1f07143dc22f2ac29394d9bc57ab21a",
    "LICENSE": "3c1daa06f24f8df995f571c2c26010f7d6e334c8d9cfdb153050b66896eff91a",
    "annotations-en.xml": "14d0e9bb5003c085250df4ac7bd7ba1e26d92e74174d7a3a2f42dc16e07fb155",
    "annotationsDerived-en.xml": "a4a6c1a4c341d94179cb116623c5f44c47400a5bc55da483423ef7430ecf622e",
    "annotations-fr.xml": "0260cb3610c3c3a0aea24093f679f18e8e8f4bb42c8093aac7608ebbde70a6d5",
    "annotationsDerived-fr.xml": "68162c5d006c308b1ed99c6dfc8cdebe611e55ccd0addddfe375dce2510d0fcc",
    "annotations-vi.xml": "3fffc2f2e662330cb965e5be13b8224e417822ad0b20ae0b8f205f098a212cb0",
    "annotationsDerived-vi.xml": "bc0dd605678bee7f8b0af81f30f41c27a51de02b894b39d9f7379233c3ede274",
}

GROUPS = {
    "Smileys & Emotion": "people",
    "People & Body": "people",
    "Animals & Nature": "nature",
    "Food & Drink": "food",
    "Travel & Places": "travel",
    "Activities": "activities",
    "Objects": "objects",
    "Symbols": "symbols",
    "Flags": "flags",
}

TONES = range(0x1F3FB, 0x1F400)
VARIATION = 0xFE0F
LINE = re.compile(r"^([0-9A-F ]+?)\s*;\s*fully-qualified\s*#\s*\S+\s+E(\d+)\.(\d+)\s+(.+)$")

OUTPUT = pathlib.Path(__file__).resolve().parent.parent / "Packages/Domain/Sources/Domain/Resources/Emoji"


def read_sources(folder):
    files = {}
    for name, url in SOURCES.items():
        if folder:
            files[name] = (folder / name).read_bytes()
        else:
            with urllib.request.urlopen(url) as response:
                files[name] = response.read()
    return files


def verify(files):
    for name, data in files.items():
        if hashlib.sha256(data).hexdigest() != CHECKSUMS.get(name):
            sys.exit(f"{name}: SHA-256 differs from the one recorded in this script")


def slug(name):
    plain = unicodedata.normalize("NFD", name.lower())
    plain = "".join(c for c in plain if not unicodedata.combining(c))
    return re.sub(r"[^a-z0-9+-]+", "_", plain).strip("_")


def parse_emojis(text):
    """Base emojis in file order, each with its variants in one skin tone (light to dark)."""
    emojis = []
    by_key = {}
    toned = []
    group = None
    for line in text.splitlines():
        if line.startswith("# group: "):
            group = GROUPS.get(line[len("# group: "):])
            continue
        match = LINE.match(line)
        if not match or group is None:
            continue
        points = [int(code, 16) for code in match.group(1).split()]
        tones = {p for p in points if p in TONES}
        key = tuple(p for p in points if p not in TONES and p != VARIATION)
        character = "".join(map(chr, points))
        if tones:
            if len(tones) == 1:
                version = int(match.group(2)) * 10 + int(match.group(3))
                toned.append((key, tones.pop(), character, version))
            continue
        emoji = {
            "character": character,
            "version": int(match.group(2)) * 10 + int(match.group(3)),
            "group": group,
            "name": match.group(4).strip(),
            "tones": {},
            "tone_version": 0,
        }
        by_key[key] = emoji
        emojis.append(emoji)
    for key, tone, character, version in toned:
        if key in by_key and tone not in by_key[key]["tones"]:
            by_key[key]["tones"][tone] = character
            by_key[key]["tone_version"] = max(by_key[key]["tone_version"], version)
    return emojis


def parse_annotations(documents):
    names = {}
    keywords = {}
    for data in documents:
        for node in ElementTree.fromstring(data).iter("annotation"):
            character = node.get("cp").replace(chr(VARIATION), "")
            text = " ".join((node.text or "").split())
            if not text or text == "↑↑↑":
                continue
            if node.get("type") == "tts":
                names[character] = text
            else:
                keywords[character] = [word.strip() for word in text.split("|")]
    return names, keywords


def tab_separated(rows):
    for row in rows:
        if any("\t" in field or "\n" in field for field in row):
            sys.exit(f"a field holds a tab or a line break: {row}")
    return "".join("\t".join(row) + "\n" for row in rows)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=pathlib.Path)
    parser.add_argument("--print-checksums", action="store_true")
    arguments = parser.parse_args()

    files = read_sources(arguments.source)
    if arguments.print_checksums:
        for name, data in files.items():
            print(f'    "{name}": "{hashlib.sha256(data).hexdigest()}",')
        return
    verify(files)

    emojis = parse_emojis(files["emoji-test.txt"].decode("utf-8"))
    OUTPUT.mkdir(parents=True, exist_ok=True)

    rows = []
    slugs = set()
    for emoji in emojis:
        shortcode = slug(emoji["name"])
        if shortcode in slugs:
            shortcode = ""
        slugs.add(shortcode)
        tones = [emoji["tones"][tone] for tone in sorted(emoji["tones"])]
        if tones and len(tones) != len(TONES):
            sys.exit(f"{emoji['name']}: {len(tones)} skin tones")
        rows.append([
            emoji["character"], str(emoji["version"]), emoji["group"], shortcode, " ".join(tones),
            str(emoji["tone_version"]),
        ])
    (OUTPUT / "emoji.tsv").write_text(tab_separated(rows), encoding="utf-8")

    for language in LANGUAGES:
        names, keywords = parse_annotations(
            [files[f"annotations-{language}.xml"], files[f"annotationsDerived-{language}.xml"]])
        rows = []
        for emoji in emojis:
            key = emoji["character"].replace(chr(VARIATION), "")
            if key not in names:
                sys.exit(f"{language}: no name for {emoji['name']}")
            rows.append([names[key], "|".join(keywords.get(key, []))])
        (OUTPUT / f"annotations-{language}.tsv").write_text(tab_separated(rows), encoding="utf-8")

    (OUTPUT / "SOURCE.txt").write_text(
        "Generated by scripts/generate-emoji-data.py. Do not edit.\n"
        f"Unicode emoji {EMOJI_VERSION}: {UNICODE_URL}\n"
        f"Unicode CLDR {CLDR_TAG}: {CLDR_URL}\n"
        "Licence: LICENSE.txt (Unicode License v3).\n",
        encoding="utf-8")
    (OUTPUT / "LICENSE.txt").write_bytes(files["LICENSE"])
    print(f"{len(emojis)} emojis, {sum(1 for e in emojis if e['tones'])} with skin tones")


if __name__ == "__main__":
    main()
