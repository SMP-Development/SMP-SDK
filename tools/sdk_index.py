"""Write versions/*/API.md and CHANGES.md from the exported SDK lines.

Run from the repository root after adding or replacing a folder in versions/:
    python tools/sdk_index.py
The function list comes from each line's api.json; events come from its Lua host."""
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]


def line_key(name):
    return tuple(int(part) for part in name.split("."))


def events(host):
    block = re.search(r'\(\[\[(.*?)\]\]\):gmatch\("%S\+"\)\s*do\s+supported', host, re.S)
    if block:
        return sorted(set(block.group(1).split()))
    # Older hosts compare the name inside api.on itself.
    body = re.search(r'function api\.on\(event,\s*fn\)(.*?)\nend', host, re.S)
    return sorted(set(re.findall(r'event\s*==\s*"(\w+)"', body.group(1)))) if body else []


def load(folder):
    host = (folder / "runtime/lua_host.lua").read_text(encoding="utf-8")
    manifest = json.loads((folder / "manifest.json").read_text(encoding="utf-8"))
    functions = json.loads((folder / "api.json").read_text(encoding="utf-8"))
    return {"name": folder.name, "folder": folder, "functions": functions, "events": events(host),
            "commit": manifest.get("source_commit", "")}


def signature(name, params):
    return f"smp.{name}({', '.join(p.strip() for p in params)})"


def main():
    folders = sorted((p for p in (ROOT / "versions").iterdir() if p.is_dir()), key=lambda p: line_key(p.name))
    lines = [load(folder) for folder in folders]
    since_function, since_event = {}, {}
    for line in lines:
        for name in line["functions"]:
            since_function.setdefault(name, line["name"])
        for name in line["events"]:
            since_event.setdefault(name, line["name"])
    for line in lines:
        rows = [f"# SMP Lua SDK {line['name']}: API index", "",
                f"{len(line['functions'])} functions and {len(line['events'])} events of the Lua host in this line, "
                f"exported from SMP-Server `{line['commit'][:12]}`. The full guide with examples is "
                "[docs/LUA-API.md](docs/LUA-API.md); [CHANGES.md](../../CHANGES.md) lists what each line added or removed.", "",
                "## Events", "", "Register a handler with `smp.on(\"name\", function(...) ... end)`.", "",
                "| Event | Since |", "|---|---|"]
        rows += [f"| `{name}` | {since_event[name]} |" for name in line["events"]]
        rows += ["", "## Functions", "", "| Function | Since |", "|---|---|"]
        rows += [f"| `{signature(name, params)}` | {since_function[name]} |"
                 for name, params in sorted(line["functions"].items(), key=lambda item: item[0].lower())]
        (line["folder"] / "API.md").write_text("\n".join(rows) + "\n", encoding="utf-8", newline="\n")
    out = ["# Changes between SDK lines", "",
           "Generated from the `api.json` and the Lua host of each line. Parameter names are the host's own; "
           "a renamed parameter can be a documentation change only. Read the line's `docs/LUA-API.md` for behaviour.", ""]
    for previous, line in reversed(list(zip([None] + lines[:-1], lines))):
        out += [f"## {line['name']}", ""]
        if previous is None:
            out += [f"First published line: {len(line['functions'])} functions and {len(line['events'])} events.", ""]
            continue
        old, new = previous["functions"], line["functions"]
        added = sorted(set(new) - set(old), key=str.lower)
        removed = sorted(set(old) - set(new), key=str.lower)
        changed = sorted((n for n in set(old) & set(new) if [p.strip() for p in old[n]] != [p.strip() for p in new[n]]), key=str.lower)
        new_events = sorted(set(line["events"]) - set(previous["events"]))
        gone_events = sorted(set(previous["events"]) - set(line["events"]))
        if not (added or removed or changed or new_events or gone_events):
            out += [f"The function and event lists match {previous['name']}; changes are in behaviour only (see the docs).", ""]
            continue
        for title, names, render in (
                ("New functions", added, lambda n: f"`{signature(n, new[n])}`"),
                ("Removed functions", removed, lambda n: f"`{signature(n, old[n])}`"),
                ("Changed parameters", changed, lambda n: f"`{signature(n, old[n])}` → `{signature(n, new[n])}`"),
                ("New events", new_events, lambda n: f"`{n}`"),
                ("Removed events", gone_events, lambda n: f"`{n}`")):
            if names:
                out += [f"{title} ({len(names)}):", ""] + [f"- {render(n)}" for n in names] + [""]
    (ROOT / "CHANGES.md").write_text("\n".join(out).rstrip() + "\n", encoding="utf-8", newline="\n")
    print(", ".join(f"{l['name']}: {len(l['functions'])} functions, {len(l['events'])} events" for l in lines))


if __name__ == "__main__":
    main()
