# Changes between SDK lines

Generated from the `api.json` and the Lua host of each line. Parameter names are the host's own; a renamed parameter can be a documentation change only. Read the line's `docs/LUA-API.md` for behaviour.

## 0.10

New functions (54):

- `smp.dropCarriedObject(id, handle, seq, x, y, z)`
- `smp.enableCarryTransfers()`
- `smp.flipVehicle(id)`
- `smp.followEntityCamera(id, target, right, forward, up, pitch, fov, duration)`
- `smp.getBicyclePedalMode(id)`
- `smp.getDrawbridgeAngle(id)`
- `smp.getKnownVehicles(world)`
- `smp.getPlayerAnimationSequence(id)`
- `smp.getPlayerCarriedObject(id)`
- `smp.getPlayerDrunkLevel(id)`
- `smp.getPlayerFishingPhase(id)`
- `smp.getPlayerLanguage(id)`
- `smp.getPlayerParachuteState(id)`
- `smp.getPlayerRest(id)`
- `smp.getPlayerSwimState(id)`
- `smp.getVehicleDamage(handle)`
- `smp.getVehicleLoad(carrier)`
- `smp.getVehicleLook(vehicle)`
- `smp.getVehicleRotation(id)`
- `smp.getVehicleSpray(id)`
- `smp.getVehicleState(id)`
- `smp.getVehicleTrailer(truck)`
- `smp.getVehicleWindowDown(id, index)`
- `smp.isDriverDucking(id)`
- `smp.isObjectMoving(id)`
- `smp.isPlayerCrouching(id)`
- `smp.isPlayerDiving(id)`
- `smp.isPlayerSwimming(id)`
- `smp.isVehicleHornActive(id)`
- `smp.isVehicleMoving(id)`
- `smp.isVehicleOverturned(id)`
- `smp.moveObject(id, x, y, z, rx, ry, rz, duration, guard)`
- `smp.moveObjectArc(id, x, y, z, rx, ry, rz, duration, liftMm, elapsedMs)`
- `smp.pickupObject(id, handle)`
- `smp.playObjectHandoff(sender, recipient, handle, seq, give, receive, contactMs)`
- `smp.playStationAnimation(id, handle, dictionary, clip, periodMs, prop)`
- `smp.rollObject(id, x, y, z, rx, ry, rz, duration, elapsedMs)`
- `smp.setCarryGrip(model, x, y, z, rx, ry, rz)`
- `smp.setDefaultShotDamage(amount)`
- `smp.setDrawbridgeAngle(id, degrees, duration)`
- `smp.setDrawbridgeOperator(id, player)`
- `smp.setObjectVisualOnly(handle, enabled)`
- `smp.setPedLook(handle, index, key)`
- `smp.setPedOutfit(handle, items)`
- `smp.setPlayerDrunkLevel(id, level)`
- `smp.setPlayerLook(id, model, index, key)`
- `smp.setVehicleLoad(carrier, load, x, y, z)`
- `smp.setVehicleLook(vehicle, look)`
- `smp.setVehicleTrailer(truck, trailer)`
- `smp.setVehicleWindowDown(id, index, down)`
- `smp.slideObject(id, x, y, z, rx, ry, rz, duration, elapsedMs)`
- `smp.stopObject(id)`
- `smp.stopVehicleMove(id)`
- `smp.transferCarriedObject(sender, recipient, handle, seq)`

Changed parameters (5):

- `smp.createVehicle(model, x, y, z, heading, engineOn, modelSet)` → `smp.createVehicle(model, x, y, z, heading, engineOn, modelSet, damage)`
- `smp.playAnimation(id, dictionary, clip, loop, upper)` → `smp.playAnimation(id, dictionary, clip, loop, upper, periodMs)`
- `smp.playScenario(id, name, duration)` → `smp.playScenario(id, name, duration, stationary)`
- `smp.setObjectCarryable(handle, enabled)` → `smp.setObjectCarryable(handle, enabled, recovery)`
- `smp.usePasswordAccounts(localCharacter)` → `smp.usePasswordAccounts(localCharacter, form)`

New events (16):

- `canPushVehicle`
- `driverDuckChanged`
- `language`
- `objectMoveFinished`
- `objectThrow`
- `playerCrouchChanged`
- `playerFishingChanged`
- `playerParachuteChanged`
- `playerRestChanged`
- `playerSwimChanged`
- `stationCycles`
- `vehicleExit`
- `vehicleFlipped`
- `vehicleMoveFinished`
- `vehiclePushEnd`
- `vehiclePushStart`

## 0.9

Changed parameters (1):

- `smp.playAnimation(id, dictionary, clip, loop)` → `smp.playAnimation(id, dictionary, clip, loop, upper)`

## 0.8

The function and event lists match 0.7; changes are in behaviour only (see the docs).

## 0.7

New functions (12):

- `smp.commitData(id, edits, cost, commandId, payee, funds, bankCredit)`
- `smp.findCharacters(key, value, after, field)`
- `smp.getVehicleLocked(id)`
- `smp.isPlayerStockShopsEnabled(id)`
- `smp.isVehicleDestroyed(handle)`
- `smp.setMapDoorLocked(world, model, x, y, z, heading, locked)`
- `smp.setObjectFrozen(handle, enabled)`
- `smp.setPlayerBar(id, slot, spec)`
- `smp.setPlayerStockShopsEnabled(id, enabled)`
- `smp.setSceneLimit(limit)`
- `smp.setVehicleKeyContext(policy)`
- `smp.transferVehicle(entity, value, x, y, z, heading)`

Changed parameters (3):

- `smp.getPlayerVehicleContext(id, radius)` → `smp.getPlayerVehicleContext(id, radius, includeUnavailable)`
- `smp.playerAt(x, y, z, radius)` → `smp.playerAt(x, y, z, radius, world)`
- `smp.vehicleAt(x, y, z, radius, ignore)` → `smp.vehicleAt(x, y, z, radius, ignore, world)`

New events (2):

- `activity`
- `pausedVehicleImpact`

## 0.6

First published line: 161 functions and 27 events.
