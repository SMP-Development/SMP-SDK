# Xbox 1.0.2.1 title catalog

The SDK includes compact CSV lookup tables. A catalog entry identifies a definition in the title. Model availability, attachment prerequisites, a playable skeleton and the current game task can affect a particular request.

| File in `catalogs/` | Contents |
|---|---|
| `map-icons.csv` | GTA map sprites with service-oriented examples, three style hashes and six colour modifiers. The fire and monument sprites are choices for a fire station and city hall. |
| `vehicles.csv` | 327 vehicle names, full model keys for `createVehicle`, 32-bit model hashes, kind, and underlying game vehicle type. The title groups road trailers under the car engine type. |
| `weapons.csv` | 112 weapon types with group, slot, magazine capacity variants, and the individual inventory hashes that reference each type. Values separated by `|` are alternatives. An empty capacity means the type declares no clip. An empty item list means no individual inventory definition points to the type in the base weapon metadata. |
| `known-names.txt` | Name candidates for the local extractor. Each output name must match the hash in the selected title table. Additional names can be supplied with `--names list.txt`. |

### Map icons

```lua
local hospital = {style=0xc601b611, sprite=0x26cf46fc, modifier=0x705e21a6, scale=.8, distance=10000}
smp.setMapIcon(viewer, 65, {x=x, y=y, z=z}, hospital)
```

`blip_marker_heart` is a sprite. The six colours and the style IDs listed in the CSV come from the title's shared style/modifier table. The `icons` command below exports both raw tables, including entries without known names. GTA V also separates a sprite from a colour. Its numeric IDs are build-specific. [FiveM blips](https://docs.fivem.net/docs/game-references/blips/)

### Weapon IDs

`givePlayerWeapon` takes an individual item hash. For example, `0x63701876` maps to the service pistol type `0x62FDA717`, whose `ClipInfos` declares eight rounds. Use the full 64-bit model key as a string for vehicles. A 32-bit hash cannot identify all GTA VI model resources.

Loadout collections use a third namespace. Existing mode-tested collection IDs for `setPlayerWeaponCollection` are the default loadout (`0xafef2a99`), melee (`0x3b8f078a`), and fists or knife (`0x9d5558e1`). These presets replace the loadout. The CSV's group and slot columns describe weapon metadata and do not select a collection.

Vehicle names and classes were cross-checked against the Xbox build's 327-name vehicle metadata table, full model keys and the independently decoded enum names. Weapon names were matched by hash against the title. All clip capacities were read from its own weapon records. [DurtyFree's GTA VI metadata](https://github.com/DurtyFree/gta-vi-data-dumps)

### Local extraction

Use `check-build` to validate the local executable before starting an external tool. It checks the header without opening an archive or starting the reader and exits with an error on a mismatch.

Build the SDK reader with Rust 1.92 or newer. Point it at an existing local OpenRAGE installation. It checks the original title PE timestamp, reads local archives, and writes CSV to standard output. Use OpenRAGE 0.6.0 or a compatible version with the `ls --json`, `xml` and `clips` commands. [OpenRAGE CLI](https://openrage.dev/cli/)

```console
cargo run --locked --release --manifest-path title-catalog/Cargo.toml -- check-build --game GAME
cargo run --locked --release --manifest-path title-catalog/Cargo.toml -- icons --game GAME --reader OPENRAGE
cargo run --locked --release --manifest-path title-catalog/Cargo.toml -- weapons --game GAME --reader OPENRAGE
cargo run --locked --release --manifest-path title-catalog/Cargo.toml -- scenarios --game GAME --reader OPENRAGE
cargo run --locked --release --manifest-path title-catalog/Cargo.toml -- clips --game GAME --reader OPENRAGE
cargo run --locked --release --manifest-path title-catalog/Cargo.toml -- clips --game GAME --reader OPENRAGE --archive ambient/scenarios/clip_Carry.rpf --dictionary ambient@scenarios@carry@pickup@leafblower@ground@male_a@average@stand_exit_withprop
```

In the final example the archive lists clip `exit_front` (2.73 seconds). Listing all dictionaries reads each animation archive once. Specifying an archive narrows the lookup. Scenario rows include the source group and the 32-bit scenario key even when the name is unresolved. The built-in scenario names come from matching segments of the build's animation dictionary names against the scenario table. The `prop_types` column follows each scenario's conditional-animation references and lists the possible authored prop types. For example, `stand_hammer_wall` names a hammer, `prop_jackhammer_ground` names a jackhammer and `stand_cellphone` names a phone. An empty cell means the resolved variations declare no prop type. A running instance may pick one of several variations.

### Playback and visibility

| Request | Owner and streamed observers |
|---|---|
| `playAnimation(id, dictionary, clip, loop)` | Load the same dictionary and issue the full-body track on their respective actor. |
| `playUpperBodyGesture(id, dictionary, clip, durationMs)` | Play a secondary track, allowing the primary locomotion task to continue. |
| `playScenario(id, scenarioHash, durationMs)` | Issue the named scenario task on each streamed actor. GTA may create a local scenario prop depending on the scenario, model and location. |

Use the actor sequence in `SMP clip active` or `SMP scenario active` to compare owner and observer confirmation. Entering the stream during a lasting scenario sends the current order. Scenario-managed props have no independent SMP entity ID. For an inventory item or a prop requiring independent authority, spawn an SMP object and attach it through the mode's object API. GTA V's server-driven player animation uses dictionary/clip and track flags as well. [RAGE Multiplayer player animation](https://wiki.rage.mp/wiki/Player::playAnimation)

In the single-client Xbox 1.0.2.1 test, `playAnimation(id, "ambient@scenarios@stand@armscrossed@female_a@average@base", "base", true)` produced the visible crossed-arm pose. GTA confirmed actor 0, dictionary `0x3ceece6a`, clip `0x44e21c90`. In the same session the engine created map sprite `0x26cf46fc` with style `0xc601b611` and confirmed its requested position. This was an engine handle/position check; the camera hid the minimap during the pose screenshot.
