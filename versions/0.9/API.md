# SMP Lua SDK 0.9: API index

173 functions and 29 events of the Lua host in this line, exported from SMP-Server `63ec09ec4c5f`. The full guide with examples is [docs/LUA-API.md](docs/LUA-API.md); [CHANGES.md](../../CHANGES.md) lists what each line added or removed.

## Events

Register a handler with `smp.on("name", function(...) ... end)`.

| Event | Since |
|---|---|
| `activity` | 0.7 |
| `chat` | 0.6 |
| `damageObserved` | 0.6 |
| `death` | 0.6 |
| `despawn` | 0.6 |
| `dialog` | 0.6 |
| `join` | 0.6 |
| `leave` | 0.6 |
| `markerEnter` | 0.6 |
| `markerLeave` | 0.6 |
| `meleeMove` | 0.6 |
| `move` | 0.6 |
| `objectEnterView` | 0.6 |
| `objectLeaveView` | 0.6 |
| `objectVisibility` | 0.6 |
| `pausedVehicleImpact` | 0.7 |
| `phone` | 0.6 |
| `progress` | 0.6 |
| `respawn` | 0.6 |
| `seatChanged` | 0.6 |
| `seatRequest` | 0.6 |
| `serverStart` | 0.6 |
| `spawn` | 0.6 |
| `uiMissing` | 0.6 |
| `vehicleVisibility` | 0.6 |
| `visibility` | 0.6 |
| `waypoint` | 0.6 |
| `weaponRemovalFailed` | 0.6 |
| `weaponRemoved` | 0.6 |

## Functions

| Function | Since |
|---|---|
| `smp.attachObject(id, model, bone, x, y, z, rx, ry, rz)` | 0.6 |
| `smp.bindResidentVehicle(model, x, y, z)` | 0.6 |
| `smp.canRepairVehicle(handle)` | 0.6 |
| `smp.changeModeRecord(id, key, previous, value, cost, commandId, payee)` | 0.6 |
| `smp.clearHUD(id, resource, slot)` | 0.6 |
| `smp.clearPlayerObjectTransform(player, id)` | 0.6 |
| `smp.closeDialog(id, seq)` | 0.6 |
| `smp.closeUI(id)` | 0.6 |
| `smp.command(name, fn, useWaypoint)` | 0.6 |
| `smp.commitData(id, edits, cost, commandId, payee, funds, bankCredit)` | 0.7 |
| `smp.compareAndSetCharacterData(edits)` | 0.6 |
| `smp.compareAndSetServerData(k, previous, v)` | 0.6 |
| `smp.createObject(...)` | 0.6 |
| `smp.createPed(model, x, y, z, heading)` | 0.6 |
| `smp.createVehicle(model, x, y, z, heading, engineOn, modelSet)` | 0.6 |
| `smp.createVehicleFromResidentModel(low, x, y, z, heading, engineOn)` | 0.6 |
| `smp.destroyEntity(handle)` | 0.6 |
| `smp.destroyObject(handle)` | 0.6 |
| `smp.detachObject(id)` | 0.6 |
| `smp.findCharacters(key, value, after, field)` | 0.7 |
| `smp.getCharacterData(id, k)` | 0.6 |
| `smp.getEntityDimension(entity)` | 0.6 |
| `smp.getEntityPosition(entity)` | 0.6 |
| `smp.getModeRecord(id, key)` | 0.6 |
| `smp.getObjectTransform(id)` | 0.6 |
| `smp.getPlayerArmour(id)` | 0.6 |
| `smp.getPlayerData(id, k)` | 0.6 |
| `smp.getPlayerDimension(id)` | 0.6 |
| `smp.getPlayerHealth(id)` | 0.6 |
| `smp.getPlayerId(id)` | 0.6 |
| `smp.getPlayerLevel(id)` | 0.6 |
| `smp.getPlayerMoney(id, stash)` | 0.6 |
| `smp.getPlayerNavigationTarget(id)` | 0.6 |
| `smp.getPlayerPlaySeconds(id)` | 0.6 |
| `smp.getPlayerPosition(id)` | 0.6 |
| `smp.getPlayerVehicle(id)` | 0.6 |
| `smp.getPlayerVehicleContext(id, radius, includeUnavailable)` | 0.6 |
| `smp.getPlayerWantedLevel(id)` | 0.6 |
| `smp.getPlayerWeapons(id)` | 0.6 |
| `smp.getServerData(k)` | 0.6 |
| `smp.getVehicleDoorAngle(id, door)` | 0.6 |
| `smp.getVehicleEngine(id)` | 0.6 |
| `smp.getVehicleFuel(id)` | 0.6 |
| `smp.getVehicleHeading(entity)` | 0.6 |
| `smp.getVehicleIndicators(id)` | 0.6 |
| `smp.getVehicleLights(id)` | 0.6 |
| `smp.getVehicleLocked(id)` | 0.7 |
| `smp.getVehicleModel(id)` | 0.6 |
| `smp.getVehicleParts(id)` | 0.6 |
| `smp.givePlayerMoney(id, amount, key, stash)` | 0.6 |
| `smp.givePlayerWeapon(id, hash, clip, equip)` | 0.6 |
| `smp.isAutomaticCharacter(id)` | 0.6 |
| `smp.isPlayerDowned(id)` | 0.6 |
| `smp.isPlayerFrozen(id)` | 0.6 |
| `smp.isPlayerIdleCameraEnabled(id)` | 0.6 |
| `smp.isPlayerInvincible(id)` | 0.6 |
| `smp.isPlayerScreenCovered(id)` | 0.6 |
| `smp.isPlayerStockShopsEnabled(id)` | 0.7 |
| `smp.isTextChatEnabled()` | 0.6 |
| `smp.isVehicleDamaged(handle)` | 0.6 |
| `smp.isVehicleDestroyed(handle)` | 0.7 |
| `smp.kickPlayer(id, reason)` | 0.6 |
| `smp.listServerData(prefix)` | 0.6 |
| `smp.loadModule(name)` | 0.6 |
| `smp.log(category, text)` | 0.6 |
| `smp.moveVehicle(id, x, y, z, rx, ry, rz, duration)` | 0.6 |
| `smp.on(event, fn)` | 0.6 |
| `smp.onKey(key, handler, scope)` | 0.6 |
| `smp.onUI(resource, action, handler)` | 0.6 |
| `smp.onUIClose(resource, handler)` | 0.6 |
| `smp.openUI(id, resource)` | 0.6 |
| `smp.playAnimation(id, dictionary, clip, loop, upper)` | 0.6 |
| `smp.playerAt(x, y, z, radius, world)` | 0.6 |
| `smp.playerFromId(slot)` | 0.6 |
| `smp.playScenario(id, name, duration)` | 0.6 |
| `smp.playUpperBodyGesture(id, dictionary, clip, duration)` | 0.6 |
| `smp.previewVehicleCustomization(id, vehicle, slot, item)` | 0.6 |
| `smp.readLog(category, limit)` | 0.6 |
| `smp.removeMarker(id, slot)` | 0.6 |
| `smp.removePlayerFromVehicle(id)` | 0.6 |
| `smp.removePlayerWeapon(id, hash)` | 0.6 |
| `smp.removeText(id, slot)` | 0.6 |
| `smp.repairVehicle(handle)` | 0.6 |
| `smp.resetPlayerCamera(id)` | 0.6 |
| `smp.revivePlayer(id)` | 0.6 |
| `smp.sendChatMessage(id, text, color)` | 0.6 |
| `smp.sendUI(id, fields)` | 0.6 |
| `smp.setCalmedWaveHeightScale(scale)` | 0.6 |
| `smp.setCharacterData(id, k, v)` | 0.6 |
| `smp.setChatChannels(text, voice)` | 0.6 |
| `smp.setDialogResource(resource)` | 0.6 |
| `smp.setEntityDimension(entity, value)` | 0.6 |
| `smp.setEntityOwner(entity, player)` | 0.6 |
| `smp.setEntityViewer(entity, viewer)` | 0.6 |
| `smp.setHUD(id, resource, fields, slot)` | 0.6 |
| `smp.setInitialPlayerData(key, value)` | 0.6 |
| `smp.setMapDoorLocked(world, model, x, y, z, heading, locked)` | 0.7 |
| `smp.setMapIcon(id, slot, target, options)` | 0.6 |
| `smp.setMarker(id, slot, x, y, z, radius, label, navigation, appearance)` | 0.6 |
| `smp.setObjectCarryable(handle, enabled)` | 0.6 |
| `smp.setObjectFrozen(handle, enabled)` | 0.7 |
| `smp.setObjectTransform(id, x, y, z, rx, ry, rz)` | 0.6 |
| `smp.setPedStationary(handle, enabled)` | 0.6 |
| `smp.setPhoneState(id, status, display)` | 0.6 |
| `smp.setPlayerArmour(id, value)` | 0.6 |
| `smp.setPlayerBar(id, slot, spec)` | 0.7 |
| `smp.setPlayerCamera(id, x, y, z, target, fov, duration)` | 0.6 |
| `smp.setPlayerData(id, k, v)` | 0.6 |
| `smp.setPlayerDimension(id, value)` | 0.6 |
| `smp.setPlayerFrozen(id, on)` | 0.6 |
| `smp.setPlayerHealth(id, value)` | 0.6 |
| `smp.setPlayerIdleCameraEnabled(id, enabled)` | 0.6 |
| `smp.setPlayerInvincible(id, on)` | 0.6 |
| `smp.setPlayerLevel(id, value)` | 0.6 |
| `smp.setPlayerListColor(id, rgb, mapModifier)` | 0.6 |
| `smp.setPlayerMeleeDamage(id, amount)` | 0.6 |
| `smp.setPlayerMeleeEnabled(id, on)` | 0.6 |
| `smp.setPlayerModel(id, model, authoritative)` | 0.6 |
| `smp.setPlayerNameTag(id, text, showHealth, color)` | 0.6 |
| `smp.setPlayerObjectTransform(player, id, x, y, z, rx, ry, rz)` | 0.6 |
| `smp.setPlayerOutfit(id, model, items)` | 0.6 |
| `smp.setPlayerPhoneEnabled(id, on)` | 0.6 |
| `smp.setPlayerPosition(id, x, y, z, fx, fy, waitForGround)` | 0.6 |
| `smp.setPlayerRespawnDelay(id, ms)` | 0.6 |
| `smp.setPlayerScreenCovered(id, covered)` | 0.6 |
| `smp.setPlayerShotDamage(id, weapon, amount)` | 0.6 |
| `smp.setPlayerStockShopsEnabled(id, enabled)` | 0.7 |
| `smp.setPlayerWantedLevel(id, stars)` | 0.6 |
| `smp.setPlayerWeaponCollection(id, hash)` | 0.6 |
| `smp.setSceneLimit(limit)` | 0.7 |
| `smp.setScreenImage(id, slot, image, x, y, width, opacity)` | 0.6 |
| `smp.setScreenText(id, slot, text, x, y, color, font, size)` | 0.6 |
| `smp.setScreenTextResource(resource)` | 0.6 |
| `smp.setServerData(k, v)` | 0.6 |
| `smp.setStartingBalances(cash, stash)` | 0.6 |
| `smp.setStreamMapIcon(id, kind, options)` | 0.6 |
| `smp.setStreamRange(kind, enter, leave, delayMs)` | 0.6 |
| `smp.setTrigger(id, slot, x, y, z, radius)` | 0.6 |
| `smp.setVehicleCustomizationItem(vehicle, slot, item)` | 0.6 |
| `smp.setVehicleDimensionWithOccupants(entity, value)` | 0.6 |
| `smp.setVehicleDoorAngle(id, door, ratio)` | 0.6 |
| `smp.setVehicleEngine(id, on)` | 0.6 |
| `smp.setVehicleFuel(id, percent)` | 0.6 |
| `smp.setVehicleIndicators(id, mask)` | 0.6 |
| `smp.setVehicleKeyContext(policy)` | 0.7 |
| `smp.setVehicleLights(id, on)` | 0.6 |
| `smp.setVehicleLocked(id, locked)` | 0.6 |
| `smp.setVehicleTyresCanBurst(id, enabled)` | 0.6 |
| `smp.setVoiceLink(a, b, on)` | 0.6 |
| `smp.setWorldClock(hour, minute, second, rate)` | 0.6 |
| `smp.setWorldText(id, slot, text, x, y, z, distance, color, font, size)` | 0.6 |
| `smp.setWorldWeather(preset)` | 0.6 |
| `smp.showDialog(id, title, options, settings)` | 0.6 |
| `smp.showPlayerBalances(id, on)` | 0.6 |
| `smp.spectatePlayer(viewer, target)` | 0.6 |
| `smp.stopAnimation(id)` | 0.6 |
| `smp.takePlayerMoney(id, amount, key, stash)` | 0.6 |
| `smp.taskDriveToCoord(ped, car, x, y, z, speed, style, duration)` | 0.6 |
| `smp.taskDriveWander(ped, car, speed, style, duration)` | 0.6 |
| `smp.taskEnterVehicle(handle, vehicle, seat, duration)` | 0.6 |
| `smp.taskFollowNavMeshToCoord(ped, x, y, z, speed, duration)` | 0.6 |
| `smp.taskGoToEntity(handle, target, duration)` | 0.6 |
| `smp.taskStandStill(handle, duration)` | 0.6 |
| `smp.taskWalkToCoord(ped, x, y, z, speed, duration)` | 0.6 |
| `smp.timeMs()` | 0.6 |
| `smp.transferPlayerCash(id, target, amount, key)` | 0.6 |
| `smp.transferVehicle(entity, value, x, y, z, heading)` | 0.7 |
| `smp.usePasswordAccounts(localCharacter)` | 0.6 |
| `smp.useWeatherFeed(latitude, longitude, minutes, handler)` | 0.6 |
| `smp.vehicleAt(x, y, z, radius, ignore, world)` | 0.6 |
| `smp.vehicleCustomizationPreviewApplied(id)` | 0.6 |
| `smp.vehicleHasSeatGrant(vehicle)` | 0.6 |
| `smp.watchPlayerWaypoint(id, on, changesOnly)` | 0.6 |
