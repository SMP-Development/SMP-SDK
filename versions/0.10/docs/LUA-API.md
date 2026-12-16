# Server-side Lua game modes

## Player activity and vehicle state

Register each event once during mode initialization. These are server-side callbacks.
No `move` subscription, input polling or client script is required. Each change callback
receives `(player, current, previous)` after publishing the new state. Repeated samples
refresh the state without repeating the event.

| Getter | Event | Values |
|---|---|---|
| `smp.getPlayerRest(player)` | `playerRestChanged` | 0 inactive, 1–11 accepted contextual rest type. Scripted scenarios are separate. |
| `smp.getPlayerSwimState(player)` | `playerSwimChanged` | 0 dry, 1 surface, 2 submerged. `smp.isPlayerSwimming(player)` includes both water states. `smp.isPlayerDiving(player)` selects 2 only. |
| `smp.isPlayerCrouching(player)` | `playerCrouchChanged` | Boolean on-foot crouch. Unknown posture returns false. |
| `smp.getPlayerParachuteState(player)` | `playerParachuteChanged` | 0 inactive, 1 free fall with pack, 2 opening, 3 gliding. |
| `smp.getPlayerFishingPhase(player)` | `playerFishingChanged` | 0 inactive, 1 holding, 2 drawing, 3 flight, 4 water contact. A fishing pose never establishes a catch. |

These queries reflect the last accepted full pose. The compact lane does not start
or renew an interaction. Inactivity clears fishing, parachute and push after 400 ms,
rest after 700 ms and ordinary swim or crouch after 1300 ms. Expiry runs on the
next host call. Release, death and world exit clear active state. A pose is a
client observation. Validate mode rules separately before granting any reward.

```lua
smp.on("playerSwimChanged",function(player,current,previous)
    if current==2 then
        -- Start the mode's dive timer.
    elseif previous==2 then
        -- Clear it on surfacing, leaving the water or losing the sample.
    end
end)
```

`smp.getPlayerAnimationSequence(player)` returns the sequence of the current
mode animation order or nil. Before calling `smp.stopAnimation`, compare it
with the sequence recorded after your own order. A newer activity may already
own the animation. The sequence does not indicate client playback progress.

### Vehicles and confirmed input

* `smp.getKnownVehicles([dimension])` returns a new sorted list of server vehicle and
  resident vehicle handles. Omit the argument for all dimensions. Zero selects
  the default world. This is a server query, independent of any player's stream.
* `smp.getVehicleState(vehicle)` returns nil for a missing or non-vehicle handle.
  Otherwise it returns a fresh table with `id, model, dimension, x, y, z, rx, ry,
  rz, heading, speed, occupants, engineOn, lightsOn, locked, destroyed, indicators,
  scripted`. Angles are degrees. Speed in m/s comes from the active linear route
  or a driver velocity or parked physics sample less than 400 ms old. Missing speed
  is nil. `occupants[seat]` contains confirmed player IDs only, including driver
  seat −1. Iterate with `pairs`. The table carries no reservation or physics tokens.
* `smp.isDriverDucking(player)` reads a confirmed driver hold.
  `driverDuckChanged(player,vehicle,held)` fires once on each edge. Grants,
  input capture and a 1300 ms timeout bound the hold.
* `vehicleExit(player,vehicle,seat,reason,engineOn)` runs after an occupied seat is
  cleared. Reasons are `normal` or `quick` for explicit driver requests, `release`
  for unclassified release, and `forced`, `takeover`, `expired`, `death`, `despawn`,
  `leave` or `removed` for server cleanup. Engine state is sampled separately and
  may be nil if the vehicle was deleted. A quick exit preserves a stopped engine.
  Cancelled reservations do not emit this event.
* `smp.isVehicleHornActive(vehicle)` returns a boolean. `smp.getBicyclePedalMode(vehicle)`
  returns 0 for no active input or 1–2 for the reported mode. `smp.getVehicleSpray(vehicle)`
  returns nil when inactive, otherwise four values `kind, yaw, pitch, emitter`.
  Kind 1 uses the vehicle and kind 2 uses the coupled trailer. Yaw and pitch are
  the encoded integers 0–3600 and 0–1800. Horn samples expire after 250 ms and
  both pedal and spray samples after 350 ms.

See [vehicle push policy and recovery](PUSH.md) and [scripted movement and completion](MOVEMENT.md).
The event design draws on [Cfx.re vehicle exit](https://docs.fivem.net/docs/resources/baseevents/events/leftVehicle/),
[RAGE Multiplayer vehicle exit](https://wiki.rage.mp/wiki/PlayerExitVehicle) and
[open.mp state changes](https://open.mp/docs/scripting/callbacks/OnPlayerStateChange).
The vehicle snapshot follows [AmericasM's vehicle query pattern](https://github.com/Vonsek/AmericasM/blob/c9d770673daee01aba844c45a1cd4492623d2ceb/crates/americasm-script-lua/src/lib.rs#L4563-L4636)
with SMP's grant checks and dimensions. SMP uses its own existing pose, seat and
vehicle fields. No new game call or wire field is required.

## World time and weather

Settings apply to every player. New players receive current values on login and then in game frames. The game manages time and weather until the mode sets them.

| Lua call | Behavior |
| --- | --- |
| `smp.setWorldClock(hour, minute, second, rate)` | Sets hours from 0 to 23 and minutes and seconds from 0 to 59. The default rate is one game second per real second. Zero freezes the clock. Integer rates up to 120 accelerate time. Call without arguments to restore game control. |
| `smp.setWorldWeather(preset)` | Applies a named game preset. Call without an argument to release weather control. |
| `smp.useWeatherFeed(latitude, longitude, minutes, callback)` | Registers one Open-Meteo source during mode loading. The interval ranges from 15 to 1,440 minutes. The function `callback(wmoCode, observedAt)` receives a WMO weather code and report time in Unix seconds. The mode selects a suitable preset. |

```lua
smp.setWorldClock(18, 30, 0, 1)
smp.setWorldWeather("sunny")
```

Build 1.0.2.1 supports `clear`, `sunny`, `highpressure`, `clouds`, `overcast`, `overcastdark`, `misty`, `fog`, `drizzle`, `shower`, `rain`, `thunder`, `thunderstorm` and `hurricane`.

Only a server with the feed enabled queries `https://api.open-meteo.com/v1/forecast`. It sends administrator-specified coordinates and requests the `weather_code` field. It queries on startup and then on a timer, even when the server is empty. A failed or stale response triggers one retry. Two failures leave the weather unchanged. Open-Meteo estimates current conditions from weather models. See the [Open-Meteo data and code reference](https://open-meteo.com/en/docs).

The mode controls the population during SMP sessions. The adapter suppresses ambient GTA pedestrians and traffic, including random police, animals and aircraft. Use `smp.createPed` and `smp.createVehicle` for mode-controlled NPCs and vehicles.

The server loads one local Lua 5.4 file before opening the network port. Create a separate folder in `gamemodes` for each project. Restart the server to apply changes.

```powershell
.\smp-server.exe -gamemode .\gamemodes\starter\main.lua -lua .\lua.exe -listen 127.0.0.1:7777
```

The `-gamemode` flag automatically enables game sessions. All handlers share Lua tables in one local Lua process per server. Tables persist until restart. Public servers use the usual SMP mutual TLS settings.

| API | When it runs |
|---|---|
| `smp.on("join", function(id, name) ... end)` | After authorization. The ID is the character's public string identifier. |
| `smp.on("spawn", function(id) return {x,y,z,fx,fy} end)` | Required handler. The server remembers the point until the player leaves the game world and checks the initial position. Specify direction as a horizontal unit vector. |
| `smp.on("move", function(id,x,y,z,vehicle) ... end)` | After the server accepts a position, at most four times per second per character. The vehicle argument is the driven network vehicle's ID or 0. Use this for distance-based work zones. |
| `smp.on("objectThrow", function(id,handle,seq,dx,dy,dz) ... end)` | Before a validated held-object throw. Return `false` to consume it or replace it with a [mode-controlled throw](../docs/LUA-API.md#mode-controlled-pickups-and-throws). |
| `smp.command("name", function(id,args) return "reply" end)` | A game chat command. Use Latin letters for the command name, such as job. Arguments and replies support Russian text. Only the sender receives the reply. |
| `smp.on("leave", function(id) ... end)` | On disconnection. Release temporary player data here. |
| `smp.on("language", function(id, code) ... end)` | When a joined player's client reports a different interface language. `code` is a lowercase two-letter code such as `ru` or `en`. |
| `smp.on("despawn", function(id) ... end)` | When a player leaves the game world while connected or after eight seconds without a position update. Reset temporary mode data before respawning. |

Handlers run sequentially. Lua tables, functions, loops, math, string, table and utf8 are available. The server owner selects the local source file. Players supply command arguments as text. Return control promptly. If a handler stalls for more than two seconds the server stops the mode process. Fix the script and restart the server.

The starter mode answers /hello. Configure the spawn point and visibility in sdk/examples/starter/main.lua.

## Character and name tag visibility

The server builds each GTA snapshot for a specific observer. Register one handler when the mode loads.

```lua
smp.on("visibility", function(viewer, target, xy, dz)
    return xy <= 100, xy <= 15
end)
```

`viewer` and `target` identify the observer and the other player. `xy` is horizontal distance in meters. `dz` is the target's height minus the observer's height in meters. The first boolean permits sending the model and pose. The second permits sending the name and player number for the tag. Returning false first excludes the entire character from the snapshot. Changes take effect in the next snapshot. Client HUD and visibility rules may still hide an allowed tag.

This example uses horizontal distances. The rule applies to character snapshots. Chat, vehicles and NPCs follow their own rules.

### Example with rooms

The handler can instead check rooms, teams, factions or other state in Lua tables. It can allow visibility beyond the usual radius. Each check runs from the observer toward the target.

```lua
local rooms = {}
smp.on("join", function(id) rooms[id] = "lobby" end)
smp.on("leave", function(id) rooms[id] = nil end)
smp.command("room", function(id, room)
    if room == "lobby" or room == "arena" then rooms[id] = room end
    return "Room " .. rooms[id]
end)
smp.on("visibility", function(viewer, target, xy, dz)
    local same_room = rooms[viewer] ~= nil and rooms[viewer] == rooms[target]
    return same_room, same_room and xy <= 15
end)
```

Add the required spawn handler. When extending an existing mode, merge this logic into its registered join and leave handlers. The server calls visibility frequently, so use precomputed mode tables. A handler error hides the group of characters being evaluated in the current snapshot.

### Checking your mode

Start the server with your main.lua, connect two clients and test approaching, leaving and reentering the area.

## Markers, zones and actions

Add these operations to your mode handlers. Each player has individual marker slots 1 through 12. The HUD projects marker text at a world point. The entry zone is a sphere with a radius in meters. The server detects transitions from accepted positions. Placing a marker around the current position triggers entry on the next snapshot.

```lua
smp.on("join", function(id)
    smp.setMarker(id, 1, -2352.71, -5522.37, 7.018, 2.5, "Workplace")
end)
smp.on("markerEnter", function(id, slot)
    if slot == 1 then
        smp.playScenario(id, 0x240964f6, -1)
    end
end)
smp.on("markerLeave", function(id, slot)
    if slot == 1 then smp.stopAnimation(id) end
end)
```

By default a navigation marker appears on the map, and a regular marker draws a
red checkpoint in the world. To show both from a single slot, use
`smp.setMarker(id, slot, x, y, z, radius, label, true, {worldCheckpoint=true, size=1.2, distance=80})`.
`size` controls the visible radius and `distance` controls how far away it can
be seen, in metres. The positional `radius` still controls entry and exit.
Choose `shape="cylinder"`, `"house"`, `"garage"` or `"hanger"` for the 3D marker, and pass
an RGB integer such as `color=0x42eb68` to tint it. The default is a red cylinder.
Each player has 32 marker slots. The renderer draws up to 12 of the closest
visible checkpoints. An invisible trigger can retain the same entry and exit callbacks.
FiveM exposes these two effects separately through [DrawMarker](https://github.com/citizenfx/natives/blob/master/GRAPHICS/DrawMarker.md)
and [SetNewWaypoint](https://github.com/citizenfx/natives/blob/master/HUD/SetNewWaypoint.md).

`smp.playScenario(id, scenario, durationMs)` starts a game scenario for the player and observers. Pass a scenario name or its numeric 32-bit hash. Duration ranges from 1 to 3,600,000 milliseconds. Use `-1` or omit the argument to continue until stopped. Each call replaces the previous scenario. Call `smp.stopAnimation(id)` to stop it for the player and observers. Xbox build 1.0.2.1 was tested with folded arms (`0x240964f6`) and checking a phone (`0xa98783f1`). Stopping the latter makes the character put the phone away.

Some scenarios include native interactions with props. For example, `0x68aa60cb` makes the character take out a drink. If the can has already appeared, stopping the scenario leaves it in the character's hand and shows a `DROP` prompt. When the server must end an action completely, test whether the game also puts away the prop.

`removeMarker(id, slot)` removes a marker. When the script ends a job, call stopAnimation and detachObject in that handler. `attachObject(id, model, bone, x,y,z, rx,ry,rz)` assigns one prop using a numeric model ID, bone name, local offset and rotation. `detachObject(id)` removes it. Call all of these functions through smp. Calling playAnimation again starts fresh playback. The mode controls job eligibility, stages, tool selection and rewards.

Use `smp.playScenario(id, scenario, durationMs, true)` to bind a scenario to a stationary player. It returns false when the server lacks a recent position on foot or the player is unavailable. It returns true on success. A repeated request for the same indefinite scenario keeps its sequence. Moving over 1.5 m horizontally or 2 m vertically, changing dimension, swimming, a seat change or a server teleport cancels this order. The three-argument form keeps the previous behavior. The game controls the exact timing of scenario variations and the normal exit.

For clips with a known cycle duration, pass `smp.playAnimation(id, dictionary, clip, true, false, periodMs)`. The sixth argument is optional and accepts 100 to 600,000 integer milliseconds for loops only. A compatible client uses the server clock when it first plays the track, including after the actor returns to streaming range. The server keeps the start time and period constant and sends no repeat commands. An older client can still play the loop from the beginning. Pass the duration of a complete authored loop. A loop may contain several movements.

For a shared machine, place a server object with `smp.createObject` and freeze it with `smp.setObjectFrozen`. When the player has reached the machine and is facing it, use `smp.playStationAnimation(id, handle, dictionary, clip, periodMs)`. Check its first return value before showing a success message. Repeated selection preserves the order. The server checks availability, current position, dimension, visibility, seat state and exclusive use. Use `smp.stopAnimation(id)` for a voluntary exit. The mode still decides where machines are placed and how the player interacts with them.

Register `smp.on("stationCycles", function(id, handle, seq, first, last) ... end)` to receive completed loop periods on the server. The first cycle is 1. One accepted pose can confirm several cycles, so the count for a callback is `last - first + 1`. The sequence identifies the animation order within the current player session. Retrying the same order keeps the count. The callback can stop the order. Observers entering range do not trigger it.

The host counts from the original server start time only while the owner keeps the reservation with fresh, valid poses. A pause, a gap of 1,500 ms or longer between samples, or loss of the station cancels the order and discards unconfirmed periods. A player returning from the pause menu must send a live pose before booking again. These reports measure elapsed periods. They cannot verify that the client rendered a clip or performed an input. The mode decides what each cycle means.

A sixth argument can bind one temporary hand prop to the reservation. Supply a table with `model`, `bone`, `x`, `y`, `z`, `rx`, `ry` and `rz` using the same values as `smp.attachObject`. Pass all offsets and angles, including zeros. The server copies the values and returns `false, "unavailable"` for invalid input. If the hand slot is occupied, the request returns `false, "busy"`. Repeating the same request keeps the original animation clock. Stop the order before changing the equipment.

The player and observers receive the attachment with the exercise. When the reservation ends, the server removes only its own prop. Calling `smp.attachObject` or `smp.detachObject` while that prop is in use ends the exercise. A reservation without a prop leaves the ordinary attachment alone. Choose the model, bone and alignment in the mode and verify the grip on the target build.

The Xbox 1.0.2.1 adapter streams the requested dictionary and calls `PLAY_ENTITY_SCRIPTED_ANIM` for the owner and each streamed observer. Use `smp.playAnimation(id, dictionary, clip, loop)` for the full-body track and `smp.playUpperBodyGesture(id, dictionary, clip, durationMs)` for a secondary gesture. A new play request starts a new sequence. The adapter reports `SMP clip active` when the game confirms playback on that actor. See the SDK title catalog for dictionaries, clip names, scenario props and stream visibility.

## Dialogs and world objects

`smp.showDialog(id, title, items)` accepts 1 to 1,024 options and returns the dialog number. For more than 12 options, the server creates pages of ten items with Back and Next controls. Use the mouse wheel or arrow keys to highlight, Enter to select and Esc to close. The server rejects stale page responses. The handler `smp.on("dialog", function(id, seq, choice) ... end)` receives the original dialog number and the one-based item number in the full list.

`smp.createObject(model,x,y,z,rx,ry,rz)` returns a static object's network ID. Pass it to `smp.destroyObject(handle)` to remove it. Each player receives up to 12 nearest objects within 128 m. The local Lua adapter delegates creation and removal to the smp_world_objects provider. Its create function returns a local reference and destroy returns true after removal. Visible models require a provider implementation for the game client.

The interface event model draws on [FiveM NUI callbacks](https://docs.fivem.net/docs/scripting-manual/nui-development/nui-callbacks/). See [FiveM network IDs](https://docs.fivem.net/docs/scripting-manual/networking/ids/) for the distinction between server entities and local copies.

### Handing over and placing carried objects

During initialization, call `smp.setCarryGrip(model,x,y,z,rx,ry,rz)` to set the pose for a full model key in the holder's right hand. Offsets are bone-local metres from −1 to 1 on each axis. Angles are degrees from −360 to 360. The red toolbox (`0x8dfaab9cee48f691`) has a built-in grip. Other models default to six zeros. A mode can override any model, including the toolbox. This affects the held pose only. World rotation, ground clearance, throw physics and ordinary props are unchanged. Older clients display the original zero grip.

Use `smp.setObjectCarryable(handle,true)` on a shared world object with a full model key. The regular pickup and throw actions continue to use the existing object and revision. Call `smp.enableCarryTransfers()` once during mode initialization to allow handoffs and gentle placement. This enables the existing activity notification so the host can exclude paused players. It coexists with a mode's `activity` handler.

| Server-side call | Result |
|---|---|
| `smp.getPlayerCarriedObject(id)` | Returns the currently held object's handle and integer `carrySeq`, or no values when the player holds nothing. |
| `smp.pickupObject(id,handle)` | Takes a free, streamed, shared carryable object within 2.5 m. Requires `smp.enableCarryTransfers()` and a fresh active player on foot. Returns only a boolean. |
| `smp.transferCarriedObject(sender,recipient,handle,seq)` | Changes the holder in one step. The recipient must be a different player with empty hands within 2.5 m. |
| `smp.playObjectHandoff(sender,recipient,handle,seq,give,receive,contactMs)` | Starts two upper-body gestures and checks both players again when the hands should meet. A true return means the transfer is pending. See [timed handoffs](../docs/LUA-API.md#timed-object-handoffs). |
| `smp.dropCarriedObject(id,handle,seq,x,y,z)` | Places the object at a mode-approved point within 2.5 m of the holder, preserving rotation and clearing flight state. The mode supplies the surface position and clearance. |

Immediate transfer and placement return `true` and advance `carrySeq` once on success. A timed handoff advances the revision at contact. A stale revision or failed check returns `false` without changing the object. Only the current holder can give or place the prop. Participants must have the object streamed, be on foot in its dimension and have an active pose at most 1,200 ms old. Pausing, death, a pending seat, a warp, captured input, a covered screen or an attached mode prop blocks the action. Wait for a fresh visuals frame after resuming. Props restricted by `setEntityViewer` or assigned a cleanup owner by `setEntityOwner` are excluded. Object physics freezing is independent of permission to carry.

Keep offers in the mode. Bind a one-use callback to the recipient's confirmation dialog and discard it on cancellation, replacement, despawn or leave. Close the capturing dialog before accepting. A short-lived offer can keep the original handle and revision in its closure.

```lua
smp.enableCarryTransfers()

local function makeOffer(sender, recipient)
    local handle, seq = smp.getPlayerCarriedObject(sender)
    if not handle or sender == recipient then return end
    local expires = smp.timeMs() + 3000
    return function(responder)
        if responder ~= recipient or not expires or smp.timeMs() >= expires then return false end
        expires = nil
        return smp.transferCarriedObject(sender, recipient, handle, seq)
    end
end
```

Derive the sender and responder from the authenticated mode events. Apply the mode's own permissions and consent rules. For placement, use a known world surface and reject obstructions in the mode. A placed prop becomes available for pickup without a throw, velocity or landing report. The host adds no chat commands or client actions.

## World and mode data

With the test ScriptHook VI adapter for GTA VI 1.0.2.1, specify the complete model key as a string containing `0x` followed by 16 hexadecimal digits. Numeric `createObject` calls remain available to the legacy Lua adapter. The mode author chooses models and placements.

| Lua call | Result |
|---|---|
| `smp.createObject(model,x,y,z,rx,ry,rz)` | Declares an object and returns its ID. Angles are in degrees. |
| `smp.moveObject(id,x,y,z,rx,ry,rz,durationMs[,guard])` | Moves a frozen, non-carryable object over 1 to 600000 ms. The optional [closing guard](../docs/LUA-API.md#moving-gates-barriers-and-platforms) rejects or reverses an obstructed move. |
| `smp.moveObjectArc(id,x,y,z,rx,ry,rz,durationMs,liftMm[,elapsedMs])` | Moves a frozen, non-carryable object on a [server-timed arc](../docs/LUA-API.md#object-arcs-and-rolling-stops). Midpoint lift is 1 to 30000 mm above the straight line. |
| `smp.slideObject(id,x,y,z,rx,ry,rz,durationMs[,elapsedMs])` | Moves a frozen, non-carryable object at constant velocity. |
| `smp.setObjectVisualOnly(id,enabled)` | Enables or clears the collision-free presentation of a mode-created frozen object. Cannot enable on carryable or occupied interactive objects. |
| `smp.rollObject(id,x,y,z,rx,ry,rz,durationMs[,elapsedMs])` | Moves a frozen, non-carryable object to a gradual stop. Both curved paths accept a starting age from zero through the duration in integer milliseconds. |
| `smp.isObjectMoving(id)` | Checks for an active server path. |
| `smp.stopObject(id)` | Holds the current pose and reports whether a path was stopped. |
| `smp.getObjectTransform(id)` | Returns six numbers, coordinates X, Y, Z and angles RX, RY, RZ. Returns nil for missing objects. |
| `smp.setObjectTransform(id,x,y,z,rx,ry,rz)` | Updates all six values. Coordinates range from −100000 to 100000 m and angles from −360 to 360 degrees. Returns true on update and false for missing objects. |
| `smp.setPlayerObjectTransform(player,id,x,y,z,rx,ry,rz)` | Overrides position and angles for one player. Streaming for that player uses the override coordinates. Everyone else receives the shared position. |
| `smp.clearPlayerObjectTransform(player,id)` | Restores the shared position for that player. Object removal or player logout also clears the override. |
| `smp.createPed(model,x,y,z,heading)` | Declares an NPC and returns its ID. |
| `smp.taskStandStill(ped,ms)` | Tells the NPC to stand still. |
| `smp.taskGoToEntity(ped,target,ms)` | Sends the NPC toward the specified entity. |
| `smp.bindResidentVehicle(model,x,y,z)` | Binds a unique vehicle of the specified model within two meters of the point on the client. Useful for testing a stationary car. |
| `smp.taskEnterVehicle(ped,vehicle,seat,ms)` | Assigns a vehicle entry task. Seats range from −1 to 15, subject to actual vehicle capacity. |
| `smp.createVehicle(model,x,y,z,heading[,engineOn[,modelSet[,damage]]])` | Creates an unlocked vehicle and returns its ID. Pass `true` to spawn with the engine running. The optional `modelSet` is a 32-bit native vehicle group ID. The game checks that the group includes the base model. All observers receive the same group key. The game may choose color and advertising variants within that configuration. |
| `smp.setVehicleLocked(id,locked)` | Controls the lock. Passing `true` blocks entry and cancels pending entry attempts. Existing occupants can leave. |
| `smp.setVehicleDoorAngle(id,door,ratio)` | Sets a door by native index 0–5. Zero closes it and 1 opens it fully. Intermediate values round to the nearest 1/14. New observers also receive the setting. Pass `nil` to return control to the native animation. |
| `smp.getVehicleDoorAngle(id,door)` | Returns the last server-synchronized position from 0 to 1 or nil under game control. For the trunk (5), check whether the mode allowed opening and then confirm full opening with `getVehicleParts`. |
| `smp.getPlayerVehicle(id)` | Returns vehicle ID and seat index after client confirmation. Returns nil on foot or while still entering. |
| `smp.getPlayerVehicleContext(player[,radius])` | Returns `vehicle, role, seat`. Confirmed drivers receive `"driver", -1`, passengers receive `"passenger"` and their seat index. Players on foot receive `"nearby", nil` for the nearest visible unlocked vehicle in the same dimension without a driver or driver seat reservation. The radius defaults to 4 m and accepts 0–8 m. Returns nil while spectating, during server relocation, entry or exit, or when position is stale. |
| `smp.getVehicleModel(vehicle)` | Returns the model key of a server vehicle. |
| `smp.getVehicleParts(vehicle)` | Returns `{model, doors, openDoors, indicators}` from a recent game report. The `model` field holds the full key. Bits 0–5 of `doors` identify existing doors. The corresponding `openDoors` bits indicate fully open doors. Indices 4 and 5 represent the hood and trunk. In `indicators`, bit 0 represents left equipment and bit 1 right equipment. A zero mask means no parts. Returns nil without a suitable recent report. |
| `smp.setVehicleIndicators(vehicle,mask)`, `smp.getVehicleIndicators(vehicle)` | Write and read server-assigned indicator state. Use 0 for off, 1 for left, 2 for right and 3 for both. The state also arrives on stream reentry. |
| `smp.destroyEntity(id)` | Removes the declaration and any NPC tasks referring to it. An originally bound vehicle remains in the world. |
| `smp.setEntityOwner(entity,player)` | Ties the entity's lifetime to a player. Logout, disconnection or timeout removes the entity and frees occupied seats. Pass another player to transfer ownership or `nil` to leave it in the shared world. Creating a shared entity, assigning an observer or occupying a seat alone never assigns an owner. |

A standard four-door car has separate indices for seats and their corresponding doors.

| Seat | Seat ID | Door ID |
|---|---:|---:|
| Driver | −1 | 0 |
| Front passenger | 0 | 2 |
| Rear left passenger | 1 | 1 |
| Rear right passenger | 2 | 3 |

Indices 4 and 5 control the hood and trunk. Native animation handles normal entry and exit. SMP reports when a door opens fully and when it starts closing. The mode can set intermediate angles with `setVehicleDoorAngle`.

Task duration ranges from 1 to 600000 milliseconds. Each client receives up to 12 nearest entities in the new format within 128 m. NPC paths are computed locally.

With the test plugin, F requests the driver seat (−1), G requests a passenger seat (starting at 0, within capacity) and F exits when seated. The server reserves a seat for up to 10 seconds, renews occupancy on client confirmation and releases it on exit. Selection applies to a mode-registered vehicle recognized by the client. This profile passed a bench test of seat state transfer. Driving physics and visual agreement between two windows require separate checks.

The mode defines buildings, interaction points, models and placement rules. Put definitions in a neighboring world.lua file and load it with `local world = smp.loadModule("world")`. The module returns a Lua table. Modules may also sit in subfolders of the mode: `smp.loadModule("jobs/taxi")` loads `jobs/taxi.lua`. Each part of the name starts with a letter and holds only letters, digits and `_`. Pass values from that table to `smp.createObject(model,x,y,z,rx,ry,rz)`. An empty list adds no objects. The client adapter must support the game assets and models.

Players in range receive updated coordinates and angles with the next world snapshot. On entry they receive the latest position. The ScriptHook VI adapter applies the change to the existing game entity. In the local Lua adapter, a numeric model provider may implement `smp_world_objects.setTransform(ref,x,y,z,rx,ry,rz)` and return true after applying it.

See [FiveM OneSync](https://docs.fivem.net/docs/scripting-reference/onesync/), [RAGE Multiplayer Entity::position](https://wiki.rage.mp/wiki/Entity::position) and [open.mp EditObject](https://open.mp/docs/scripting/functions/EditObject) for comparable entity control and editing APIs.

To update one or two mode fields atomically, pass `smp.compareAndSetCharacterData(edits)` an array of records shaped like `{character=id,key="field",previous=old,value=new}`. Omitting `previous` requires the field to be absent. Keys must be distinct for each character. The method works for offline owners, saves all fields in one write and returns `true` on success. Changed stored values yield `false`. A write failure returns its reason as the second value.

Inside an event, use `smp.setPlayerData(id, "key", "value")` and `smp.getPlayerData(id, "key")`. Absent values return nil. The server persists data separately for each character and mode. Keep the mode directory and Lua entry filename stable because they define the namespace. Keys start with a lowercase Latin letter, allow digits and underscores and have a 48-character limit. Values are strings up to 256 bytes.

Dialog selection invokes a Lua handler that chooses the command and data to save. The progress(id, savedSeconds, playedSeconds) handler returns an amount for the interval (0 for no payment) and optional HUD text. The mode defines the formulas. The server saves time and balance changes together. Keep the calculation pure. Player data writes are unavailable inside progress.

Each connected SMP player has a level field starting at 0. Read it with `smp.getPlayerLevel(id)`. Call `smp.setPlayerLevel(id, level)` with an integer from 0 to 2147483647. TAB shows the level after a game snapshot update. For example, a join handler may assign `math.random(0, 10)` or restore a saved character value. Level changes are independent of progress and payments.

## Player language

`smp.getPlayerLanguage(id)` returns the interface language of the player's launcher as a lowercase two-letter code (`ru` or `en` today), or `nil` when the client did not report one. Clients from SMP 0.10 report it before joining, so the value is already known in the `join` handler; older clients never report it. Choose your own default for `nil`. The `language` event runs if the same player reports another language later.

```lua
local text = {ru = "Добро пожаловать", en = "Welcome"}
smp.on("join", function(id)
    smp.sendChatMessage(id, text[smp.getPlayerLanguage(id)] or text.en)
end)
```

## Login and queue

By default, players join by nickname without a registration window. To collect details after login, open a custom resource with `smp.openUI` and process replies in `smp.onUI`. Enforce gameplay access on the server. Use `smp.usePasswordAccounts` to enable password accounts.

The second argument to `smp.usePasswordAccounts(localCharacter, form)` controls the login form. This example omits the test character.

```lua
smp.usePasswordAccounts(nil, {
    layout="passwordOnly", theme="midnight",
    registerTitle="Регистрация", registerTitleEn="Join the city",
    registerButton="Создать аккаунт", registerButtonEn="Create account"
})
```

- `layout` controls input order. Use `passwordFirst` for the original form, `characterFirst` for gender selection first or `passwordOnly` to let the mode collect character data after login. The server ignores older clients' gender selections and preserves existing data during migration.
- Supported `theme` values are `sunset`, `midnight` and `light`.
- Each stage (`login`, `register`, `migrate`) accepts headings with the suffix `Title` up to 36 characters and button labels with the suffix `Button` up to 24 characters. Append `En` for English. Text appears literally.
- The server copies settings on startup. The mode never receives passwords or code to execute in the login window. Existing password checks and queuing remain active.

Call `smp.usePasswordAccounts()` during mode loading to enable nickname registration, gender selection and subsequent password login. Use `smp.getPlayerData(id, "gender")` to retrieve `male` or `female`. For an older character, the client requests the previous local key to set the first password.

For local testing, pass a name in `smp.usePasswordAccounts("Character Name")`. The server creates a secret beside the state file and installs a copy in the user profile on the server machine. That character authenticates automatically over loopback. Move the state file and key together when migrating. `smp.isAutomaticCharacter(id)` returns the result of the local login check.

When the server is full the game client displays queue position. The startup option `-max-queue 64` sets queue capacity. Zero disables waiting. Queue entries belong to a connection and expire on cancellation, disconnection or 30 seconds without polling.

## Moderation and spectating

- `smp.playerFromId(slot)` resolves a connected character ID from its TAB slot. Another character can reuse a free slot.
- `smp.kickPlayer(id, reason)` disconnects the player after the handler completes successfully. It accepts a character ID or TAB slot and a reason of up to 256 UTF-8 bytes. It returns `false` for a missing player.
- `smp.getCharacterData(id, key)` and `smp.setCharacterData(id, key, value)` use persistent character IDs, including offline players. Data belongs to the current mode.
- `smp.spectatePlayer(viewer, target)` starts spectating a connected player with a reported position. The server streams the target's surroundings to the observer and hides the observer from other people's game snapshots. `smp.spectatePlayer(viewer, nil)` restores ordinary view. Spectating ends when the target leaves. The mode controls access to these calls.

## Tasks, vehicles and camera

`smp.moveVehicle(vehicle, x, y, z, rx, ry, rz, durationMs)` schedules movement by server time. `smp.setPlayerCamera(player, x, y, z, targetEntity, fov, durationMs)` points a separate camera at an entity. `smp.resetPlayerCamera(player)` restores ordinary view. A camera-capable client supplies its current render target to `move(id, x, y, z, driving, cameraTarget)` for diagnostics.

`smp.followEntityCamera(player, target, right, forward, up, pitch, fov, durationMs)` mounts a private camera on a streamed object or vehicle. Offsets in metres (each from -20 to 20) rotate with the model's heading. Pitch is in degrees (-89 to 89, negative looks down), independent of body roll. The field of view accepts 10 to 120 degrees, and the duration accepts 1 to 600000 ms. For example, `smp.followEntityCamera(id, car, 0, -4, 1, -14, 60, 30000)` follows four metres behind for 30 seconds. Older adapters see a fixed camera looking towards the target. Reset with `smp.resetPlayerCamera(id)`. Removing the target, hiding it from that player or changing its dimension clears the shot.

`smp.getPlayerPlaySeconds(player)` returns the play time recorded for the account. Modes that register a `progress` callback receive live updates, including the current sample inside that callback.

Call `smp.setPlayerIdleCameraEnabled(player, false)` to suspend the automatic cinematic camera for one connected player. The setting applies during character selection, scripted cameras and ordinary gameplay. Pass `true` when the scene ends. `smp.isPlayerIdleCameraEnabled(player)` returns the mode’s current policy. Each new connection starts with the normal idle camera enabled.

Use `smp.setPlayerStockShopsEnabled(player, false)` to suspend the game's built-in retail menus and their interaction prompts for that player. This affects the stock retail director for all stores currently loaded by the client. A mode can apply it when the player approaches its own shop and restore it with `true` on leaving the area. The game can start the retail director again as shops stream in. Lua dialogs and payments operate independently. New connections start enabled. Read the current setting with `smp.isPlayerStockShopsEnabled(player)`.

For a camera cut or a long teleport, call `smp.setPlayerScreenCovered(player, true)` and keep the current shot until `smp.isPlayerScreenCovered(player)` returns true. The latter acknowledges a fully opaque frame drawn on this client's render thread. A false result from the setter means that the client has not advertised support. Once the new camera target or the final gameplay position is ready, call `smp.setPlayerScreenCovered(player, false)` to fade back into the game. The cover expires with the session.

`smp.setEntityViewer(entity, player)` restricts a created entity to one viewer. Pass `nil` for normal distribution. `smp.createVehicleFromResidentModel(lowHash, x, y, z, heading)` finds a full key from a matching vehicle model loaded on the client. For deterministic model selection, pass the full key to `smp.createVehicle`.

`smp.transferPlayerCash(id, target, amount, commandId)` transfers a positive integer between two players' wallets in one transaction. Supply the replay key from the command handler. It returns the sender's balance on success or `nil, reason` on failure. Repeating the same key, players and amount leaves balances unchanged.

`smp.givePlayerMoney(id, amount, commandId, stash)` credits funds and `smp.takePlayerMoney(id, amount, commandId, stash)` debits them. Set `stash=true` to select the second account. Use `false` or omit the argument for cash. Both functions return the balance on success or `nil, reason` on failure. Retry with the same 32-digit lowercase hexadecimal ID. Read the selected account with `smp.getPlayerMoney(id, stash)`. Call `smp.showPlayerBalances(id, true)` to include both server balances in the player's private frame. `smp.setPlayerWantedLevel(id, level)` accepts integers from 0 to 6.

### Vehicle mesh at join

To offer original vehicle artwork through the C++ GNS server, create a `client-assets` directory beside the mode's `main.lua`. Place `net_elegy.smpmesh` there for the Elegy, `net_cypher.smpmesh` for the Cypher, or both files to offer both vehicles. Each file independently enables a download for all admitted players. Restart the server after adding, changing or removing a file.

Neither mesh requires a Lua call or an entry in `hud.list`. You can still list HUD images named `net_elegy.tga` or `net_cypher.tga` by their stems. Clients that only recognize the Elegy field can continue downloading that mesh when both are available.

Use editable ASCII `SMPTRI1` for source control or supply the [SMPMESH1 binary layout](../docs/PROTOCOL.md#vehicle-mesh) directly. Both formats use the same filename for each vehicle. The server converts text to binary at startup and publishes the same binary bytes and SHA-256 for equivalent geometry. Use artwork you have permission to distribute.

Each ASCII file can be up to 768 KiB. Begin with `SMPTRI1 near_count far_count` using unsigned decimal counts for the near (1–8,192) and far (1–1,200) triangles. Follow with one line per triangle in near then far order. Each line contains exactly eleven decimal integers in the order `material bone x1 y1 z1 x2 y2 z2 x3 y3 z3`. Coordinates are in millimetres. Use a minus sign for negative coordinates. Separate fields with one or more ASCII spaces and use LF or CRLF line endings. The last newline is optional. Omit the byte order mark, leading and trailing spaces, tabs, comments and blank lines.

This small example illustrates the file format with one triangle per distance. A complete model must also fit the vehicle.

```text
SMPTRI1 1 1
0 0 -300 0 450 300 0 450 0 400 650
0 0 -300 0 450 300 0 450 0 400 650
```

| Index | Material | Bone |
| --- | --- | --- |
| 0 | Paint | Chassis |
| 1 | Black | Bonnet |
| 2 | Silver | Trunk |
| 3 | Glass | Left door |
| 4 | Red | Right door |
| 5 | White | Front windshield |
| 6 | Amber | Rear windshield |
| 7 | Stop | Left quarter glass |
| 8 | Grey | Right quarter glass |
| 9 | — | Left door glass |
| 10 | — | Right door glass |

Choose the material and bone independently for each triangle. For example, use material 3 and bone 9 for left door glass.

The server rejects malformed files, symbolic links and hard links. Both binary meshes and all original HUD images share a 2 MiB limit. Clients can apply further checks for fit. The downloads create no vehicles and change no server physics.

## Key presses

### Display and world state

`smp.setPlayerDrunkLevel(id, level)` requests a private screen effect. Use a Lua integer from 0 to 100. Zero clears the effect. Repeating the same level leaves the current request in place. The setter returns `true` on success and `false` for a positive level while the player is dead or downed. Invalid arguments raise a Lua error. `smp.getPlayerDrunkLevel(id)` reads the requested level, initially zero. Death, leaving the world and disconnecting clear the level. Mode scripts control its duration.

```lua
smp.setPlayerDrunkLevel(id, 35)
local level = smp.getPlayerDrunkLevel(id)
-- When the effect ends
smp.setPlayerDrunkLevel(id, 0)
```

A mode can call `smp.setPlayerNameTag(id, text, showHealth, color)` after login or a role change. Specify RGB as a case-insensitive hexadecimal string `RRGGBB` without `#` or alpha, such as `FF0000` for red, `00FF00` for green or `0000FF` for blue. The default is **white `FFFFFF`**. The `showHealth` flag controls the health bar. Existing three-argument calls reset any previous color to white.

You can replace the string with a sequence of `{text=..., color=...}` fragments. A fragment may be a single letter. Omit `color` for white. Leave out the fourth argument when using fragments.

```lua
smp.setPlayerNameTag(id, "On duty", true, "66CCFF")
smp.setPlayerNameTag(id, {
    {text="А", color="FF0000"},
    {text="н", color="00FF00"},
    {text="я"}, -- white letter
}, true)
smp.setPlayerNameTag(id, "Аня", true) -- restore all-white text
smp.setPlayerNameTag(id, "", false)   -- hide the tag
```

Limits are 128 fragments and 128 total UTF-8 bytes. Control characters and invalid colors are rejected before the tag changes. Rendering collapses repeated spaces and preserves letter colors. An empty string hides the overhead tag. **Tab displays the same tag in the same colors.** If the tag differs from the account name, Tab also shows the account name in square brackets. An empty tag makes Tab show the account name in white. Chat continues to use the account name. `smp.getPlayerId(id)` returns the numeric ID. The `visibility` handler controls overhead tags per observer. Denial excludes both text and colored fragments from spatial replication. Tab operates independently of streaming. Names and styles are public to connected players. Keep private details out of tags.

Colors require an updated server, Python adapter and rebuilt VIctory HUD with `NC1`. Older adapters and HUDs use plain text and retain their previous colors. See the standalone SDK example at `examples/nametags/main.lua`. Transmission and parsing passed offline checks. Rendering in this version requires a Windows verification run.

The SMP client supplies Tab without mode code. Its online count includes loading players and excludes guests and the queue. Your own row stays first with a highlighted background that preserves nickname colors. Other rows sort by numeric ID. Case-insensitive substring searches on account names or tags filter other rows without changing the count. The server assigns the lowest available ID starting at 0. This connection number is reusable after disconnect and is independent of the persistent account ID. Tab and input blocking depend on the HUD build. The CoolFox profile includes both.

`smp.on("vehicleVisibility", function(viewer, vehicle, xy, dz, streamed) ... end)` returns a boolean. Horizontal distance and elevation difference are in meters. Return `xy <= (streamed and 140 or 120)` to keep departing vehicles visible a little longer. Private entities retain ownership restrictions. Vehicles currently being entered and active camera targets have priority. This adapter version handles up to 12 scene entities per snapshot.

`smp.setVehicleFuel(vehicle, percent)` stores a whole percentage from 0 to 100 on the server entity. Read it with `smp.getVehicleFuel(vehicle)`. `smp.setPlayerInvincible(id, on)` and `smp.isPlayerInvincible(id)` control the character's protection state. Use `smp.setPlayerWeaponCollection(id, collectionHash)` for a verified game inventory collection. The script chooses the recipient and checks permissions first.

`smp.givePlayerWeapon(id, weaponId, clip, equip)` queues one game inventory item. Supply a positive 32-bit hash from the build's catalog. The function returns `true` when queued and `false` if the queue is full. The adapter checks item type and space and keeps a single copy of existing items. Optional arguments include `clip`, an integer request from 0 to 255 subject to game capacity, and `equip`. With `equip=true`, the adapter requests selection after confirming the item is present.

Compatible clients supply the third argument to `smp.command(name, function(id, args, commandId) ... end)`. Pass it to `smp.givePlayerMoney(target, amount, commandId)` to prevent duplicate payments after reconnect. Older clients may omit the key.

Handlers are limited to five million Lua instructions per event. An infinite loop returns an error while the mode continues accepting requests. Two TCP clients test this behavior.

Register subscriptions during loading, for example `smp.onKey("I", function(id) smp.openUI(id,"welcome") end)`. The client receives the list on world entry and sends only new presses of registered keys while the game has focus. Chat, dialogs and open HTML panels handle input locally. Supported keys include letters, digits, `[`, `]` and, for vehicles, `CTRL`. Keys `F` and `G` are reserved for entry and exit. The server checks subscription, rate and recent game position.

`smp.setPlayerShotDamage(id,weapon,amount)` assigns per-shot game damage for a player and numeric item ID. The value ranges from 0 to 1000 and defaults to 0. Positive values set impact strength in the game simulation. Replaying a network frame cannot create another shot. The game client handles misses and player invincibility.

Use `smp.setPlayerMeleeEnabled(player, true)` to replicate unarmed swings for this player. The server validates the target, dimension and distance (up to three metres). Observers play one animation for each new swing. Use `smp.setPlayerMeleeDamage(player, amount)` to set the damage dealt by a confirmed contact. The amount is an integer from 0 to 1000, with a default of 0. A missed swing deals no damage. Invulnerable players are protected.

The HUD profile setting `nametag_height` places the tag 0 to 2 meters above the head bone, defaulting to 0.25. It follows the head during movement and crouching.

Call `smp.setPlayerPosition(id,x,y,z)` to reposition a character. It returns `true` when the server issues a one-time request to a connected character. A normal position update confirms arrival. `smp.getPlayerNavigationTarget(id)` returns the coordinates of the active mode-selected navigation marker or `nil`. If multiple markers qualify, the lowest slot wins.

A command registered with `smp.command(name,handler,true)` can receive the player's manual waypoint `{x,y,z}` as the fourth handler argument. This client value is supplied on command entry and may be `nil`. The mode checks permissions before using the coordinates.

Use `smp.getPlayerPosition(id)` and `smp.getEntityPosition(entity)` to retrieve three coordinates or `nil` when unavailable. `smp.vehicleAt(x,y,z,radius,ignoreEntity)` and `smp.playerAt(x,y,z,radius)` return an ID found inside a sphere. `smp.vehicleHasSeatGrant(vehicle)` accounts for passengers, drivers and pending entry.

### Labels and player models

For objects with full model keys, `objectVisibility(viewer,object,distanceXY,dz,streamed)` returns a boolean deciding whether to send the object. For example, a 100 m entry radius and a 120 m exit radius stabilize visibility near the boundary. The events `objectEnterView(viewer,object)` and `objectLeaveView(viewer,object)` report changes to the camera's visible object set. The ScriptHook client checks created entities with `IS_ENTITY_ON_SCREEN`. The server accepts reports only for objects sent to that player. Use these events for UI and verify permissions and gameplay distances on the server.

`smp.setScreenText(id,slot,text,x,y,color,font,size)` sets player-specific text. Coordinates range from 0 to 1 from the top left. The label is centered at that point. For example, use `smp.setScreenText(id,1,"Welcome",0.5,0.5,"DC3448","serif",32)`.

`smp.setScreenImage(id,slot,image,x,y,width,opacity)` draws an installed image in the recipient's HUD. The center is `x,y`, `width` is a fraction of screen width and `opacity` ranges from 0 to 1. The aspect ratio is preserved. For `image="local_emblem"`, put a 32-bit uncompressed TGA with transparency (up to 512×256) in `hud_images/local_emblem.tga` under the local UI resource directory. Names start with a lowercase Latin letter and allow lowercase letters, digits, hyphens and underscores. Clients display up to four images at once. Text and images share slots 1–16. Free a slot with `smp.removeText(id,slot)`. The network carries the name and placement settings.

The C++ GNS server can supply a HUD image at join time. Put `client-assets/hud.list` next to `main.lua` under the mode directory. Add one stem per line, for example `net_emblem`, and place `net_emblem.tga` beside the list. Use `smp.setScreenImage(id,1,"net_emblem",0.5,0.12,0.18,1)` in a spawn handler. Only listed images are read at startup. The [vehicle mesh](#vehicle-mesh-at-join) is a separate opt-in. Restart it to apply changes.

Use unique names starting with `net_` and at least one following character, up to 40 characters total, using lowercase ASCII letters, digits, hyphens and underscores. Use plain ASCII lines with LF or CRLF and no comments or blank lines. The limit is 32 uncompressed 32-bit type 2 TGA files up to 512×256. All original images and both optional binary vehicle meshes must fit within 2 MiB in total. Export without a trailing application footer. Links and malformed images are rejected. Only use images intended for all admitted guests. Clients that predate [join_assets_v1](../docs/PROTOCOL.md#join-assets) still join but may omit the image. Keep essential instructions in text.

At startup the server also prepares a lossless RLE download for each image where it saves bytes. Compatible clients can fetch the smaller version. The original remains available to older clients. Keep the source files uncompressed. The same file limits and Lua calls apply.

`smp.setWorldText(id,slot,text,x,y,z,distance,color,font,size)` anchors text at a world point. The server sends it within the specified radius and the client projects it onto the screen. To share a label, call this function when each recipient joins. Labels behind the camera are hidden. There is no wall occlusion check.

Both text calls share slots 1–16 per player. Reusing a slot replaces the label. Remove it with `smp.removeText(id,slot)`. Text allows up to 192 UTF-8 bytes. The last three arguments are optional. Color uses six RGB digits, font is `sans` or `serif`, and size ranges from 12 to 48 at 720 pixels of screen height. Defaults are white, `sans` and size 20.

`smp.setPlayerModel(id, "0xe51c07d47574e857")` requests a model by its full game key. This example selects `cs_ali` from the Xbox 1.0.2.1 wardrobe. To find another key, run `smp-wardrobe --list-models` from the client tools. The first column holds the complete `0x`-prefixed string. The second contains the name when known. Pass the key as a Lua string to preserve all 64 bits. The list comes from game data. The client checks the type, waits for loading and changes the model on foot. Observers receive the actual reported model by default. A third argument of `true` immediately publishes the server-selected model. Pass `false` or omit the flag to resume publishing the client's last reported model. Verify the selected character's controls and animations in the game.

`smp.onKey("CTRL",function(id,vehicle) ... end,"driver")` subscribes to a driver key. The handler receives the vehicle ID after confirmed entry. Use `getVehicleEngine`, `setVehicleEngine`, `getVehicleLights` and `setVehicleLights` in the `smp` module for engine and headlights. Setters take a vehicle ID and a boolean.

`smp.onKey("CTRL",function(player,vehicle,role,seat) ... end,"vehicle")` covers the three cases documented under `getPlayerVehicleContext`. For separate turn signals, register `"["` and `"]"` in the `"driver"` scope. Windows uses the physical keys right of P. The handler runs once per new press. Use UI events while an HTML menu is open. Recheck `getPlayerVehicleContext` on every action and compare its ID with the vehicle for which the menu opened.

The game adapter submits parts reports only to its own server, at most twice a second. The server checks ID, model, dimension, streaming and the reporting player's role. Reports expire after 2.6 seconds. Use them to display relevant buttons. The server mode controls ownership, item access, quantities and storage changes. Comparable indicator and door operations appear in [RAGE Multiplayer](https://wiki.rage.mp/wiki/Vehicle::setIndicatorLights) and [open.mp](https://open.mp/docs/scripting/functions/SetVehicleParamsCarDoors).

### Displaying an HTML panel

The Windows client opens a local HTML resource inside the game's client area using Microsoft Edge WebView2 Runtime. Put the x64 WebView2Loader.dll from the official Microsoft.Web.WebView2 SDK in the adapter folder. The Windows test kit includes the loader and its licence. The client also checks %LOCALAPPDATA%/SMP/WebView2. Resources and server commands install no software.

Optionally add panel.json at the resource root with `anchor` (`center` or `right`) and `width` and `height` in logical pixels. The client handles DPI and fits the panel to the game area. Without the file the panel opens in the center. Send the `close` action from a close button. The mode can subscribe through `smp.onUI`.

Use `smp.onUIClose(resource,function(player) ... end)` to release resources on panel closure or replacement. Also handle `leave` when a game session ends.

See [Fullscreen NUI](https://docs.fivem.net/docs/scripting-manual/nui-development/full-screen-nui/) for focus management and named actions. Layout and sizing use [WebView2 Controller](https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/win32/icorewebview2controller).

## First connection and separate scenes

Call `smp.setInitialPlayerData(key, value)` when the mode loads. Account creation atomically stores the string in mode data. Existing accounts keep their values. For example, `smp.setInitialPlayerData("tutorial", "new")` lets players resume the tutorial after a disconnect.

Players and mode-created entities default to dimension 0. Both `smp.setPlayerDimension(id, dimension)` and `smp.setEntityDimension(handle, dimension)` accept integers from 0 to 2147483647. Read them with `smp.getPlayerDimension(id)` and `smp.getEntityDimension(handle)`. Players receive character models, names, local chat and entities from their dimension. Distance limits and personal `setEntityViewer` restrictions apply within a dimension. Cameras can follow available entities there. For a private preview, assign the player and preview object to an unused dimension. Remove the object and restore the original player dimension afterward. See [FiveM routing buckets and session separation](https://docs.fivem.net/docs/scripting-reference/onesync/#buckets-and-why-you-should-use-them).

### Communication channels and starting funds

Call `smp.setChatChannels(text, voice)` when loading the mode. Both arguments are booleans. Text chat is enabled by default. The server verifies recipients. Players hear only participants streamed to them in the same virtual world. Voice plays at full volume up to 10 m, then fades to silence at the outer `setStreamRange("player",…)` radius, or 128 m without a custom rule. Players outside this area hear nothing. Phone calls through `setVoiceLink` remain at full volume regardless of distance. Use `smp.isTextChatEnabled()` to honor this setting in custom text commands. Administrative commands and panels remain available when chat is disabled.

The Windows client uses F12 for local microphone settings and F4 for push-to-talk. Players can choose another key or side mouse button in the F12 panel. Holding the talk button displays a microphone above the right edge of chat. Opening an input panel pauses transmission. The level test runs locally. Voice frames go only to the connected game server, use bounded memory queues and play through the system output device. TAB opens the built-in HTML player list with name and ID search, scrolling and colored tags.

`smp.setStartingBalances(cash, stash)` sets initial cash and stash funds for new accounts. Both are integers from 0 to 1000000000. The server creates the account and opening posting in one operation.

`smp.on("seatChanged", function(player,vehicle,seat) ... end)` receives confirmed seat entry and release. On exit, vehicle and seat are nil. The driver's seat is −1. Call `smp.watchPlayerWaypoint(player,true)` to subscribe to a player's manual waypoint. The handler `smp.on("waypoint",function(player,x,y,z) ... end)` receives changes and removal (nil coordinates). XY is sufficient for routing because distant terrain heights may still be unloaded. Pass false to unsubscribe. Compare [FiveM NUI](https://docs.fivem.net/docs/scripting-manual/nui-development/full-screen-nui/) and [RAGE Multiplayer client map events](https://wiki.rage.mp/wiki/Client-side_events).

`smp.on("seatRequest", function(player,vehicle,seat,action) ... end)` runs before a seat grant. The `action` is `driver`, `passenger` or `takeover`. A takeover is a nearby player's attempt to enter the occupied driver seat of an unlocked stationary vehicle. Return `false` to deny that seat to the player. Seat −1 is the driver. Passenger seats start at 0. If the client accepts several passenger seats, the host checks the next available one. `smp.removePlayerFromVehicle(player)` cancels a reservation or releases an occupied seat and returns `true` for an active assignment. Releasing an occupied seat triggers `seatChanged`.

`smp.showDialog(player,title,options,settings)` accepts an optional `settings` table. Set `captureInput=true` to block game actions until the dialog closes while preserving the independent `setPlayerFrozen` state. With `notifyCancel=true`, the `dialog` handler receives option 0 on cancellation, programmatic closure or replacement. `smp.closeDialog(player,seq)` closes only the dialog identified by its original `showDialog` result.

`smp.setTrigger(id,slot,x,y,z,radius)` creates an invisible spherical interaction zone. The server invokes `markerEnter` and `markerLeave` with that slot number. Coordinates stay on the server. Remove the zone with `smp.removeMarker(id,slot)`.

Call `smp.setHUD(id,resource,fields)` for an informational HTML panel. Calling again with the same resource updates the existing panel. `smp.clearHUD(id,resource)` closes it. A mode can update speed or lap time as the player drives. The HUD receives no focus, keyboard or mouse events. Data uses the same `smp:state` event as modal HTML menus. Set width, height and position in the local `panel.json`. Positions include `top-left`, `top-right`, `upper-right`, `bottom-left`, `bottom-right` and `above-map` for placement above the minimap. The fourth `setHUD` argument and third `clearHUD` argument select slots 1–4, defaulting to slot 1. Different slots appear simultaneously.


### Local web styling for dialogs and notifications

Before player registration the mode can call `smp.setDialogResource("my_dialog")`. Subsequent `showDialog` calls for the mode open the installed client HTML resource inside the game window. The page receives `smp:state` with `title`, `items`, `seq`, `variant`, `page` and `pages`. Select a style with `settings.variant` in `showDialog`. The dialog captures game input. Send a selection using the `choose` action with a `seq/number` string. Options start at 1 and cancellation uses 0. Page changes update `seq`. The mode can still close the original dialog by its ID on zone exit.

```js
parent.postMessage({type:"smp:action", action:"choose", value:state.seq+"/"+row}, "*");
```

For passive notifications, call `smp.setScreenTextResource("my_notice")` during initialization. The local page receives `setScreenText` content as a `rows` array with `text`, `color` and `y` fields. The client groups messages separately in the upper and lower halves of the screen. `removeText` and game exit remove the relevant notifications. Styling ships as a local mode resource. Page names and data use the same protocol as other web panels.

### Shared mode records and tyre properties

`smp.getModeRecord(player,key)` reads a private record for the current mode, returning an empty string for a missing key. `smp.changeModeRecord(player,key,previous,value,cost,commandId,payee)` compares the old value and writes the new one. An empty string deletes the record. A positive cost combines a cash debit, optional payment and record update in one operation. Use another character's permanent ID for the payee, who may be offline. Retry the same payment with the original 32-digit hexadecimal key. Success returns `true`. Failure returns `false` and an optional reason. Free writes rely only on comparing the previous value. Keys start with a lowercase Latin letter and allow up to 48 letters, digits and underscores. Values are limited to 256 bytes.

`smp.setVehicleTyresCanBurst(vehicle,enabled)` controls whether a server vehicle's tyres can be punctured. The property is sent on stream entry, including to newly connected players. Existing wheel damage persists.

`smp.setVehicleCustomizationItem(vehicle, slot, item)` assigns a part to a slot for the lifetime of the server vehicle. Use native numeric slot and item IDs suitable for the model. Observers receive up to 64 slots on stream entry. Pass `nil` to clear one slot. The adapter applies the changes to the game instance.

`smp.previewVehicleCustomization(player, vehicle, slot, item)` shows one option to the current driver. `smp.vehicleCustomizationPreviewApplied(player)` returns `true` when the client confirms the chosen vehicle, slot and item. The mode checks the catalog, permissions, price and transaction conditions. Cancel with `smp.previewVehicleCustomization(player, nil)`. To keep a part, assign it to the vehicle before ending the preview.

`smp.setVehicleDimensionWithOccupants(vehicle, dimension)` moves the vehicle and its seated players into the same dimension and returns the list of transferred players. Confirmed seats retain their tokens. Pending entries are canceled. `smp.getVehicleHeading(vehicle)` returns heading in degrees. To select an installed local web panel for one dialog, set `settings.resource` in `smp.showDialog`.

### Initial vehicle damage

The optional eighth argument to `smp.createVehicle` sets damage before the first stream snapshot. Pass `nil` for the default model set. `smp.getVehicleDamage(vehicle)` returns a new table with the same fields.

| Field | Values |
| --- | --- |
| bodyLoss | 0 to 1000 per mille |
| engineLoss, tankLoss | 0 to 5000 per mille |
| brokenDoors | Six-bit game door mask |
| brokenWindows | Twelve-bit game window mask, only panes present on the model can break |
| components | Optional table keyed by the model's 32-bit collision part hashes with nonnegative damage amounts, up to 128 parts at 0.01 resolution. A repair clears these values. The client records named collision parts. Visual replay currently supports the Stanier's left headlamp, for example `{[0x8f403980]=4}`. |
| burstTyres | Six-bit tyre mask, only installed tyres apply |
| destroyed | Boolean wreck state |
| detachedParts | Unsigned 32-bit physical fragment mask. The game resolves each selected part on the current model. A puncture has a separate field, `burstTyres`. A parent fragment can take child fragments with it. See the bit assignments below. |
| deformation | Optional model-local collision points. To spawn a car with a recorded dent, copy this field from `smp.getVehicleDamage` on a vehicle with the same model. |
| panelPoints | Optional positions of moving panel particles from the same observation as `deformation`. The two fields travel together when present. The game can move these panels as their physics settle. |
| impactMarks | Optional bullet marks on vehicle surfaces. Copy this field from `smp.getVehicleDamage` when recreating the same model. Each mark keeps its attachment, local position, orientation and diameter. A repair clears the list. |
| paneFractures | Optional native glass state for the same vehicle model, including pane joints, fracture stage, pattern and the center and radius of localized glass damage. Pair this field with `impactMarks` to preserve the surface marks. Repair clears both fields. |

| Bit range, low bit first | Named parts |
|---|---|
| 0–5 | Left front, right front, left rear, right rear, left middle 1, right middle 1 wheel |
| 6–9 | Front bumper, rear bumper, bonnet, boot |
| 10–13 | Driver front, passenger front, driver rear, passenger rear door |
| 14–17 | Exhaust, middle transmission, left mirror, right mirror |
| 18–24 | Left wing, right wing, left aileron, right aileron, rudder, left elevator, right elevator |
| 25–31 | Main rotor, rear rotor, propeller 1, propeller 2, exhaust 2, windscreen, propeller |

Omitted numeric and boolean fields default to zero or false. A repair clears both geometry fields. Each geometry string encodes ascending, model-specific groups as lowercase hexadecimal. Each group starts with a little-endian 16-bit index and 16-bit point count, followed by four signed 16-bit values per point at 1/256 m resolution. Each string holds at most 64 groups and 1,024 points. A panel group must also occur in the collision shape and can have at most 256 particles. The authority may observe additional damaged panes after a door detaches. Invalid fields reject the spawn before a vehicle ID is allocated.

## Two-stop cabin example

The lift mode in `examples/lift/main.lua` and its controller in `examples/lift/lift.lua` exercise a physical four-metre trip on a level test apron. Use both Lua files in the same mode directory. Stand well inside the cabin and use `/lift 2` and `/lift 1`. There is no building at the test location. Stay inside at the upper stop. For a permanent installation the mode must supply appropriate landing floors, doors and access controls.

The controller accepts either destination from inside. A caller outside can only summon the cabin at their own landing. It rejects conflicting commands during travel and for 1.2 seconds after arrival. There is no forced repositioning of passengers. The title's floor collision carries a standing player.

`smp.setPedLook(ped, index, key)` streams a complete outfit authored for the ped's model.
`smp.setPlayerLook(id, model, index, key)` applies the same outfit to a player and their observers.
Use the zero-based model index (0..127) and the corresponding nonzero unsigned 32-bit look ID.
The client checks both against the current model before requesting the outfit. Keep choices on
the server and validate menu selections against that list. A preview follows the existing ped's
visibility rules. Changing its clothing does not restart its task. For explicit item lists,
`smp.setPedOutfit(ped, items)` accepts the same 1..64 hash/variant pairs as `smp.setPlayerOutfit`.
Individual items require loaded definitions. Prefer a complete look for changing clothes.

`smp.setPedStationary(ped, true)` holds a server NPC in place, suppresses event reactions and prevents damage and falls. Pass `false` to restore normal behavior. This applies to NPCs with no task or with `taskStandStill`.

`smp.isVehicleDamaged(vehicle)` checks recorded damage. `smp.canRepairVehicle(vehicle)` checks whether the driver's client supports confirmation of the repaired state. `smp.repairVehicle(vehicle)` clears damage and advances the repair sequence for all observers. Repairing an undamaged vehicle returns `false`. The mode handles pricing and payment.


### Vehicle destruction

`smp.isVehicleDestroyed(vehicle)` returns true once the title has reported the physical vehicle dead. It stays true for that server entity until the entity is removed. Component damage, a stopped engine, a missing local handle and a stream-out do not report death. The gamemode decides when to retire the wreck and how to handle its occupants. A vehicle without a connected client simulating it has no source of physical observations.

On 0.8.1 and later, a confirmed wreck cannot start its engine, accept a new seat grant, or be repaired in place. Existing occupants can leave. To replace it, create a fresh vehicle and retire the wreck according to the mode's rules.

### Animation and handheld props

`smp.playAnimation(id, dictionary, clip, loop, upper)` accepts an optional boolean fifth argument. An upper-body loop leaves walking available and persists until replaced or stopped. A short chat gesture yields to that loop. A full 64-bit model key passed to `smp.attachObject` renders on the local actor and streamed peers. A viewer entering range receives the current pose and prop. Use `smp.detachObject` when the actor puts the item down. The attachment uses each viewer's local bone index, as described in the [RAGE Multiplayer attachment API](https://wiki.rage.mp/wiki/Entity%3A%3AattachTo) and the [Cfx.re networking ID reference](https://docs.fivem.net/docs/scripting-manual/networking/ids/).

In C++ mode frames, a timed loop carries `start_ms_v1` on the same timeline as `ocean_ms_v1` and `period_ms_v1` for the cycle. The server omits these fields on ordinary orders. A stationary scenario keeps its anchor private to Lua. The optional arguments are `periodMs` in position six for `playAnimation` and `stationary` in position four for `playScenario`.

Use `smp.playStationAnimation(id, handle, dictionary, clip, periodMs, prop)` for a full-body loop at a shared, frozen server object. The player must have a recent on-foot pose within 0.6 m horizontally and 2 m vertically, in the same dimension with the station streamed in. The mode checks model, facing and placement. Starting the same loop twice preserves its sequence and phase. A second participant cannot take the station until it is free. The first return value is a boolean. Failure also returns `busy`, `position` or `unavailable`.

The optional `prop` is a table with all eight `attachObject` fields (`model`, `bone`, `x`, `y`, `z`, `rx`, `ry`, `rz`). An equipped order needs a free attachment slot. Retrying with the same values keeps the original cycle. An explicit detach or replacement ends an equipped order. Release removes only the reservation's own prop. Omit the argument for existing machines that use no handheld equipment.

Stop with `smp.stopAnimation(id)`. Moving away from the initial spot or changing task releases the station. So do a seat grant, dimension change, disconnect or movement of the object. Stale poses expire after 1,500 ms. A reported animation is a playback order. It does not confirm a completed repetition.

### World scene size

Call `smp.setSceneLimit(count)` while loading the mode to set the maximum number of nearby mode entities per viewer. The default is 12. Values from 1 through 64 are accepted. Each connection uses the lower of this setting and its adapter's negotiated capacity. Existing adapters receive at most 12. Player streaming distances are configured separately with `smp.setStreamRange`. Streamed objects reported by the game can trigger `objectEnterView` and `objectLeaveView`.

### Shots between players

`smp.setPlayerShotDamage(id, weapon, amount)` sets the damage of one network shot of that player with that weapon (0–1000, default 0). The shooter's game decides the hit on its own replica of the victim and reports it; the server checks the shot and orders the victim's health down by this amount, once per shot, unless the victim is invincible, spectating, being moved or in another virtual world. Other clients replay the bullet only as an effect. `smp.setDefaultShotDamage(amount)` (0–1000, default 0) applies to every weapon without its own amount, including weapons from a collection. The server logs each reported hit as `shot contact ATTACKER -> VICTIM ...` with the check that refused it, if any. At zero health the victim's game plays the stock death and reports it, so `death` (with the shooter as its source when the server saw the shot) and `respawn` run as for any death.

### Vehicle contact during a suspended game

`smp.on("pausedVehicleImpact", function(driver, victim, vehicle, speed) ... end)` lets a mode return an integer from 0 to 1000 in health points. Speed is measured by the server in metres per second. The server requires an occupied driver seat, a streamed pedestrian in the same dimension, a suspended victim and a matching vehicle trajectory and client contact report. Returning zero leaves the victim's health unchanged.

## Pedestrian NPC routes

`smp.taskFollowNavMeshToCoord(ped, x, y, z, speed, duration)` sends a server-created pedestrian to a world coordinate along the game's available navigation mesh. For example, `smp.taskFollowNavMeshToCoord(guide, x, y, z, 1.0, 30000)` requests a normal walk for up to 30 seconds. The stopping distance is 0.5 m. The next task replaces the previous one. The area must have a loaded navigation mesh with a traversable path. The server sends one target to observers. Each game client computes its own route. The Lua call cannot confirm arrival.


### GTA damage observations

`smp.on("damageObserved", function(victim, bone, dead, source) ... end)` subscribes the mode to reports from the affected player's client after their published health decreases. `bone` is the 32-bit identifier of the last affected bone on this build or 0 when unknown. `dead` reports the game's observed death state. The bone may refer to a previous hit.

`source` is usually `nil`. On death, the server may supply another player's ID if the local game identified that player as the source and the server observed a recent permitted shot toward the victim within the same virtual world and streaming area. Treat this match as diagnostic evidence. Server logic decides damage, kills and rewards.

### Player models for observers

`smp.setPlayerModel(id, key, authoritative)` requests a model change on the player's client. Pass the full 64-bit key as a string such as `"0xe51c07d47574e857"`.

With `true`, the server immediately publishes the selected key to all observers, including those who stream the player in later. Observers keep seeing that model while the player's client loads it or reports a different key. Calling again with `false` or omitting the third argument resumes publishing the last model the client actually reported. Assigning clothes to the same model preserves this setting. On reconnect, the mode can restore a model from the saved profile.

### Carryable objects

Create an object with `smp.createObject` and its full model key, then call `smp.setObjectCarryable(object,true)`. A player on foot picks up the nearest such object within 2.5 m with the native `INPUT_PICKUP` action and throws it with `INPUT_ATTACK`. Each player can carry one item. The server sets its model, availability and virtual world. Observers see the same object attached to the character's right hand and receive the throw direction. The thrower's client reports the final position after the object stops. If the game destroys a fragile item, the server removes it from the stream. The default timeout is 12 seconds. Without confirmation the server returns the item to its last pickup location.

Call `smp.enableCarryTransfers()` during initialization to track pauses. Then `smp.setObjectCarryable(object,true,true)` opts a shared prop into secondary landing reports. Use this for ordinary scenery where a second simulation may supply a slightly different position. Keep the two-argument form for valuables or fragile objects. A nearby player who saw the release within 250 ms, already had the item in view and keeps receiving it may report a resting position after 2.5 seconds. The server checks the current revision, session, visibility, time, direction and distance. Only the original thrower can report destruction. Whichever valid landing arrives first ends the flight. If nobody qualifies, the ordinary timeout still applies.

### Mode-controlled pickups and throws

After calling `smp.enableCarryTransfers()` during initialization, a mode can use
`smp.pickupObject(id,handle)` in a key handler. It returns only `true` or `false`.
The player must have empty hands, a live on-foot pose at most 1200 ms old and
the object in view within 2.5 m in the same dimension. The object must be
carryable, shared, unclaimed and at rest. A cleanup owner or private viewer
blocks this path. Pause, captured input, a seat, a warp or an attached prop
also block it. After resuming, wait for a fresh pose. A successful pickup
uses the native action's ownership change and advances the revision once.

`smp.on("objectThrow",function(id,handle,seq,dx,dy,dz) ... end)` runs after the
host validates the holder, revision and direction, before the ordinary release.
Return `false` to consume the action. The player retains the object if the
handler leaves it alone. Any other return permits the normal throw only if
the same holder, revision, object and player state remain valid. A mode can
replace a throw with a server-controlled path by using `smp.dropCarriedObject`
at a valid release point, disabling carry with `smp.setObjectCarryable(handle,false)`,
freezing the prop and starting an [arc](#object-arcs-and-rolling-stops).
Return `false` to suppress the default flight. Restore carry after the path ends.

### Timed object handoffs

Call `smp.enableCarryTransfers()` at initialization. After the recipient accepts a mode offer, call `smp.playObjectHandoff(sender,recipient,handle,seq,give,receive,contactMs)` once. Each gesture is a table with `dict`, `clip` and `duration` in milliseconds. Use single upper-body clips. Choose the gesture pair, spacing and facing in the mode. Contact must be an integer from 150 to 5,000 ms. Each clip must run at least 200 ms beyond contact and at most 10,000 ms in total.

A true result starts both gestures and reserves the participants. The sender still holds the item. On the first fresh participant frame at contact, the host rechecks the handle, revision, hands, gestures, visibility and proximity. Both poses must be at most 450 ms old. A pause, change of dimension, replacement gesture, displacement over 25 cm from a starting pose or a delay of over 180 ms beyond contact cancels the pending exchange. The host clears only its own gestures on cancellation. A successful handoff lets both clips finish. Check `smp.getPlayerCarriedObject(recipient)` for the actual holder and new revision before applying mode rewards. Store one-use offers in the mode and never infer consent from proximity.

### Water

`smp.setCalmedWaveHeightScale(scale)` sets the native `SET_CALMED_WAVE_HEIGHT_SCALER` multiplier (0.01–10) for every client. Pass `nil` to release server control. This scales the calm water model's height without aligning ocean wave phases. To measure surface height across two game processes, run `tests/in_game_pair.py --suite waves --water X Y Z --weather thunderstorm`. The check records the time and height of each pair and distinguishes a changing surface from two identical constant readings.

### Vehicle look

A vehicle has one look for every player: paint, parts, livery and wear. The first client that creates it reports what the title picked, the server keeps that for the lifetime of the entity, and later clients create the same vehicle. A mode needs to do nothing for this.

`smp.getVehicleLook(vehicle)` returns the look as a string, or nil while no client has created the vehicle. `smp.setVehicleLook(vehicle, look)` gives a vehicle a look that `getVehicleLook` returned before for the same model, and returns false if there is no such vehicle. Store the string with an owned car and set it right after `smp.createVehicle`, and the car keeps its look after a restart. Clients that already show a parked, empty vehicle with another look create it again; a used one changes when it is next streamed in. The string belongs to one build of the title: treat it as opaque. A look that does not fit the model is ignored by the clients.

Workshop parts set with `smp.setVehicleCustomizationItem` are applied on top of the look.

### Side windows

Use `smp.setVehicleWindowDown(id,index,down)` to request a side window position. Indices 0 through 3 are front left, front right, rear left and rear right. Pass `true` to lower the glass or `false` to raise it. Each call changes only the selected pane. The function returns false for a wreck, a resident or unresolved vehicle, or a pane already reported broken.

`smp.getVehicleWindowDown(id,index)` returns the last request or `nil` for an uncontrolled window. A successful request cannot guarantee that a model has a movable pane. An intact window follows the request on stream return and after repair. Breakage takes priority.

### Trailer requests

Use `smp.setVehicleTrailer(truck,trailer)` for a specific pair of shared vehicles with full model keys. Pass `nil` for the trailer to release the pair. The call returns true when the mode's request is accepted. An identical request is idempotent. Release the old pair before selecting another trailer. `smp.getVehicleTrailer(truck)` returns the requested handle while the pair exists. The native joint depends on local model loading and hitch alignment.

Both vehicles must be in the same dimension and their origins must be within 22 m. A member can belong to only one pair. A destroyed vehicle, a private preview, a scripted movement or a driver in the trailer prevents coupling. Removing either vehicle, moving it to a new world, starting a scripted transfer or separating the origins by over 32 m clears the request. The mode must select compatible models and arrange the hitch points close together. The client matches model keys and streamed handles, checks the two mount points and preserves the relative yaw. It will not reposition distant vehicles or detach a different local trailer.

Place vehicles using their individual model dimensions. A long trailer's origin may be several metres behind its hitch. The towing vehicle's controller simulates the trailer as well. A mode can keep a request across stream exit and entry. Observers receive the relation only while both vehicles are in their scene.

### Vehicle loads

Use `smp.setVehicleLoad(carrier,load,x,y,z)` to secure one empty vehicle to a platform. Both IDs must name shared vehicles with full model keys in the same dimension, initially within 14 m. The carrier may be a trailer with its own towing vehicle. The load cannot already be carrying or towing anything, participating in a hitch or reserved for boarding. Destroyed, private, scripted and transferring vehicles cannot be paired.

Offsets are metres from the carrier origin. Positive X points right, Y forward and Z up. The accepted ranges are −3 to 3, −10 to 10 and −1 to 5 respectively. Choose the coordinates for the actual deck and wheel geometry. Both vehicles face the same direction. Place the car near the mounting point before calling. The server does not check deck clearance or animate a ramp.

The function returns a boolean. Repeating an identical placement succeeds. Release a load with `smp.setVehicleLoad(carrier,nil)` before changing the placement. `smp.getVehicleLoad(carrier)` returns the vehicle ID and the three offsets, or nil. The car cannot be boarded or independently driven while secured. The carrier's movement determines its position. Unhitching the trailer preserves the load. Removing a member of the load pair, transferring it, starting scripted movement or changing its dimension clears the mounting.

### Vehicle transfers and grounded placement

`smp.transferVehicle(vehicle, dimension, x, y, z, heading)` moves a server vehicle and its confirmed occupants to the destination and returns their player IDs. The vehicle ID, seat indices and grants survive. Incomplete boarding is cancelled. The driver resumes physical updates after the client has reached the destination. Use an updated game adapter for transfers with a driver. For a dimension change at the same coordinates use `smp.setVehicleDimensionWithOccupants(vehicle, dimension)`.

`smp.vehicleAt(x,y,z,radius,ignore,dimension)` and `smp.playerAt(x,y,z,radius,dimension)` optionally limit the occupancy check to one dimension. Pass 0 for the public world or omit the last argument to search all dimensions.

For a grounded player placement, `smp.setPlayerPosition(id,x,y,z,fx,fy,true)`, the GTA adapter defers creation of nearby vehicles until the local character has stable floor collision at the destination. Existing vehicles retain their identities. For populated private interiors, wait for a visitor's movement samples at the destination and create parked cars one at a time. Discard pending work when the last visitor leaves.

### Map doors

`smp.setMapDoorLocked(dimension, model, x, y, z, heading, locked)` controls an existing map door in one dimension. Supply its full 64-bit asset key as a string, its closed map coordinates and its heading in degrees. Use the same coordinates and model with `false` to release it. Each viewer receives the nearest 24 configured doors within 64 metres. Loading or returning to the area applies the current lock state.

The adapter holds the door entity at its closed transform. Telescoping doors can have independently animated sections. To close the entire opening in a private interior, a mode can spawn the matching extended door model in that dimension and remove it when the room empties.

### Peregrine Bay drawbridge

`smp.setDrawbridgeAngle(1, degrees, durationMs)` moves both leaves of the road bridge.
The only supported bridge ID is integer 1. Use 0 degrees for the closed road deck and
up to 57.5 degrees for an opening. The duration is an integer from 0 to 600000 ms.
Zero applies the angle immediately. Invalid arguments return `false` and leave the
previous order intact.

`smp.getDrawbridgeAngle(1)` returns the current server angle in degrees. It returns
`nil` for unsupported IDs and until the first accepted order. The first timed move
starts at 0 degrees. A new target or duration starts from the angle reached at that
instant. Repeating the same target and duration returns `true` without restarting
the motion. Both ends ease smoothly, as in `smp.moveObject`.

```lua
assert(smp.setDrawbridgeAngle(1, 57.5, 18000))
```

The bridge is shared across the mode. Its position follows the server clock even
when no players are nearby and the mode has no timers. Viewers within 275 metres
horizontally receive the current motion, including on entry. The mode is responsible
for traffic checks.

Manual operation is disabled by default. A mode can call
`smp.setDrawbridgeOperator(1, playerId)` to nominate a connected player by their
session entity ID. Check the player's role in the mode before calling it.
Passing `true` opens the desk to the first eligible player. Passing `false` or
`nil` disables the desk and returns a manually operated bridge to its closed
position. Invalid IDs and unknown players return `false`. A successful
`smp.setDrawbridgeAngle` takes priority and disables manual operation.

Only one player can hold the desk. The server requires an active player on
foot in dimension 0, within 1.65 metres horizontally of `(-1457.75, -4536)`
and between 11.9 and 14.1 metres in height. A frozen player, spectator or
player with captured input cannot acquire control. The desk becomes available
once the bridge is fully closed.

Walking away, entering a vehicle, pausing, leaving the world or losing contact
releases control. The decks return smoothly at an average of two degrees per
second. After a timeout, the same player must leave and approach again or
receive an explicit nomination. A nomination ends on world exit or disconnect.

### Minimap icons and checkpoint appearance

Use `smp.setMapIcon(viewer, slot, target, appearance)` to show a map icon to one viewer. Slots are integers from 1 through 128. A coordinate target belongs to the viewer's current dimension when created. An attachment follows a streamed player or entity and disappears when that target leaves the viewer's stream. Replace a slot to update it. Pass `nil` as the target to remove it.

```lua
local house = {style=0xc601b611, sprite=0x9386a142, modifier=0x38d6afb8, scale=0.72, distance=64}
smp.setMapIcon(viewer, 1, {x=x, y=y, z=z}, house)
smp.setMapIcon(viewer, 2, {entity=vehicle}, {style=0xac6a6b7b, sprite=0x682549aa})
smp.setMapIcon(viewer, 3, {player=targetPlayer}, {style=0x97b6f06c, sprite=0xe0c59962})
smp.setMapIcon(viewer, 1, nil)
```

`smp.setStreamMapIcon(viewer, kind, appearance)` applies one style to all streamed targets of a kind (`player`, `vehicle`, `object`, or `ped`). An explicit attachment overrides the default for that target. Use `nil` as the appearance to clear the default. Distance is horizontal in metres (default 200, maximum 10000). The client receives at most the nearest 128 icons. Style, sprite and optional modifier are native unsigned 32-bit identifiers for the game build. To tint a blip on GTA 1.0.2.1, set its `modifier` to the authored colour modifier.

| Colour | Modifier | Game palette |
| --- | --- | --- |
| Blue | `0x2262b668` | `#2099CD` |
| Green | `0x38d6afb8` | `#77D777` |
| Red | `0x705e21a6` | `#D8303A` |
| Yellow | `0x8c5dddc9` | `#FFD464` |
| Purple | `0x3b249995` | `#AA81DE` |
| Pink | `0xce87d36d` | `#FF74A6` |

```lua
-- Give all nearby players a blue icon and one selected player a yellow icon.
local playerSprite = 0xe0c59962
smp.setStreamMapIcon(viewer, "player", {sprite=playerSprite, style=0x97b6f06c, modifier=0x2262b668})
smp.setMapIcon(viewer, 12, {player=targetPlayer}, {sprite=playerSprite, style=0x97b6f06c, modifier=0x8c5dddc9})
-- Removing the override restores the default colour while the player is streamed.
smp.setMapIcon(viewer, 12, nil)
```

Scale defaults to 1 and may be set between 0 (exclusive) and 5 (inclusive).

`smp.setMarker(viewer, slot, x, y, z, radius, label, false, {size=0.5, distance=8})` creates a world checkpoint with an independent drawing radius and viewing distance. In this example the glyph has a half-metre radius and becomes visible within eight metres. The original `radius` still controls entry and exit events. Set `navigation=true` for a destination in the game's route planner.

Platform references: [FiveM entity blips](https://github.com/citizenfx/natives/blob/master/HUD/AddBlipForEntity.md) and [open.mp per-player map icons](https://open.mp/docs/scripting/functions/SetPlayerMapIcon).


### Roster colours and vehicle occupancy

`smp.setPlayerListColor(player, rgb, mapModifier)` sets the name colour in TAB. Pass a six-digit RGB string and the matching stock map palette modifier, or pass `nil` to reset. A viewer's icon appearance with `listColor=true` uses that player's modifier at full opacity. Players without a map colour retain the configured default. This works independently of the name tag distance.

The icon appearance accepts `alpha` in the range 0–255 (default 255). Zero hides the icon. The GTA adapter uses the opacity levels available in the game palette. For vehicles, `emptyOnly=true` hides the marker while a driver or passenger occupies a confirmed seat. A reservation by itself leaves the marker visible.

```lua
local circle, neutral = 0x607ab926, 0x97b6f06c
smp.setStreamMapIcon(viewer, "player", {style=neutral, sprite=circle, modifier=0x5c3cd939, alpha=128, scale=0.7, listColor=true})
smp.setStreamMapIcon(viewer, "vehicle", {style=neutral, sprite=circle, modifier=0x4b5d9662, scale=0.42, emptyOnly=true})
smp.setPlayerListColor(member, "26F7DB", 0x07b32846)
```
### Watching a scripted walk

`smp.taskWalkToCoord(ped, x, y, z, speed, durationMs)` returns the sequence number of that task. When the script camera follows the same ped, clients advertising `camera_walk_done_v1` can send an observation as the ninth argument to the Lua `move` callback, after the horizontal facing vector. Zero means the client is still walking. The matching positive sequence means the camera subject reached the requested XY within 0.55 m and Z within 1.5 m. A missing observation is nil. Always compare the camera target and task sequence. Use this client observation for staging local scenes.

## Mode UI and private server state

Every page opens as `index.html?lang=ru` or `index.html?lang=en`: the player's interface language, which SMP Launcher sets from the Windows display language. A page can read it with `new URLSearchParams(location.search).get("lang")` and translate itself. Text the mode sends from Lua (chat, dialogs, nametags) is shown as sent.

A missing interactive page or passive HUD slot closes that instance and fires
`uiMissing(id, resource)` once. The server verifies the instance sequence and
resource. Modes can show a native fallback dialog or send an update notice.
Available in clients that support `gta1_ui_missing`.

An interactive page can set `"streamImages": true` in its `panel.json` and use
`<img src="img/item.png" loading="lazy">`. The client requests each image from
the connected game server when the browser needs it. The game server looks in
`ui/<active resource>/img/` next to the mode script and checks the requesting
player's open panel and sequence. Use lowercase ASCII letters, digits,
underscores and hyphens in the filename and a `.png` suffix. Each PNG can be
up to 96 KiB and 1024 × 1024 pixels. The client keeps up to 32 images in memory
for that open panel. Streamed PNGs belong in the server deployment. The player
EXE includes the panel markup, scripts and manifest.

Several panels can share the same previews. Put a PNG such as `sedan.png` in
`ui/_images/rp_models/` on the server and declare the library on each interactive
panel that uses it.

```json
{"streamImages": true, "imageLibrary": "rp_models"}
```

In the HTML, use `<img src="img/sedan.png" loading="lazy">` for either storage
location. The server reads the library name from the current panel's manifest.
A library name starts with a lowercase ASCII letter and contains up to 40
lowercase ASCII letters, digits, underscores or hyphens. Omitting `imageLibrary`
uses the panel's own `img/` directory. The reserved `ui/_images/` directory
is distributed with the game mode on the server.

A Web-rendered dialog also accepts an optional `settings.illustration` key
for one picture shared by the whole page. The Web resource receives this as
`data.illustration` and maps the key to a bundled local asset. Keys use
1–63 lowercase ASCII letters, digits, underscores or hyphens and begin with a
letter or digit. The key stays with the dialog across page changes.

A Web-rendered `showDialog` can display the same previews beside selected
options. In the following example the dialog renderer's `panel.json` declares
the image library and the server has `phone.png` and `book.png`.

```lua
smp.showDialog(id, "Shop", {"Mobile phone", "Directory", "Close"}, {
    resource="shop_dialog", images={[1]="phone", [2]="book"}
})
```

The keys in `settings.images` are one-based indices in the original options.
Each value is the filename without `.png`, beginning with a lowercase ASCII
letter or digit, using up to 63 lowercase ASCII letters, digits, underscores
or hyphens. The Web renderer receives `data.images` alongside `data.items`,
with one string per visible row and an empty string for rows without a picture
and for navigation. Request `img/<key>.png` for nonempty keys. Old renderers
can continue using the text labels. Omitting `images` preserves the usual
dialog payload. The server authorizes each image against the player's current
dialog, page revision and visible row keys. Selection callbacks still receive
the original option index.

`sendUI(id, fields)` and `setHUD` accept nested objects and dense arrays.
String keys use the UI identifier syntax. An empty table is an object. The
encoded JSON budget is 16,384 UTF-8 bytes per page, with at most 12 levels.
`sendUI` returns false after 20 accepted updates per player in one second.
Invalid values, cycles, sparse arrays and mixed array/object keys raise an error.

`smp.findCharacters(key,value,after,field)` returns up to 64 online and offline characters whose private field in this mode matches the supplied string. Each row has `id`, `name` and an optional `value` from the requested additional field. Results are ordered by character ID. Pass the last ID as `after` for the next page. `smp.compareAndSetCharacterData(edits)` compares and commits up to eight character fields together, including offline characters.

`serverStart` runs after storage is available and before the server listens.
Use it to load persistent configuration. `getServerData(key)` returns a UTF-8
string or nil. `setServerData(key, value)` sets or deletes (nil) one value.
`commitData(actor, edits, cost, commandId[, payee[, funds]])` compares up to 16 short fields and commits them with a cash debit or transfer. Each edit supplies `scope` (`character`, `record`, or `server`), `key`, `previous` and `value`. A character field also needs its stable `character` ID. Omit `previous` for an absent field. Use an empty new value to remove a mode record. Values are UTF-8 text up to 256 bytes. Optional `funds` maps up to two stable character IDs to minimum cash balances required at commit time, before net settlement. A positive cost uses the existing 32-hex receipt for retry. A failed comparison or persistence error leaves the fields and balances together in their prior revision; an uncertain storage outcome requires reopening the world before retrying.

`compareAndSetServerData(key, previous, value)` returns false on mismatch. A previous value of
nil matches an absent key. `listServerData(prefix)` returns sorted matching
keys (the default prefix lists all). Keys match `[a-z][a-z0-9_]*` and are at
most 48 bytes, values at most 16 KiB. Each mode has a private namespace in
the world snapshot. A successful write has already been committed.

`log(category, text)` appends one timestamped UTC entry to the mode's private
world data. `readLog(category, limit)` returns up to 128 entries in chronological
order. Each category retains the latest 128 entries. Category names follow
the storage key rules and messages are single-line UTF-8 up to 512 bytes.

`leave(id, reason)` passes `quit` for a graceful protocol exit, `kick` for a
server kick, `timeout` for an expired transport read, `server` for shutdown
and `crash` for an unexpected peer loss (including a broken network path).

## Observed weapon inventory

Calling `getPlayerWeapons(id)` requests a snapshot of the actual character's
inventory, including items issued by a collection. On build 1.0.2.1 the adapter follows the active character's owned branch of the backing inventory. Items belonging to another story character stay private. It returns the most recent
observations and a second boolean indicating a complete snapshot less than
three seconds old. Poll again after the client's next update if false. Each
entry contains the pickup/inventory `hash`, rounds in `clip` and rounds in
`reserve`. If the title supplies no ammo counter for an item, its corresponding
counts are nil. Identical item hashes can appear multiple times, once for each
inventory GUID. Individually issued items also report after resolving their GUID.
`removePlayerWeapon(id, hash)` queues removal of one instance. A true return
means the command was queued. Retries target the same inventory GUID.
`weaponRemoved(id, hash, clip, reserve)` fires once when the client confirms
that instance is absent. If the title refuses the operation or the client exhausts its retries, `weaponRemovalFailed(id, hash)` clears the pending operation and starts a fresh inventory read. Account for ammunition only in the success callback. An older client cannot receive a removal as a grant. For an economy,
cap returned rounds by the amount the server issued.

## Player health, armour and respawn

`smp.getPlayerHealth(id)` returns the last sampled health in native hit points, with zero meaning dead. `smp.setPlayerHealth(id, hp)` accepts whole numbers from 0 to 65535. The adapter caps healing at the current model's native maximum. A mode can request 65535 for a full heal. Changing health preserves the player's model and loadout.

`smp.getPlayerArmour(id)` and `smp.setPlayerArmour(id, percent)` use 0–100 percent of the actor's standard torso protection. Other body slots retain their own protection. A setter returns whether it queued a command for a sampled, living actor. Read the getter on a later update to observe the result. Unavailable samples are `nil`. Commands expire after ten seconds. An unchanged order is applied once, so subsequent damage remains effective. The tenth argument to `move` is the latest sampled health.

`smp.on("death", function(id, killer, weapon) ... end)` fires once when the local game reports zero health for a life. A killer ID and weapon hash are supplied only for a matching server-observed shot. An unknown source or weapon is `nil`. A mode can register `smp.on("respawn", function(id) return {x,y,z,fx,fy} end)` to select the destination on death. Return `nil` for the title's default. The server keeps this order while the title recovers and acknowledges the destination only when the living actor arrives. The regular `spawn` callback still governs entry and reconnect.

`smp.setPlayerRespawnDelay(id, milliseconds)` enables a mode-managed downed period after a death. The default is zero. Values up to 600000 are accepted, and the mode can change the delay inside its death callback. The player remains at the death point with zero replicated health and blocked movement and combat. `smp.isPlayerDowned(id)` reports this state. A mode can call `smp.revivePlayer(id)` to return the player to that position and facing before the timer expires. It returns false for a player who is already alive or has no active downed period. On timeout, the mode's `respawn` callback selects the destination. A delayed respawn falls back to the death point if no destination is provided. While the player is downed, nearby clients keep displaying the body even if the server hides nametag health. The adapter uses the title’s lying-down clip after stock Wasted recovers the local actor. A mode-provided animation takes precedence. Ordinary freezes and the character slot survive either release.

## Multiplayer melee

Enable combat with `smp.setPlayerMeleeEnabled(id, true)`. Register `smp.on("meleeMove", function(attacker, victim, move, attackerDict, attackerClip, victimDict, victimClip, elapsedMs) ... end)` to authorize a move and each subsequent track change. Return false to deny it. The four resource IDs are 32-bit hashes. The victim's hashes are zero for attacker-only strikes. Elapsed time is measured from the beginning of the current track. To disable combat in a safe zone, disable melee for its occupants. This also covers contacts whose track the game does not expose.

Press H facing a player within reach to start a front grapple. The attacker can release it with H. The victim can escape with three separate left mouse clicks. The server checks reach, dimension, participant state and the maximum hold duration. Players who stream in receive both roles and the current phase.

When GTA's melee graph does not expose a swing track, SMP plays one of the build's upper-body animations and leaves physical contact to the original strike task. The client sends the move after the title confirms playback and reports its phase. The catalogue contains 232 actions. In paired scenes both participants use the attacker as the common origin. The sender reports clip progress to account for a slow game clock. The heavy beatdown KO hands the victim over to the title's physics partway through the clip.

## Phone input and private communication

Register `smp.on("phone", function(id, action, number) ... end)` to receive input from the player's handset. Call `smp.setPlayerPhoneEnabled(id, true)` when that player may open it. Access defaults to disabled. The host checks it again with every event. For `dial` and `lookup`, `number` is a string of 1–16 ASCII digits, including any leading zeroes. For `answer`, `reject` and `hangup` it is an empty string. The mode owns the meaning of the digits, the directory, permissions, busy state and timeouts.

On the supported title build, Up opens the physical handset. The player can enter digits on the computer keyboard or select the phone's own buttons. Enter dials or answers, Backspace removes a digit, Delete declines or hangs up, and Escape puts the phone away. The star button on the handset or Home on the keyboard invokes directory lookup. If the installed game data does not match the supported keypad resources, the client can show its bundled Web dialer. Both interfaces send the same Lua events.

Use `smp.setPhoneState(id, state, display)` to update one handset. Supported states are `idle`, `dialing`, `ringing` and `active`. The display is a UTF-8 string of up to 96 bytes. The function returns false if the handset is disabled. Disabling it clears its displayed state. Clients receive only their own phone state.

With voice chat enabled, `smp.setVoiceLink(a,b,true)` routes these two players' push-to-talk frames exclusively to each other, across streaming distances and virtual worlds. It returns false for unavailable participants or if either is already talking to a different partner. A linked call is always at full volume. Proximity voice is at full volume up to 10 metres; beyond that the server fades it to silence at the outer radius of `setStreamRange("player", ...)`, or at 128 metres without that rule. Call `smp.setVoiceLink(a,b,false)` at hangup to restore ordinary proximity routing. Disconnect also clears the link. Ordinary microphone and voice settings still apply. The mode can deliver private text with `sendChatMessage` and return `false` from the existing `chat` callback to consume the original line. Other return values preserve normal chat.

FiveM's pma-voice exposes separate call routing to its resources. SMP's Lua mode authorizes the link on the server. [pma-voice exports](https://github.com/AvarianKnight/pma-voice/blob/main/README.md)

## Distance-based streaming

Call `smp.setStreamRange(kind, enterMetres, leaveMetres, delayMs)` during mode initialization for each of `"player"`, `"vehicle"`, and `"object"` that needs a distance rule. For example, `smp.setStreamRange("vehicle", 90, 100, 2000)` admits vehicles within 90 horizontal metres. Once admitted, the vehicle remains visible until it has stayed beyond 100 metres for two continuous seconds of server time. Returning to 100 metres or closer cancels the timer. After removal it must enter 90 metres again. Delay can be zero. Vertical separation is ignored by this rule.

With a vehicle range configured, a player who is boarding or already seated follows the vehicle transmitted to that viewer, including across the boundary. The local seat and active camera target have priority within their permitted dimension. A mode can still hide a player, name, vehicle, or object immediately with its visibility callback. A player callback using this range may return `true, xy <= 12` to show the name only at close range. Dimension and viewer restrictions always apply. Existing modes can keep their callback-only rules.

### Vehicle key proximity

Call `smp.setVehicleKeyContext("nearest")` at mode startup to include locked and occupied cars in vehicle key notifications. The default `"accessible"` policy preserves nearby interaction with open cars that have no driver. Both policies use the current seat for a seated player. The nearest policy considers only streamed, visible cars in the player's dimension and requires a fresh player position.

Use `smp.getPlayerVehicleContext(id, radius, true)` to resolve this nearest car again when handling a command or panel action. The default radius is four metres. Omitting the last argument uses the accessible policy. Read the current lock state with `smp.getVehicleLocked(car)` and change it with `smp.setVehicleLocked(car, locked)`. Ownership, keys and persistence are mode rules.
### Player status bars

`smp.setPlayerBar(id, slot, spec)` draws a solid status bar on one player's gameplay HUD. Slots run from 1 through 8 and are private to the player. Update a slot when the underlying value changes. Pass `nil` to remove it. Leaving the session clears all slots.

```lua
smp.setPlayerBar(id, 1, {
    x=.15, y=.96, width=.12, height=.008,
    value=32, max=50, color="54CBEE"
})
```

Coordinates and dimensions are fractions of the viewport. The anchor is the top centre of the bar. The rectangle must fit on screen. The default maximum is 100. Values from zero through the maximum are inclusive. The color is a six-digit RGB string. The HUD hides the bars in pause and full-screen menus.
### Gameplay activity and atomic bank credits

`smp.on("activity", function(player, paused, unixMilliseconds) ... end)` receives server-timestamped samples for a spawned player. The server samples at most once per second while the state stays the same and immediately on pause or resume. Standing still is a normal sample. A GTA pause heartbeat is an inactive sample. Treat gaps as unknown time and keep the mode's reward rules in Lua. Unlike the legacy `progress` callback this callback may read and write mode records.

The optional seventh argument of `smp.commitData(player, edits, 0, receipt, nil, nil, bankCredit)` credits the player's bank together with the compared fields. A positive integer credit requires at least one edit and a zero cost. A repeated successful receipt cannot post the credit twice.

### Fixed mapping objects

Call `smp.setObjectFrozen(object, true)` after `smp.createObject` with a full
model key to hold an object's server position and rotation against gravity
and vehicle contact. It keeps its collision and can still be moved with
`smp.setObjectTransform`. Each client applies the policy when the object
streams in. Passing `false` releases it to local physics. An attachment or an
active throw temporarily takes precedence. A carryable object can be anchored
again at its landing point after the server accepts the landing.

### Collision-free presentation

Use `smp.setObjectVisualOnly(id,true)` on a frozen server object whose
motion is simulated by the mode. It returns false for a non-frozen object,
a carryable object, an active station or an attached task. Unfreezing or
enabling pickup clears this setting. Pass false to restore normal collision.
The optional `visualOnlyV1` field affects only this object's local physics.
It does not alter map collision or remove an entity from the server.

### Object arcs and rolling stops

`smp.moveObjectArc(id,x,y,z,rx,ry,rz,durationMs,liftMm[,elapsedMs])`,
`smp.slideObject(id,x,y,z,rx,ry,rz,durationMs[,elapsedMs])` and
`smp.rollObject(id,x,y,z,rx,ry,rz,durationMs[,elapsedMs])` share the frozen,
non-carryable object requirements of `smp.moveObject`. Use a duration from
1 to 600000 ms. Optional elapsed time starts the segment partway through if
a mode callback runs late. It defaults to zero. At exactly the duration the
object settles immediately at the target. Times and lift must be integers.

For elapsed fraction `t`, an arc interpolates positions and shortest-angle
rotations linearly, adding `0.004 * liftMm * t * (1 - t)` metres to Z.
Choose a midpoint lift of 1 to 30000 mm. The endpoints and the highest
point must remain within the world bounds of ±100000 m. A rolling stop
uses the fraction `t * (2 - t)` for both position and rotation.

The host samples the same path for spatial queries and late observers.
`travelV1.curveV1` carries a positive lift for arcs, −1 for rolling stops and −2 for constant-speed slides.
Zero or absence selects the existing smooth movement. The path supplies
positions only. Modes decide when to score, bounce or end a flight.

### Moving gates, barriers and platforms

`smp.moveObject(id,x,y,z,rx,ry,rz,durationMs[,guard])` schedules a shared
movement on a frozen full-key object. The object must be free of carry
ownership and cannot be marked carryable. Use integer durations of 1 to
600000 ms. Position and angles use the same units as `setObjectTransform`.
The server eases both ends and uses the shorter arc for each angle.
A repeated destination keeps the active clock. A new destination starts at
the current server pose. The function returns true on acceptance and false
for incompatible or missing objects. Starting a path releases a station user.

`smp.isObjectMoving(id)` reports whether a path remains active.
`smp.stopObject(id)` holds the sampled pose and returns true if it halted
a path. Both return false for missing or idle objects. A direct transform,
thaw or transition to carryable ends movement. A per-player preview hides
the path only for that viewer. Clearing the preview shows the current phase.

Supply a guard only in the closing direction. Its centre, full dimensions
and optional heading define a box in world metres and degrees. The server
checks recent player origins in the same dimension and the centres of
shared vehicles, expanding the box on all axes by `vehicleMargin` metres
for vehicles (default 3). Choose clearance for the largest vehicle in use.
This is a position check with finite sampling, so it can miss fast crossings,
local objects and body parts outside the box.

```lua
local passage = {x=x, y=y, z=z+2, width=6, depth=3, height=5,
                 heading=yaw, vehicleMargin=3}
local ok, reason = smp.moveObject(panel,x,y,z,0,0,yaw,6400,passage)
```

If occupied at the start, the call returns `false,"blocked"`. During the
move the server checks on scene or transform sampling at most once per 50 ms.
An intrusion reverses the object to its starting pose once. The mode decides
when to retry. Check access in the mode before issuing any movement. Opening
a visual gate never grants access to an interior.
