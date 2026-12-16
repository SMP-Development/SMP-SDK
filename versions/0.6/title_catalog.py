"""List Xbox 1.0.2.1 gameplay identifiers from a local installation. No network access."""
import argparse
import csv
import json
from pathlib import Path
import re
import struct
import subprocess
import sys
import xml.etree.ElementTree as ET


BUILD = 1794606036
BLIPS = "data.rpf/data/ui/loose/map/data/blip_data.#mt"
SCENARIOS = "data.rpf/data/scenario/info"
CONDITIONAL_ANIMS = "data.rpf/data/scenario/conditionalanims"
ANIM = "anim.rpf/anim/ingame"
WEAPONS = "packs.rpf/packs/base/data/weapons/weapon_metadata.rpf/entries"
CATALOG = Path(__file__).with_name("catalogs")


def joaat(name):
    value = 0
    for byte in name.lower().encode("ascii"):
        value = (value + byte) * 1025 & 0xffffffff
        value ^= value >> 6
    value = value * 9 & 0xffffffff
    return (value ^ (value >> 11)) * 32769 & 0xffffffff


def check_build(game):
    with (game / "game_scarlett_master.exe").open("rb") as title:
        if title.read(2) != b"MZ":
            raise ValueError("Invalid game executable")
        title.seek(60)
        title.seek(struct.unpack("<I", title.read(4))[0])
        signature, machine, _, timestamp = struct.unpack("<4sHHI", title.read(12))
        if (signature, machine, timestamp) != (b"PE\0\0", 0x8664, BUILD):
            raise ValueError("Expected the Xbox 1.0.2.1 title (PE timestamp 1794606036)")


def indexed_names(extra):
    names = {}
    for path in (CATALOG / "known-names.txt", extra):
        if path is None:
            continue
        with path.open(encoding="utf-8") as source:
            for line in source:
                token = line.strip()
                if re.fullmatch(r"[a-zA-Z0-9_@.-]{1,160}", token):
                    key = f"0x{joaat(token):08x}"
                    if key in names and names[key].lower() != token.lower():
                        raise ValueError(f"Ambiguous asset name at {key}")
                    names[key] = token.lower()
    return names


def id_at(node, field):
    child = node.find(field)
    if child is None:
        raise ValueError(f"Missing field {field}")
    return f"0x{int(child.attrib['value'], 16):08x}"


def map_icons(root, names):
    yield ("table", "hash", "name")
    for table, query in (("sprite", "hash_02D93D40/hash_728CEC21"), ("style_or_modifier", "hash_F78B2BC9")):
        entries = root.findall(query + "/Item")
        if not entries:
            raise ValueError(f"Missing map {table} table")
        for item in entries:
            key = id_at(item, "key")
            yield table, key, names.get(key, "")


def scenario_rows(documents, conditional_documents, names):
    yield "group", "hash", "name", "prop_types"
    props = {}
    for _, root in conditional_documents:
        for variant in root.findall("hash_61E6069A/Item"):
            key = id_at(variant, "hash_ACEC22BE")
            bucket = props.setdefault(key, set())
            for entry in variant.iter("hash_B655E4E7"):  # PropType in the conditional animation
                raw = entry.get("value", "0x0")
                if int(raw, 16):
                    prop = f"0x{int(raw, 16):08x}"
                    bucket.add(names.get(prop, prop))
    for group, root in documents:
        items = root.find("hash_E1024072")
        if items is None:
            raise ValueError(f"Unknown scenario schema: {group}")
        for item in items.findall("Item"):
            key = id_at(item, "hash_ACEC22BE")
            observed = set()
            for ref in item.findall("hash_61E6069A/hash_61E6069A/Item"):
                observed.update(props.get(ref.attrib["value"].lower(), ()))
            yield group, key, names.get(key, ""), "|".join(sorted(observed))


def weapon_rows(documents, names):
    types, variants = {}, {}
    for _, root in documents:
        for item in root.findall("hash_B411FA7E/Item"):
            kind = item.get("type")
            if kind == "hash_454C2E3B":
                key = id_at(item, "hash_ACEC22BE")
                clips = item.findall("hash_6D43951C/Item/hash_D1E4788A")
                types[key] = (id_at(item, "hash_66239F17"), id_at(item, "hash_5CCEFFC2"),
                              "|".join(str(int(entry.attrib["value"])) for entry in clips))
            elif kind == "hash_BC92474A":
                key = id_at(item, "hash_ACEC22BE")
                variants[key] = id_at(item, "hash_A99C100B")
    if not types or not variants:
        raise ValueError("Weapon or inventory variant table missing")
    yield "weapon_type", "name", "group", "slot", "clip_sizes", "item_hashes"
    for key in sorted(types, key=lambda value: names.get(value, value)):
        related = sorted(item for item, base in variants.items() if base == key)
        yield key, names.get(key, ""), *types[key], "|".join(related)


def clip_rows(read, archive, dictionary):
    packs = json.loads(read("ls", "--json", "-r", ANIM))
    if archive and archive not in {p["path"] for p in packs if p["kind"] == "rpf"}:
        raise ValueError("Animation archive not in title")
    yield "archive", "dictionary", "clip", "seconds"
    found = False
    for pack in packs:
        if pack["kind"] != "rpf" or (archive and pack["path"] != archive):
            continue
        base = f"{ANIM}/{pack['path']}"
        for entry in json.loads(read("ls", "--json", base)):
            path = entry["path"]
            if not path.endswith(".#cd"):
                continue
            name = path[:-4]
            if dictionary is None:
                yield pack["path"], name, "", ""
                continue
            if name != dictionary:
                continue
            found = True
            data = read("clips", base + "/" + path)
            for line in data.splitlines():
                match = re.match(r"^\s+(\S+)\s+([0-9.]+)s\s+", line)
                if match:
                    yield pack["path"], name, *match.groups()
    if dictionary and not found:
        raise ValueError("Animation dictionary not in selected archive")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kind", choices=("icons", "scenarios", "clips", "weapons"))
    parser.add_argument("--game", type=Path, required=True)
    parser.add_argument("--reader", type=Path, required=True, help="Local OpenRAGE executable (tested on 0.6.0)")
    parser.add_argument("--names", type=Path, help="Optional local name candidates, one identifier per line")
    parser.add_argument("--archive", help="Limit clips to one animation archive relative to anim/ingame/")
    parser.add_argument("--dictionary", help="Show clips in this exact dictionary; omit to list dictionary names")
    args = parser.parse_args()
    if (args.archive or args.dictionary) and args.kind != "clips":
        parser.error("--archive and --dictionary apply to clips")
    check_build(args.game)
    names = indexed_names(args.names)

    def read(*command):
        return subprocess.check_output([args.reader.resolve(), "--game", args.game.resolve(), *command],
                                       text=True, encoding="utf-8")

    def documents(folder):
        for entry in json.loads(read("ls", "--json", folder)):
            path = entry["path"]
            if path.endswith(".#mt"):
                yield path[:-4], ET.fromstring(read("xml", folder + "/" + path))

    if args.kind == "icons":
        rows = map_icons(ET.fromstring(read("xml", BLIPS)), names)
    elif args.kind == "scenarios":
        rows = scenario_rows(documents(SCENARIOS), documents(CONDITIONAL_ANIMS), names)
    elif args.kind == "weapons":
        rows = weapon_rows(documents(WEAPONS), names)
    else:
        rows = clip_rows(read, args.archive, args.dictionary)
    sys.stdout.reconfigure(encoding="utf-8", newline="")
    csv.writer(sys.stdout, lineterminator="\n").writerows(rows)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, ET.ParseError, struct.error, subprocess.CalledProcessError) as error:
        sys.exit(f"Catalog failed: {error}")
