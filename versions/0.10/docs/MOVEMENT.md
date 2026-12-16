# Scripted movement in Lua

The mode can chain server-timed paths without polling a player or keeping the
entity in view. These events describe the **server path**. They do not measure
physical speed or confirm that a client rendered the endpoint.

| API | Result |
|---|---|
| `smp.isVehicleMoving(vehicle)` | True while a path started by `smp.moveVehicle` is active. Ordinary driving does not count. |
| `smp.stopVehicleMove(vehicle)` | Samples the current position and rotation, cancels the path and returns true. Returns false if no path is active. |
| `smp.isObjectMoving(object)` and `smp.stopObject(object)` | Corresponding queries and cancellation for frozen, non-carryable objects. |
| `smp.on("vehicleMoveFinished", function(vehicle) ... end)` | The current vehicle path reached its destination. |
| `smp.on("objectMoveFinished", function(object, reversed) ... end)` | A move, arc, slide or roll finished. `reversed` is true only after a [guarded path](../docs/LUA-API.md#moving-gates-barriers-and-platforms) returned to its origin due to an obstruction. |

Use the handles returned by the mode's [entity creation functions](GAMEMODES.md).
The following example assumes the mode already owns a vehicle and a frozen
gate. The mode opens the gate, then sends the vehicle through.

```lua
local waiting = false

smp.on("objectMoveFinished", function(handle, reversed)
    if handle ~= gate or not waiting then return end
    waiting = false
    if not reversed then
        smp.moveVehicle(car, exitX, exitY, exitZ, 0, 0, exitHeading, 3000)
    end
end)

smp.on("vehicleMoveFinished", function(handle)
    if handle == car then
        smp.moveObject(gate, gateX, gateY, gateZ, 0, 0, 0, 1500, passage)
    end
end)

local function openForCar()
    waiting = smp.moveObject(gate, gateX, gateY, gateZ + 3, 0, 0, 0, 1500)
end

local function cancel()
    waiting = false
    smp.stopObject(gate)
    smp.stopVehicleMove(car)
end
```

### Timing and cancellation

- The host checks deadlines before processing each request. When the server
  is idle, delivery waits for the next call into Lua. The host samples the
  endpoint before calling the handler, including when no player can see it.
  A move submitted with `elapsedMs == durationMs` is reported on the next call,
  never recursively from the setter or a getter.
- Each path can finish once. Explicit cancellation, replacement, authoritative
  driver takeover, transfer, transform override or entity deletion discards
  the old notification. An identical object move accepted as a retry keeps
  the original deadline. A guarded move rejected at launch earns no event.
- The host orders due paths by deadline and then handle. A handler can start
  the next path, delete an entity or override another pending destination.
  Replaced work is skipped even within the same batch. An ordinary Lua error
  is logged once and does not retry the callback.
- Stopping a vehicle uses the same brief handoff period as reaching the
  destination. Physical control can move the vehicle again afterward.

### References and verification

The API follows the server-side completion and stop semantics of open.mp's
[OnObjectMoved](https://open.mp/docs/scripting/callbacks/OnObjectMoved) and
[StopObject](https://open.mp/docs/scripting/functions/StopObject). Compare
[FiveM's Lua event handlers](https://docs.fivem.net/docs/scripting-reference/runtimes/lua/functions/AddEventHandler/)
and [RAGE Multiplayer's render-driven slide](https://wiki.rage.mp/wiki/Object::slide).
SMP uses its own Lua host and existing replicated transforms. No new game
native, client extension or network field is required.

Run `lua tests/integration/movement.lua` under Lua 5.4 from the server root
for deterministic server-side checks. This test does not launch GTA VI.
