**English** | [Русский](README.ru.md)

# SMP Lua SDK

An SMP server is the SMP core plus a game mode written in Lua 5.4. This repository holds the SDK of every SMP line, so you can read the API your server actually runs, and the server builds of each line for Windows and Linux.

## Versions

A server reports its version as `major.minor.patch`. Patches of one line share the same Lua API, so the SDK is kept per line. Players need an SMP client of the same line as the server.

| SDK line | Server | Released | Lua API | Server download |
|---|---|---|---|---|
| [0.10](versions/0.10) | 0.10.0, C++ over GameNetworkingSockets | 17 Dec 2026 | 227 functions, 45 events | [Windows, Linux](https://github.com/SMP-Development/SMP-SDK/releases/tag/server-0.10.0) |
| [0.9](versions/0.9) | 0.9.0, Go | 4 Dec 2026 | 173 functions, 29 events | [Windows, Linux](https://github.com/SMP-Development/SMP-SDK/releases/tag/server-0.9.0) |
| [0.8](versions/0.8) | 0.8.1, Go | 4 Dec 2026 | 173 functions, 29 events | [Windows, Linux](https://github.com/SMP-Development/SMP-SDK/releases/tag/server-0.8.1) |
| [0.7](versions/0.7) | 0.7.0, Go | 4 Dec 2026 | 173 functions, 29 events | [Windows, Linux](https://github.com/SMP-Development/SMP-SDK/releases/tag/server-0.7.0) |
| [0.6](versions/0.6) | 0.6.1, Go | 3 Dec 2026 | 161 functions, 27 events | [Windows, Linux](https://github.com/SMP-Development/SMP-SDK/releases/tag/server-0.6.1) |

Current SMP launchers connect only over GameNetworkingSockets, so they join 0.10 servers. The Go servers of 0.6 to 0.9 stay here for modes written against those lines; they need an external Lua 5.4 interpreter (`-lua`).

[CHANGES.md](CHANGES.md) lists the functions, parameters and events each line added or removed.

## What a line contains

| Path | Contents |
|---|---|
| `API.md` | Every function and event of the line, with the line that introduced it |
| `docs/LUA-API.md` | The guide: events, commands, dialogs, entities, storage, with examples |
| `api.json` | Function names and parameters, read from the real Lua host |
| `runtime/lua_host.lua` | The exact Lua host of that server, without RP rules |
| `examples/` | A starter mode and other small examples |
| `check/` (0.10) or `check.py` (0.6 to 0.9) | The local mode checker |
| `catalogs/`, `docs/TITLE-CATALOG.md` | Vehicle, weapon, map icon and name lookups of the game build |
| `manifest.json` | The SMP-Server commit and the SHA-256 of every file |

## Writing a mode

A mode is a folder with `main.lua`. It registers handlers and commands through `smp`:

```lua
local names = {}
smp.on("join", function(id, name) names[id] = name end)
smp.on("spawn", function(id) return {-2352.71, -5522.37, 7.018, 0, 1} end)
smp.command("hello", function(id) return "Hello, " .. names[id] end)
```

Since 0.10 a mode can answer each player in their language: `smp.getPlayerLanguage(id)` returns `"ru"` or `"en"` for clients of 0.10 and `nil` for older ones.

Check a mode against the 0.10 SDK before starting a server (Rust 1.92+ and Lua 5.4):

```console
cargo run --locked --manifest-path versions/0.10/check/Cargo.toml -- path/to/main.lua --lua lua
```

The checker runs the real host through start, join and spawn with in-memory data. It does not test networking, storage or the game itself.

## Running a server

Download the archive of your line and system from the table, unpack it and start the server from a folder of your own:

```console
smp-server -gamemode path/to/main.lua -state data/world.json -listen 127.0.0.1:7777
```

Each archive has a README with the exact command and its third-party notices; `SHA256SUMS` in the release lists the checksums. A 0.10 server reachable from the internet needs a GNS certificate for its public address, signed by the SMP team, and `-public-join`. To get one, or a place in the Hosted list of the launcher, see [6mp.pro](https://6mp.pro/creators.html).

## Maintainers

A new line goes into `versions/<major.minor>/`, exported from SMP-Server with `cargo run --locked --manifest-path tools/Cargo.toml --bin smp-sdk-export -- <folder>`. Then run `python tools/sdk_index.py` to rewrite `API.md` and `CHANGES.md`, and publish the server archives as a `server-<version>` release. The 0.6 to 0.9 lines were exported from SMP-Server history with the file names of their own exporter (`sdk/export.py`).

The SDK is under the MIT license ([versions/0.10/LICENSE](versions/0.10/LICENSE)).
