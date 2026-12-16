# SMP Lua SDK v1

Package for developing independent server modes. Python 3.10+ and Lua 5.4
are needed only for local verification. No new dependencies are downloaded.

The exported package contains:

- `docs/LUA-API.md` — event, command, UI, entity, and storage agreements;
- `api.json` — function names and arguments from the real Lua host;
- `docs/TITLE-CATALOG.md`, `catalogs/` and `title_catalog.py` — build-specific map, vehicle, weapon, scenario and animation lookups;
- `runtime/lua_host.lua` — an exact copy of the SMP host, without RP rules;
- `examples/starter/main.lua` — an independent mode example;
- `examples/nametags/main.lua` — white, single-color, and multi-color name tags via `setPlayerNameTag`;
- `manifest.json` — the source commit and SHA-256 of every package file.

From the separate mode directory:

```console
python sdk/check.py main.lua --lua lua
```

The check loads modules through the same host as the server, verifies handler registration,
test-player entry, and the final numeric spawn coordinates.
The created account fields and starting balances are available to the check in memory. Execution is limited
to 10 seconds. Run only your trusted mode. This is not a test of connection,
payments, storage, physics, or GTA VI rendering. `api.json` describes Lua signatures;
it does not prove that the corresponding game native works.

For a real server test, use a compatible SMP build with Lua 5.4:

```console
smp-server -gamemode /path/to/absolute-rp/main.lua -lua lua -listen 127.0.0.1:7777 -state /path/to/private-data/world.json
```

Client HTML resources are connected via `--ui-resources /path/to/absolute-rp/ui`.
Saves, keys, and game files live outside the source tree.
The mode folder name and `main.lua` are part of the save namespace: keep the
name `absolute-rp` when migrating. The SDK does not give the website access to balances or passwords.

The owner updates the package from the SMP sources:

```console
python work/SMP-Absolute-RP/smp/sdk/export.py /path/to/new-sdk
```

Compare the manifest and API, run the mode checks, then replace the old package.
The name-tag color is an RGB `RRGGBB` string without `#`, defaulting to `FFFFFF`.
Instead of text, you can pass an array of fragments with individual colors,
including one letter per fragment. See `docs/LUA-API.md` and the `nametags` example.
Name appearance changes require an updated client HUD. Tab, search, and
reissuing the smallest free ID are handled by the SMP platform;
the mode does not need to duplicate the player list or keyboard handling.
There is no automatic download of a new version. To build the platform without the embedded
old RP profile, use the existing `smp_public` build tag:

```console
go build -tags smp_public -trimpath -o bin/smp-server ./cmd/server
```

Follow the offline build settings from the SMP Makefile. SDK version, network
protocol version, supported GTA VI EXE, and VIctory profile are versioned separately.
