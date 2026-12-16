# Pushing and righting a vehicle

Register hooks when the mode loads. Player IDs are strings and vehicle IDs are server handles.

```lua
local protected, touching = {}, {}
smp.on("canPushVehicle", function(player, car)
    return not protected[car]
end)
smp.on("vehiclePushStart", function(player, car)
    touching[player] = car
end)
smp.on("vehiclePushEnd", function(player, car)
    if touching[player] == car then touching[player] = nil end
end)
smp.on("vehicleFlipped", function(car, source)
    -- "physics" for a measured recovery or "script" for smp.flipVehicle.
    local pitch, roll, heading = smp.getVehicleRotation(car)
end)
```

## Contact

The server combines the accepted hand pose with a fresh parked-vehicle report from the same player. It checks the physics token, streamed vehicles, shared dimension, on-foot status, input, distance and facing. A car must be the sole eligible candidate in the forward cone, within 4.2 m horizontally and less than 1.9 m vertically. Both the old and reported positions must qualify, and reported speed must be below 3 m/s. Occupied, reserved, destroyed, coupled and scripted vehicles are excluded.

* `canPushVehicle(player, vehicle)` runs before applying the first matching transform. Returning `false` drops that sample, revokes the simulation lease and holds the last server transform for 1.2 seconds. A callback can remove the vehicle safely.
* `vehiclePushStart(player, vehicle)` fires once when the first matching sample is accepted. A stationary brace can start contact. It does not imply the car has moved.
* `vehiclePushEnd(player, vehicle)` closes the interval on release, loss of eligibility, changed target, timeout or world exit. Contact expires after 400 ms without a fresh match. Events are evaluated when the host processes input. The vehicle may already be gone when this callback runs.

The client sends hand coordinates without a vehicle ID. Multiple candidates suppress attribution. The policy covers recognized contact only. Ordinary physics, collisions, ambiguous cases and local animations can still move a car. Use separate server authority checks for gameplay rewards or locking. Never assume a particular player caused a recovery.

## Orientation and recovery

* `smp.getVehicleRotation(vehicle)` returns the current X, Y and Z angles in degrees, including in-progress scripted rotation.
* `smp.isVehicleOverturned(vehicle)` checks the vertical component of the local up axis, `cos(rx) * cos(ry) <= 0.35`. This includes a vehicle resting on its side. It says nothing about wheel contact.
* `smp.flipVehicle(vehicle)` returns a boolean. It requires a stopped, overturned, unoccupied server vehicle with a live physics owner and a report younger than 400 ms. Reservations, coupling, destruction, an active tracked push, a transfer or scripted motion prevent the operation. On success it orders zero pitch and roll at the existing position, heading and dimension. A 1.2-second transfer barrier rejects stale transforms. The server cannot test clearance or snap the wheels to terrain. Choose a safe location before calling it.
* `vehicleFlipped(vehicle, source)` reports a successful script order immediately. For `"physics"`, a single simulation lease must observe a settled tipped vehicle and then a settled upright vehicle (vertical component at least 0.85). Transient rotations and an ownership change alone cannot establish recovery.

## Verification and references

Run `lua tests/integration/vehicle_push.lua` under Lua 5.4 from the server root. The fixture checks policy, leases, ambiguous targets, state transitions and recovery in the real Lua host with synthetic input. It does not test contact animation or terrain in the game.

[QBCore's vehicle push](https://github.com/qbcore-fivem/qb-smallresources/blob/main/client/vehiclepush.lua) checks proximity and seat state. [open.mp's unoccupied update](https://open.mp/docs/scripting/callbacks/OnUnoccupiedVehicleUpdate) illustrates server rejection of a reported transform. [RAGE Multiplayer's placement API](https://wiki.rage.mp/wiki/Vehicle::setOnGroundProperly) performs a client ground query. SMP uses its existing parked-vehicle lease and transfer commands. The detection thresholds follow the SMP client's `brace_pose.h` and `world.c` checks. No compatibility with a GTA V native is assumed.
