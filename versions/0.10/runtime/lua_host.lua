assert(_VERSION == "Lua 5.4", "SMP requires Lua 5.4")
local callbacks, commands = {}, {}
local api = {}
local nowMs=assert(tonumber(arg[2]))
local keyHandlers, keyScopes, keyRegistrationClosed = {}, {}, false
local vehicleKeysUsed=false
local nearestVehicleKeys=false
function api.setVehicleKeyContext(policy)
    assert(not keyRegistrationClosed and (policy=="accessible" or policy=="nearest"),"invalid vehicle key context")
    nearestVehicleKeys=policy=="nearest"
end
function api.onKey(key, handler, scope)
    assert(scope==nil or scope=="driver" or scope=="vehicle","unsupported key scope")
    assert(not keyRegistrationClosed and type(key)=="string" and (key:match("^[A-Z0-9]$") or key=="[" or key=="]" or (key=="CTRL" and scope~=nil))
        and key~="F" and key~="G" and type(handler)=="function" and not keyHandlers[key], "invalid key binding")
    keyHandlers[key]=handler
    keyScopes[key]=scope or "global"
    if scope=="vehicle" then vehicleKeysUsed=true end
end
local passwordAccounts, automaticName, accountForm = false, "", {}
local initialPlayerData={}
function api.setInitialPlayerData(key,value)
    assert(not keyRegistrationClosed and type(key)=="string" and #key<=48 and key:match("^[a-z][a-z0-9_]*$"))
    assert(type(value)=="string" and #value<=256 and utf8.len(value) and not value:find("[%c]"))
    local count=0
    for _ in pairs(initialPlayerData) do count=count+1 end
    assert(initialPlayerData[key] or count<32,"too many initial fields")
    initialPlayerData[key]=value
end
-- The mode describes the screen. Password entry and derivation stay in the
-- trusted client, so no remote code runs in the credential window.
function api.usePasswordAccounts(localCharacter, form)
    assert(not keyRegistrationClosed, "account policy must be set during initialization")
    assert(localCharacter == nil or (type(localCharacter)=="string" and #localCharacter<=96))
    assert(form==nil or type(form)=="table", "invalid account form")
    local copy={}
    for k,v in pairs(form or {}) do
        assert(type(k)=="string" and type(v)=="string","expected account form text")
        if k=="layout" then
            assert(v=="passwordFirst" or v=="characterFirst" or v=="passwordOnly","invalid registration layout")
        elseif k=="theme" then
            assert(v=="sunset" or v=="midnight" or v=="light","invalid account theme")
        else
            local label=k:gsub("En$","")
            local title=label=="loginTitle" or label=="registerTitle" or label=="migrateTitle"
            local button=label=="loginButton" or label=="registerButton" or label=="migrateButton"
            assert((title or button) and #v>0 and #v<=144 and utf8.len(v) and
                   utf8.len(v)<=(title and 36 or 24) and not v:find("[%c]"),"invalid account form label")
        end
        copy[k]=v
    end
    accountForm=copy
    passwordAccounts, automaticName = true, localCharacter or ""
end
do
    local supported={}
    for name in ([[
        pausedVehicleImpact stationCycles objectThrow activity phone meleeMove
        join leave despawn spawn move visibility
        vehicleVisibility objectVisibility objectEnterView objectLeaveView markerEnter markerLeave
        dialog weaponRemoved weaponRemovalFailed serverStart uiMissing progress
        chat waypoint seatChanged seatRequest death respawn
        damageObserved objectMoveFinished vehicleMoveFinished vehiclePushStart vehiclePushEnd vehicleFlipped
        canPushVehicle driverDuckChanged vehicleExit playerRestChanged playerSwimChanged playerCrouchChanged
        playerParachuteChanged playerFishingChanged language
    ]]):gmatch("%S+") do supported[name]=true end
    function api.on(event,fn)
        assert(supported[event],"unknown event")
        assert(type(fn)=="function" and not callbacks[event],"invalid or duplicate handler")
        callbacks[event]=fn
    end
end
local chatText,chatVoice=true,false
local openingFunds
function api.setChatChannels(text,voice)
    assert(not keyRegistrationClosed and type(text)=="boolean" and type(voice)=="boolean")
    chatText,chatVoice=text,voice
end
function api.isTextChatEnabled() return chatText end
function api.setStartingBalances(cash,stash)
    assert(not keyRegistrationClosed and math.type(cash)=="integer" and math.type(stash)=="integer")
    assert(cash>=0 and cash<=1000000000 and stash>=0 and stash<=1000000000)
    openingFunds=cash.." "..stash
end
local waypointCommands={}
function api.command(name, fn, useWaypoint)
    assert(type(name) == "string" and name:match("^[a-z][a-z0-9_]*$"), "invalid command")
    assert(type(fn) == "function" and not commands[name], "invalid or duplicate command")
    assert(useWaypoint==nil or type(useWaypoint)=="boolean")
    if useWaypoint then waypointCommands[name]=true end
    commands[name] = fn
end
-- The server mode defines the state. Each connection owns its own markers.
local visuals = {}
-- One reservation belongs to a stationary animation, never to the account.
-- The object's private backlink points to that exact session, not a reusable id.
local station={}
function station.release(s)
    local g=s and s.stationaryScenario
    if not g or not g.station then return end
    if g.station.stationUser==s then g.station.stationUser=nil end
    if s.anim and s.anim.seq==g.seq then s.anim=nil end
    if g.prop and s.prop==g.prop then s.prop=nil end
    s.stationaryScenario=nil
end
-- Private input lives on the confirmed driver grant. Independent sequences
-- span all grants in the mode, including presses in the same millisecond.
local seatChanges={}
local driverInput={sequence=0,spraySequence=0}
-- Only active players have a deadline. Idle sessions do not add work to each host call.
local locomotion={active={},ducks={}}
function locomotion.schedule(at)
    if not locomotion.nextAt or at<locomotion.nextAt then locomotion.nextAt=at end
end
function driverInput.duck(c,held)
    if not c then return end
    local was=c.duckAt~=nil
    if held then
        c.duckAt=nowMs
        locomotion.ducks[c]=true
        locomotion.schedule(nowMs+1300)
    elseif was then
        c.duckAt=nil
        locomotion.ducks[c]=nil
    end
    if was~=held then
        seatChanges[c.player]=true
        if callbacks.driverDuckChanged then callbacks.driverDuckChanged(c.player,c.vehicle,held) end
    end
end
function driverInput.coast(c)
    if c and c.pedalAt then c.pedalAt,c.pedalMode=nil,nil end
end
function driverInput.clear(c)
    driverInput.coast(c)
    driverInput.duck(c,false)
    if c then c.spray,c.velocityAt=nil,nil end
    if c and c.hornAt then c.hornAt,c.hornSequence=nil,nil end
end
local ranges={}
local sceneLimit=12
function api.setSceneLimit(limit)
    assert(not keyRegistrationClosed and math.type(limit)=="integer" and limit>=1 and limit<=64,"invalid scene limit")
    sceneLimit=limit
end
function api.setStreamRange(kind,enter,leave,delayMs)
    assert(not keyRegistrationClosed and (kind=="player" or kind=="vehicle" or kind=="object"),"invalid stream kind or late configuration")
    assert(type(enter)=="number" and type(leave)=="number" and enter>=0 and leave>=enter and leave<=200000,"invalid stream radii")
    assert(math.type(delayMs)=="integer" and delayMs>=0 and delayMs<=60000,"invalid stream delay")
    ranges[kind]={enter,leave,delayMs}
end
-- A deadline is created only on the first observation beyond the outer radius.
-- Keep it only for entities that were actually included in the previous snapshot.
local function withinRange(rule,distance,previous,deadlines,key)
    if not previous then deadlines[key]=nil; return distance<=rule[1] end
    if distance<=rule[2] then deadlines[key]=nil; return true end
    local untilMs=deadlines[key] or nowMs+rule[3]
    if nowMs>=untilMs then deadlines[key]=nil; return false end
    deadlines[key]=untilMs
    return true
end
-- Both actors reserve the same pending exchange. Never stop an animation
-- which the mode has since replaced.
local handoff={}
function handoff.cancel(s)
    local h=s and s.handoff
    if not h then return end
    h.a.handoff,h.b.handoff=nil,nil
    if h.a.anim==h.give then h.a.anim,h.a.gestureUntil=nil,nil end
    if h.b.anim==h.receive then h.b.anim,h.b.gestureUntil=nil,nil end
end
local function resetStream(id)
    local s=visuals[id]
    handoff.cancel(s)
    if s then
        s.streamedPlayers,s.playerDeadlines=nil,nil
        s.streamedVehicles,s.streamedObjects,s.entityDeadlines=nil,nil,nil
        s.landingSession=nil
    end
    for _,other in pairs(visuals) do
        if other.streamedPlayers then other.streamedPlayers[id]=nil;other.playerDeadlines[id]=nil end
    end
end
local function forgetStreamEntity(s,handle)
    if s.streamedVehicles then s.streamedVehicles[handle]=nil end
    if s.streamedObjects then s.streamedObjects[handle]=nil end
    if s.entityDeadlines then s.entityDeadlines[handle]=nil end
end
local chatLines={}
function api.sendChatMessage(id,text,color)
    assert(visuals[id] and #chatLines<1024)
    assert(type(text)=="string" and #text>0 and #text<=512 and utf8.len(text) and not text:find("[%c]"))
    assert(type(color)=="string" and #color==6 and color:match("^%x+$"))
    chatLines[#chatLines+1]={id,color,text}
end
local kicks = {}
local watchChanges={}
local dimensionChanges={}
local modelChanges={}
local syncPublicModels=false
function api.playerFromId(slot)
    if math.type(slot)~="integer" then return nil end
    for id,s in pairs(visuals) do if s.slot==slot then return id end end
end
function api.isAutomaticCharacter(id) return visuals[id] and visuals[id].automatic or false end
-- The language of the player's launcher ("ru", "en"), or nil when the client did not tell it.
function api.getPlayerLanguage(id) return visuals[id] and visuals[id].language or nil end
function api.spectatePlayer(viewer,target)
    local s=visuals[viewer]
    if not s or (target~=nil and (target==viewer or not visuals[target] or visuals[target].spectating or
        not visuals[target].viewPose or visuals[target].dimension~=s.dimension)) then return false end
    if s.spectating==target then return true end
    resetStream(viewer)
    if target then driverInput.clear(s.seat);station.release(s);locomotion.clear(viewer) end
    s.spectating=target
    watchChanges[viewer]=target or "-"
    if target then
        for id,other in pairs(visuals) do
            if other.spectating==viewer then resetStream(id);other.spectating=nil;watchChanges[id]="-" end
        end
    end
    return true
end
function api.kickPlayer(id, reason)
    if type(id)=="number" then id=api.playerFromId(id) end
    if not visuals[id] or kicks[id] then return false end
    reason=reason or "Отключён администратором"
    assert(type(reason)=="string" and #reason>0 and #reason<=256 and utf8.len(reason) and not reason:find("[%c]"),"invalid kick reason")
    kicks[id]=reason
    return true
end
local function state(id) return assert(visuals[id], "unknown player") end
local voiceChanges={}
function api.setVoiceLink(a,b,on)
    assert(type(on)=="boolean")
    if a==b or not visuals[a] or not visuals[b] then return false end
    local left=voiceChanges[a] or visuals[a].voicePeer or "-"
    local right=voiceChanges[b] or visuals[b].voicePeer or "-"
    if on then
        if not chatVoice or (left~="-" and left~=b) or (right~="-" and right~=a) then return false end
        voiceChanges[a],voiceChanges[b]=b,a
    else
        if left~=b or right~=a then return false end
        voiceChanges[a],voiceChanges[b]="-","-"
    end
    return true
end
local function releaseVoice(id)
    local s=visuals[id]
    if s and s.voicePeer and visuals[s.voicePeer] and visuals[s.voicePeer].voicePeer==id then
        visuals[s.voicePeer].voicePeer=nil
    end
    local partner=voiceChanges[id] or (s and s.voicePeer)
    if s then s.voicePeer=nil end
    if partner and partner~="-" then voiceChanges[id],voiceChanges[partner]="-","-" end
end
function api.setPlayerPhoneEnabled(id,on)
    assert(type(on)=="boolean")
    local s=state(id)
    s.phoneEnabled=on
    if not on then s.phoneStatus=nil end
end
function api.setPhoneState(id,status,display)
    assert(status=="idle" or status=="ringing" or status=="dialing" or status=="active")
    display=display or ""
    assert(type(display)=="string" and #display<=96 and utf8.len(display) and not display:find("[%c]"))
    local s=state(id)
    if not s.phoneEnabled then return false end
    if s.phoneStatus and s.phoneStatus.state==status and s.phoneStatus.display==display then return true end
    s.phoneRevision=(s.phoneRevision or 0)%0x7fffffff+1
    s.phoneStatus={state=status,display=display,seq=s.phoneRevision}
    return true
end
function api.setPlayerLevel(id,value)
    assert(math.type(value)=="integer" and value>=0 and value<=2147483647,"invalid player level")
    state(id).level=value
end
function api.getPlayerLevel(id) return state(id).level or 0 end
function api.getPlayerPlaySeconds(id) return state(id).playSeconds or 0 end
function api.setPlayerWantedLevel(id,stars)
    assert(math.type(stars)=="integer" and stars>=0 and stars<=6)
    state(id).wanted=stars
end
function api.getPlayerWantedLevel(id) return state(id).wanted end
function api.setPlayerDrunkLevel(id,level)
    assert(math.type(level)=="integer" and level>=0 and level<=100,"invalid drunk level")
    local s=state(id)
    if level>0 and (s.dead or s.downed) then return false end
    s.drunkLevel=level>0 and level or nil
    return true
end
function api.getPlayerDrunkLevel(id) return state(id).drunkLevel or 0 end
function api.getPlayerId(id) return state(id).slot end
function api.setPlayerModel(id,model,authoritative)
    assert(type(model)=="string" and #model==18 and model:match("^0x%x+$") and not model:match("^0x0+$"))
    assert(authoritative==nil or type(authoritative)=="boolean","invalid model authority")
    local s=state(id)
    s.modelRequest=(s.modelRequest or 0)%0xffffffff+1
    s.playerModel=model:lower()
    if syncPublicModels then
        modelChanges[id]=authoritative and s.playerModel:sub(3) or "0"
    end
    s.authoritativeModel=authoritative==true
    if s.outfitModel~=s.playerModel then s.outfit=nil end
end
local function encodeOutfit(items)
    assert(type(items)=="table" and #items>=1 and #items<=64)
    local encoded={}
    for i=1,#items do
        local item=items[i]
        assert(type(item)=="table" and math.type(item.hash)=="integer" and item.hash>0 and item.hash<=0xffffffff)
        local variant=item.variant or 0
        assert(math.type(variant)=="integer" and variant>=0 and variant<=0xffffffff)
        encoded[i]=string.format("[%u,%u]",item.hash,variant)
    end
    return table.concat(encoded,",")
end
local function encodeLook(index,key)
    assert(math.type(index)=="integer" and index>=0 and index<128,"invalid model look index")
    assert(math.type(key)=="integer" and key>0 and key<=0xffffffff,"invalid model look key")
    return string.format('"index":%u,"look":%u',index,key)
end
local function playerOutfit(id,model,fields)
    assert(type(model)=="string" and model:match("^0x%x+$") and #model==18)
    local s=state(id)
    api.setPlayerModel(id,model,s.authoritativeModel and s.playerModel==model:lower())
    s.outfitModel=s.playerModel
    s.outfit=string.format('{"model":"%s","seq":%u,%s}',s.playerModel,s.modelRequest,fields)
end
function api.setPlayerOutfit(id,model,items)
    playerOutfit(id,model,'"items":['..encodeOutfit(items)..']')
end
function api.setPlayerLook(id,model,index,key)
    playerOutfit(id,model,encodeLook(index,key))
end
function api.showPlayerBalances(id,on)
    assert(type(on)=="boolean")
    state(id).showFunds=on
end
function api.setPlayerFrozen(id,on)
    assert(type(on)=="boolean")
    local s=state(id)
    if on then driverInput.clear(s.seat);locomotion.clear(id) end
    s.frozen=on
end
function api.isPlayerFrozen(id) return state(id).frozen==true end
local function capturesInput(id)
    local s=state(id)
    return s.downed~=nil or s.frozen or s.ui~=nil or s.spectating~=nil or (s.dialog and s.dialog.captureInput)
end
-- Absolute health points; the adapter clamps to the controlled model's maximum.
-- Armour is the percentage of that actor's torso protection.
function api.getPlayerHealth(id) return state(id).health end
function api.getPlayerArmour(id) return state(id).armour end
local function vitalOrder(id,field,points,limit)
    assert(math.type(points)=="integer" and points>=0 and points<=limit,"invalid vital value")
    local s=state(id)
    if s[field]==nil or s.dead then return false end
    s.vitalSeq=(s.vitalSeq or 0)%0xffffffff+1
    s.vitals=s.vitals or {}
    s.vitals[field]={seq=s.vitalSeq,value=points,expires=nowMs+10000}
    return true
end
function api.setPlayerHealth(id,value) return vitalOrder(id,"health",value,65535) end
function api.setPlayerArmour(id,value) return vitalOrder(id,"armour",value,100) end
local function requestInventory(s)
    s.inventorySeq=(s.inventorySeq or 0)%0xffffffff+1
    s.inventoryAsked=nowMs
end
function api.getPlayerWeapons(id)
    local s=state(id)
    if not s.inventoryAsked or nowMs-s.inventoryAsked>=1500 then requestInventory(s) end
    local fresh=s.inventoryAt~=nil and nowMs-s.inventoryAt<=3000
    local result={}
    if fresh then
        for _,item in ipairs(s.inventoryItems) do
            result[#result+1]={hash=item.hash,clip=item.clip,reserve=item.reserve}
        end
    else
        for _,order in ipairs(s.weaponOrders or {}) do
            local item=order.sample
            if item then result[#result+1]={hash=order.hash,clip=item.clip,reserve=item.reserve} end
        end
    end
    return result,fresh
end
function api.removePlayerWeapon(id,hash)
    assert(math.type(hash)=="integer" and hash>0 and hash<=0xffffffff)
    local s=state(id)
    local sample,index
    s.weaponOrders=s.weaponOrders or {}
    if (s.weaponSeq or 0)>=0xffffffff then return false end
    for i,order in ipairs(s.weaponOrders) do
        if order.hash==hash then
            if order.remove then return false end
            index,sample=i,order.sample
            break
        end
    end
    if s.inventoryAt and nowMs-s.inventoryAt<=3000 then
        sample=nil
        for _,item in ipairs(s.inventoryItems) do if item.hash==hash then sample=item; break end end
    end
    if not sample or (not index and #s.weaponOrders>=64) then return false end
    if index then table.remove(s.weaponOrders,index) end
    s.weaponSeq=(s.weaponSeq or 0)+1
    s.weaponOrders[#s.weaponOrders+1]={seq=s.weaponSeq,hash=hash,remove=true,sample=sample}
    return true
end
function api.setPlayerInvincible(id,on)
    assert(type(on)=="boolean")
    state(id).invincible=on
end
function api.isPlayerInvincible(id) return state(id).invincible==true end
function api.setPlayerMeleeEnabled(id,on)
    assert(type(on)=="boolean")
    state(id).meleeEnabled=on
end
-- Damage of one network shot from any weapon without its own setPlayerShotDamage amount.
local defaultShotDamage=0
function api.setDefaultShotDamage(amount)
    assert(math.type(amount)=="integer" and amount>=0 and amount<=1000)
    defaultShotDamage=amount
end
function api.setPlayerShotDamage(id,weapon,amount)
    assert(math.type(weapon)=="integer" and weapon>0 and weapon<=0xffffffff)
    assert(math.type(amount)=="integer" and amount>=0 and amount<=1000)
    local s=state(id)
    s.shotDamage=s.shotDamage or {}
    s.shotDamage[weapon]=amount>0 and amount or nil
end
function api.setPlayerMeleeDamage(id,amount)
    assert(math.type(amount)=="integer" and amount>=0 and amount<=1000)
    state(id).meleeDamage=amount
end
function api.setPlayerWeaponCollection(id,hash)
    assert(math.type(hash)=="integer" and hash>0 and hash<=0xffffffff)
    local s=state(id)
    s.loadoutSeq=(s.loadoutSeq or 0)+1
    s.loadout=hash
end
function api.givePlayerWeapon(id,hash,clip,equip)
    assert(math.type(hash)=="integer" and hash>0 and hash<=0xffffffff,"invalid weapon ID")
    assert(clip==nil or (math.type(clip)=="integer" and clip>=0 and clip<=255),"invalid clip size")
    assert(equip==nil or type(equip)=="boolean","invalid equip flag")
    local s=state(id)
    s.weaponOrders=s.weaponOrders or {}
    if (s.weaponSeq or 0)>=0xffffffff then return false end
    for i,order in ipairs(s.weaponOrders) do
        if order.hash==hash then table.remove(s.weaponOrders,i); break end
    end
    if #s.weaponOrders>=64 then return false end
    s.weaponSeq=(s.weaponSeq or 0)+1
    s.weaponOrders[#s.weaponOrders+1]={seq=s.weaponSeq,hash=hash,clip=clip,equip=equip}
    return true
end
function api.setPlayerNameTag(id,text,showHealth,color)
    assert(showHealth==nil or type(showHealth)=="boolean")
    local spans
    local function part(value,rgb)
        if rgb==nil then rgb="FFFFFF" end
        assert(type(value)=="string" and utf8.len(value) and not value:find("[%c]"),"invalid name tag text")
        assert(type(rgb)=="string" and #rgb==6 and rgb:match("^%x+$"),"expected RRGGBB name tag color")
        return {text=value,color=rgb:upper()}
    end
    if type(text)=="table" then
        assert(color==nil and #text>=1 and #text<=128,"invalid name tag spans")
        spans={}
        local joined={}
        for i,value in ipairs(text) do
            assert(type(value)=="table","invalid name tag span")
            spans[i]=part(value.text,value.color)
            joined[i]=spans[i].text
        end
        text=table.concat(joined)
    else
        local value=part(text,color)
        if color~=nil then spans={value} end
    end
    assert(#text<=128,"name tag exceeds 128 UTF-8 bytes")
    local s=state(id)
    s.tag,s.tagHealth,s.tagSpans=text,showHealth,text~="" and spans or nil
end
local function validKey(value,maxLength)
    return type(value)=="string" and #value>0 and #value<=(maxLength or 64) and value:match("^[%w_@%.:%-]+$")
end
local function key(value, maxLength)
    assert(validKey(value,maxLength), "invalid asset or key")
    return value
end
local function number(value, bound)
    -- math.abs(math.mininteger) wraps back to a negative integer in Lua 5.4.
    assert(type(value) == "number" and value >= -bound and value <= bound, "invalid coordinate")
    return value
end
local markerSlots=32
local function markerRegion(slot,x,y,z,radius)
    assert(math.type(slot)=="integer" and slot>=1 and slot<=markerSlots)
    number(x,100000); number(y,100000); number(z,100000); number(radius,1000)
    assert(radius>0)
    return {x=x,y=y,z=z,r=radius}
end
function api.setMarker(id,slot,x,y,z,radius,label,navigation,appearance)
    local region=markerRegion(slot,x,y,z,radius)
    assert(type(label)=="string" and #label<=96 and utf8.len(label) and not label:find("[%c]"))
    assert(navigation==nil or type(navigation)=="boolean")
    region.label,region.navigation=label,navigation
    if appearance then
        assert(type(appearance)=="table")
        if appearance.worldCheckpoint~=nil then
            assert(type(appearance.worldCheckpoint)=="boolean","expected a boolean for worldCheckpoint")
            region.worldCheckpoint=appearance.worldCheckpoint
        end
        if appearance.shape~=nil then
            assert(appearance.shape=="cylinder" or appearance.shape=="house" or appearance.shape=="garage"
                or appearance.shape=="hanger","unknown marker shape")
            region.shape=appearance.shape
        end
        if appearance.color~=nil then
            local color=appearance.color
            assert(math.type(color)=="integer" and color>=0 and color<=0xffffff,"expected an RGB marker color")
            region.color=color
        end
        if appearance.priority~=nil then
            assert(math.type(appearance.priority)=="integer" and appearance.priority>=0 and appearance.priority<=255)
            region.priority=appearance.priority
        end
        if appearance.size~=nil then
            region.size=number(appearance.size,1000)
            assert(region.size>0)
        end
        if appearance.distance~=nil then
            region.drawDistance=number(appearance.distance,10000)
            assert(region.drawDistance>=0)
        end
    end
    state(id).markers[slot]=region
end
function api.setTrigger(id,slot,x,y,z,radius)
    state(id).markers[slot]=markerRegion(slot,x,y,z,radius)
end
function api.watchPlayerWaypoint(id,on,changesOnly)
    assert(type(on)=="boolean" and (changesOnly==nil or type(changesOnly)=="boolean"))
    local s=state(id)
    local edits=on and changesOnly==true
    if on and edits and (not s.reportWaypoint or not s.waypointEdits) then
        s.waypointSerial=(s.waypointSerial or 0)+1
    end
    s.reportWaypoint,s.waypointEdits=on,edits
end
function api.getPlayerNavigationTarget(id)
    local markers=state(id).markers
    local best
    for slot=1,markerSlots do
        local m=markers[slot]
        if m and m.navigation and (not best or (m.priority or 0)>(best.priority or 0)) then best=m end
    end
    if best then return best.x,best.y,best.z end
end
function api.removeMarker(id, slot)
    local s=state(id)
    s.markers[slot],s.inside[slot]=nil,nil
end

local function uiKey(v)
    assert(type(v)=="string" and #v<=40 and v:match("^[a-z][a-z0-9_-]*$"),"invalid UI identifier")
    return v
end
local screenTextResource
function api.setScreenTextResource(resource)
    assert(not keyRegistrationClosed,"screen text resource must be set at initialization")
    screenTextResource=resource and uiKey(resource) or nil
end
local function textSlots(id, slot)
    assert(math.type(slot)=="integer" and slot>=1 and slot<=16)
    local s=state(id)
    s.texts=s.texts or {}
    return s.texts
end
local function styledText(text,color,font,size)
    color,font,size=color or "FFFFFF",font or "sans",size or 20
    assert(type(text)=="string" and #text>0 and #text<=192 and utf8.len(text) and not text:find("[%c]"))
    assert(type(color)=="string" and #color==6 and color:match("^%x+$"))
    assert(font=="sans" or font=="serif")
    assert(math.type(size)=="integer" and size>=12 and size<=48)
    return {text=text,color=color,font=font,size=size}
end
function api.setScreenText(id,slot,text,x,y,color,font,size)
    local label=styledText(text,color,font,size)
    label.resource=screenTextResource
    label.x,label.y=number(x,1),number(y,1)
    assert(x>=0 and y>=0)
    textSlots(id,slot)[slot]=label
end
function api.setScreenImage(id,slot,image,x,y,width,opacity)
    assert(type(image)=="string" and #image<=40 and image:match("^[a-z][a-z0-9_%-]*$"))
    opacity=opacity or 1
    number(x,1); number(y,1); number(width,1); number(opacity,1)
    assert(x>=0 and y>=0 and width>0 and opacity>=0)
    textSlots(id,slot)[slot]={image=image,x=x,y=y,width=width,opacity=opacity}
end
function api.setWorldText(id,slot,text,x,y,z,distance,color,font,size)
    local label=styledText(text,color,font,size)
    label.x,label.y,label.z=number(x,100000),number(y,100000),number(z,100000)
    label.distance=number(distance,10000)
    assert(distance>0)
    textSlots(id,slot)[slot]=label
end
function api.removeText(id,slot) textSlots(id,slot)[slot]=nil end
function api.setPlayerBar(id,slot,spec)
    assert(math.type(slot)=="integer" and slot>=1 and slot<=8,"invalid bar slot")
    local s=state(id)
    s.bars=s.bars or {}
    if spec==nil then s.bars[slot]=nil;return end
    assert(type(spec)=="table","invalid bar")
    local x,y=number(spec.x,1),number(spec.y,1)
    local w,h=number(spec.width,1),number(spec.height,1)
    local max=number(spec.max or 100,1000000000)
    local value=number(spec.value,1000000000)
    assert(w>0 and h>0 and x-w/2>=0 and x+w/2<=1 and y>=0 and y+h<=1,"bar outside screen")
    assert(max>0 and value>=0 and value<=max,"invalid bar value")
    local color=spec.color or "FFFFFF"
    assert(type(color)=="string" and #color==6 and color:match("^%x+$"),"invalid bar color")
    s.bars[slot]={x=x,y=y,width=w,height=h,value=value/max,color=color}
end
local animationDictionaryLimit=128
api.animationDictionaryLimit=animationDictionaryLimit
local function validPeriod(ms)
    return math.type(ms)=="integer" and ms>=100 and ms<=600000
end
function api.playAnimation(id, dictionary, clip, loop, upper, periodMs)
    assert(type(loop)=="boolean" and (upper==nil or type(upper)=="boolean"))
    assert(periodMs==nil or (loop and validPeriod(periodMs)),
        "animation period requires a loop and 100 to 600000 integer milliseconds")
    dictionary,clip=key(dictionary,animationDictionaryLimit),key(clip)
    local s = state(id)
    station.release(s)
    s.seq = s.seq + 1
    s.anim = {dict=dictionary,clip=clip,loop=loop,seq=s.seq,upper=upper or nil}
    if periodMs then
        -- Capture the order time once, even if the actor is not streamed yet.
        s.anim.start_unix_ms=nowMs
        s.anim.period_ms_v1=periodMs
    end
    s.gestureUntil=nil
end
function api.playScenario(id,name,duration,stationary)
    assert(stationary==nil or type(stationary)=="boolean")
    if type(name)=="string" then name=key(name)
    else assert(math.type(name)=="integer" and name>=1 and name<=0xffffffff,"invalid scenario hash") end
    duration=duration or -1
    assert(math.type(duration)=="integer" and (duration==-1 or duration>=1 and duration<=3600000))
    local s=state(id)
    local origin
    if stationary then
        local x,y,z=api.getPlayerPosition(id)
        if not x or not s.onFoot or s.seat or s.dead or s.downed or s.spectating or s.warp then return false end
        local current=s.stationaryScenario
        if current and s.anim and current.seq==s.anim.seq and s.anim.scenario==name and
           s.anim.duration==-1 and duration==-1 then return true end
        origin={x,y,z,world=s.dimension,seq=s.seq+1}
    end
    station.release(s)
    s.seq=s.seq+1
    s.anim={scenario=name,duration=duration,seq=s.seq}
    s.stationaryScenario=origin
    s.scenarioUntil=duration>0 and api.timeMs()+duration or nil
    if stationary then return true end
end
function api.playUpperBodyGesture(id,dictionary,clip,duration)
    assert(math.type(duration)=="integer" and duration>0 and duration<=10000)
    local s=state(id)
    if s.anim and (not s.anim.upper or s.anim.loop) then return false end
    api.playAnimation(id,dictionary,clip,false,true)
    s.gestureUntil=api.timeMs()+duration
    return true
end
-- Modes use the sequence to avoid cancelling a different activity's later order.
function api.getPlayerAnimationSequence(id)
    local s=state(id)
    local a=s.anim
    if not a or (a.upper and s.gestureUntil and nowMs>=s.gestureUntil)
        or (a.scenario and s.scenarioUntil and nowMs>=s.scenarioUntil) then return nil end
    return a.seq
end
function api.stopAnimation(id)
    local s=state(id)
    station.release(s)
    s.anim=nil
end
function station.attachment(model, bone, x,y,z, rx,ry,rz)
    if type(model)=="string" then
        assert(#model==18 and model:match("^0x%x+$") and tonumber(model:sub(3),16)~=0,"expected a full model key")
    else
        assert(math.type(model) == "integer" and model > 0 and model <= 0xffffffff)
    end
    return {model=model,bone=key(bone),x=number(x,10),y=number(y,10),z=number(z,10),
        rx=number(rx,360),ry=number(ry,360),rz=number(rz,360)}
end
function api.attachObject(id, model, bone, x,y,z, rx,ry,rz)
    local prop=station.attachment(model,bone,x,y,z,rx,ry,rz)
    local s=state(id)
    if s.stationaryScenario and s.stationaryScenario.prop then station.release(s) end
    s.prop=prop
end
function api.detachObject(id)
    local s=state(id)
    if s.stationaryScenario and s.stationaryScenario.prop then station.release(s) end
    s.prop=nil
end

local function quote(s)
    return '"' .. s:gsub('["\\]', function(c) return '\\' .. c end) .. '"'
end
local function record(t)
    local fields = {}
    for k,v in pairs(t) do
        fields[#fields+1] = quote(k) .. ":" .. (type(v) == "string" and quote(v) or
            k=="followV1" and type(v)=="table" and record(v) or tostring(v))
    end
    return "{" .. table.concat(fields,",") .. "}"
end
local objects, nextObject = {}, 0
local viewers,owners={},{}
-- Anchored scenery owns a server-clock path. Both readers and writers
-- sample the same pose, even with no players in streaming range.
local objectMotion={pending={}}
do
    -- Sample functions can run inside entity scans and inside mode callbacks.
    -- Deliver completions only at the host boundary, never from a getter.
    local nextDue=math.huge
    function objectMotion.track(id,path)
        path.handle=id
        path.due=path.start+path.duration
        objectMotion.pending[id]=path
        nextDue=math.min(nextDue,path.due)
    end
    function objectMotion.finishDue()
        if nowMs<nextDue then return end
        local due={}
        nextDue=math.huge
        for id,path in pairs(objectMotion.pending) do
            if path.due>nowMs then
                nextDue=math.min(nextDue,path.due)
            elseif callbacks.vehicleMoveFinished or callbacks.objectMoveFinished then
                due[#due+1]=path
            else
                objectMotion.pending[id]=nil
            end
        end
        table.sort(due,function(a,b)
            if a.due==b.due then return a.handle<b.handle end
            return a.due<b.due
        end)
        for _,path in ipairs(due) do
            local id=path.handle
            local o=objects[id]
            -- An earlier handler may have retargeted or removed this entity.
            if o and objectMotion.pending[id]==path then
                objectMotion.pending[id]=nil
                local vehicle=o.kind=="vehicle"
                local event=vehicle and "vehicleMoveFinished" or "objectMoveFinished"
                if callbacks[event] then
                    local ok,err
                    if vehicle then
                        objectMotion.advanceVehicle(o)
                        ok,err=pcall(callbacks[event],id)
                    else
                        objectMotion.sample(o)
                        ok,err=pcall(callbacks[event],id,path.reversed==true)
                    end
                    if not ok then io.stderr:write("Lua ",event,": ",tostring(err),"\n") end
                end
            end
        end
    end
end
do
    local fields={"x","y","z","rx","ry","rz"}
    local serial=0
    local function passage(box)
        if box==nil then return nil end
        local angle=math.rad(number(box.heading or 0,360))
        local g={x=number(box.x,100000),y=number(box.y,100000),z=number(box.z,100000),
            cs=math.cos(angle),sn=math.sin(angle),width=number(box.width,256)/2,
            depth=number(box.depth,256)/2,height=number(box.height,256)/2,
            margin=number(box.vehicleMargin or 3,50)}
        assert(g.width>0 and g.depth>0 and g.height>0 and g.margin>=0,"invalid passage dimensions")
        return g
    end
    local function inside(g,x,y,z,pad)
        local a,b=x-g.x,y-g.y
        return math.abs(z-g.z)<=g.height+pad and math.abs(a*g.cs+b*g.sn)<=g.width+pad
            and math.abs(b*g.cs-a*g.sn)<=g.depth+pad
    end
    local function blocked(o,g)
        for _,s in pairs(visuals) do
            local p=s.viewPose
            if s.dimension==o.dimension and p and nowMs-p[4]<=8000 and inside(g,p[1],p[2],p[3],0) then
                return true
            end
        end
        for _,car in pairs(objects) do
            if car.dimension==o.dimension and (car.kind=="vehicle" or car.kind=="resident_vehicle")
                and not viewers[car.id] then
                objectMotion.advanceVehicle(car)
                if inside(g,car.x,car.y,car.z,g.margin) then return true end
            end
        end
        return false
    end
    local function begin(o,target,duration,g,curve,elapsed)
        station.release(o.stationUser)
        serial=serial%0x7ffffffe+1
        o.travelV1={seq=serial,start=nowMs-(elapsed or 0),duration=duration,from={o.x,o.y,o.z,o.rx,o.ry,o.rz},to=target,
            curveV1=curve,guard=g,probeAt=nowMs+50}
        objectMotion.track(o.id,o.travelV1)
    end
    function objectMotion.sample(o)
        local m=o.travelV1
        if not m then return false end
        local age=math.max(0,nowMs-m.start)
        if age>=m.duration then
            for i,k in ipairs(fields) do o[k]=m.to[i] end
            o.travelV1=nil
            return false
        end
        local t=age/m.duration
        local curve=m.curveV1 or 0
        local weight=curve==-1 and t*(2-t) or curve~=0 and t or t*t*(3-2*t)
        for i,k in ipairs(fields) do
            local delta=m.to[i]-m.from[i]
            if i>3 then delta=(delta+180)%360-180 end
            local value=m.from[i]+weight*delta
            if i==3 and curve>0 then value=value+.004*curve*t*(1-t) end
            if i>3 and math.abs(value)>360 then value=(value+180)%360-180 end
            o[k]=value
        end
        -- Reverse once from the pose reached at detection. Do not retry
        -- automatically while a player or parked vehicle remains inside.
        if m.guard and nowMs>=m.probeAt then
            m.probeAt=nowMs+50
            if blocked(o,m.guard) then
                begin(o,m.from,math.max(1,math.floor(m.duration*weight+.5)))
                o.travelV1.reversed=true
            end
        end
        return true
    end
    local function move(id,x,y,z,rx,ry,rz,duration,guard,curve,elapsed)
        local o=objects[id]
        if not o or o.kind~="object" or not o.frozen or o.carryable or o.task then return false end
        assert(math.type(duration)=="integer" and duration>=1 and duration<=600000,"invalid duration")
        if elapsed==nil then elapsed=0 end
        assert(math.type(elapsed)=="integer" and elapsed>=0 and elapsed<=duration,"invalid elapsed time")
        local target={number(x,100000),number(y,100000),number(z,100000),number(rx,360),number(ry,360),number(rz,360)}
        local g=passage(guard)
        if objectMotion.sample(o) then
            local m=o.travelV1
            local same=true
            for i,v in ipairs(target) do if v~=m.to[i] then same=false;break end end
            if same and m.curveV1==curve and (not g or m.guard) and elapsed==0 then return true end
        end
        if g and blocked(o,g) then return false,"blocked" end
        if curve and curve>0 then
            -- The endpoints bound X, Y and the minimum height. Check the actual
            -- maximum of Z, including arcs with endpoints at different heights.
            local lift=.004*curve
            local slope=z-o.z+lift
            if slope>0 and slope<2*lift then
                assert(o.z+slope*slope/(4*lift)<=100000,"arc exceeds world bounds")
            end
        end
        begin(o,target,duration,g,curve,elapsed)
        if elapsed>0 then objectMotion.sample(o) end
        return true
    end
    function api.moveObject(id,x,y,z,rx,ry,rz,duration,guard)
        return move(id,x,y,z,rx,ry,rz,duration,guard)
    end
    function api.moveObjectArc(id,x,y,z,rx,ry,rz,duration,liftMm,elapsedMs)
        assert(math.type(liftMm)=="integer" and liftMm>=1 and liftMm<=30000,"invalid lift")
        return move(id,x,y,z,rx,ry,rz,duration,nil,liftMm,elapsedMs)
    end
    function api.slideObject(id,x,y,z,rx,ry,rz,duration,elapsedMs)
        return move(id,x,y,z,rx,ry,rz,duration,nil,-2,elapsedMs)
    end
    function api.rollObject(id,x,y,z,rx,ry,rz,duration,elapsedMs)
        return move(id,x,y,z,rx,ry,rz,duration,nil,-1,elapsedMs)
    end
    function api.isObjectMoving(id)
        local o=objects[id]
        return o~=nil and objectMotion.sample(o)
    end
    function api.stopObject(id)
        local o=objects[id]
        if not o or not objectMotion.sample(o) then return false end
        o.travelV1=nil
        objectMotion.pending[id]=nil
        return true
    end
end
-- Both leaves of the Peregrine Bay crossing share one server clock.
-- Sample it on demand so modes without timers and late viewers agree.
do
    local motion,policy,lease
    local serial=0
    local function sample(at)
        if not motion then return 0,0 end
        local elapsed=math.max(0,(at or nowMs)-motion.start)
        if elapsed>=motion.duration or motion.from==motion.target then return motion.target,0 end
        local t=elapsed/motion.duration
        return motion.from+(motion.target-motion.from)*t*t*(3-2*t),motion.duration-elapsed
    end
    local function move(target,duration,at)
        local seq=(motion and motion.seq or 0)%0xffffffff+1
        motion={from=sample(at),target=target,start=at or nowMs,duration=duration,seq=seq}
    end
    local function close(at)
        lease=nil
        if not motion or motion.target~=0 then
            local angle=sample(at)
            move(0,math.ceil(angle*500),at)
        end
    end
    local function atDesk(x,y,z)
        -- Allow for subtraction of kilometre-scale coordinates at the exact boundary.
        return x and y and z and z>=11.9 and z<=14.1 and (x+1457.75)^2+(y+4536)^2<=1.65^2+1e-9
    end
    local function eligible(id,s)
        local p=s and s.viewPose
        return p and atDesk(p[1],p[2],p[3]) and (s.dimension or 0)==0 and not s.seat and s.onFoot
            and not s.bridgeBlocked and not s.dead and not s.warp and not s.cover and not capturesInput(id)
    end
    local function checkLease()
        if not lease then return end
        local s=visuals[lease.id]
        local deadline=math.min(lease.pose+1500,lease.expires)
        if nowMs>=deadline or nowMs<lease.at or nowMs<lease.pose then
            if s then s.bridgeStale=true end
            -- No timer callback is required. Count the return trip from expiry
            -- even when the next viewer only arrives much later.
            close(math.min(nowMs,deadline))
        elseif not eligible(lease.id,s) then close() end
    end
    function api.getDrawbridgeAngle(id)
        if math.type(id)~="integer" or id~=1 or not motion then return nil end
        checkLease()
        return (sample())
    end
    function api.setDrawbridgeAngle(id,degrees,duration)
        if math.type(id)~="integer" or id~=1 or type(degrees)~="number" or not (degrees>=0 and degrees<=57.5)
            or math.type(duration)~="integer" or duration<0 or duration>600000 then return false end
        checkLease()
        policy,lease=nil,nil
        if motion and motion.target==degrees and motion.duration==duration then return true end
        move(degrees,duration)
        return true
    end
    function api.setDrawbridgeOperator(id,player)
        if math.type(id)~="integer" or id~=1 then return false end
        if player==false then player=nil end
        if player~=nil and player~=true and (type(player)~="string" or not visuals[player]) then return false end
        checkLease()
        if player and player~=true then visuals[player].bridgeStale=nil end
        if policy~=player then
            if lease or player then close() end
            policy=player
        end
        return true
    end
    function objectMotion.dropOperator(id,leaving)
        if lease and lease.id==id then close() end
        if leaving and policy==id then policy=nil end
    end
    function objectMotion.reportBridge(id,value)
        checkLease()
        if not lease or lease.id~=id then return "0" end
        local token,mdeg,x,y,z=value:match("^(%d+) (%d+) (%S+) (%S+) (%S+)$")
        local angle=tonumber(mdeg)
        if tonumber(token)~=lease.token or not angle or angle>57500 then return "0" end
        -- The compact lane may have moved this actor since the last full frame.
        if not atDesk(tonumber(x),tonumber(y),tonumber(z)) then close();return "0" end
        -- Charge total travel, including reversals. Share one 0.1 degree
        -- jitter allowance across reports so bursts cannot accumulate drift.
        local travel=math.abs(angle-lease.angle)
        local budget=lease.credit+3*(nowMs-lease.at)
        if travel>budget then return "0" end
        lease.credit=math.min(100,budget-travel)
        lease.angle,lease.at,lease.expires=angle,nowMs,nowMs+1500
        if travel>0 then
            move(angle/1000,220)
            motion.observed=true
        end
        return "1"
    end
    function objectMotion.drawbridge(id,x,y)
        if policy then
            checkLease()
            local s=visuals[id]
            local p=s.viewPose
            if not atDesk(p[1],p[2],p[3]) then s.bridgeStale=nil end
            if not lease and (policy==true or policy==id) and not s.bridgeStale and eligible(id,s) then
                local angle,left=sample()
                if angle==0 and left==0 then
                    serial=serial%0xffffffff+1
                    lease={id=id,token=serial,angle=0,credit=100,at=nowMs,pose=nowMs,expires=nowMs+3500}
                end
            end
            if lease and lease.id==id then
                lease.pose=nowMs
                return ',"drawbridgeOperator":'..lease.token
            end
        end
        if not motion or (x+1481.29)^2+(y+4528.97)^2>275^2 then return "" end
        local _,left=sample()
        return string.format(',"drawbridge":[1,%.17g,%.17g,%d,%u,%d]',motion.from,motion.target,left,motion.seq,motion.duration)
            .. (motion.observed and ',"drawbridgeLive":true' or '')
    end
end
local function iconAppearance(options)
    assert(type(options)=="table")
    local icon={}
    for _,name in ipairs({"style","sprite","modifier"}) do
        local value=options[name] or 0
        assert(math.type(value)=="integer" and value>=0 and value<=0xffffffff)
        icon[name]=value
    end
    local alpha=options.alpha
    if alpha~=nil then
        assert(math.type(alpha)=="integer" and alpha>=0 and alpha<=255)
        icon.alpha=alpha
    end
    for _,key in ipairs({"listColor","emptyOnly"}) do
        if options[key]~=nil then assert(type(options[key])=="boolean");icon[key]=options[key] end
    end
    icon.scale=number(options.scale or 1,5)
    icon.distance=number(options.distance or 200,10000)
    assert(icon.scale>0 and icon.distance>0)
    return icon
end
function api.setPlayerListColor(id,rgb,mapModifier)
    local s=state(id)
    if rgb==nil then s.listColor,s.listModifier=nil,nil;return end
    assert(type(rgb)=="string" and #rgb==6 and rgb:match("^%x+$"))
    assert(mapModifier==nil or (math.type(mapModifier)=="integer" and mapModifier>0 and mapModifier<=0xffffffff))
    s.listColor,s.listModifier=rgb:upper(),mapModifier
end
function api.setMapIcon(id,slot,target,options)
    assert(math.type(slot)=="integer" and slot>=1 and slot<=128)
    local s=state(id)
    s.mapIcons=s.mapIcons or {}
    if target==nil then s.mapIcons[slot]=nil;return end
    local icon=iconAppearance(options)
    icon.slot=slot
    if target.player then state(target.player);icon.player=target.player
    elseif target.entity then assert(objects[target.entity]);icon.entity=target.entity
    else
        icon.x,icon.y,icon.z=number(target.x,100000),number(target.y,100000),number(target.z,100000)
        icon.dimension=s.dimension or 0
    end
    s.mapIcons[slot]=icon
end
function api.setStreamMapIcon(id,kind,options)
    assert(kind=="player" or kind=="vehicle" or kind=="object" or kind=="ped")
    local s=state(id)
    s.mapStyles=s.mapStyles or {}
    if not options then s.mapStyles[kind]=nil;return end
    local icon=iconAppearance(options)
    icon.kind=kind
    s.mapStyles[kind]=icon
end
function api.setVehicleFuel(id,percent)
    assert(math.type(percent)=="integer" and percent>=0 and percent<=100)
    local car=objects[id]
    if not car or (car.kind~="vehicle" and car.kind~="resident_vehicle") then return false end
    car.fuel=percent
    return true
end
function api.getVehicleFuel(id) return objects[id] and objects[id].fuel end
function api.setVehicleTyresCanBurst(id,enabled)
    assert(type(enabled)=="boolean")
    local car=objects[id]
    if not car or (car.kind~="vehicle" and car.kind~="resident_vehicle") then return false end
    car.tyresCanBurst=enabled
    return true
end
local seats, nextGrant, nextEntrySequence = {}, 0, 0
local function newVehicleGrantToken()
    nextGrant=nextGrant%0xffffffff+1
    return nextGrant
end

function api.timeMs() return nowMs end
local worldClock, worldWeather, weatherFeed, waveScale
function api.setWorldClock(hour,minute,second,rate)
    if hour==nil then worldClock=nil; return end
    rate=rate or 1
    assert(math.type(hour)=="integer" and hour>=0 and hour<24)
    assert(math.type(minute)=="integer" and minute>=0 and minute<60)
    assert(math.type(second)=="integer" and second>=0 and second<60)
    assert(math.type(rate)=="integer" and rate>=0 and rate<=120)
    worldClock={seconds=hour*3600+minute*60+second, epoch=nowMs//1000, rate=rate}
end
local weatherPresets={clear=true,sunny=true,highpressure=true,clouds=true,overcast=true,overcastdark=true,
    misty=true,fog=true,drizzle=true,shower=true,rain=true,thunder=true,thunderstorm=true,hurricane=true}
function api.setWorldWeather(preset)
    assert(preset==nil or weatherPresets[preset],"unknown weather preset")
    worldWeather=preset
end
function api.setCalmedWaveHeightScale(scale)
    assert(scale==nil or (type(scale)=="number" and scale>=.01 and scale<=10),"invalid wave height scale")
    waveScale=scale
end
function api.useWeatherFeed(latitude,longitude,minutes,handler)
    assert(not keyRegistrationClosed and not weatherFeed,"register one weather feed during initialization")
    assert(type(latitude)=="number" and latitude>=-90 and latitude<=90)
    assert(type(longitude)=="number" and longitude>=-180 and longitude<=180)
    assert(math.type(minutes)=="integer" and minutes>=15 and minutes<=1440 and type(handler)=="function")
    weatherFeed={config=string.format("%.6f %.6f %d",latitude,longitude,minutes),handler=handler}
end
local function environment()
    if not worldClock and not worldWeather and not waveScale then return nil end
    local seconds=worldClock and (worldClock.seconds+(nowMs//1000-worldClock.epoch)*worldClock.rate)%86400
    return record({seconds=seconds,weather=worldWeather,waveScale=waveScale})
end
local carried,carryGround={},{}
do
    local function near(p,x,y,z)
        return (p[1]-x)^2+(p[2]-y)^2<=.36 and math.abs(p[3]-z)<=2
    end
    local function rejected(id,s,o,g)
        -- Owner only controls cleanup on disconnect. A viewer restriction or
        -- per-player preview, on the other hand, makes the placement private.
        if not o or o.kind~="object" or not o.frozen or viewers[o.id] or o.carryable or objectMotion.sample(o) or
           o.holder or o.thrower or o.dimension~=s.dimension then return "unavailable" end
        local p=s.viewPose
        if not p or nowMs<p[4] or nowMs-p[4]>=1500 or not near(p,o.x,o.y,o.z) or
           (g and not near(p,g[1],g[2],g[3])) then return "position" end
        if s.stationPaused or not s.onFoot or s.seat or s.dead or s.downed or s.spectating or s.warp or
           carried[id] or not s.streamedObjects or not s.streamedObjects[o.id] then
            return "unavailable"
        end
    end
    function station.refresh(s)
        local g=s.stationaryScenario
        if not g or not g.station then return end
        -- Only accepted visuals extend this deadline. A move callback, a
        -- command retry or a paused heartbeat must never renew an old order.
        if not s.anim or g.seq~=s.anim.seq or g.station.stationUser~=s or
           (g.prop and g.prop~=s.prop) or nowMs<s.anim.start_unix_ms or
           nowMs<g.sample or nowMs-g.sample>=1500 or g.world~=s.dimension or
           rejected(g.player,s,g.station,g) then station.release(s) end
    end
    function station.sample(s,g)
        station.refresh(s)
        if s.stationaryScenario~=g then return end
        g.sample=nowMs
        -- Use the original order clock for every boundary. One accepted pose
        -- can cover several short periods, even if a command was retried.
        local last=(nowMs-s.anim.start_unix_ms)//s.anim.period_ms_v1
        if last<=g.cycles then return end
        local first=g.cycles+1
        g.cycles=last
        -- The handler may stop, destroy or rebook the station.
        if callbacks.stationCycles then callbacks.stationCycles(g.player,g.station.id,g.seq,first,last) end
    end
    local function equipment(spec)
        if spec==nil then return true,nil end
        if type(spec)~="table" then return false end
        return pcall(station.attachment,spec.model,spec.bone,
            spec.x,spec.y,spec.z,spec.rx,spec.ry,spec.rz)
    end
    local function sameEquipment(a,b)
        if not a or not b then return a==b end
        for k,v in pairs(a) do if b[k]~=v then return false end end
        return true
    end
    function api.playStationAnimation(id,handle,dictionary,clip,periodMs,prop)
        local s=visuals[id]
        if not s or math.type(handle)~="integer" or not validPeriod(periodMs) or
           not validKey(dictionary,animationDictionaryLimit) or not validKey(clip) then
            return false,"unavailable"
        end
        local valid,attachment=equipment(prop)
        if not valid then return false,"unavailable" end
        local o=objects[handle]
        local reason=rejected(id,s,o)
        if reason then return false,reason end
        -- A move callback arrives before the on-foot flag of the new pose.
        if s.viewPose.pending then return false,"unavailable" end
        station.refresh(s)
        if o.stationUser and o.stationUser~=s then station.refresh(o.stationUser) end
        local g=s.stationaryScenario
        if g and g.station then
            if g.station==o and s.anim.dict==dictionary and s.anim.clip==clip and
               s.anim.period_ms_v1==periodMs and sameEquipment(g.prop,attachment) then return true end
            return false,"busy"
        end
        if o.stationUser or (attachment and s.prop) then return false,"busy" end
        -- Only a new booking needs to check for another player's draft.
        for _,v in pairs(visuals) do
            if v.objectTransforms and v.objectTransforms[handle] then return false,"unavailable" end
        end
        local p=s.viewPose
        api.playAnimation(id,dictionary,clip,true,false,periodMs)
        s.stationaryScenario={p[1],p[2],p[3],world=s.dimension,seq=s.anim.seq,
            station=o,player=id,sample=p[4],prop=attachment,cycles=0}
        if attachment then s.prop=attachment end
        o.stationUser=s
        return true
    end
end
local carryTransfers=false
-- Only modes that opt in may use one early observer's resting position.
-- Never let another player delete a prop or take over a late flight.
local landing={enabled={},witness={}}
do
    local function present(o,id,s)
        local p=s and s.viewPose
        return s and not viewers[o.id] and not owners[o.id] and
            s.dimension==o.dimension and s.onFoot and not s.seat and not s.warp and
            not s.dead and not s.spectating and not capturesInput(id) and
            s.carryActive and s.streamedObjects and s.streamedObjects[o.id] and
            p and nowMs-p[4]<=650 and (p[1]-o.x)^2+(p[2]-o.y)^2+(p[3]-o.z)^2<=32^2
    end
    function landing.observe(o,viewer,age)
        if not landing.enabled[o.id] or viewer==o.thrower then return end
        local w=landing.witness[o.id]
        local s=visuals[viewer]
        if not w and age<=250 and present(o,viewer,s) then
            s.landingSession=s.landingSession or {}
            w={viewer=viewer,session=s.landingSession,last=nowMs,seq=o.carrySeq}
            landing.witness[o.id]=w
        end
        if w and w.viewer==viewer then
            if not s or w.session~=s.landingSession or w.seq~=o.carrySeq or nowMs-w.last>650 or not present(o,viewer,s) then
                landing.witness[o.id]=nil
                return
            end
            w.last=nowMs
            if age>=2500 then w.offered=true; return true end
        end
    end
    function landing.accept(o,id,dt,x,y,z)
        local w=landing.witness[o.id]
        local s=visuals[id]
        if not w or w.viewer~=id or not s or w.session~=s.landingSession or w.seq~=o.carrySeq or
            not w.offered or dt<2.5 or dt>12 or nowMs-w.last>650 or not present(o,id,s) then
            return false
        end
        local dx,dy,dz=x-o.x,y-o.y,z-o.z
        local speed=math.sqrt(o.vx^2+o.vy^2)
        local distance=math.sqrt(dx^2+dy^2)
        -- Allow a short bounce. A steep drop, long slide or large deflection
        -- needs the original simulation. Otherwise use the saved ground pose.
        return distance<=math.min(40,3+speed*math.min(dt,3)) and
            dx*o.vx+dy*o.vy>=-speed and
            math.abs(dx*o.vy-dy*o.vx)<=(3+.1*distance)*speed and
            dz>=-8 and dz<=1.5+math.max(0,o.vz)^2/19.62
    end
end
local function releaseObject(o)
    landing.witness[o.id]=nil
    if o.holder then
        handoff.cancel(visuals[o.holder])
        carried[o.holder]=nil
    end
    o.holder,o.thrower,o.thrownAt,o.vx,o.vy,o.vz=nil,nil,nil,nil,nil,nil
    o.carrySeq=(o.carrySeq or 0)%0x7ffffffe+1
end
function api.setObjectCarryable(handle,enabled,recovery)
    local o=assert(objects[handle],"unknown object")
    assert(o.kind=="object" and type(o.model)=="string" and type(enabled)=="boolean")
    assert(recovery==nil or type(recovery)=="boolean","expected landing recovery boolean")
    assert(not recovery or carryTransfers,"enable carry transfers before using landing recovery")
    landing.enabled[handle]=enabled and recovery or nil
    if not landing.enabled[handle] then landing.witness[handle]=nil end
    if enabled~=(o.carryable==true) then
        if enabled then o.visualOnlyV1=nil; api.stopObject(handle); station.release(o.stationUser) end
        releaseObject(o)
        o.carryable=enabled or nil
    end
end
function api.setObjectVisualOnly(handle,enabled)
    local o=assert(objects[handle],"unknown object")
    assert(o.kind=="object" and type(o.model)=="string" and type(enabled)=="boolean")
    if enabled and (not o.frozen or o.carryable or o.task or o.stationUser) then return false end
    o.visualOnlyV1=enabled or nil
    return true
end
function api.setObjectFrozen(handle,enabled)
    local o=assert(objects[handle],"unknown object")
    assert(o.kind=="object" and type(o.model)=="string" and type(enabled)=="boolean")
    if not enabled then o.visualOnlyV1=nil; api.stopObject(handle); station.release(o.stationUser) end
    o.frozen=enabled or nil
end
-- Optional server actions for shared props. Engine freeze controls physics,
-- while setObjectCarryable controls whether the prop can be held.
function api.enableCarryTransfers()
    assert(not keyRegistrationClosed,"enable carry transfers during initialization")
    carryTransfers=true
end
function api.getPlayerCarriedObject(id)
    local o=objects[carried[id]]
    if o and o.carryable and o.holder==id then return o.id,o.carrySeq end
end
do
    local function available(id,o)
        local s=visuals[id]
        if not s or not s.onFoot or s.seat or s.dead or s.warp or s.cover or s.prop or capturesInput(id) or
            s.dimension~=o.dimension or not s.streamedObjects or not s.streamedObjects[o.id] then return end
        -- A move callback can replace the position before the new on-foot flag arrives.
        local p=s.carryPose
        if not p or p~=s.viewPose or nowMs<p[4] or nowMs-p[4]>1200 then return end
        local hp=s.vitals and s.vitals.health
        if hp and hp.expires>nowMs and hp.value==0 then return end
        return p
    end
    local function held(id,handle,seq)
        if not carryTransfers or math.type(handle)~="integer" or math.type(seq)~="integer" then return end
        local o=objects[handle]
        if o and o.carryable and o.holder==id and carried[id]==handle and o.carrySeq==seq
            and not o.thrower and not viewers[handle] and not owners[handle] then
            return o,available(id,o)
        end
    end
    local function near(p,x,y,z)
        return (p[1]-x)^2+(p[2]-y)^2+(p[3]-z)^2<=2.5^2
    end
    -- Both the native action and a mode-authorized pickup commit one revision.
    function handoff.pickup(id,s,o)
        station.release(s)
        releaseObject(o)
        handoff.cancel(s)
        carryGround[o.id]={o.x,o.y,o.z}
        o.holder,carried[id]=id,o.id
    end
    function api.pickupObject(id,handle)
        if not carryTransfers or math.type(handle)~="integer" or carried[id] then return false end
        local o,s=objects[handle],visuals[id]
        if not o or not o.carryable or o.holder or o.thrower or viewers[handle] or owners[handle] or
            not s or not s.carryActive or s.stationPaused then return false end
        local p=available(id,o)
        if not p or not near(p,o.x,o.y,o.z) then return false end
        handoff.pickup(id,s,o)
        return true
    end
    local function partners(sender,recipient,handle,seq)
        local o,p=held(sender,handle,seq)
        if not p or sender==recipient or carried[recipient] then return end
        local q=available(recipient,o)
        if q and near(p,q[1],q[2],q[3]) then return o,p,q end
    end
    local function commit(o,recipient,q)
        -- No callback or intermediate scene publication during the handoff.
        local receiver=visuals[recipient]
        handoff.cancel(receiver)
        station.release(receiver)
        releaseObject(o)
        o.holder,carried[recipient]=recipient,o.id
        o.x,o.y,o.z=q[1],q[2],q[3]
    end
    function api.transferCarriedObject(sender,recipient,handle,seq)
        local o,p,q=partners(sender,recipient,handle,seq)
        if not o then return false end
        commit(o,recipient,q)
        return true
    end
    local function validGesture(g,contact)
        return type(g)=="table" and validKey(g.dict,animationDictionaryLimit) and validKey(g.clip)
            and math.type(g.duration)=="integer" and g.duration>=contact+200 and g.duration<=10000
    end
    local function steady(p,origin)
        return nowMs-p[4]<=450 and (p[1]-origin[1])^2+(p[2]-origin[2])^2+(p[3]-origin[3])^2<=.25^2
    end
    function api.playObjectHandoff(sender,recipient,handle,seq,give,receive,contactMs)
        if math.type(contactMs)~="integer" or contactMs<150 or contactMs>5000 or
            not validGesture(give,contactMs) or not validGesture(receive,contactMs) then return false end
        local o,p,q=partners(sender,recipient,handle,seq)
        if not o or not steady(p,p) or not steady(q,q) then return false end
        local a,b=visuals[sender],visuals[recipient]
        if a.handoff or b.handoff or a.anim or b.anim then return false end
        -- Both dictionaries were checked before the first gesture. No mode
        -- callback runs between the orders. The mode owns consent and staging.
        api.playUpperBodyGesture(sender,give.dict,give.clip,give.duration)
        api.playUpperBodyGesture(recipient,receive.dict,receive.clip,receive.duration)
        local h={sender=sender,recipient=recipient,handle=handle,seq=seq,at=nowMs+contactMs,
            a=a,b=b,give=a.anim,receive=b.anim,p=p,q=q}
        a.handoff,b.handoff=h,h
        return true
    end
    function handoff.tick(s)
        local h=s.handoff
        if not h then return end
        local o,p,q=partners(h.sender,h.recipient,h.handle,h.seq)
        if not o or h.a.anim~=h.give or h.b.anim~=h.receive or nowMs>h.at+180 or
           not steady(p,h.p) or not steady(q,h.q) then
            handoff.cancel(s)
        elseif nowMs>=h.at then
            -- Detach the reservation before releasing the old holder. Let
            -- both gestures finish normally after ownership changes.
            h.a.handoff,h.b.handoff=nil,nil
            commit(o,h.recipient,q)
        end
    end
    local function coordinate(n)
        return type(n)=="number" and n>=-100000 and n<=100000
    end
    function api.dropCarriedObject(id,handle,seq,x,y,z)
        local o,p=held(id,handle,seq)
        if not p or not coordinate(x) or not coordinate(y) or not coordinate(z) or not near(p,x,y,z) then return false end
        releaseObject(o)
        carryGround[handle]=nil
        o.x,o.y,o.z=x,y,z
        return true
    end
end
local function interactWithObject(id,request)
    local action,handle,seq,a,b,c=request:match("^(%a+) (%d+) (%d+) (%S+) (%S+) (%S+)$")
    local o=objects[tonumber(handle)]
    local s=state(id)
    local p=s.viewPose
    if not o or not o.carryable or o.carrySeq~=tonumber(seq) or o.dimension~=s.dimension or
        not p or nowMs-p[4]>1800 or (viewers[o.id] and viewers[o.id]~=id) then return "" end
    a,b,c=tonumber(a),tonumber(b),tonumber(c)
    if action=="land" or action=="gone" then
        local dt=o.thrownAt and (nowMs-o.thrownAt)/1000 or 0
        local reporter=o.thrower==id or (action=="land" and landing.accept(o,id,dt,a,b,c))
        if reporter and dt>=.25 and dt<=12 and
            (a-o.x)^2+(b-o.y)^2<=(2+16*dt)^2 and math.abs(c-o.z)<=2+16*dt+5*dt^2 then
            o.x,o.y,o.z=a,b,c
            releaseObject(o)
            carryGround[o.id]=nil
            if action=="gone" then api.destroyObject(o.id) end
        end
    elseif not capturesInput(id) and s.onFoot and not s.seat and not s.spectating then
        if action=="pickup" and not carried[id] and not o.holder and not o.thrower and
            s.streamedObjects and s.streamedObjects[o.id] and (o.x-p[1])^2+(o.y-p[2])^2+(o.z-p[3])^2<=2.5^2 then
            handoff.pickup(id,s,o)
        elseif action=="throw" and a and b and c and math.abs(1.0*a*a+1.0*b*b+1.0*c*c-1)<.05 then
            local function canThrow()
                return objects[o.id]==o and o.carryable and o.holder==id and carried[id]==o.id and
                    o.carrySeq==tonumber(seq) and not o.thrower and o.dimension==s.dimension and
                    (not viewers[o.id] or viewers[o.id]==id) and visuals[id]==s and s.viewPose==p and
                    nowMs>=p[4] and nowMs-p[4]<=1800 and s.onFoot and not s.seat and not s.spectating and
                    not s.dead and not s.downed and not s.warp and not s.stationPaused and s.carryActive~=false and
                    not capturesInput(id)
            end
            if not canThrow() then return "" end
            if callbacks.objectThrow then
                -- A mode may consume, place or transfer the held object inside the callback.
                if callbacks.objectThrow(id,o.id,o.carrySeq,a,b,c)==false or not canThrow() then return "" end
            end
            releaseObject(o)
            o.x,o.y,o.z=p[1]+.8*a,p[2]+.8*b,p[3]+.6+.8*c
            o.thrower,o.thrownAt=id,nowMs
            o.vx,o.vy,o.vz=14*a,14*b,14*c+3
        end
    end
    return ""
end
local releaseSeat, giveReleasedPhysics
local function dimension(value)
    assert(math.type(value)=="integer" and value>=0 and value<=0x7fffffff,"invalid dimension")
    return value~=0 and value or nil
end
function api.getPlayerDimension(id) return state(id).dimension or 0 end
-- Map doors belong to a dimension. Every stream-in receives the current closed
-- transforms, including observers who missed the original lock operation.
local nearbyMapDoors
do
    local cells={}
    local function cell(d,x,y) return d.."/"..x.."/"..y end
    function api.setMapDoorLocked(world,model,x,y,z,heading,locked)
        local d=dimension(world) or 0
        assert(type(model)=="string" and #model==18 and model:match("^0x%x+$")
            and model:sub(3)~=string.rep("0",16),"expected a full map door model key")
        model=model:lower()
        x,y,z,heading=number(x,100000),number(y,100000),number(z,100000),number(heading,360)
        assert(type(locked)=="boolean","expected map door lock state")
        local key=cell(d,math.floor(x/64),math.floor(y/64))
        local id=("%s/%.3f/%.3f/%.3f"):format(model,x,y,z)
        local group=cells[key]
        if locked then
            if not group then group={};cells[key]=group end
            group[id]={x=x,y=y,z=z,id=id,wire=record({model=model,x=x,y=y,z=z,heading=heading})}
        elseif group then
            group[id]=nil
            if not next(group) then cells[key]=nil end
        end
    end
    nearbyMapDoors=function(d,x,y,z)
        local cx,cy=math.floor(x/64),math.floor(y/64)
        local near={}
        for i=cx-1,cx+1 do for j=cy-1,cy+1 do
            for _,door in pairs(cells[cell(d or 0,i,j)] or {}) do
                local dist=(x-door.x)^2+(y-door.y)^2+(z-door.z)^2
                if dist<=64^2 then near[#near+1]={dist=dist,door=door} end
            end
        end end
        table.sort(near,function(a,b)
            return a.dist<b.dist or (a.dist==b.dist and a.door.id<b.door.id)
        end)
        local rows={}
        for i=1,math.min(24,#near) do rows[i]=near[i].door.wire end
        return "["..table.concat(rows,",").."]"
    end
end
local function changePlayerDimension(id,value,keepSeat)
    local s=state(id)
    local d=dimension(value)
    if s.dimension==d then return end
    station.release(s)
    locomotion.clear(id)
    s.vehicleArrival=nil
    if carried[id] then releaseObject(objects[carried[id]]) end
    if not keepSeat then releaseSeat(id) end
    resetStream(id)
    s.dimension=d
    dimensionChanges[id]=value
    if s.spectating then api.spectatePlayer(id,nil) end
    for viewer,other in pairs(visuals) do if other.spectating==id then api.spectatePlayer(viewer,nil) end end
end
function api.setPlayerDimension(id,value) changePlayerDimension(id,value,false) end
local coupling={loads={}}
function api.setEntityDimension(entity,value)
    local o=assert(objects[entity],"unknown entity")
    local d=dimension(value)
    if o.dimension==d then return end
    coupling.clear(entity)
    station.release(o.stationUser)
    if o.holder or o.thrower then releaseObject(o) end
    o.dimension=d
    for player,s in pairs(visuals) do
        forgetStreamEntity(s,entity)
        if s.seat and s.seat.vehicle==entity and s.dimension~=d then releaseSeat(player) end
    end
end
function api.getEntityDimension(entity) return assert(objects[entity],"unknown entity").dimension or 0 end
function api.setEntityOwner(entity,player)
    assert(objects[entity] and (player==nil or visuals[player]),"unknown entity or owner")
    owners[entity]=player
end
function api.setEntityViewer(entity,viewer)
    assert(objects[entity] and (viewer==nil or visuals[viewer]))
    if viewers[entity]==viewer then return end
    if viewer then coupling.clear(entity);station.release(objects[entity].stationUser) end
    viewers[entity]=viewer
    if viewer then
        for id,s in pairs(visuals) do if id~=viewer then forgetStreamEntity(s,entity) end end
    end
end
local function fullModelKey(model)
    assert(type(model)=="string" and #model==18 and model:match("^0x%x+$") and
        model:sub(3)~=string.rep("0",16),"expected a full model key")
    return model:lower()
end
-- Apply the model's bone-local grip only to an active holder's scene row.
-- Stored world transforms, ownership and the revision are independent.
local carryGrips={}
function api.setCarryGrip(model,x,y,z,rx,ry,rz)
    assert(not keyRegistrationClosed,"configure carry grips during initialization")
    carryGrips[fullModelKey(model)]={ox=number(x,1),oy=number(y,1),oz=number(z,1),
        ax=number(rx,360),ay=number(ry,360),az=number(rz,360)}
end
api.setCarryGrip("0x8dfaab9cee48f691",.30,-.035,.01,-90,0,90) -- Red toolbox

local function createEntity(kind,model,x,y,z,rx,ry,rz)
    if type(model)=="string" then
        model=fullModelKey(model)
    else
        assert(kind=="object" and math.type(model)=="integer" and model>0 and model<=0xffffffff,"expected a full model key")
    end
    local count=0
    for _ in pairs(objects) do count=count+1 end
    assert(count < 2048,"world object capacity reached")
    nextObject=nextObject+1
    objects[nextObject]={id=nextObject,kind=kind,model=model,x=number(x,100000),y=number(y,100000),z=number(z,100000),
        rx=number(rx,360),ry=number(ry,360),rz=number(rz,360)}
    return nextObject
end
function api.createObject(...) return createEntity("object",...) end
function api.getObjectTransform(id)
    local o=objects[id]
    if o and o.kind=="object" then
        objectMotion.sample(o)
        return o.x,o.y,o.z,o.rx,o.ry,o.rz
    end
end
function api.setObjectTransform(id,x,y,z,rx,ry,rz)
    local o=objects[id]
    if not o or o.kind~="object" then return false end
    -- Validate all six fields before publishing a changed pose.
    local moved=o.stationUser and (o.x~=x or o.y~=y or o.z~=z or o.rx~=rx or o.ry~=ry or o.rz~=rz)
    o.x,o.y,o.z,o.rx,o.ry,o.rz=number(x,100000),number(y,100000),number(z,100000),
        number(rx,360),number(ry,360),number(rz,360)
    o.travelV1=nil
    objectMotion.pending[id]=nil
    if moved then station.release(o.stationUser) end
    if o.holder or o.thrower then releaseObject(o) end
    return true
end
function api.setPlayerObjectTransform(player,id,x,y,z,rx,ry,rz)
    local s=state(player)
    local o=objects[id]
    if not o or o.kind~="object" then return false end
    local pose={x=number(x,100000),y=number(y,100000),z=number(z,100000),
        rx=number(rx,360),ry=number(ry,360),rz=number(rz,360)}
    station.release(o.stationUser)
    s.objectTransforms=s.objectTransforms or {}
    s.objectTransforms[id]=pose
    return true
end
function api.clearPlayerObjectTransform(player,id)
    local s=state(player)
    if s.objectTransforms then s.objectTransforms[id]=nil end
end
function api.createPed(model,x,y,z,heading) return createEntity("ped",model,x,y,z,0,0,heading) end
local damageLimits={bodyLoss=1000,engineLoss=5000,tankLoss=5000,brokenDoors=63,brokenWindows=4095,burstTyres=63,detachedParts=0xffffffff}
local function encodeComponentDamage(parts)
    if parts==nil then return nil end
    assert(type(parts)=="table","expected vehicle damage components")
    local cells={}
    for key,value in pairs(parts) do
        assert(math.type(key)=="integer" and key>0 and key<=0xffffffff and
            type(value)=="number" and value>=0 and value<=655.35 and #cells<128,"invalid component damage")
        local amount=math.floor(value*100+.5)
        if amount>0 then cells[#cells+1]=string.format("%08x%04x",key,amount) end
    end
    if #cells==0 then return nil end
    table.sort(cells)
    return table.concat(cells)
end
local function decodeComponentDamage(encoded)
    local parts={}
    for i=1,#(encoded or ""),12 do
        parts[tonumber(encoded:sub(i,i+7),16)]=tonumber(encoded:sub(i+8,i+11),16)/100
    end
    return parts
end
-- Little-endian group index, point count and four signed fixed-point coordinates per point.
local function validDeformation(data,bodyGroups)
    if type(data)~="string" or #data<24 or #data>16896 or #data%8~=0 or data:find("[^0-9a-f]") then return false end
    local pos,last,groups,points=1,-1,0,0
    local ranges={}
    while pos<=#data do
        if pos+7>#data then return false end
        local group=tonumber(data:sub(pos,pos+1),16)+256*tonumber(data:sub(pos+2,pos+3),16)
        local count=tonumber(data:sub(pos+4,pos+5),16)+256*tonumber(data:sub(pos+6,pos+7),16)
        points,groups=points+count,groups+1
        if group<=last or group>=1024 or count==0 or points>1024 or groups>64 then return false end
        if bodyGroups and (count>256 or not bodyGroups[group] or count>bodyGroups[group]) then return false end
        ranges[group]=count
        last,pos=group,pos+8+16*count
    end
    return pos==#data+1 and ranges
end
-- Each model-local impact contains a material class, reserved byte, joint index,
-- three fixed-point coordinates, two unit axes and the diameter in 1/1024 m.
local function validImpactMarks(data,observations)
    if type(data)~="string" or #data==0 or #data>64*36 or #data%36~=0 or data:find("[^0-9a-f]") then return false end
    local bytes=data:gsub("..", function(pair) return string.char(tonumber(pair,16)) end)
    for pos=1,#bytes,18 do
        local kind,reserved,bone,x,y,z,tx,ty,tz,nx,ny,nz,size=string.unpack("<BBI2i2i2i2bbbbbbI2",bytes,pos)
        local tangent=tx*tx+ty*ty+tz*tz
        local normal=nx*nx+ny*ny+nz*nz
        if kind<1 or kind>7 or (reserved~=0 and not (observations and reserved==1)) or bone>=1024 or
           math.max(math.abs(x),math.abs(y),math.abs(z))>16384 or size<8 or size>2048 or
           tangent<15500 or tangent>16750 or normal<15500 or normal>16750 or
           math.abs(tx*nx+ty*ny+tz*nz)>650 then return false end
    end
    return true
end
local function mergeImpactMarks(saved,sample)
    local result,seen,remove={},{},{}
    for pos=1,#sample,36 do
        if sample:sub(pos+2,pos+3)=="01" then remove[sample:sub(pos,pos+1).."00"..sample:sub(pos+4,pos+19)]=true end
    end
    saved=saved or ""
    for pos=1,#saved,36 do
        local key=saved:sub(pos,pos+19)
        if not remove[key] then
            result[#result+1]=saved:sub(pos,pos+35)
            seen[key]=true
        end
    end
    for pos=1,#sample,36 do
        if #result>=64 then break end
        local key=sample:sub(pos,pos+19)
        if key:sub(3,4)=="00" and not seen[key] then
            result[#result+1]=sample:sub(pos,pos+35)
            seen[key]=true
        end
    end
    return #result>0 and table.concat(result) or nil
end
-- One bounded record per model joint. Material zero denotes ejected glass.
local function mergePaneFractures(saved,data)
    if type(data)~="string" or #data==0 or #data>13*32 or #data%32~=0 or data:find("[^0-9a-f]") then return nil end
    local panes={}
    for pos=1,#(saved or ""),32 do
        local row=saved:sub(pos,pos+31)
        panes[tonumber(row:sub(1,2),16)+256*tonumber(row:sub(3,4),16)]=row
    end
    local bytes=data:gsub("..",function(pair) return string.char(tonumber(pair,16)) end)
    local previous=-1
    for pos=1,#bytes,16 do
        local bone,material,stage,pattern,x,y,z,radius,flags=string.unpack("<I2BBI2i2i2i2I2I2",bytes,pos)
        if bone<=previous or bone>=1024 or material>2 or stage>3 or flags~=0 or
            math.max(math.abs(x),math.abs(y),math.abs(z))>16384 or radius>2048 or
            (material==0 and (stage~=0 or pattern~=0 or x~=0 or y~=0 or z~=0 or radius~=0)) or
            (material==1 and pattern~=2) or (material==2 and pattern~=1) then return nil end
        previous=bone
        panes[bone]=data:sub(2*pos-1,2*pos+30)
    end
    local bones={}
    for bone in pairs(panes) do bones[#bones+1]=bone end
    if #bones>13 then return nil end
    table.sort(bones)
    local rows={}
    for i,bone in ipairs(bones) do rows[i]=panes[bone] end
    return table.concat(rows)
end
local function packVehicleDamage(damage)
    if damage==nil then return 0,0 end
    assert(type(damage)=="table","expected vehicle damage table")
    local groups=damage.deformation and validDeformation(damage.deformation)
    for key,value in pairs(damage) do
        assert(key=="components" or (key=="deformation" and groups) or (key=="impactMarks" and validImpactMarks(value)) or
               (key=="paneFractures" and mergePaneFractures(nil,value)) or
               (key=="panelPoints" and groups and validDeformation(value,groups)) or (key=="destroyed" and type(value)=="boolean") or
               (damageLimits[key] and math.type(value)=="integer" and value>=0 and value<=damageLimits[key]),
               "invalid vehicle damage field")
    end
    return (damage.bodyLoss or 0) | ((damage.engineLoss or 0)<<10),
           (damage.tankLoss or 0) | ((damage.brokenDoors or 0)<<13) |
            (((damage.brokenWindows or 0)&15)<<19) | ((damage.burstTyres or 0)<<23)
end
function api.createVehicle(model,x,y,z,heading,engineOn,modelSet,damage)
    assert(engineOn==nil or type(engineOn)=="boolean","expected boolean engine state")
    assert(modelSet==nil or (math.type(modelSet)=="integer" and modelSet>0 and modelSet<=0xffffffff),"invalid vehicle model set")
    local a,b=packVehicleDamage(damage)
    local components=encodeComponentDamage(damage and damage.components)
    local id=createEntity("vehicle",model,x,y,z,0,0,heading)
    objects[id].modelSet=modelSet
    objects[id].componentsV1=components
    objects[id].deformationV1=damage and damage.deformation
    objects[id].panelPointsV1=damage and damage.panelPoints
    objects[id].paneFracturesV1=damage and damage.paneFractures
    objects[id].impactMarksV1=damage and damage.impactMarks and mergeImpactMarks(nil,damage.impactMarks)
    if damage and (damage.detachedParts or 0)~=0 then objects[id].fragmentsV1=damage.detachedParts end
    if a~=0 then objects[id].damageA=a end
    if b~=0 then objects[id].damageB=b end
    local glass=damage and (damage.brokenWindows or 0)>>4 or 0
    if glass~=0 then objects[id].glassV1=glass end
    objects[id].locked=false
    objects[id].destroyed=damage and damage.destroyed or nil
    objects[id].engineOn=engineOn==true and not objects[id].destroyed
    return id
end
function api.createVehicleFromResidentModel(low,x,y,z,heading,engineOn)
    assert(math.type(low)=="integer" and low>0 and low<=0xffffffff)
    local id=api.createVehicle(string.format("0x%016x",low),x,y,z,heading,engineOn)
    objects[id].resolve=true
    return id
end
-- Server-clock trajectories for staged scenes. Angles are degrees.
local trajectories, physics, scriptedVehicles, vehicleParts = {}, {}, {}, {}
do
    local idle={rest=0,swim=0,crouch=false,chute=0,fishing=0,brace=false}
    local function current(id)
        state(id)
        return locomotion.active[id] or idle
    end
    function api.getPlayerRest(id) return current(id).rest end
    function api.getPlayerSwimState(id) return current(id).swim end
    function api.isPlayerSwimming(id) return current(id).swim~=0 end
    function api.isPlayerDiving(id) return current(id).swim==2 end
    function api.isPlayerCrouching(id) return current(id).crouch end
    function api.getPlayerParachuteState(id) return current(id).chute end
    function api.getPlayerFishingPhase(id) return current(id).fishing end
    local events={{"rest","playerRestChanged"},{"swim","playerSwimChanged"},{"crouch","playerCrouchChanged"},
                  {"chute","playerParachuteChanged"},{"fishing","playerFishingChanged"}}
    local function publish(id,s,fx,fy,x,y,z)
        local old=locomotion.active[id] or idle
        if s==idle then
            locomotion.active[id]=nil
        else
            s.expires=nowMs+((s.brace or s.chute~=0 or s.fishing~=0) and 400 or s.rest~=0 and 700 or 1300)
            locomotion.active[id]=s
            locomotion.schedule(s.expires)
        end
        if old.brace or s.brace then physics.updatePush(id,s.brace,fx,fy,x,y,z) end
        for _,entry in ipairs(events) do
            -- A previous handler can start a transfer and invalidate this sample.
            if (locomotion.active[id] or idle)~=s then break end
            local key,fn=entry[1],callbacks[entry[2]]
            if fn and old[key]~=s[key] then fn(id,s[key],old[key]) end
        end
    end
    function locomotion.clear(id)
        if locomotion.active[id] then publish(id,idle) end
    end
    function locomotion.accept(id,value)
        local owner=state(id)
        if value=="" or owner.dead or owner.frozen or owner.spectating or owner.warp or owner.seat then
            locomotion.clear(id)
            return ""
        end
        local rest,swim,crouch,chute,fishing,contact=value:match("^(%d+) ([012]) ([01]) ([0-3]) ([0-4])%s*(.*)$")
        assert(rest,"invalid locomotion sample")
        local s={rest=tonumber(rest),swim=tonumber(swim),crouch=crouch=="1",chute=tonumber(chute),
                 fishing=tonumber(fishing),brace=contact~=""}
        if s.brace then
            local fx,fy,x,y,z=contact:match("^(%S+) (%S+) (%S+) (%S+) (%S+)$")
            publish(id,s,tonumber(fx),tonumber(fy),tonumber(x),tonumber(y),tonumber(z))
        else
            publish(id,s)
        end
        return ""
    end
    function locomotion.expire()
        if not locomotion.nextAt or nowMs<locomotion.nextAt then return end
        locomotion.nextAt=nil
        for id,s in pairs(locomotion.active) do
            if nowMs>=s.expires then locomotion.clear(id) else locomotion.schedule(s.expires) end
        end
        for c in pairs(locomotion.ducks) do
            if nowMs>=c.duckAt+1300 then driverInput.duck(c,false) else locomotion.schedule(c.duckAt+1300) end
        end
    end
end
local damageSources,vehicleTransfers={},{}
local resolvedVehicleModels={}
local function reportsVehicleModel(car,model)
    local resolved=resolvedVehicleModels[car.id]
    if resolved then return resolved==model end
    return car.model==model or (car.resolve and model:sub(-8)==car.model:sub(-8))
end
local function occupiedDriver(handle)
    local driver=seats[handle] and seats[handle][-1]
    if driver and driver.occupied and driver.expires>nowMs then return driver end
end
function driverInput.allowed(car,c,leaving)
    local s=visuals[c.player]
    return s and s.seat==c and c.vehicle==car.id and c.seat==-1 and occupiedDriver(car.id)==c and
        (leaving or not c.exiting) and not c.displaced and not c.takeover and not capturesInput(c.player) and
        not s.dead and not s.warp and s.dimension==car.dimension and not car.destroyed and
        not vehicleTransfers[car.id] and not trajectories[car.id] and not scriptedVehicles[car.id]
end
do
    -- Full model keys from sdk/catalogs/vehicles.csv (kind bicycle). Never
    -- infer vehicle class from a rider's input, speed, or an unresolved low key.
    local bicycles={
        ["0x70d54e4d43616bcb"]=true, -- BMX
        ["0xc90b5928e300da7f"]=true, -- Cruiser
        ["0x475005fa83394e3e"]=true, -- Crusher
        ["0x80e3e11fe143afd4"]=true, -- Erode
        ["0x51fe21298ab08763"]=true, -- Lombike
        ["0xb8a9409bd69c586c"]=true, -- Scorcher
        ["0xc6886898e7aae4af"]=true, -- Tribike
    }
    function driverInput.bicycle(car)
        return bicycles[resolvedVehicleModels[car.id] or car.model]
    end
end
-- A driver reports direction only. Resolve the nozzle from the server's
-- complete model key and, for the spreader, the current physical coupling.
function driverInput.emitter(car,kind)
    if kind==1 and car.model=="0x9f174535f0776a5b" then return car.id end
    if kind==2 then
        local trailer=api.getVehicleTrailer(car.id)
        if trailer and objects[trailer].model=="0xf3482f1c2bba4f6f" then return trailer end
    end
end
function driverInput.setSpray(car,c,kind,yaw,pitch)
    local emitter=kind and driverInput.emitter(car,kind)
    if not emitter then c.spray=nil;return end
    driverInput.spraySequence=driverInput.spraySequence%0xffffffff+1
    c.spray={seq=driverInput.spraySequence,at=nowMs,kind=kind,yaw=yaw,pitch=pitch,emitter=emitter}
end
function driverInput.sample(car,viewer,row)
    local c=occupiedDriver(car.id)
    if not c or (not c.hornAt and not c.pedalAt and not c.spray) then return end
    if not driverInput.allowed(car,c) then driverInput.clear(c);return end
    if c.pedalAt then
        local age=nowMs-c.pedalAt
        if age<0 or age>=350 or not driverInput.bicycle(car) then driverInput.coast(c)
        elseif c.player~=viewer then row.bicycle_pedal_v1=c.pedalMode end
    end
    local horn
    if c.hornAt then
        local age=nowMs-c.hornAt
        if age<0 or age>=250 then c.hornAt,c.hornSequence=nil,nil
        elseif c.player~=viewer then
            horn=string.format(',"vehicle_horn_v1":[%u,%u]}',c.hornSequence,250-age)
        end
    end
    local spray=c.spray
    if spray then
        local age=nowMs-spray.at
        if age<0 or age>=350 or driverInput.emitter(car,spray.kind)~=spray.emitter then c.spray=nil end
    end
    if c.player~=viewer then return horn,c.spray end
end
function api.isVehicleDamaged(handle)
    local car=assert(objects[handle],"unknown vehicle")
    assert(car.kind=="vehicle" or car.kind=="resident_vehicle")
    return (car.damageA or 0)~=0 or (car.damageB or 0)~=0 or car.glassV1~=nil or car.componentsV1~=nil or
        car.fragmentsV1~=nil or car.deformationV1~=nil or car.impactMarksV1~=nil or car.paneFracturesV1~=nil or car.destroyed==true
end
function api.getVehicleDamage(handle)
    local car=assert(objects[handle],"unknown vehicle")
    assert(car.kind=="vehicle" or car.kind=="resident_vehicle","expected vehicle")
    local a,b=car.damageA or 0,car.damageB or 0
    return {bodyLoss=a&1023,engineLoss=a>>10,tankLoss=b&8191,brokenDoors=(b>>13)&63,
            brokenWindows=((b>>19)&15)|((car.glassV1 or 0)<<4),burstTyres=(b>>23)&63,destroyed=car.destroyed==true,
            deformation=car.deformationV1,panelPoints=car.panelPointsV1,impactMarks=car.impactMarksV1,paneFractures=car.paneFracturesV1,
            components=decodeComponentDamage(car.componentsV1),detachedParts=car.fragmentsV1 or 0}
end
function api.isVehicleDestroyed(handle)
    local car=assert(objects[handle],"unknown vehicle")
    assert(car.kind=="vehicle" or car.kind=="resident_vehicle","expected vehicle")
    return car.destroyed==true
end
function api.canRepairVehicle(handle)
    local car=objects[handle]
    local driver=occupiedDriver(handle)
    local report=damageSources[handle]
    return car~=nil and not car.destroyed and driver~=nil and not driver.displaced and report~=nil
        and report.id==driver.player and report.token==driver.token and report.repairCapable==true
end
function api.repairVehicle(handle)
    if not api.isVehicleDamaged(handle) or objects[handle].destroyed then return false end
    local car=objects[handle]
    car.repairRevision=(car.repairRevision or 0)%0x3ffffffe+1
    car.damageA,car.damageB,car.glassV1,car.componentsV1=nil,nil,nil,nil
    car.fragmentsV1,car.deformationV1,car.panelPointsV1=nil,nil,nil
    car.impactMarksV1,car.paneFracturesV1=nil,nil
    damageSources[handle],vehicleParts[handle]=nil,nil
    return true
end
local function advanceVehicle(o)
    local move=trajectories[o.id]
    if not move then return end
    local t=math.min(1,math.max(0,(nowMs-move.start)/move.duration))
    for i,k in ipairs({"x","y","z","rx","ry","rz"}) do
        local delta=move.to[i]-move.from[i]
        if i>3 then delta=(delta+180)%360-180 end
        o[k]=t==1 and move.to[i] or move.from[i]+t*delta
    end
    if t==1 then
        trajectories[o.id]=nil
        scriptedVehicles[o.id]=nowMs+350
    end
end
objectMotion.advanceVehicle=advanceVehicle
function api.moveVehicle(id,x,y,z,rx,ry,rz,duration)
    local o=assert(objects[id],"unknown vehicle")
    assert(o.kind=="vehicle" and math.type(duration)=="integer" and duration>=1 and duration<=600000)
    local target={number(x,100000),number(y,100000),number(z,100000),number(rx,360),number(ry,360),number(rz,360)}
    coupling.clear(id)
    driverInput.clear(occupiedDriver(id))
    vehicleTransfers[id]=nil
    advanceVehicle(o)
    o.bx,o.by,o.bz=o.bx or o.x,o.by or o.y,o.bz or o.z
    o.anchored,o.driven=true,true
    physics[id],scriptedVehicles[id]=nil,true
    trajectories[id]={start=nowMs,duration=duration,from={o.x,o.y,o.z,o.rx,o.ry,o.rz},to=target}
    objectMotion.track(id,trajectories[id])
end
function api.isVehicleMoving(id)
    if not trajectories[id] then return false end
    advanceVehicle(objects[id])
    return trajectories[id]~=nil
end
function api.stopVehicleMove(id)
    if not api.isVehicleMoving(id) then return false end
    trajectories[id],objectMotion.pending[id]=nil,nil
    -- Keep the same short handoff window as a naturally completed route.
    scriptedVehicles[id]=nowMs+350
    return true
end
function api.setPlayerCamera(id,x,y,z,target,fov,duration)
    assert(objects[target] and type(objects[target].model)=="string","unknown camera target")
    assert(math.type(duration)=="integer" and duration>=1 and duration<=600000 and number(fov,120)>=10)
    state(id).camera={x=number(x,100000),y=number(y,100000),z=number(z,100000),target=target,fov=fov,expires=nowMs+duration}
end
-- Camera offsets rotate with the rendered heading. Pitch is independent of
-- roll so the horizon stays level. Keep a fixed view for older adapters.
function api.followEntityCamera(id,target,right,forward,up,pitch,fov,duration)
    local o=assert(objects[target],"unknown camera target")
    assert(o.kind=="object" or o.kind=="vehicle","invalid camera subject")
    local follow={right=number(right,20),forward=number(forward,20),up=number(up,20),pitch=number(pitch,89)}
    local a=math.rad(o.rz)
    api.setPlayerCamera(id,o.x+3*math.sin(a),o.y-3*math.cos(a),o.z+1,target,fov,duration)
    state(id).camera.followV1=follow
end
function api.resetPlayerCamera(id) state(id).camera=nil end
function api.setPlayerIdleCameraEnabled(id,enabled)
    assert(type(enabled)=="boolean","expected a boolean")
    state(id).idleCameraDisabled=not enabled
end
function api.isPlayerIdleCameraEnabled(id)
    return not state(id).idleCameraDisabled
end
function api.setPlayerStockShopsEnabled(id,enabled)
    assert(type(enabled)=="boolean","expected a boolean")
    state(id).stockShopsDisabled=not enabled
end
function api.isPlayerStockShopsEnabled(id)
    return not state(id).stockShopsDisabled
end
-- The mode can keep its current shot until the local renderer has covered it.
function api.setPlayerScreenCovered(id,covered)
    assert(type(covered)=="boolean","expected a boolean")
    local s=state(id)
    if not covered then s.cover=nil;s.coverReady=nil;return true end
    if not s.coverSupported then return false end
    if not s.cover then
        s.coverSequence=(s.coverSequence or 0)%2147483647+1
        s.cover=s.coverSequence
        s.coverReady=nil
    end
    return true
end
function api.isPlayerScreenCovered(id)
    local s=state(id)
    return s.cover~=nil and s.coverReady==s.cover
end
function api.bindResidentVehicle(model,x,y,z)
    return createEntity("resident_vehicle",model,x,y,z,0,0,0)
end
function driverInput.released(c,reason)
    if not c.occupied then return end
    local car=objects[c.vehicle]
    local engine
    if car then engine=car.engineOn==true end
    driverInput.clear(c)
    if callbacks.vehicleExit then callbacks.vehicleExit(c.player,c.vehicle,c.seat,reason,engine) end
    if callbacks.seatChanged and reason~="removed" then callbacks.seatChanged(c.player,nil,nil) end
end
local function removeEntity(handle)
    coupling.clear(handle)
    station.release(objects[handle].stationUser)
    landing.enabled[handle],landing.witness[handle]=nil,nil
    carryGround[handle]=nil
    if objects[handle].holder then releaseObject(objects[handle]) end
    vehicleParts[handle]=nil
    damageSources[handle]=nil
    resolvedVehicleModels[handle]=nil
    vehicleTransfers[handle]=nil
    physics[handle],scriptedVehicles[handle]=nil,nil
    owners[handle]=nil
    viewers[handle]=nil
    trajectories[handle]=nil
    objectMotion.pending[handle]=nil
    objects[handle]=nil
    seats[handle]=nil
end
local function forgetEntities(removed)
    for id,s in pairs(visuals) do
        if s.objectTransforms then
            for handle in pairs(s.objectTransforms) do
                if removed[handle] then s.objectTransforms[handle]=nil end
            end
        end
        if s.seat and removed[s.seat.vehicle] then
            local old=s.seat
            s.seat=nil
            seatChanges[id]=true
            driverInput.released(old,"removed")
        end
        if s.camera and removed[s.camera.target] then s.camera=nil end
    end
    for _,o in pairs(objects) do
        if o.target and removed[o.target] then o.task=nil; o.target=nil end
    end
end
function api.destroyEntity(handle)
    if objects[handle] then
        removeEntity(handle)
        forgetEntities({[handle]=true})
    end
end
local function clearPlayerEntities(id)
    -- A returning player can have the same ID and send a physics packet
    -- before the next scene. Never reuse that player's old simulation lease.
    for v,grant in pairs(physics) do
        if type(v)=="number" and grant.player==id then physics[v]=nil end
    end
    if visuals[id] then visuals[id].physicsSeen,visuals[id].braceReports=nil,nil end
    if carried[id] then releaseObject(objects[carried[id]]) end
    local removed={}
    for entity,owner in pairs(owners) do
        if owner==id then removeEntity(entity); removed[entity]=true end
    end
    if next(removed) then forgetEntities(removed) end
    if visuals[id] then visuals[id].prop=nil end
end
function api.destroyObject(handle)
    if objects[handle] and objects[handle].kind=="object" then api.destroyEntity(handle) end
end
local function setTask(handle,task,duration,target,seat)
    local ped=assert(objects[handle],"unknown ped")
    assert(ped.kind=="ped" and math.type(duration)=="integer" and duration>0 and duration<=600000)
    ped.seq=(ped.seq or 0)+1
    ped.task,ped.duration,ped.target,ped.seat=task,duration,target,seat
    ped.tx,ped.ty,ped.tz,ped.speed,ped.style=nil,nil,nil,nil,nil
    ped.deadline=nowMs+duration
end
local function pedOutfit(handle,fields)
    local ped=assert(objects[handle],"unknown ped")
    assert(ped.kind=="ped","expected a ped")
    if ped.outfitFields==fields then return end
    ped.outfitFields=fields
    ped.outfitSeq=(ped.outfitSeq or 0)%0xffffffff+1
end
function api.setPedOutfit(handle,items)
    pedOutfit(handle,'"items":['..encodeOutfit(items)..']')
end
function api.setPedLook(handle,index,key)
    pedOutfit(handle,encodeLook(index,key))
end
function api.setPedStationary(handle,enabled)
    local ped=assert(objects[handle],"unknown ped")
    assert(ped.kind=="ped" and type(enabled)=="boolean")
    ped.stationary=enabled or nil
end
function api.taskStandStill(handle,duration) setTask(handle,"stand",duration) end
function api.taskGoToEntity(handle,target,duration)
    assert(objects[target] and handle~=target and type(objects[target].model)=="string","unknown target")
    setTask(handle,"goto",duration,target)
end
function api.taskEnterVehicle(handle,vehicle,seat,duration)
    local car=objects[vehicle]
    assert(car and (car.kind=="vehicle" or car.kind=="resident_vehicle"),"unknown vehicle")
    assert(math.type(seat)=="integer" and seat>=-1 and seat<=15)
    if car.destroyed then return false end
    setTask(handle,"enter",duration,vehicle,seat)
end
local function moveTask(handle,task,vehicle,x,y,z,speed,style,duration)
    number(speed,100); assert(speed>0,"speed must be positive")
    number(x,100000); number(y,100000); number(z,100000)
    assert(math.type(style)=="integer" and style>=0 and style<=0xffffffff,"invalid driving style")
    if vehicle then
        local car=assert(objects[vehicle],"unknown vehicle")
        assert(car.kind=="vehicle" or car.kind=="resident_vehicle","expected vehicle")
        if car.destroyed then return false end
    end
    setTask(handle,task,duration,vehicle)
    local ped=objects[handle]
    ped.tx,ped.ty,ped.tz,ped.speed,ped.style=x,y,z,speed,style
end
function api.taskWalkToCoord(ped,x,y,z,speed,duration)
    moveTask(ped,"straight",nil,x,y,z,speed,0,duration)
    return objects[ped].seq
end
function api.taskFollowNavMeshToCoord(ped,x,y,z,speed,duration)
    moveTask(ped,"navmesh",nil,x,y,z,speed,0,duration)
end
function api.taskDriveToCoord(ped,car,x,y,z,speed,style,duration)
    return moveTask(ped,"drive",car,x,y,z,speed,style,duration)
end
function api.taskDriveWander(ped,car,speed,style,duration)
    return moveTask(ped,"wander",car,0,0,0,speed,style,duration)
end
local function uiText(s)
    assert(type(s)=="string" and #s>0 and #s<=96 and utf8.len(s) and not s:find("[%c]"))
    return s
end
local dialogResource
function api.setDialogResource(resource)
    assert(not keyRegistrationClosed,"dialog resource must be set at initialization")
    dialogResource=resource and uiKey(resource) or nil
end
local function dialogPage(s,d,page)
    s.dialogSeq=(s.dialogSeq or 0)+1
    d.seq,d.page,d.items,d.actions=s.dialogSeq,page,{},{}
    d.images=d.optionImages and {} or nil
    local multiple=#d.options>12
    local first=multiple and (page-1)*10+1 or 1
    local last=multiple and math.min(first+9,#d.options) or #d.options
    local function add(label,action)
        d.items[#d.items+1]=label
        d.actions[#d.actions+1]=action
        if d.images then d.images[#d.images+1]=d.optionImages[action] or "" end
    end
    if first>1 then add(quote("← Назад"),-1) end
    for index=first,last do add(d.options[index],index) end
    if last<#d.options then add(quote("Далее →"),-2) end
end
function api.showDialog(id,title,options,settings)
    local s=state(id)
    assert(type(options)=="table" and #options>=1 and #options<=1024)
    assert(settings==nil or type(settings)=="table","invalid dialog settings")
    local d={title=quote(uiText(title)),options={},notifyCancel=settings and settings.notifyCancel==true,
        resource=settings and settings.resource and uiKey(settings.resource) or dialogResource,
        captureInput=dialogResource~=nil or (settings and (settings.resource~=nil or settings.captureInput==true)),
        variant=settings and settings.variant and uiKey(settings.variant) or "menu"}
    if settings and settings.illustration~=nil then
        local key=settings.illustration
        assert(type(key)=="string" and #key<=63 and key:match("^[a-z0-9][a-z0-9_-]*$"),"invalid dialog illustration key")
        d.illustration=key
    end
    for i=1,#options do d.options[i]=quote(uiText(options[i])) end
    if settings and settings.images~=nil then
        assert(type(settings.images)=="table","invalid dialog images")
        d.optionImages={}
        for index,key in pairs(settings.images) do
            assert(math.type(index)=="integer" and index>=1 and index<=#options,"invalid dialog image row")
            assert(type(key)=="string" and #key<=63 and (key=="" or key:match("^[a-z0-9][a-z0-9_-]*$")),"invalid dialog image key")
            d.optionImages[index]=key
        end
    end
    dialogPage(s,d,1)
    d.root=d.seq
    api.closeDialog(id)
    if d.resource and s.ui then api.closeUI(id) end
    if d.captureInput then driverInput.clear(s.seat) end
    s.dialog=d
    return d.root
end
function api.closeDialog(id,seq)
    local s=state(id)
    local d=s.dialog
    if d and (seq==nil or d.root==seq) then
        s.dialog=nil
        if d.notifyCancel and callbacks.dialog then callbacks.dialog(id,d.root,0) end
    end
end
-- HTML, CSS and JavaScript are installed on the client. Only page IDs and data cross the network.
local nuiActions, nuiClosed = {}, {}
function api.openUI(id,resource)
    local s=state(id)
    resource=uiKey(resource)
    if s.dialog and s.dialog.resource then api.closeDialog(id,s.dialog.root) end
    if s.ui then api.closeUI(id) end
    s.uiSeq=(s.uiSeq or 0)+1
    driverInput.clear(s.seat)
    s.ui={seq=s.uiSeq,resource=resource,data="{}",revision=0}
end
local function uiPayload(fields)
    assert(type(fields)=="table")
    local chunks,bytes,active={},0,{}
    local function add(s)
        bytes=bytes+#s
        assert(bytes<=16384,"UI data exceeds 16 KiB")
        chunks[#chunks+1]=s
    end
    local function encode(v,depth)
        local kind=type(v)
        if kind=="string" then
            assert(#v<=16384 and utf8.len(v),"invalid UI string")
            add((quote(v):gsub("[%z\1-\31]",function(c) return string.format("\\u%04x",c:byte()) end)))
        elseif kind=="boolean" then add(tostring(v))
        elseif kind=="number" then add(tostring(number(v,1000000000)))
        else
            assert(kind=="table" and depth<=12 and not active[v],"invalid nested UI table")
            active[v]=true
            local keys,count,indices={},0,0
            for k in pairs(v) do
                count=count+1
                assert(count<=8192,"too many UI fields")
                if math.type(k)=="integer" then
                    assert(k>0 and k<=8192,"invalid array index")
                    indices=math.max(indices,k)
                else keys[#keys+1]=uiKey(k) end
            end
            local array=indices>0
            if array then assert(#keys==0 and indices==count,"expected dense UI array")
            else table.sort(keys) end
            add(array and "[" or "{")
            for i=1,count do
                if i>1 then add(",") end
                local k=array and i or keys[i]
                if not array then add(quote(k)..":") end
                encode(v[k],depth+1)
            end
            add(array and "]" or "}")
            active[v]=nil
        end
    end
    encode(fields,1)
    return table.concat(chunks)
end
function api.sendUI(id,fields)
    local s=state(id)
    local ui=assert(s.ui,"UI is closed")
    if not s.uiWindow or nowMs-s.uiWindow>=1000 then s.uiWindow,s.uiWrites=nowMs,0 end
    if s.uiWrites>=20 then return false end
    ui.data=uiPayload(fields)
    ui.revision=ui.revision+1
    s.uiWrites=s.uiWrites+1
    return true
end
local function hudSlot(slot)
    if slot==nil then return 1 end
    assert(math.type(slot)=="integer" and slot>=1 and slot<=4,"expected HUD slot 1..4")
    return slot
end
function api.setHUD(id,resource,fields,slot)
    local s=state(id)
    slot=hudSlot(slot)
    resource=uiKey(resource)
    if s.missingHUD and s.missingHUD[resource] then return false end
    local data=uiPayload(fields)
    s.hudPages=s.hudPages or {}
    local p=s.hudPages[slot]
    if not p or p.resource~=resource then
        s.hudSeq=(s.hudSeq or 0)+1
        p={resource=resource,seq=s.hudSeq,revision=0}
        s.hudPages[slot]=p
    end
    if p.data~=data then
        p.data=data
        p.revision=p.revision+1
    end
end
function api.clearHUD(id,resource,slot)
    local pages=state(id).hudPages
    slot=hudSlot(slot)
    if pages and pages[slot] and (not resource or pages[slot].resource==resource) then pages[slot]=nil end
end
function api.closeUI(id)
    local s=state(id)
    local panel=s.ui
    s.ui=nil
    if panel and nuiClosed[panel.resource] then nuiClosed[panel.resource](id) end
end
function api.onUIClose(resource,handler)
    local key=uiKey(resource)
    assert(type(handler)=="function" and not nuiClosed[key],"invalid or duplicate UI close handler")
    nuiClosed[key]=handler
end
function api.onUI(resource,action,handler)
    local k=uiKey(resource).."/"..uiKey(action)
    assert(type(handler)=="function" and not nuiActions[k],"invalid or duplicate UI callback")
    nuiActions[k]=handler
end
-- The incumbent keeps the authoritative driver seat during a carjack. One
-- challenger may hold a separate entry token until the physical seat changes.
local function cancelTakeover(slots)
    local incoming=slots.takeover
    if not incoming then return end
    slots.takeover=nil
    local entrant=visuals[incoming.player]
    if entrant and entrant.seat==incoming then entrant.seat=nil end
    seatChanges[incoming.player]=true
    local driver=slots[-1]
    if driver and driver.displaced then
        driver.displaced=nil
        seatChanges[driver.player]=true
    end
end

local function expireTakeover(slots)
    if slots and slots.takeover and (slots.takeover.expires<=nowMs or
       (slots[-1] and slots[-1].expires<=nowMs)) then cancelTakeover(slots) end
end

local function expireSeat(slots,index)
    local old=slots[index]
    if not old or old.expires>nowMs then return end
    slots[index]=nil
    local holder=visuals[old.player]
    if holder and holder.seat==old then
        holder.seat=nil
        seatChanges[old.player]=true
        driverInput.released(old,"expired")
    end
end

local function playerSeat(id)
    local s=state(id)
    local c=s.seat
    local slots=c and seats[c.vehicle]
    expireTakeover(slots)
    if slots and slots[c.seat]==c then expireSeat(slots,c.seat) end
    if slots and (slots[c.seat]==c or slots.takeover==c) and nowMs<c.expires then return c end
    if s.seat then seatChanges[id]=true end
    s.seat=nil
end

releaseSeat=function(id,keepTakeover,reason)
    local c=playerSeat(id)
    if c then
        local slots=seats[c.vehicle]
        if slots.takeover==c then cancelTakeover(slots);return end
        if c.displaced and not keepTakeover then cancelTakeover(slots) end
        slots[c.seat]=nil; state(id).seat=nil
        seatChanges[id]=true
        if c.occupied and c.seat==-1 and not slots.takeover then giveReleasedPhysics(id,c.vehicle) end
        driverInput.released(c,reason or "forced")
    end
end

function api.removePlayerFromVehicle(id)
    if not playerSeat(id) then return false end
    releaseSeat(id)
    return true
end

local function cancelPendingSeats(id)
    for player,s in pairs(visuals) do
        if s.seat and s.seat.vehicle==id and not s.seat.occupied then releaseSeat(player) end
    end
end
function api.setVehicleLocked(id,locked)
    local car=assert(objects[id],"unknown vehicle")
    assert((car.kind=="vehicle" or car.kind=="resident_vehicle") and type(locked)=="boolean","expected vehicle and boolean lock state")
    car.locked=locked
    if locked then cancelPendingSeats(id) end
end

local function vehicle(id)
    local car=assert(objects[id],"unknown vehicle")
    assert(car.kind=="vehicle" or car.kind=="resident_vehicle","expected vehicle")
    return car
end
function api.getVehicleModel(id) return vehicle(id).model end
function api.isDriverDucking(id)
    local c=playerSeat(id)
    return c~=nil and c.duckAt~=nil and nowMs>=c.duckAt and nowMs-c.duckAt<1300 and
        driverInput.allowed(vehicle(c.vehicle),c) or false
end
-- Poll the same short-lived inputs shown to an observer, without exposing grants or mutable state.
function driverInput.live(id)
    local car=vehicle(id)
    local c=occupiedDriver(id)
    if c and driverInput.allowed(car,c) then return c,car end
end
function api.isVehicleHornActive(id)
    local c=driverInput.live(id)
    return c~=nil and c.hornAt~=nil and nowMs>=c.hornAt and nowMs-c.hornAt<250
end
function api.getBicyclePedalMode(id)
    local c,car=driverInput.live(id)
    return c and c.pedalAt and nowMs>=c.pedalAt and nowMs-c.pedalAt<350 and driverInput.bicycle(car) and c.pedalMode or 0
end
function api.getVehicleSpray(id)
    local c,car=driverInput.live(id)
    local spray=c and c.spray
    if spray and nowMs>=spray.at and nowMs-spray.at<350 and driverInput.emitter(car,spray.kind)==spray.emitter then
        return spray.kind,spray.yaw,spray.pitch,spray.emitter
    end
    return nil
end
function api.getVehicleLocked(id) return vehicle(id).locked==true end
function api.getVehicleEngine(id) return vehicle(id).engineOn end
function api.getVehicleLights(id) return vehicle(id).lightsOn end
function api.getVehicleIndicators(id) return vehicle(id).indicators or 0 end
function api.setVehicleIndicators(id,mask)
    assert(math.type(mask)=="integer" and mask>=0 and mask<=3,"expected indicator mask 0..3")
    vehicle(id).indicators=mask
end
-- Each requested side has a known bit and a separate lowered bit. A
-- missing request leaves the model's normal window behavior alone.
local function windowBit(i)
    assert(math.type(i)=="integer" and i>=0 and i<4,"expected window index 0..3")
    return 1<<i
end
function api.getVehicleWindowDown(id,index)
    local car,bit=vehicle(id),windowBit(index)
    local value=car.windowTravelV1 or 0
    if value&(bit<<4)~=0 then return value&bit~=0 end
    return nil
end
function api.setVehicleWindowDown(id,index,down)
    local car,bit=vehicle(id),windowBit(index)
    assert(type(down)=="boolean","expected boolean window state")
    if car.kind~="vehicle" or car.resolve or car.destroyed or ((car.damageB or 0)&(bit<<19))~=0 then
        return false
    end
    local value=(car.windowTravelV1 or 0)|(bit<<4)
    car.windowTravelV1=down and (value|bit) or (value&~bit)
    return true
end
function api.getVehicleParts(id)
    local car=vehicle(id)
    local report=vehicleParts[car.id]
    local source=report and visuals[report.reporter]
    if source and (not resolvedVehicleModels[id] or resolvedVehicleModels[id]==report.model) and
       report.untilTime>nowMs and source.dimension==car.dimension and not source.spectating and
       source.streamedVehicles and source.streamedVehicles[id] and (not viewers[id] or viewers[id]==report.reporter) then
        return {model=report.model,doors=report.doors,openDoors=report.openDoors,indicators=report.indicators}
    end
    return nil
end
function api.getVehicleDoorAngle(id,door)
    assert(math.type(door)=="integer" and door>=0 and door<6,"expected door 0..5")
    local phase=((vehicle(id).doorPhase or 0) >> (door*4)) & 15
    if phase>0 then return (phase-1)/14 end
    return nil
end
function api.setVehicleEngine(id,on)
    assert(type(on)=="boolean")
    local car=vehicle(id)
    if car.destroyed and on then return false end
    car.engineOn=on
end
function api.setVehicleLights(id,on)
    assert(type(on)=="boolean")
    vehicle(id).lightsOn=on
end

-- Four bits per engine door: zero delegates to the game's ordinary door tasks.
function api.setVehicleDoorAngle(id,door,ratio)
    local car=vehicle(id)
    assert(math.type(door)=="integer" and door>=0 and door<6,"expected door 0..5")
    local value=0
    if ratio~=nil then
        assert(type(ratio)=="number" and ratio>=0 and ratio<=1,"expected angle ratio 0..1")
        value=1+math.floor(14*ratio+.5)
    end
    local shift=4*door
    car.doorPhase=((car.doorPhase or 0) & ~(15 << shift)) | (value << shift)
    car.doorObserved=(car.doorObserved or 0) & ~(1 << door)
end

function api.getPlayerVehicle(id)
    local c=playerSeat(id)
    if c and c.occupied then return c.vehicle,c.seat end
end

-- Transfer confirmed occupants with their vehicle in one event, retaining seat tokens.
function api.setVehicleDimensionWithOccupants(entity,value)
    local car=vehicle(entity)
    local d=dimension(value)
    local riders,entering={},{}
    for player,s in pairs(visuals) do
        local c=s.seat
        if c and c.vehicle==entity then
            if c.occupied and not c.exiting and c.expires>nowMs then riders[#riders+1]=player
            else entering[#entering+1]=player end
        end
    end
    for _,player in ipairs(entering) do releaseSeat(player) end
    if objects[entity]~=car then return {} end
    if car.dimension~=d then coupling.clear(entity);driverInput.clear(occupiedDriver(entity)) end
    car.dimension=d
    for _,player in ipairs(riders) do changePlayerDimension(player,value,true) end
    return riders
end
function api.getVehicleHeading(entity)
    local car=vehicle(entity)
    advanceVehicle(car)
    return car.rz
end

-- A server-side snapshot, independent of the viewer's streaming radius. Never return
-- a grant or an entity table. Seat -1 is the driver, including during a pending takeover.
function api.getKnownVehicles(world)
    local d=world~=nil and dimension(world) or nil
    local ids={}
    for id,car in pairs(objects) do
        if (car.kind=="vehicle" or car.kind=="resident_vehicle") and (world==nil or car.dimension==d) then
            ids[#ids+1]=id
        end
    end
    table.sort(ids)
    return ids
end
function api.getVehicleState(id)
    local car=objects[id]
    if not car or (car.kind~="vehicle" and car.kind~="resident_vehicle") then return nil end
    advanceVehicle(car)
    local occupants={}
    for index,c in pairs(seats[id] or {}) do
        if type(index)=="number" and c.occupied and c.expires>nowMs then occupants[index]=c.player end
    end
    local route,driver,grant=trajectories[id],occupiedDriver(id),physics[id]
    local speed
    if route then
        local a,b=route.from,route.to
        speed=math.sqrt((b[1]-a[1])^2+(b[2]-a[2])^2+(b[3]-a[3])^2)*1000/route.duration
    elseif driver and driver.velocityAt and nowMs>=driver.velocityAt and nowMs-driver.velocityAt<400 and
           not vehicleTransfers[id] and not scriptedVehicles[id] and car.mvx then
        speed=math.sqrt(car.mvx^2+car.mvy^2+car.mvz^2)
    elseif not driver and grant and grant.reported and grant.expires>nowMs and nowMs>=grant.sample and nowMs-grant.sample<400 then
        speed=grant.speed
    end
    return {id=id,model=car.model,dimension=car.dimension or 0,x=car.x,y=car.y,z=car.z,
        rx=car.rx,ry=car.ry,rz=car.rz,heading=car.rz,speed=speed,occupants=occupants,
        engineOn=car.engineOn==true,lightsOn=car.lightsOn==true,locked=car.locked==true,
        destroyed=car.destroyed==true,indicators=car.indicators or 0,scripted=route~=nil}
end

-- A driver's last physical sample may arrive after the server changes worlds.
-- Keep the ordered pose until the same vehicle reports its destination.
function api.transferVehicle(entity,value,x,y,z,heading)
    local car=vehicle(entity)
    x,y,z,heading=number(x,100000),number(y,100000),number(z,100000),number(heading,360)
    local riders=api.setVehicleDimensionWithOccupants(entity,value)
    if objects[entity]~=car then return riders end
    coupling.clear(entity)
    driverInput.clear(occupiedDriver(entity))
    car.bx,car.by,car.bz=car.bx or car.x,car.by or car.y,car.bz or car.z
    car.x,car.y,car.z,car.rx,car.ry,car.rz=x,y,z,0,0,heading
    car.anchored,car.driven,car.stopped=true,true,true
    trajectories[entity],physics[entity],scriptedVehicles[entity]=nil,nil,nil
    objectMotion.pending[entity]=nil
    vehicleTransfers[entity]=nowMs+1200
    for _,player in ipairs(riders) do
        local s=state(player)
        s.vehicleArrival={vehicle=entity,token=s.seat.token,x=x,y=y,z=z,untilTime=nowMs+35000}
    end
    return riders
end

local function customizationValue(slot,item)
    assert(math.type(slot)=="integer" and slot>=0 and slot<=0xffffffff,"invalid vehicle slot")
    assert(math.type(item)=="integer" and item>0 and item<=0xffffffff,"invalid vehicle item")
end
local function customizationList(current,slot,item)
    local list={}
    for s,i in (current or ""):gmatch("(%x+):(%x+)") do
        if tonumber(s,16)~=slot then list[#list+1]=s..":"..i end
    end
    if item then list[#list+1]=("%08x:%08x"):format(slot,item) end
    assert(#list<=64,"too many customized vehicle slots")
    table.sort(list)
    return table.concat(list,",")
end
function api.setVehicleCustomizationItem(vehicle,slot,item)
    customizationValue(slot,item==nil and 1 or item)
    local car=objects[vehicle]
    if not car or (car.kind~="vehicle" and car.kind~="resident_vehicle") then return false end
    car.customization=customizationList(car.customization,slot,item)
    return true
end
-- Four hexadecimal numbers the title builds a vehicle from: variation, its number,
-- an extra and a preset. The first client to create the vehicle reports them.
function api.getVehicleLook(vehicle)
    local car=objects[vehicle]
    return car and car.kind=="vehicle" and car.look or nil
end
function api.setVehicleLook(vehicle,look)
    local zero="00000000"
    local variation,number,extra,preset
    if type(look)=="string" then variation,number,extra,preset=look:match("^(%x+):(%x+):(%x+):(%x+)$") end
    assert(variation and #variation==8 and #number==8 and #extra==8 and #preset==8 and look==look:lower() and
        (variation==zero)~=(preset==zero) and (variation~=zero or (number==zero and extra==zero)),"invalid vehicle look")
    local car=objects[vehicle]
    if not car or car.kind~="vehicle" then return false end
    car.look=look
    return true
end
function api.previewVehicleCustomization(id,vehicle,slot,item)
    local s=state(id)
    if vehicle==nil then s.customPreview=nil; return true end
    customizationValue(slot,item)
    local driven,seat=api.getPlayerVehicle(id)
    if driven~=vehicle or seat~=-1 then return false end
    customizationList(objects[vehicle].customization,slot,item)
    s.customPreview={vehicle=vehicle,slot=slot,item=item}
    return true
end
function api.vehicleCustomizationPreviewApplied(id)
    local request=state(id).customPreview
    return request~=nil and request.applied==true
end

function api.getPlayerVehicleContext(id,radius,includeUnavailable)
    radius=radius or 4
    assert(includeUnavailable==nil or type(includeUnavailable)=="boolean","expected boolean")
    assert(type(radius)=="number" and radius>=0 and radius<=8,"expected interaction radius 0..8 metres")
    local s=state(id)
    if s.spectating or s.warp or not s.viewPose or nowMs-s.viewPose[4]>1200 then return end
    local c=playerSeat(id)
    if c then
        local car=objects[c.vehicle]
        if c.occupied and not c.exiting and not c.displaced and car and car.dimension==s.dimension and
           (not viewers[car.id] or viewers[car.id]==id) then
            return c.vehicle,c.seat==-1 and "driver" or "passenger",c.seat
        end
        return
    end
    if not s.onFoot then return end
    local nearest,limit=nil,radius^2
    for car in pairs(s.streamedVehicles or {}) do
        local o=objects[car]
        local slots=seats[car]
        expireTakeover(slots)
        local driver=slots and slots[-1]
        local accessible=o and not o.destroyed and not o.locked and not (slots and slots.takeover) and (not driver or driver.expires<=nowMs)
        if o and (includeUnavailable or accessible) and o.dimension==s.dimension and (not viewers[car] or viewers[car]==id) then
            advanceVehicle(o)
            local d=(s.viewPose[1]-o.x)^2+(s.viewPose[2]-o.y)^2+(s.viewPose[3]-o.z)^2
            if d<limit or (d==limit and (not nearest or car<nearest)) then nearest,limit=car,d end
        end
    end
    if nearest then return nearest,"nearby",nil end
end

function api.vehicleHasSeatGrant(vehicle)
    for _,grant in pairs(seats[vehicle] or {}) do
        if grant.expires>nowMs then return true end
    end
    return false
end

function api.vehicleAt(x,y,z,radius,ignore,world)
    number(x,100000); number(y,100000); number(z,100000); number(radius,1000)
    assert(radius>=0)
    local d=world~=nil and dimension(world) or nil
    for id,o in pairs(objects) do
        if id~=ignore and (world==nil or o.dimension==d) and (o.kind=="vehicle" or o.kind=="resident_vehicle") then
            advanceVehicle(o)
            if (o.x-x)^2+(o.y-y)^2+(o.z-z)^2<=radius^2 then return id end
        end
    end
end

function api.getEntityPosition(entity)
    local o=objects[entity]
    if not o then return end
    if o.travelV1 then objectMotion.sample(o) else advanceVehicle(o) end
    return o.x,o.y,o.z
end

function api.getPlayerPosition(id)
    local p=state(id).viewPose
    if p and nowMs-p[4]<1500 then return p[1],p[2],p[3] end
end
local function orderPosition(id,x,y,z,fx,fy,waitForGround)
    assert(waitForGround==nil or type(waitForGround)=="boolean")
    x,y,z=number(x,100000),number(y,100000),number(z,100000)
    if fx~=nil or fy~=nil then
        number(fx,1);number(fy,1)
        local length=math.sqrt(fx*fx+fy*fy)
        assert(length>.01)
        fx,fy=fx/length,fy/length
    end
    local s=state(id)
    station.release(s)
    locomotion.clear(id)
    releaseSeat(id)
    s.lastRespawn=nil
    s.warpSerial=(s.warpSerial or 0)+1
    -- A distant destination can still be loading while the title finishes a previous transfer.
    s.warp={seq=s.warpSerial,x=x,y=y,z=z,fx=fx,fy=fy,ground=waitForGround,expires=nowMs+35000}
    return true
end
local function placeAfterDeath(id,s,point,revive)
    if point==nil then return end
    assert(type(point)=="table" and #point==5,"invalid respawn point")
    for i=1,5 do number(point[i],i<=3 and 100000 or 1) end
    assert(point[4]^2+point[5]^2>.0001,"invalid respawn heading")
    orderPosition(id,point[1],point[2],point[3],point[4],point[5],true)
    s.warp.respawn=true
    s.warp.revive=revive or nil
end
local function finishDowned(id,s,revive)
    local downed=s.downed
    s.downed=nil
    s.warp=nil
    local destination=downed.point
    if not revive and callbacks.respawn then destination=callbacks.respawn(id) or destination end
    placeAfterDeath(id,s,destination,true)
end
local function stillDowned(id,s)
    if s.downed and nowMs>=s.downed.deadline then finishDowned(id,s,false) end
    return s.downed~=nil
end
function api.setPlayerRespawnDelay(id,ms)
    assert(math.type(ms)=="integer" and ms>=0 and ms<=600000,"invalid respawn delay")
    local s=state(id)
    s.respawnDelay=ms
    if stillDowned(id,s) then
        s.downed.deadline=s.downed.start+ms
        stillDowned(id,s)
    end
end
function api.isPlayerDowned(id) return stillDowned(id,state(id)) end
function api.revivePlayer(id)
    local s=state(id)
    if not stillDowned(id,s) then return false end
    finishDowned(id,s,true)
    return true
end
function api.setPlayerPosition(id,x,y,z,fx,fy,waitForGround)
    if state(id).downed or not api.getPlayerPosition(id) then return false end
    return orderPosition(id,x,y,z,fx,fy,waitForGround)
end
function api.playerAt(x,y,z,radius,world)
    number(x,100000); number(y,100000); number(z,100000); number(radius,1000)
    assert(radius>=0)
    local d=world~=nil and dimension(world) or nil
    for id,s in pairs(visuals) do
        local px,py,pz=api.getPlayerPosition(id)
        if (world==nil or s.dimension==d) and px and (px-x)^2+(py-y)^2+(pz-z)^2<=radius^2 then return id end
    end
end

local function publicSeat(c)
    return c and record({vehicle=c.vehicle,seat=c.seat,token=c.token,occupied=c.occupied,exiting=c.exiting,
        takeover=c.takeover,displaced=c.displaced,entry_seq=c.entrySequence,
        duck_held=c.duckAt and nowMs>=c.duckAt and nowMs-c.duckAt<1300 or nil}) or "null"
end

local function stoppedDriver(car,driver)
    return driver and driver.occupied and not driver.exiting and driver.expires>nowMs and car.stopped
        and driver.lastVehiclePose and nowMs-driver.lastVehiclePose<=1500 and not scriptedVehicles[car.id]
end

-- Standard four-door engine indices, grouped by side. Front passenger is 2.
local entryDoor={[-1]=0,[0]=2,[1]=1,[2]=3}
local function withinBoardingDistance(car,x,y,z)
    local dx,dy,dz=x-car.x,y-car.y,z-car.z
    local distance=dx*dx+dy*dy+dz*dz
    if distance<=25 then return true end
    if car.model~="0xeebae6ad3830e800" or distance>81 then return false end
    -- Airport Bus entrance hinges measured in the game, relative to the body.
    -- Rotate the trusted car pose rather than accepting a client door position.
    local yaw=math.rad(car.rz)
    local right=dx*math.cos(yaw)+dy*math.sin(yaw)
    local forward=-dx*math.sin(yaw)+dy*math.cos(yaw)
    return (right-1.11)^2+math.min((forward-6.04)^2,(forward-5.22)^2)+(dz-.25)^2<=2.25^2
end
local function seatEvent(id,value)
    local op,vehicle,mask,token,x,y,z=value:match("^(%a+) (%d+) (%d+) (%d+) (%S+) (%S+) (%S+)$")
    vehicle,mask,token=tonumber(vehicle),tonumber(mask),tonumber(token)
    local car=objects[vehicle]
    local current=playerSeat(id)
    if op=="dooropen" or op=="doorclosing" then
        -- The caller supplies no door number. Only the door of its current
        -- authenticated seat grant may change, never boot, bonnet or another seat.
        if car and current and not current.displaced and current.vehicle==vehicle and current.token==token and current.seat<=2 then
            local door=entryDoor[current.seat]
            local opened=op=="dooropen"
            local observed=((car.doorObserved or 0) & (1 << door))~=0
            -- A scripted angle owns this hinge until Lua relinquishes it.
            -- The passenger still samples its own door during entry and exit.
            local scripted=not observed and api.getVehicleDoorAngle(vehicle,door)~=nil
            if not scripted and current.doorFullyOpen~=opened and (current.doorFullyOpen~=nil or opened or observed) then
                api.setVehicleDoorAngle(vehicle,door,opened and 1 or 0)
                car.doorObserved=car.doorObserved | (1 << door)
            end
            current.doorFullyOpen=opened
        end
        return publicSeat(current)
    end
    if op=="release" or op=="occupied" or op=="exiting" then
        if current and current.vehicle==vehicle and current.token==token then
            -- A masked action cannot claim a pending seat, finish a takeover or act for a passenger.
            if mask~=0 and (not current.occupied or current.seat~=-1 or current.takeover or current.displaced or
                occupiedDriver(vehicle)~=current or seats[vehicle].takeover) then return publicSeat(current) end
            if op=="release" then
                if mask~=0 and mask~=1 and mask~=2 then return publicSeat(current) end
                -- A normal exit stops the engine before the mode's seatChanged callback.
                -- A quick exit preserves the current state, including an engine the mode stopped.
                if mask==1 and car and not car.locked and driverInput.allowed(car,current,true) then car.engineOn=false end
                releaseSeat(id,true,mask==1 and "normal" or mask==2 and "quick" or "release")
                return "null"
            end
            if op=="exiting" then
                driverInput.clear(current)
                if current.occupied then current.exiting=true; current.expires=nowMs+3500 end
                return publicSeat(current)
            end
            if mask~=0 and (mask~=1 or not car or not driverInput.allowed(car,current)) then
                driverInput.duck(current,false)
                return publicSeat(current)
            end
            if car and car.destroyed and not current.occupied then releaseSeat(id);return "null" end
            if current.takeover then
                local slots=seats[vehicle]
                if not car or car.locked or capturesInput(id) or car.dimension~=state(id).dimension or
                   (viewers[vehicle] and viewers[vehicle]~=id) or scriptedVehicles[vehicle] or
                   not withinBoardingDistance(car,tonumber(x),tonumber(y),tonumber(z)) then
                    cancelTakeover(slots);return "null"
                end
                if slots[-1] then releaseSeat(slots[-1].player,true,"takeover") end
                -- Gamemodes may remove/lock the vehicle from the old driver's exit callback.
                if slots.takeover~=current then return publicSeat(playerSeat(id)) end
                if objects[vehicle]~=car or car.destroyed or car.locked or car.dimension~=state(id).dimension or capturesInput(id) then
                    cancelTakeover(slots);return "null"
                end
                slots.takeover=nil; slots[-1]=current; current.takeover=nil
            end
            if car and not current.occupied and current.seat==-1 then car.engineOn=true end
            local entering=not current.occupied
            current.occupied=true
            if entering and current.seat==-1 then physics[vehicle],vehicleParts[vehicle]=nil,nil end
            current.expires=nowMs+8000
            if entering then locomotion.clear(id) end
            driverInput.duck(current,mask==1)
            if entering and callbacks.seatChanged then callbacks.seatChanged(id,vehicle,current.seat) end
        end
        return publicSeat(playerSeat(id))
    end
    if current or capturesInput(id) then return publicSeat(current) end
    if not car or car.destroyed or car.dimension~=state(id).dimension or car.locked or coupling.cargo(vehicle) or (viewers[vehicle] and viewers[vehicle]~=id) or (car.kind~="resident_vehicle" and car.kind~="vehicle") or
       not withinBoardingDistance(car,tonumber(x),tonumber(y),tonumber(z)) then return "null" end
    local slots=seats[vehicle] or {}
    expireTakeover(slots)
    local first,last=-1,-1
    if op=="passenger" then first,last=0,14 end
    for seat=first,last do
        expireSeat(slots,seat)
        if objects[vehicle]~=car then return "null" end
        local old=slots[seat]
        local taking=op=="takeover"
        local available=taking and mask==1 and stoppedDriver(car,old) or (not taking and (not old or old.expires<=nowMs))
        if mask & (1 << (seat+1))~=0 and available and (seat~=-1 or not slots.takeover) and
           (not callbacks.seatRequest or callbacks.seatRequest(id,vehicle,seat,op)~=false) then
            if objects[vehicle]~=car or car.destroyed or car.locked or car.dimension~=state(id).dimension or
               (viewers[vehicle] and viewers[vehicle]~=id) or capturesInput(id) or
               (taking and (slots[-1]~=old or not stoppedDriver(car,old))) then return "null" end
            -- Entry is animated in game time. A slow client can take more than
            -- ten wall-clock seconds to reach the door and finish the animation.
            local c={player=id,vehicle=vehicle,seat=seat,token=newVehicleGrantToken(),occupied=false,expires=nowMs+30000}
            if taking then
                c.takeover=true; c.expires=nowMs+25000
                nextEntrySequence=nextEntrySequence%0xffffffff+1
                c.entrySequence=nextEntrySequence
                driverInput.clear(old)
                slots.takeover=c; old.displaced=true
                seatChanges[old.player]=true
            else slots[seat]=c end
            seats[vehicle]=slots
            local entrant=state(id)
            station.release(entrant)
            entrant.seat=c
            return publicSeat(c)
        end
    end
    return "null"
end

local function hasDriver(car)
    local slots=seats[car]
    expireTakeover(slots)
    return (slots and slots.takeover) or occupiedDriver(car)
end
-- The mode requests a specific pair. Clients must still check both local
-- attachment points and query the physical joint before releasing it.
-- A load is rigid in the carrier's local frame. Only the carrier has
-- a physics publisher. A separately hitched carrier can keep its load.
function coupling.unload(id)
    local l=coupling.loads[id]
    if not l then return end
    coupling.loads[l.carrier],coupling.loads[l.load]=nil,nil
    physics[l.load]=nil
end
function coupling.cargo(id)
    local l=coupling.loads[id]
    return l and l.load==id
end
function coupling.follow(id)
    local l=coupling.loads[id]
    if not l or l.carrier~=id then return end
    local a,b=objects[id],objects[l.load]
    if not a or not b or a.destroyed or b.destroyed or a.dimension~=b.dimension or
        viewers[id] or viewers[l.load] or api.vehicleHasSeatGrant(l.load) then
        coupling.unload(id)
        return
    end
    -- GET_ENTITY_ROTATION order 2, Z-X-Y. Both vehicles face forward.
    local roll,pitch,yaw=math.rad(a.ry),math.rad(a.rx),math.rad(a.rz)
    local x=l.x*math.cos(roll)+l.z*math.sin(roll)
    local z=l.z*math.cos(roll)-l.x*math.sin(roll)
    local y=l.y*math.cos(pitch)-z*math.sin(pitch)
    local dx=x*math.cos(yaw)-y*math.sin(yaw)
    local dy=x*math.sin(yaw)+y*math.cos(yaw)
    local dz=l.y*math.sin(pitch)+z*math.cos(pitch)
    if math.abs(a.x+dx)>100000 or math.abs(a.y+dy)>100000 or math.abs(a.z+dz)>100000 then
        coupling.unload(id)
        return
    end
    if not b.anchored then b.bx,b.by,b.bz=b.x,b.y,b.z;b.anchored=true end
    b.x,b.y,b.z=a.x+dx,a.y+dy,a.z+dz
    b.rx,b.ry,b.rz=a.rx,a.ry,a.rz
    b.driven,b.stopped,b.poseSampleMs=true,a.stopped,a.poseSampleMs
    return l
end
function api.getVehicleLoad(carrier)
    if math.type(carrier)~="integer" then return end
    local l=coupling.follow(carrier)
    if l then return l.load,l.x,l.y,l.z end
end
function api.setVehicleLoad(carrier,load,x,y,z)
    if math.type(carrier)~="integer" then return false end
    local old=coupling.loads[carrier]
    if old and old.carrier~=carrier then return false end
    if load==nil then
        if not old then return false end
        coupling.unload(carrier)
        return true
    end
    if math.type(load)~="integer" or carrier==load or
        type(x)~="number" or not (x>=-3 and x<=3) or type(y)~="number" or not (y>=-10 and y<=10) or
        type(z)~="number" or not (z>=-1 and z<=5) then return false end
    if old then return coupling.follow(carrier)~=nil and old.load==load and old.x==x and old.y==y and old.z==z end
    if coupling.loads[load] or coupling[load] then return false end
    local a,b=objects[carrier],objects[load]
    if not a or not b or a.kind~="vehicle" or b.kind~="vehicle" or a.resolve or b.resolve or
        a.destroyed or b.destroyed or a.dimension~=b.dimension or viewers[carrier] or viewers[load] or
        scriptedVehicles[carrier] or scriptedVehicles[load] or vehicleTransfers[carrier] or vehicleTransfers[load] or
        api.vehicleHasSeatGrant(load) or (a.x-b.x)^2+(a.y-b.y)^2+(a.z-b.z)^2>14^2 then return false end
    local l={carrier=carrier,load=load,x=x,y=y,z=z}
    coupling.loads[carrier],coupling.loads[load]=l,l
    physics[load]=nil
    return coupling.follow(carrier)~=nil
end
function coupling.clear(id)
    coupling.unload(id)
    coupling.disconnect(id)
end
function coupling.disconnect(id)
    local pair=coupling[id]
    if not pair then return end
    local driver=occupiedDriver(pair.truck)
    if driver and driver.spray and driver.spray.kind==2 then driver.spray=nil end
    coupling[pair.truck],coupling[pair.trailer]=nil,nil
    physics[pair.trailer]=nil
end
function coupling.current(id)
    local pair=coupling[id]
    if not pair then return end
    local a,b=objects[pair.truck],objects[pair.trailer]
    if not a or not b or a.destroyed or b.destroyed or a.dimension~=b.dimension or
        viewers[a.id] or viewers[b.id] or scriptedVehicles[a.id] or scriptedVehicles[b.id] or
        vehicleTransfers[a.id] or vehicleTransfers[b.id] or hasDriver(b.id) or
        (a.x-b.x)^2+(a.y-b.y)^2+(a.z-b.z)^2>32^2 then
        coupling.disconnect(id)
        return
    end
    return pair
end
function api.getVehicleTrailer(truck)
    if math.type(truck)~="integer" then return end
    local pair=coupling.current(truck)
    if pair and pair.truck==truck then return pair.trailer end
end
function api.setVehicleTrailer(truck,trailer)
    if math.type(truck)~="integer" then return false end
    local old=coupling.current(truck)
    if old then
        if old.truck~=truck then return false end
        if trailer==nil then coupling.disconnect(truck);return true end
        return old.trailer==trailer
    end
    if math.type(trailer)~="integer" or truck==trailer or coupling.current(trailer) then return false end
    if coupling.cargo(truck) or coupling.cargo(trailer) then return false end
    local a,b=objects[truck],objects[trailer]
    if not a or not b or a.kind~="vehicle" or b.kind~="vehicle" or a.resolve or b.resolve or
        a.destroyed or b.destroyed or a.dimension~=b.dimension or viewers[truck] or viewers[trailer] or
        scriptedVehicles[truck] or scriptedVehicles[trailer] or vehicleTransfers[truck] or
        vehicleTransfers[trailer] or hasDriver(trailer) or
        (a.x-b.x)^2+(a.y-b.y)^2+(a.z-b.z)^2>22^2 then return false end
    local pair={truck=truck,trailer=trailer}
    coupling[truck],coupling[trailer]=pair,pair
    physics[trailer]=nil
    return true
end
local function grantPhysics(id,player)
    local car=objects[id]
    vehicleParts[id]=nil
    physics[id]={player=player,token=newVehicleGrantToken(),sample=nowMs-100,expires=nowMs+3000,
        turnX=car.rx,turnY=car.ry,turnZ=car.rz}
    return physics[id]
end
local function physicsViewer(player,car)
    local s=visuals[player]
    local p=s and s.viewPose
    return s and s.physicsSeen and nowMs-s.physicsSeen<=1500 and not s.spectating
        and s.dimension==car.dimension and (not viewers[car.id] or viewers[car.id]==player)
        and p and nowMs-p[4]<=1500 and (car.x-p[1])^2+(car.y-p[2])^2+(car.z-p[3])^2<=128^2
end
-- One peer must simulate both halves. A trailer never acquires an
-- independent physics lease while the towing vehicle has no controller.
function coupling.allows(car,viewer)
    if coupling.cargo(car.id) then return false end
    local pair=coupling.current(car.id)
    if not pair or pair.trailer~=car.id then return true end
    local source=occupiedDriver(pair.truck) or physics[pair.truck]
    local s=visuals[viewer]
    return source and source.player==viewer and source.expires>nowMs and not source.displaced and
        s and s.streamedVehicles and s.streamedVehicles[pair.truck] and physicsViewer(viewer,objects[pair.truck])
end
-- Let a nearby pedestrian simulate contact with an empty, settled car.
-- Keep the incumbent while another player is also within reach. Once the
-- car rolls, retain the same simulator through the shove and settlement.
function coupling.bumperPriority(car,viewer,holder)
    if not car.stopped or coupling[car.id] or coupling.loads[car.id] or car.kind~="vehicle" then return false end
    local s=visuals[viewer]
    local p=s and s.viewPose
    if not p or not s.onFoot or s.dead or s.downed or s.seat or s.stationPaused or s.warp or
        p.pending or not s.streamedVehicles or not s.streamedVehicles[car.id] or
        math.abs(p[3]-car.z)>2 or (p[1]-car.x)^2+(p[2]-car.y)^2+(p[3]-car.z)^2>3.75^2 then return false end
    local q=holder.viewPose
    if (q[1]-car.x)^2+(q[2]-car.y)^2+(q[3]-car.z)^2<5.5^2 then return false end
    for _,claim in pairs(seats[car.id] or {}) do
        if claim.expires>nowMs then return false end
    end
    return physicsViewer(viewer,car) and not capturesInput(viewer)
end
local function physicsToken(car,viewer)
    if vehicleTransfers[car.id] then
        if nowMs<vehicleTransfers[car.id] or hasDriver(car.id) then return nil end
        vehicleTransfers[car.id]=nil
    end
    local untilTime=scriptedVehicles[car.id]
    if type(untilTime)=="number" and nowMs>=untilTime then scriptedVehicles[car.id]=nil end
    if scriptedVehicles[car.id] or hasDriver(car.id) then return nil end
    local grant=physics[car.id]
    if grant then
        local holder=visuals[grant.player]
        if grant.expires<=nowMs or not physicsViewer(grant.player,car) or not coupling.allows(car,grant.player) or
           (holder.streamedVehicles and not holder.streamedVehicles[car.id]) then
            physics[car.id]=nil
            grant=nil
        elseif viewer~=grant.player and coupling.bumperPriority(car,viewer,holder) then
            grant=grantPhysics(car.id,viewer)
        end
    end
    if not grant and physicsViewer(viewer,car) and coupling.allows(car,viewer) then grant=grantPhysics(car.id,viewer) end
    return grant and grant.player==viewer and grant.token or nil
end
giveReleasedPhysics=function(id,vehicle)
    local car=objects[vehicle]
    if car and not scriptedVehicles[vehicle] and physicsViewer(id,car) then grantPhysics(vehicle,id) end
end
local function nearbyObjects(x,y,z,focus,viewer)
    local nearby={}
    local s=state(viewer)
    local previous=s.streamedVehicles or {}
    local previousObjects=s.streamedObjects or {}
    local deadlines=s.entityDeadlines or {}
    local streamedObjects={}
    local streamed={}
    local c=playerSeat(viewer)
    for _,entity in pairs(objects) do
        local o=entity
        if o.holder then
            local holder=visuals[o.holder]
            local pos=holder and holder.viewPose
            if pos and nowMs-pos[4]<=8000 and holder.dimension==o.dimension and not holder.seat then
                o.x,o.y,o.z=pos[1],pos[2],pos[3]
            else releaseObject(o) end
        elseif o.thrownAt and nowMs-o.thrownAt>12000 then
            if carryGround[o.id] then o.x,o.y,o.z=table.unpack(carryGround[o.id]) end
            carryGround[o.id]=nil
            releaseObject(o)
        end
        if o.travelV1 then objectMotion.sample(o) end
        advanceVehicle(o)
        if o.dimension==s.dimension and (not viewers[o.id] or viewers[o.id]==viewer) then
            local pose=not o.carryable and s.objectTransforms and s.objectTransforms[o.id]
            if pose then
                o={}
                for k,v in pairs(entity) do o[k]=v end
                for k,v in pairs(pose) do o[k]=v end
                o.travelV1=nil
            end
            local xy=(o.x-x)^2+(o.y-y)^2
            local dz=o.z-z
            local d=xy+dz^2
            local include=d<=128^2
            if o.id==focus or (c and c.vehicle==o.id) then
                include,d=true,-1
                deadlines[o.id]=nil
            else
                local vehicle=o.kind=="vehicle" or o.kind=="resident_vehicle"
                local rule=vehicle and ranges.vehicle or (o.kind=="object" and ranges.object)
                local filter=vehicle and callbacks.vehicleVisibility or (o.kind=="object" and callbacks.objectVisibility)
                if rule or filter then
                    local prior=(vehicle and previous or previousObjects)[o.id]==true
                    local distance=math.sqrt(xy)
                    include=not rule or withinRange(rule,distance,prior,deadlines,o.id)
                    if include and filter then
                        include=filter(viewer,o.id,distance,dz,prior)
                        assert(type(include)=="boolean")
                    end
                    d=xy
                end
            end
            if include then
                local priority=2
                if c and c.vehicle==o.id then priority=0
                elseif o.id==focus then priority=1
                elseif seats[o.id] then
                    for _,claim in pairs(seats[o.id]) do
                        if claim.expires>nowMs then priority=1;break end
                    end
                end
                nearby[#nearby+1]={priority=priority,d=d,o=o}
            end
        end
    end
    table.sort(nearby,function(a,b)
        if a.priority~=b.priority then return a.priority<b.priority end
        return a.d<b.d or (a.d==b.d and a.o.id<b.o.id)
    end)
    local legacy,entities={},{}
    local trailers,loads,sprays
    for _,entry in ipairs(nearby) do
        local o=entry.o
        if type(o.model)=="number" then
            if #legacy<12 then legacy[#legacy+1]=record(o) end
        elseif #entities<math.min(sceneLimit,s.sceneCapacity or 12) then
            local row={}
            for k,v in pairs(o) do if k~="deadline" then row[k]=v end end
            local grip=o.carryable and o.holder and carryGrips[o.model]
            if grip then
                for k,v in pairs(grip) do row[k]=v end
            end
            if o.thrownAt then
                row.throwAge=nowMs-o.thrownAt
                row.reportLanding=o.thrower==viewer
                row.recoverLandingV1=landing.observe(o,viewer,row.throwAge)
                row.thrownAt,row.thrower=nil,nil
            end
            if o.task then
                row.duration=math.min(o.duration,o.deadline-nowMs)
                if row.duration<=0 then row.task=nil; row.target=nil; row.duration=nil end
            end
            local sceneTail
            if o.kind=="object" then
                row.stationUser,row.travelV1=nil,nil
                local m=o.travelV1
                if m then
                    -- record() is flat. These two arrays contain only the six
                    -- coordinates and angles validated by the transform APIs.
                    local curve=m.curveV1 and ',"curveV1":'..m.curveV1 or ""
                    sceneTail=string.format(',"travelV1":{"seq":%d,"age":%d,"duration":%d,"from":[%s],"to":[%s]%s}}',
                        m.seq,math.max(0,nowMs-m.start),m.duration,table.concat(m.from,","),table.concat(m.to,","),curve)
                end
                streamedObjects[o.id]=true
            end
            if o.kind=="vehicle" or o.kind=="resident_vehicle" then
                streamed[o.id]=true
                for seat,claim in pairs(seats[o.id] or {}) do
                    if type(seat)=="number" and claim.occupied and not claim.displaced and claim.expires>nowMs then
                        row.occupied=true
                        break
                    end
                end
                local linked=coupling[o.id] and api.getVehicleTrailer(o.id)
                if linked then
                    trailers=trailers or {}
                    trailers[#entities+1]=linked
                end
                local l=coupling.loads[o.id]
                if l and l.carrier==o.id then
                    loads=loads or {}
                    loads[#entities+1]=l
                elseif l then
                    row.locked=true
                end
                row.physicsToken=physicsToken(o,viewer)
                if vehicleTransfers[o.id] then row.transferPoseV1=true end
                if trajectories[o.id] or scriptedVehicles[o.id] then row.scriptedMotionV1=true end
                local spray
                sceneTail,spray=driverInput.sample(o,viewer,row)
                if spray then
                    sprays=sprays or {}
                    sprays[#entities+1]=spray
                end
                local preview=s.customPreview
                if preview and preview.vehicle==o.id and c and c.occupied and c.vehicle==o.id and c.seat==-1 then
                    row.customization=customizationList(o.customization,preview.slot,preview.item)
                    row.previewSlot,row.previewItem=preview.slot,preview.item
                end
            end
            if sceneTail then
                entities[#entities+1]=record(row):sub(1,-2)..sceneTail
            elseif row.outfitFields then
                -- Only the validated numeric fields above enter this nested object.
                row.outfitFields,row.outfitSeq=nil,nil
                entities[#entities+1]=record(row):sub(1,-2)..string.format(
                    ',"outfit_v1":{"model":"%s","seq":%u,%s}}',o.model,o.outfitSeq,o.outfitFields)
            else
                entities[#entities+1]=record(row)
            end
        end
    end
    -- Do not reveal an entity filtered by the mode or the viewer's scene cap.
    if sprays then
        for index,spray in pairs(sprays) do
            if streamed[spray.emitter] then
                entities[index]=entities[index]:sub(1,-2)..string.format(',"vehicle_spray_v1":[%u,%u,%u,%u,%u,%u]}',
                    spray.seq,350-(nowMs-spray.at),spray.kind,spray.yaw,spray.pitch,spray.emitter)
            end
        end
    end
    if trailers then
        for index,trailer in pairs(trailers) do
            if streamed[trailer] then
                entities[index]=entities[index]:sub(1,-2)..',"trailerV1":'..trailer..'}'
            end
        end
    end
    if loads then
        for index,l in pairs(loads) do
            if streamed[l.load] then
                entities[index]=entities[index]:sub(1,-2)..string.format(',"loadV1":[%d,%.6f,%.6f,%.6f]}',l.load,l.x,l.y,l.z)
            end
        end
    end
    for key in pairs(deadlines) do
        if not streamed[key] and not streamedObjects[key] then deadlines[key]=nil end
    end
    s.entityDeadlines=deadlines
    s.streamedVehicles=streamed
    s.streamedObjects=streamedObjects
    return table.concat(legacy,","),table.concat(entities,",")
end
local function sampleVisuals(id,value)
    local x,y,z,report = value:match("^(%S+) (%S+) (%S+)%s*(.*)$")
    x,y,z = tonumber(x),tonumber(y),tonumber(z)
    local s = state(id)
    local onFoot,blocked,paused,rest=report:match("^!([01])(~?)(p?)%s*(.*)$")
    s.onFoot=onFoot=="1"
    s.bridgeBlocked=blocked=="~"
    s.stationPaused=paused=="p"
    if rest then report=rest end
    local markers = {}
    s.viewPose={x,y,z,nowMs}
    if s.carryActive then s.carryPose=s.viewPose end
    if s.downed then stillDowned(id,s) end
    if s.handoff then handoff.tick(s) end
    for slot=1,markerSlots do
        local m = s.markers[slot]
        if m then
            local inside = (m.x-x)^2+(m.y-y)^2+(m.z-z)^2 <= m.r^2
            if inside ~= (s.inside[slot] or false) then
                s.inside[slot] = inside
                local fn = callbacks[inside and "markerEnter" or "markerLeave"]
                if fn then fn(id,slot) end
            end
        end
        m = s.markers[slot]
        if not m then s.inside[slot]=nil
        elseif m.label~=nil then markers[#markers+1]=record(m) end
    end
    local dialog=s.dialog
    local renderer=dialog and dialog.resource and (',"resource":'..quote(dialog.resource)..',"root":'..dialog.root..
        ',"variant":'..quote(dialog.variant)..',"page":'..dialog.page..',"pages":'..(#dialog.options>12 and math.ceil(#dialog.options/10) or 1)) or ""
    if dialog and dialog.resource and dialog.illustration then
        renderer=renderer..',"illustration":'..quote(dialog.illustration)
    end
    if dialog and dialog.resource and dialog.images then
        local images={}
        for i,key in ipairs(dialog.images) do images[i]=quote(key) end
        renderer=renderer..',"images":['..table.concat(images,",")..']'
    end
    local panel=dialog and ('{"seq":'..dialog.seq..renderer..',"title":'..dialog.title..',"items":['..table.concat(dialog.items,",")..']}') or 'null'
    local function page(u)
        return u and ('{"resource":'..quote(u.resource)..',"seq":'..u.seq..',"revision":'..u.revision..',"data":'..u.data..'}') or 'null'
    end
    local pages=s.hudPages or {}
    local extra={}
    for i=2,4 do
        if pages[i] then extra[#extra+1]=quote(tostring(i))..":"..page(pages[i]) end
    end
    local seat=playerSeat(id)
    if seat and seat.occupied and not seat.displaced and seat.seat==-1 and not objects[seat.vehicle].driven then
        local car=objects[seat.vehicle]
        car.x,car.y,car.z=x,y,z
        if coupling.loads[car.id] then coupling.follow(car.id) end
    end
    local camera=s.camera
    if camera and (camera.expires<=nowMs or not objects[camera.target] or objects[camera.target].dimension~=s.dimension or
        (viewers[camera.target] and viewers[camera.target]~=id)) then s.camera=nil; camera=nil end
    local tx,ty,tz=x,y,z
    local watching=s.spectating and visuals[s.spectating]
    if watching and watching.viewPose and nowMs-watching.viewPose[4]<8000 then
        tx,ty,tz=table.unpack(watching.viewPose)
    elseif s.spectating then api.spectatePlayer(id,nil) end
    local legacy,entities=nearbyObjects(tx,ty,tz,camera and camera.target,id)
    if callbacks.objectEnterView or callbacks.objectLeaveView then
        local before=s.inView or {}
        local after={}
        if report:sub(1,1)=="@" then
            for object in report:gmatch("%d+") do
                local key=tonumber(object)
                if s.streamedObjects[key] then after[key]=true end
            end
        else
            for key in pairs(before) do if s.streamedObjects[key] then after[key]=true end end
        end
        s.inView=after
        if callbacks.objectLeaveView then
            for key in pairs(before) do if not after[key] then callbacks.objectLeaveView(id,key) end end
        end
        if callbacks.objectEnterView then
            for key in pairs(after) do if not before[key] then callbacks.objectEnterView(id,key) end end
        end
    end
    if s.warp and s.warp.respawn then s.warp.expires=nowMs+35000
    elseif s.warp and s.warp.expires<=nowMs then s.warp=nil end
    if s.anim and s.anim.upper and s.gestureUntil and nowMs>=s.gestureUntil then s.anim=nil end
    if s.anim and s.anim.scenario and s.scenarioUntil and nowMs>=s.scenarioUntil then s.anim=nil end
    -- Use the same movement limits as the client. A late viewer must not
    -- restart a discarded activity at the player's new position.
    local origin=s.stationaryScenario
    if origin then
        if origin.station then
            station.sample(s,origin)
        elseif not s.anim or origin.seq~=s.anim.seq then
            s.stationaryScenario=nil
        elseif not s.onFoot or s.seat or s.dead or s.downed or s.spectating or s.warp or
            s.dimension~=origin.world or (x-origin[1])^2+(y-origin[2])^2>2.25 or math.abs(z-origin[3])>2 then
            s.anim,s.stationaryScenario=nil,nil
        end
    end
    local vitals={}
    for field,v in pairs(s.vitals or {}) do
        if v.expires>nowMs then vitals[#vitals+1]=quote(field)..":"..record({seq=v.seq,value=v.value})
        else s.vitals[field]=nil end
    end
    local weaponOrders={}
    local modelOrder=s.playerModel and record({key=s.playerModel,seq=s.modelRequest}) or "null"
    local texts={}
    local bars={}
    for slot=1,8 do
        if s.bars and s.bars[slot] then bars[#bars+1]=record(s.bars[slot]) end
    end
    for slot=1,16 do
        local t=s.texts and s.texts[slot]
        if t and (not t.z or (t.x-tx)^2+(t.y-ty)^2+(t.z-tz)^2<=t.distance^2) then
            texts[#texts+1]=record(t)
        end
    end
    for i,order in ipairs(s.weaponOrders or {}) do
        weaponOrders[i]=record({seq=order.seq,hash=order.hash,clip=order.clip,equip=order.equip,remove=order.remove})
    end
    local mapIcons={}
    for _,icon in pairs(s.mapIcons or {}) do
        if not icon.dimension or icon.dimension==(s.dimension or 0) then mapIcons[#mapIcons+1]=record(icon) end
    end
    for _,icon in pairs(s.mapStyles or {}) do mapIcons[#mapIcons+1]=record(icon) end
    local tagSpans={}
    for i,span in ipairs(s.tagSpans or {}) do tagSpans[i]=record(span) end
    local ctx="null"
    if vehicleKeysUsed and not capturesInput(id) then
        local target,role,position=api.getPlayerVehicleContext(id,nil,nearestVehicleKeys)
        if target then ctx=record({vehicle=target,role=role,seat=position}) end
    end
    return '{"level":'..(s.level or 0)..',"wanted":'..(s.wanted or "null")..',"ui":'..page(s.ui)..',"overlay":'..page(pages[1])..',"hudPages":{'..table.concat(extra,",")..'}'..',"dialog":'..panel..',"objects":['..legacy..'],"scene":['..entities..'],"markers":[' .. table.concat(markers,",") .. '],"animation":' .. (s.anim and record(s.anim) or "null")
        .. (s.stationaryScenario and s.stationaryScenario.station and ',"stationActive":true' or "")
        .. ',"tag":'..(s.tag and quote(s.tag) or "null")..',"tagHealth":'..tostring(s.tagHealth==nil and "null" or s.tagHealth)
        .. ',"listColor":'..(s.listColor and quote(s.listColor) or "null")..',"listModifier":'..(s.listModifier or 0)
        .. ',"mapIcons":['..table.concat(mapIcons,",")..']'
        .. ',"mapDoors":'..nearbyMapDoors(s.dimension,tx,ty,tz)
        .. objectMotion.drawbridge(id,tx,ty)
        .. ',"tagSpans":['..table.concat(tagSpans,",")..'],"meleeEnabled":'..tostring(s.meleeEnabled==true)
        .. ',"outfit":'..(s.outfit or "null")..',"playerModel":'..modelOrder..',"texts":['..table.concat(texts,",")..'],"bars":['..table.concat(bars,",")..'],"weaponOrders":['..table.concat(weaponOrders,",")..']'
        .. (callbacks.phone and (',"phoneEnabled":'..tostring(s.phoneEnabled==true)..',"phoneStatus":'..(s.phoneStatus and record(s.phoneStatus) or '{"state":"idle","display":"","seq":0}')) or "")
        .. ',"inventoryRead":'..(s.inventoryAsked and nowMs-s.inventoryAsked<=3000 and s.inventorySeq or 0)
        .. ',"reportWaypoint":'..tostring(s.reportWaypoint==true)..',"waypointWatchId":'..(s.waypointEdits and s.waypointSerial or 0)..',"showFunds":'..tostring(s.showFunds==true)..',"frozen":'..tostring(s.frozen==true or s.downed~=nil)..',"invincible":'..tostring(s.invincible==true)..',"loadout":'..(s.loadout or 0)..',"loadoutSeq":'..(s.loadoutSeq or 0)
        .. ',"vitals":{'..table.concat(vitals,",")..'}'
        .. ',"vehicleContext":'..ctx..',"environment":'..(environment() or "null")..',"warp":'..(s.warp and record(s.warp) or "null")
        .. (s.drunkLevel and ',"drunkLevelV1":'..s.drunkLevel or "")
        .. ',"stockShopsDisabled":'..tostring(s.stockShopsDisabled==true)
        .. ',"idleCameraDisabled":'..tostring(s.idleCameraDisabled==true).. ',"screenCover":'..tostring(s.cover or 0).. ',"spectating":'..(s.spectating and quote(s.spectating) or "null")..',"camera":'..(camera and record(camera) or "null")..',"seat":'..publicSeat(seat)..',"attachment":' .. (s.prop and record(s.prop) or "null") .. '}'
end

local env = {smp=api, assert=assert, error=error, ipairs=ipairs, pairs=pairs,
    tonumber=tonumber, tostring=tostring, type=type, math=math, string=string,
    table=table, utf8=utf8, select=select, next=next}
local directory = arg[1]:match("^(.*[/\\])") or "./"
-- A module is a file of the mode folder or of its subfolders: "world" or "jobs/taxi".
function api.loadModule(name)
    assert(type(name)=="string" and #name<=128, "invalid module name")
    for part in (name.."/"):gmatch("(.-)/") do
        assert(part:match("^[a-zA-Z][a-zA-Z0-9_]*$"), "invalid module name")
    end
    -- Join with the mode folder's own separator: a Windows "\\?\" path takes no "/".
    return assert(loadfile(directory..(name:gsub("/",directory:sub(-1)))..".lua","t",env))()
end
local function playerData(op,id,k,v)
    if op=="charget" or op=="charset" or op=="compare" then
        assert(type(id)=="string" and #id==32 and id:match("^[a-f0-9]+$"))
    else state(id) end
    assert(type(k)=="string" and #k<=48 and (((op=="grant" or op=="stashgrant" or op=="pay" or op=="recordchange") and #k==32 and k:match("^[0-9a-f]+$")) or k:match("^[a-z][a-z0-9_]*$")))
    local limit=(op=="compare" or op=="recordchange") and 16384 or 256
    if v~=nil then assert(type(v)=="string" and #v<=limit and utf8.len(v) and not v:find("[%c]")) end
    io.write("data ",op," ",id," ",k," ",((v or ""):gsub(".",function(c) return string.format("%02x",c:byte()) end)),"\n")
    io.flush()
    local response=assert(io.read("*l"))
    if response=="missing" then return nil end
    if response:match("^denied ") then
        return nil,(response:sub(8):gsub("%x%x",function(b) return string.char(tonumber(b,16)) end))
    end
    assert(response:match("^value "), "player data operation failed")
    return (response:sub(7):gsub("%x%x",function(b) return string.char(tonumber(b,16)) end))
end
local function storeHex(v)
    if v==nil then return "-" end
    assert(type(v)=="string" and #v<=16384 and utf8.len(v),"invalid storage value")
    return (v:gsub(".",function(c) return string.format("%02x",c:byte()) end))
end
local function storeCall(op,k,arg)
    assert(type(k)=="string" and (#k<=48 and k:match("^[a-z][a-z0-9_]*$") or (op=="keys" and k=="")))
    io.write("data ",op," - ",k=="" and "-" or k," ",arg,"\n")
    io.flush()
    local line=assert(io.read("*l"))
    if line=="missing" then return nil end
    local status,body=line:match("^(%a+) (%x*)$")
    assert(body,"server storage unavailable")
    local result=body:gsub("%x%x",function(b) return string.char(tonumber(b,16)) end)
    assert(status=="value",result)
    return result
end
local function lines(text)
    local result={}
    for line in text:gmatch("[^\n]+") do result[#result+1]=line end
    return result
end
function api.getServerData(k) return storeCall("get",k,"-:-") end
function api.setServerData(k,v) return storeCall("set",k,"-:"..storeHex(v))=="1" end
function api.compareAndSetServerData(k,previous,v) return storeCall("cas",k,storeHex(previous)..":"..storeHex(v))=="1" end
function api.listServerData(prefix) return lines(storeCall("keys",prefix or "","-")) end
function api.findCharacters(key,value,after,field)
    assert(type(value)=="string" and #value<=256 and (not after or #after==32 and after:match("^[a-f0-9]+$")))
    assert(field==nil or #field<=48 and field:match("^[a-z][a-z0-9_]*$"))
    local rows={}
    for _,line in ipairs(lines(storeCall("characters",key,storeHex(value)..":"..(after or "")..":"..(field or "")))) do
        local id,name,data=line:match("^(%x+)\t([^\t]+)\t(.*)$")
        rows[#rows+1]={id=assert(id),name=name,value=data~="" and data or nil}
    end
    return rows
end
function api.log(category,text)
    assert(type(text)=="string" and #text>0 and #text<=512 and not text:find("[%c]"))
    storeCall("log",category,storeHex(text))
end
function api.readLog(category,limit)
    assert(math.type(limit)=="integer" and limit>=0 and limit<=128)
    return lines(storeCall("readlog",category,tostring(limit)))
end
function api.getPlayerData(id,k) return playerData("get",id,k) end
function api.getModeRecord(id,key) return playerData("recordget",id,key) end
function api.changeModeRecord(id,key,previous,value,cost,commandId,payee)
    assert(type(key)=="string" and #key<=48 and key:match("^[a-z][a-z0-9_]*$"))
    for _,s in ipairs({previous,value}) do assert(type(s)=="string" and #s<=256 and utf8.len(s) and not s:find("[%c]")) end
    assert(previous~=nil and value~=nil)
    assert(math.type(cost)=="integer" and cost>=0 and cost<=1000000000)
    assert(type(commandId)=="string" and #commandId==32 and commandId:match("^[0-9a-f]+$"))
    assert(payee==nil or (type(payee)=="string" and #payee==32 and payee:match("^[0-9a-f]+$")))
    local ok,reason=playerData("recordchange",id,commandId,record({key=key,previous=previous,value=value,cost=cost,payee=payee}))
    return ok=="1",reason
end
function api.getCharacterData(id,k) return playerData("charget",id,k) end
-- Atomically compare short mode-owned records, optionally charging the actor.
function api.commitData(id,edits,cost,commandId,payee,funds,bankCredit)
    assert(type(edits)=="table" and #edits<=16 and (#edits>0 or funds and next(funds)))
    if bankCredit~=nil then
        assert(math.type(bankCredit)=="integer" and bankCredit>0 and bankCredit<=1000000000 and cost==0 and payee==nil)
    end
    assert(math.type(cost)=="integer" and cost>=0 and cost<=1000000000)
    assert(type(commandId)=="string" and #commandId==32 and commandId:match("^[0-9a-f]+$"))
    assert(payee==nil or (type(payee)=="string" and #payee==32 and payee:match("^[0-9a-f]+$")))
    local rows={}
    local function valid(v) return type(v)=="string" and #v<=256 and utf8.len(v) and not v:find("[%c]") end
    for i,e in ipairs(edits) do
        assert(e.scope=="record" or e.scope=="server" or e.scope=="character")
        assert((e.scope=="character" and type(e.character)=="string" and #e.character==32 and e.character:match("^[0-9a-f]+$"))
            or (e.scope~="character" and e.character==nil))
        assert(type(e.key)=="string" and #e.key<=48 and e.key:match("^[a-z][a-z0-9_]*$"))
        assert((e.previous==nil or valid(e.previous)) and valid(e.value))
        rows[i]=record({scope=e.scope,character=e.character,key=e.key,previous=e.previous,value=e.value})
    end
    local required=0
    for who,minimum in pairs(funds or {}) do
        assert(type(who)=="string" and #who==32 and who:match("^[0-9a-f]+$"))
        assert(math.type(minimum)=="integer" and minimum>=0 and minimum<=1000000000)
        required=required+1
    end
    assert(required<=2)
    local payload='{"edits":['..table.concat(rows,",")..'],"cost":'..cost..(payee and ',"payee":'..quote(payee) or '')
        ..(funds and ',"funds":'..record(funds) or '')..(bankCredit and ',"bank_credit":'..bankCredit or '')..'}'
    local ok,reason=playerData("recordchange",id,commandId,payload)
    return ok=="1",reason
end
function api.setCharacterData(id,k,v) playerData("charset",id,k,v) end
function api.compareAndSetCharacterData(edits)
    assert(type(edits)=="table" and #edits>=1 and #edits<=8)
    local rows={}
    for i,e in ipairs(edits) do
        assert(type(e.character)=="string" and #e.character==32 and e.character:match("^[a-f0-9]+$"))
        assert(type(e.key)=="string" and #e.key<=48 and e.key:match("^[a-z][a-z0-9_]*$"))
        local function valid(s) return type(s)=="string" and #s<=256 and utf8.len(s) and not s:find("[%c]") end
        assert(valid(e.value) and (e.previous==nil or valid(e.previous)))
        rows[i]=record({character=e.character,key=e.key,previous=e.previous,value=e.value})
    end
    local ok,reason=playerData("compare",edits[1].character,edits[1].key,"["..table.concat(rows,",").."]")
    return ok=="1",reason
end
function api.getPlayerMoney(id,stash) return tonumber((playerData(stash and "stashbalance" or "balance",id,"wallet"))) end
local function changeMoney(id,amount,commandId,stash,sign)
    assert(math.type(amount)=="integer" and amount>0 and amount<=1000000000)
    assert(stash==nil or type(stash)=="boolean")
    assert(type(commandId)=="string" and #commandId==32 and commandId:match("^[0-9a-f]+$"))
    local result,reason=playerData(stash and "stashgrant" or "grant",id,commandId,tostring(sign*amount))
    return tonumber(result),reason
end
function api.transferPlayerCash(id,target,amount,key)
    state(target)
    assert(math.type(amount)=="integer" and amount>0 and amount<=1000000000)
    assert(type(key)=="string" and #key==32 and key:match("^[0-9a-f]+$"))
    local result,reason=playerData("pay",id,key,target.." "..tostring(amount))
    return tonumber(result),reason
end
function api.givePlayerMoney(id,amount,key,stash) return changeMoney(id,amount,key,stash,1) end
function api.takePlayerMoney(id,amount,key,stash) return changeMoney(id,amount,key,stash,-1) end
function api.setPlayerData(id,k,v) playerData("set",id,k,v) end
-- Only the current driver or the host of a parked vehicle can publish damage.
-- Keep losses on the vehicle. A fresh local instance starts undamaged and must
-- never erase a broken component while it is applying the first snapshot.
local function acceptVehicleDamage(car,id,token,a,b,doors,opened,revision,dead)
    local driver=occupiedDriver(car.id)
    local authority=driver or physics[car.id]
    if not authority or authority.player~=id or authority.token~=token or authority.expires<=nowMs
        or (not driver and (not coupling.allows(car,id) or physics[car.id]~=authority))
        or vehicleTransfers[car.id] or (not driver and (hasDriver(car.id) or scriptedVehicles[car.id] or not physicsViewer(id,car))) then return end
    if (revision or 0)~=(car.repairRevision or 0) then return end
    -- The incumbent is still the physical driver until the challenger occupies the seat.
    -- Its final death observation can cancel the handover, but it no longer controls damage.
    if driver and driver.displaced and not (dead and revision~=nil) then return end
    if dead and revision~=nil and not car.destroyed then
        car.destroyed,car.engineOn=true,false
        coupling.clear(car.id)
        driverInput.clear(driver)
        cancelPendingSeats(car.id)
        -- Do not replay an old NPC boarding or driving order to a viewer streaming in after the wreck.
        for _,ped in pairs(objects) do
            if ped.target==car.id and (ped.task=="enter" or ped.task=="drive" or ped.task=="wander") then
                ped.task,ped.target=nil,nil
            end
        end
    end
    local oldA,oldB=car.damageA or 0,car.damageB or 0
    local newA=math.max(oldA & 1023,a & 1023) | (math.max(oldA >> 10,a >> 10) << 10)
    local newB=math.max(oldB & 8191,b & 8191) | ((oldB | b) & ~8191)
    if newA~=0 then car.damageA=newA end
    if newB~=0 then car.damageB=newB end

    local previous=damageSources[car.id]
    local same=previous and previous.id==id and previous.token==token
    for door=0,5 do
        local bit=1<<door
        if (doors & bit)~=0 and (newB & (bit<<13))==0 then
            local open=(opened & bit)~=0
            local phase=api.getVehicleDoorAngle(car.id,door)
            local observed=((car.doorObserved or 0) & bit)~=0
            local changed=same and (previous.doors & bit)~=0 and ((previous.opened ~ opened) & bit)~=0
            if (phase==nil and open) or (observed and changed and (phase==1)~=open) then
                api.setVehicleDoorAngle(car.id,door,open and 1 or 0)
                car.doorObserved=(car.doorObserved or 0) | bit
            end
        end
    end
    damageSources[car.id]={id=id,token=token,doors=doors,opened=opened,repairCapable=revision~=nil}
    return true
end

-- Track cumulative rotation, ignoring suspension jitter and the +/-180 degree seam.
local function vehicleTurning(grant,rx,ry,rz)
    if not grant.turnX then
        grant.turnX,grant.turnY,grant.turnZ=rx,ry,rz
    elseif math.abs((rx-grant.turnX+180)%360-180)>.5 or
           math.abs((ry-grant.turnY+180)%360-180)>.5 or math.abs((rz-grant.turnZ+180)%360-180)>.5 then
        grant.turnX,grant.turnY,grant.turnZ,grant.turnAt=rx,ry,rz,nowMs
    end
    return grant.turnAt~=nil and nowMs-grant.turnAt<350
end

-- A brace has hand positions only. Match the same forward cone and slow
-- vehicle criteria as the client, restricted to the actor's current leases.
-- Ambiguity is a reason to suppress attribution, never to pick the first ID.
do
    local function available(car)
        local v=car.id
        if car.kind~="vehicle" or car.destroyed or vehicleTransfers[v] or scriptedVehicles[v]
            or coupling[v] or coupling.loads[v] then return false end
        for _,seat in pairs(seats[v] or {}) do
            if seat.expires>nowMs then return false end
        end
        return true
    end
    local function up(car)
        return math.cos(math.rad(car.rx))*math.cos(math.rad(car.ry))
    end
    function api.getVehicleRotation(id)
        local car=vehicle(id)
        advanceVehicle(car)
        return car.rx,car.ry,car.rz
    end
    function api.isVehicleOverturned(id)
        local car=vehicle(id)
        advanceVehicle(car)
        return up(car)<=.35
    end
    function api.flipVehicle(id)
        local car=vehicle(id)
        local grant=physics[id]
        if not available(car) or not car.stopped or up(car)>.35 or not grant or not grant.reported or
            grant.expires<=nowMs or nowMs<grant.sample or nowMs-grant.sample>=400 or grant.push or
            not physicsViewer(grant.player,car) then return false end
        -- Use the normal transfer barrier to reject old physics packets.
        api.transferVehicle(id,car.dimension or 0,car.x,car.y,car.z,car.rz)
        if callbacks.vehicleFlipped then callbacks.vehicleFlipped(id,"script") end
        return true
    end
    local function observeFlip(car,grant)
        if not available(car) then grant.tipped=nil;return end
        if not car.stopped then return end
        local vertical=up(car)
        if vertical<=.35 then grant.tipped=true
        elseif grant.tipped and vertical>=.85 then
            grant.tipped=nil
            callbacks.vehicleFlipped(car.id,"physics")
        end
    end
    function physics.pushEnabled()
        return (callbacks.vehiclePushStart or callbacks.vehiclePushEnd or callbacks.canPushVehicle or callbacks.vehicleFlipped)~=nil
    end
    local function finish(id,s)
        local p=s.push
        if not p then return end
        s.push,p.grant.push=nil,nil
        if callbacks.vehiclePushEnd then callbacks.vehiclePushEnd(id,p.car.id) end
    end
    local function near(p,x,y,z)
        local dx,dy=x-p.x,y-p.y
        local d,forward=dx*dx+dy*dy,dx*p.fx+dy*p.fy
        return math.abs(z-p.z)<1.9 and d<=4.2^2 and forward>.6 and forward*forward>.40*d
    end
    local function candidate(id,s,p)
        if not locomotion.active[id] or not locomotion.active[id].brace or not s.onFoot or s.seat
            or s.dead or s.downed or s.warp or s.stationPaused or capturesInput(id) then return end
        local selected
        for v in pairs(s.streamedVehicles or {}) do
            local car,grant=objects[v],physics[v]
            if car and grant and grant.player==id and grant.expires>nowMs and available(car)
                and physicsViewer(id,car) and near(p,car.x,car.y,car.z) then
                if selected then return end
                selected=car
            end
        end
        return selected
    end
    local function approve(id,s,p,x,y,z,speed)
        if speed>=3 or not near(p,x,y,z) then p.lost=true;return true end
        local car=p.car
        local v=car.id
        if physics[v]~=p.grant then return false end
        if not s.push and callbacks.canPushVehicle then
            local allowed=callbacks.canPushVehicle(id,v)
            -- The callback may have removed, moved or reserved the car.
            if physics[v]~=p.grant or candidate(id,s,p)~=car then return false end
            if allowed==false then
                physics[v],vehicleTransfers[v]=nil,nowMs+1200
                return false
            end
        end
        p.accepted=true
        return true
    end
    function physics.apply(id,s,value,target)
        for line in value:gmatch("([^;]+);") do
            local v,key,x,y,z,rx,ry,rz,speed=line:match("^(%d+) (%d+) (%S+) (%S+) (%S+) (%S+) (%S+) (%S+) (%S+)$")
            v=tonumber(v)
            local grant=physics[v]
            local car=objects[v]
            if grant and grant.player==id and grant.token==tonumber(key) and nowMs<grant.expires and
                    s.streamedVehicles and s.streamedVehicles[v] and car and not hasDriver(v) and
                    not scriptedVehicles[v] and physicsViewer(id,car) and coupling.allows(car,id) and physics[v]==grant then
                x,y,z,rx,ry,rz,speed=tonumber(x),tonumber(y),tonumber(z),tonumber(rx),tonumber(ry),tonumber(rz),tonumber(speed)
                local elapsed=nowMs-grant.sample
                local change=(x-car.x)^2+(y-car.y)^2+(z-car.z)^2
                local pair=coupling[v]
                local truck=pair and pair.trailer==v and objects[pair.truck]
                if elapsed>=65 and change<=(1+math.min(elapsed,600)*.25)^2 and
                    (not truck or (x-truck.x)^2+(y-truck.y)^2+(z-truck.z)^2<=32^2) and
                    (not target or target.car~=car or approve(id,s,target,x,y,z,speed)) then
                    grant.expires,grant.sample,grant.reported,grant.speed=nowMs+1600,nowMs,true,speed
                    if not car.anchored then car.bx,car.by,car.bz=car.x,car.y,car.z;car.anchored=true end
                    car.x,car.y,car.z=x,y,z
                    car.rx,car.ry,car.rz=rx,ry,rz
                    local turning=vehicleTurning(grant,rx,ry,rz)
                    car.driven,car.stopped=true,speed<.12 and not turning
                    car.poseSampleMs=nowMs%0x40000000
                    if coupling.loads[v] then coupling.follow(v) end
                    if callbacks.vehicleFlipped then observeFlip(car,grant) end
                end
            end
        end
    end
    function physics.updatePush(id,brace,fx,fy,x,y,z)
        local s=visuals[id]
        if not s then return end
        local reports=s.braceReports
        s.braceReports=nil
        if not brace then finish(id,s);return end
        local p={fx=fx,fy=fy,x=x,y=y,z=z}
        p.car=candidate(id,s,p)
        p.grant=p.car and physics[p.car.id]
        if s.push and s.push.grant~=p.grant then finish(id,s) end
        if reports then physics.apply(id,s,reports,p) end
        if p.accepted and physics[p.car.id]==p.grant and candidate(id,s,p)==p.car then
            local first=not s.push
            s.push,p.grant.push,p.at=p,true,nowMs
            if first and callbacks.vehiclePushStart then callbacks.vehiclePushStart(id,p.car.id) end
        elseif s.push and (p.lost or physics[s.push.car.id]~=s.push.grant or nowMs-s.push.at>=400) then
            finish(id,s)
        end
    end
end

-- Install all API functions before mode initialization, including rotation and recovery.
assert(loadfile(arg[1], "t", env))()
keyRegistrationClosed=true
assert(callbacks.spawn, "missing spawn handler")
local function dispatch(event, id, value)
    if event=="locomotion" then return locomotion.accept(id,value) end
    if event=="worldexit" or event=="leave" or event=="join" or event=="spawn" then locomotion.clear(id) end
    if event=="drawbridge" then return objectMotion.reportBridge(id,value) end
    if event=="bridgepause" then objectMotion.dropOperator(id);return "" end
    if event=="worldexit" or event=="leave" or event=="join" then objectMotion.dropOperator(id,true) end
    if event=="scenecapacity" then
        state(id).sceneCapacity=assert(tonumber(value))
        return ""
    end
    if event=="carry" then return interactWithObject(id,value) end
    if event=="initialdata" then return record(initialPlayerData) end
    if event=="environment" then return environment() or "null" end
    if event=="weatherfeed" then return weatherFeed and weatherFeed.config or "" end
    if event=="weatherreport" then
        local code,at=value:match("^(%d+) (%d+)$")
        weatherFeed.handler(assert(tonumber(code)),assert(tonumber(at)))
        return ""
    end
    if event=="vitalsample" then
        local hp,armour,killer,weapon,pose=value:match("^(%S+) (%S+) (%S+) (%d+)%s*(.*)$")
        local s=state(id)
        local order=s.vitals and s.vitals.health
        if order and order.value==s.health and tonumber(hp) and tonumber(hp)~=s.health then
            -- The actor reached this order before a subsequent change in health.
            s.vitals.health=nil
        end
        s.health,s.armour=tonumber(hp),tonumber(armour)
        if s.armour and s.armour>100 then s.armour=nil end
        if s.health==0 and not s.dead then
            s.dead=true
            locomotion.clear(id)
            s.drunkLevel=nil
            station.release(s)
            s.vitals=nil
            releaseSeat(id,false,"death")
            if callbacks.death then callbacks.death(id,killer~="-" and killer or nil,tonumber(weapon)~=0 and tonumber(weapon) or nil) end
            if (s.respawnDelay or 0)>0 then
                local point={}
                for v in pose:gmatch("%S+") do point[#point+1]=tonumber(v) end
                if point[4]^2+point[5]^2<.0001 then point[4],point[5]=0,1 end
                s.downed={point=point,start=nowMs,deadline=nowMs+s.respawnDelay}
                placeAfterDeath(id,s,point,false)
                s.warp.downed=true
            elseif callbacks.respawn then
                placeAfterDeath(id,s,callbacks.respawn(id),false)
            end
        elseif s.health and s.health>0 and s.dead and not s.downed then
            s.dead=false
        end
        return ""
    end
    if event=="shothit" then
        -- A shooter's hit on a running victim: only the health order. The victim's game
        -- plays an ordinary death at zero and reports it, so death and respawn keep their path.
        local damage=value:match("^%S+ (%d+) %d+")
        local s=state(id)
        if not damage or s.dead or s.invincible or s.spectating or s.warp or not s.health or s.health<=0 then return "" end
        local previous=s.vitals and s.vitals.health
        local hp=previous and previous.expires>nowMs and previous.value or s.health
        hp=math.max(0,math.floor(hp)-tonumber(damage))
        vitalOrder(id,"health",hp,65535)
        return tostring(hp)
    end
    if event=="pausedamage" then
        local source,damage,weapon,pose=value:match("^(%S+) (%d+) (%d+) (.+)$")
        local s=state(id)
        if s.dead or s.invincible or s.spectating or s.warp or not s.health or s.health<=0 then return "" end
        local previous=s.vitals and s.vitals.health
        local hp=previous and previous.expires>nowMs and previous.value or s.health
        hp=math.max(0,math.floor(hp)-tonumber(damage))
        vitalOrder(id,"health",hp,65535)
        local orders=s.vitals
        dispatch("vitalsample",id,("%d %s %s %s %s"):format(hp,s.armour or "-",source,weapon,pose))
        if hp==0 then
            if s.warp and s.warp.respawn and not s.warp.downed then s.warp.revive=true
            else s.vitals=orders end
        end
        return tostring(hp)
    end
    if event=="impactdamage" then
        local s,v=state(id),state(value)
        local c=playerSeat(id)
        if not callbacks.pausedVehicleImpact or not c or not c.occupied or c.seat~=-1 or c.exiting or c.displaced
            or capturesInput(id) or v.invincible or v.dead or v.warp or v.spectating or playerSeat(value)
            or v.dimension~=s.dimension or not v.viewPose then return "0" end
        local history=c.impactPath or {}
        local p=v.viewPose
        local car=objects[c.vehicle]
        if not car or math.abs(car.z-p[3])>2.5 or (car.x-p[1])^2+(car.y-p[2])^2>15^2 then return "0" end
        if c.lastImpact and c.lastImpact[value] then return "0" end
        for i=#history,2,-1 do
            local a,b=history[i-1],history[i]
            local dx,dy,dz=b[1]-a[1],b[2]-a[2],b[3]-a[3]
            local len=dx*dx+dy*dy+dz*dz
            local dt=b[4]-a[4]
            if nowMs-b[4]<=350 and nowMs-a[4]<=900 and dt>0 and dt<=600 and len>0 then
                local u=math.max(0,math.min(1,((p[1]-a[1])*dx+(p[2]-a[2])*dy+(p[3]-a[3])*dz)/len))
                local z=a[3]+u*dz-p[3]
                local speed=1000*math.sqrt(len)/dt
                if speed>=2 and speed<=200 and math.abs(z)<=2.0 and
                   (a[1]+u*dx-p[1])^2+(a[2]+u*dy-p[2])^2<=4.0^2 then
                    c.lastImpact=c.lastImpact or {}
                    c.lastImpact[value]={p[1],p[2],nowMs}
                    local amount=callbacks.pausedVehicleImpact(id,value,c.vehicle,speed)
                    assert(math.type(amount)=="integer" and amount>=0 and amount<=1000,"invalid impact damage")
                    return tostring(amount)
                end
            end
        end
        return "0"
    end
    if event=="damageObserved" then
        if not callbacks.damageObserved then return "" end
        local bone,dead,source=value:match("^(%d+) (%a+) (%S+)$")
        callbacks.damageObserved(id,tonumber(bone),dead=="true",source~="-" and source or nil)
        return ""
    end
    if event=="grapplerequest" then
        local target,move,ad,ac,vd,vc,elapsed=value:match("^(%S+) (%S+) (%d+) (%d+) (%d+) (%d+) (%d+)$")
        local a,v=visuals[id],visuals[target]
        if not a or not v or not a.meleeEnabled or not v.meleeEnabled or a.invincible or v.invincible
            or a.dimension~=v.dimension or a.warp or v.warp or capturesInput(id) or capturesInput(target)
            or playerSeat(id) or playerSeat(target) then return "0" end
        if callbacks.meleeMove and callbacks.meleeMove(id,target,move,tonumber(ad),tonumber(ac),tonumber(vd),tonumber(vc),tonumber(elapsed))==false then return "0" end
        return "1"
    end
    if event=="meleedamage" then
        local attacker,victim=visuals[id],visuals[value]
        if not attacker or not attacker.meleeEnabled or not victim or victim.invincible or victim.spectating
            or victim.warp or attacker.warp or attacker.dimension~=victim.dimension or capturesInput(id) then return "0" end
        return tostring(attacker.meleeDamage or 0)
    end
    if event=="shotdamage" then
        local s=state(id)
        return tostring(s.shotDamage and s.shotDamage[tonumber(value)] or defaultShotDamage)
    end
    if event=="inputanchor" then
        local s=state(id)
        if not capturesInput(id) then return "" end
        local p=s.viewPose
        if not p then return "blocked" end
        local c=playerSeat(id)
        local vehicle=c and c.occupied and c.seat>=0 and objects[c.vehicle]
        if vehicle then return string.format("%.17g %.17g %.17g",vehicle.x,vehicle.y,vehicle.z) end
        return string.format("%.17g %.17g %.17g",p[1],p[2],p[3])
    end
    if event=="customapplied" then
        local car,slot,item=value:match("^(%d+) (%d+) (%d+)$")
        local p=state(id).customPreview
        local driven,seat=api.getPlayerVehicle(id)
        if p and p.vehicle==tonumber(car) and driven==p.vehicle and seat==-1
            and p.slot==tonumber(slot) and p.item==tonumber(item) then p.applied=true end
        return ""
    end
    if event=="vehicleparts" then
        local s=state(id)
        local p=s.viewPose
        if not p or nowMs-p[4]>1200 or s.spectating then return "" end
        for v,model,doors,opened,indicators,token,a,b,rev,dead,glass,components,fragments,shape,panels,marks,panes in value:gmatch("(%d+) (0x%x+) (%d+) (%d+) (%d+) (%d+) (%d+) (%d+) ?(%d*) ?(%d*) ?(%d*) ?(%x*) ?(%d*) ?(%x*) ?(%x*) ?(%x*) ?(%x*);") do
            local carID=tonumber(v)
            local car=objects[carID]
            local driver=occupiedDriver(carID)
            if car and s.streamedVehicles and s.streamedVehicles[carID] and car.dimension==s.dimension and
                (not viewers[carID] or viewers[carID]==id) and reportsVehicleModel(car,model) then
                local old=vehicleParts[carID]
                local d=(car.x-p[1])^2+(car.y-p[2])^2+(car.z-p[3])^2
                local owner=physics[carID]
                local authorized=token~="0" and acceptVehicleDamage(car,id,tonumber(token),tonumber(a),tonumber(b),
                    tonumber(doors),tonumber(opened),tonumber(rev),dead=="1")
                if authorized and car.resolve and model:sub(3,10)~="00000000" then resolvedVehicleModels[carID]=model end
                if authorized and tonumber(glass) and tonumber(glass)>0 then
                    car.glassV1=(car.glassV1 or 0)|tonumber(glass)
                end
                if authorized and fragments~="" then car.fragmentsV1=(car.fragmentsV1 or 0)|tonumber(fragments) end
                if authorized and panes~="" and panes~=car.paneFracturesV1 then
                    car.paneFracturesV1=mergePaneFractures(car.paneFracturesV1,panes) or car.paneFracturesV1
                end
                if authorized and marks~="" and marks~=car.impactMarksV1 and validImpactMarks(marks,true) then
                    car.impactMarksV1=mergeImpactMarks(car.impactMarksV1,marks)
                end
                if authorized and shape~="" and (shape~=car.deformationV1 or panels~="" and panels~=car.panelPointsV1) then
                    local groups=validDeformation(shape)
                    if groups and (panels=="" or validDeformation(panels,groups)) then
                        car.deformationV1=shape
                        car.panelPointsV1=panels~="" and panels or nil
                    end
                end
                if authorized and components~="" and components~=car.componentsV1 then
                    local combined=decodeComponentDamage(car.componentsV1)
                    local count=0
                    for _ in pairs(combined) do count=count+1 end
                    for key,amount in pairs(decodeComponentDamage(components)) do
                        if combined[key] then combined[key]=math.max(combined[key],amount)
                        elseif count<128 then combined[key]=amount;count=count+1 end
                    end
                    car.componentsV1=encodeComponentDamage(combined)
                end
                local eligible=(driver and driver.player==id and not driver.displaced) or
                    (not driver and d<=8^2 and (not old or old.untilTime<=nowMs or old.reporter==id or
                        (owner and owner.player==id and owner.expires>nowMs)))
                if eligible and (token=="0" or authorized) then
                    vehicleParts[carID]={model=model,doors=tonumber(doors),openDoors=tonumber(opened),
                        indicators=tonumber(indicators),reporter=id,untilTime=nowMs+2600}
                end
            end
        end
        return ""
    end
    if event=="vehiclelooks" then
        local s=state(id)
        local p=s.viewPose
        if not p or nowMs-p[4]>1200 then return "" end
        for v,model,look in value:gmatch("(%d+) (0x%x+) ([%x:]+);") do
            local car=objects[tonumber(v)]
            -- The first look stays: every later client creates the car from it.
            if car and car.kind=="vehicle" and not car.look and s.streamedVehicles and s.streamedVehicles[car.id] and
                car.dimension==s.dimension and (not viewers[car.id] or viewers[car.id]==id) and
                reportsVehicleModel(car,model) then car.look=look end
        end
        return ""
    end
    if event=="vehiclearrival" then
        local s=state(id)
        local a=s.vehicleArrival
        local c=playerSeat(id)
        if a and a.untilTime>=nowMs and c and c.occupied and c.vehicle==a.vehicle and c.token==a.token then
            local x,y,z=value:match("^(%S+) (%S+) (%S+)$")
            if (a.x-tonumber(x))^2+(a.y-tonumber(y))^2+(a.z-tonumber(z))^2<=5^2 then
                s.vehicleArrival=nil
                return "ok"
            end
        end
        return ""
    end
    if event=="vehiclepose" then
        -- Empty means a reliable player-only pose from a seated driver.
        if value=="" then
            local seat=state(id).seat
            driverInput.coast(seat)
            if seat then seat.spray=nil end
            return ""
        end
        if capturesInput(id) then driverInput.clear(state(id).seat);return "" end
        -- Only a full pose carries an air bit, optional velocity and input
        -- suffixes. Compact transforms never renew or release these inputs.
        local v,x,y,z,rx,ry,rz,air,motion=value:match("^(%d+) (%S+) (%S+) (%S+) (%S+) (%S+) (%S+) ?([01]?)(.*)$")
        local mvx,mvy,mvz,hornToken,pedalToken,pedalMode
        local sprayToken,sprayKind,yaw,pitch
        if air and air~="" and motion:find(" spray=",1,true) then
            local prefix,token,kind,y,p=motion:match("^(.*) spray=(%d+):([12]):(%d+):(%d+)$")
            if not token then return "" end
            motion,sprayToken,sprayKind,yaw,pitch=prefix,tonumber(token),tonumber(kind),tonumber(y),tonumber(p)
            if yaw>3600 or pitch>1800 or (sprayKind==2 and (yaw~=1800 or pitch~=900)) then return "" end
        end
        if air and air~="" and motion:find(" pedal=",1,true) then
            local prefix,token,mode=motion:match("^(.*) pedal=(%d+):([12])$")
            if not token then return "" end
            motion,pedalToken,pedalMode=prefix,tonumber(token),tonumber(mode)
        end
        if air and air~="" and motion:find(" horn=",1,true) then
            local velocity,token=motion:match("^(.*) horn=(%d+)$")
            if not token then return "" end
            motion,hornToken=velocity,tonumber(token)
        end
        if motion then mvx,mvy,mvz=motion:match("^ (%S+) (%S+) (%S+)$") end
        if motion and motion~="" and not mvx then return "" end
        local c=playerSeat(id)
        if c and c.occupied and not c.displaced and c.seat==-1 and c.vehicle==tonumber(v) then
            if not c.exiting then c.expires=nowMs+8000 end
            local car=objects[c.vehicle]
            -- Check before accepting the first pose after a scripted move
            -- or a transfer. That pose can retire the server's motion order.
            local allowed=(hornToken==c.token or pedalToken==c.token or sprayToken==c.token) and driverInput.allowed(car,c)
            local held=allowed and hornToken==c.token
            local pedalling=allowed and pedalToken==c.token and driverInput.bicycle(car)
            local hold=vehicleTransfers[c.vehicle]
            if hold then
                if nowMs<hold or (tonumber(x)-car.x)^2+(tonumber(y)-car.y)^2+(tonumber(z)-car.z)^2>3^2 then return "" end
                vehicleTransfers[c.vehicle]=nil
                c.motionAt=nil
            end
            trajectories[c.vehicle],physics[c.vehicle],scriptedVehicles[c.vehicle]=nil,nil,nil
            objectMotion.pending[c.vehicle]=nil
            if not car.anchored then car.bx,car.by,car.bz=car.x,car.y,car.z; car.anchored=true end
            car.x,car.y,car.z=number(tonumber(x),100000),number(tonumber(y),100000),number(tonumber(z),100000)
            car.rx,car.ry,car.rz=number(tonumber(rx),360),number(tonumber(ry),360),number(tonumber(rz),360)
            if air~="" then
                car.airborne=air=="1" or nil
                if mvx then
                    car.mvx,car.mvy,car.mvz=number(tonumber(mvx),200),number(tonumber(mvy),200),number(tonumber(mvz),200)
                else car.mvx,car.mvy,car.mvz=nil,nil,nil end
                c.velocityAt=mvx and nowMs or nil
                if held then
                    driverInput.sequence=driverInput.sequence%0xffffffff+1
                    c.hornAt,c.hornSequence=nowMs,driverInput.sequence
                elseif c.hornAt then c.hornAt,c.hornSequence=nil,nil end
                if allowed and not car.airborne and sprayToken==c.token then driverInput.setSpray(car,c,sprayKind,yaw,pitch)
                else c.spray=nil end
            end
            if callbacks.pausedVehicleImpact then
                local path=c.impactPath or {}
                if not path[#path] or nowMs-path[#path][4]>=60 then
                    while path[1] and (nowMs-path[1][4]>950 or #path>=16) do table.remove(path,1) end
                    path[#path+1]={car.x,car.y,car.z,nowMs}
                    c.impactPath=path
                end
                for who,hit in pairs(c.lastImpact or {}) do
                    if nowMs-hit[3]>1200 and (car.x-hit[1])^2+(car.y-hit[2])^2>10^2 then c.lastImpact[who]=nil end
                end
            end
            car.driven=true
            -- The driver's pose contains rotation and position, but no speed. Publish
            -- a stop only after repeated samples stay within normal suspension jitter.
            if not c.motionAt or nowMs-c.lastVehiclePose>1000 or
                    (car.x-c.motionX)^2+(car.y-c.motionY)^2+(car.z-c.motionZ)^2>.04^2 then
                c.motionX,c.motionY,c.motionZ,c.motionAt=car.x,car.y,car.z,nowMs
            end
            c.lastVehiclePose=nowMs
            car.poseSampleMs=nowMs%0x40000000
            local turning=vehicleTurning(c,car.rx,car.ry,car.rz)
            car.stopped=nowMs-c.motionAt>=350 and not turning
            if coupling.loads[car.id] then coupling.follow(car.id) end
            if air~="" then
                if pedalling and not car.stopped then c.pedalAt,c.pedalMode=nowMs,pedalMode
                else driverInput.coast(c) end
            end
        end
        return ""
    end
    if event=="bracephysics" then
        -- One batch per full pose. The next batch replaces a rejected pose,
        -- even when empty. Only the matching locomotion sample may apply it.
        local s=state(id)
        s.braceReports=value
        if value~="" then s.physicsSeen=nowMs end
        return ""
    end
    if event=="physics" then
        local s=state(id)
        s.physicsSeen,s.braceReports=nowMs,nil
        physics.apply(id,s,value)
        return ""
    end
    if event=="seat" then return seatEvent(id,value) end
    if event=="seatcheck" then
        local s=state(id)
        driverInput.clear(s.seat)
        if value=="pause" then
            s.stationPaused=true
            station.release(s)
            -- Preserve the latest pending state while a live frontend suspends
            -- native frames. Superseded orders retain their usual sequence rules.
            if s.warp and s.warp.expires>nowMs then s.warp.expires=nowMs+35000 end
            for _,v in pairs(s.vitals or {}) do
                if v.expires>nowMs then v.expires=nowMs+10000 end
            end
            if s.viewPose then s.viewPose[4],s.viewPose.pending=nowMs,true end
        end
        local c=playerSeat(id)
        local anchor=s.pausedPassenger
        if value~="pause" then s.pausedPassenger=nil end
        if (value=="pause" or value=="resume") and c and c.occupied and c.seat>=0 and not c.exiting and not c.displaced then
            local car=objects[c.vehicle]
            if car and car.dimension==s.dimension then
                advanceVehicle(car)
                c.expires=nowMs+8000
                s.viewPose={car.x,car.y,car.z,nowMs}
                if value=="pause" then s.pausedPassenger={car.x,car.y,car.z,dimension=s.dimension} end
                return ("%g %g %g"):format(car.x,car.y,car.z)
            end
        end
        if anchor and not c then
            s.pausedPassenger=nil
            if anchor.dimension==s.dimension and not s.warp and not s.dead and not s.spectating then
                orderPosition(id,anchor[1],anchor[2],anchor[3],nil,nil,true)
            end
        end
        return ""
    end
    if event=="unseat" then releaseSeat(id); return "" end
    if event=="respawnretry" then
        local s=state(id)
        local t=s.lastRespawn
        if s.warp or not t or t.seq~=tonumber(value) then return "" end
        orderPosition(id,t.x,t.y,t.z,t.fx,t.fy,true)
        s.warp.respawn=true
        s.warp.restore=true
        return "ok"
    end
    if event=="restorepose" then
        -- The title moved the actor further than the server accepts. Send it back to the
        -- last accepted pose; mode orders, death and spectating keep their own flow.
        local s=state(id)
        local x,y,z=value:match("^(%S+) (%S+) (%S+)$")
        x,y,z=tonumber(x),tonumber(y),tonumber(z)
        if not (x and y and z) or s.warp or s.dead or s.downed or s.spectating then return "" end
        orderPosition(id,x,y,z,nil,nil,true)
        return "ok"
    end
    if event=="warpdone" then
        local s=state(id)
        if not s.warp or s.warp.seq~=tonumber(value) or s.warp.expires<=nowMs then return "" end
        if s.warp.respawn then s.lastRespawn=s.warp end
        s.warp=nil
        return "ok"
    end
    if event=="worldexit" then
        resetStream(id)
        local s=state(id)
        station.release(s)
        s.carryActive,s.carryPose=nil,nil
        s.drunkLevel=nil
        s.pausedPassenger=nil
        s.warp,s.health,s.armour,s.vitals,s.dead,s.lastRespawn,s.downed=nil,nil,nil,nil,nil,nil,nil
        releaseSeat(id,false,"despawn")
        local ok,err=pcall(function() if callbacks.despawn then callbacks.despawn(id) end end)
        s.drunkLevel=nil
        releaseVoice(id)
        clearPlayerEntities(id)
        if not ok then error(err) end
        return ""
    end
    if event=="activity" then
        local paused,stamp=value:match("^(%a+) (%d+)$")
        if carryTransfers then
            local s=state(id)
            s.carryActive=paused=="false"
            -- A paused frontend can keep refreshing viewPose without live movement.
            if not s.carryActive then
                handoff.cancel(s)
                s.carryPose,s.landingSession=nil,nil
            end
        end
        if callbacks.activity then callbacks.activity(id,paused=="true",assert(tonumber(stamp))) end
        return ""
    end
    if event=="progress" then
        local before,after=value:match("^(%d+) (%d+)$")
        state(id).playSeconds=tonumber(after)
        local credit,message=callbacks.progress(id,tonumber(before),tonumber(after))
        assert(math.type(credit)=="integer" and credit>=0 and credit<=1000000000)
        return credit..(message and " "..uiText(message) or "")
    end
    if event == "automatic" then return automaticName end
    if event == "accountform" then return record(accountForm) end
    if event=="channels" then
        -- Voice fades out at the radius where a player leaves the stream; 0 keeps the host default.
        return ("%s %s %g"):format(chatText and "1" or "0",chatVoice and "1" or "0",ranges.player and ranges.player[2] or 0)
    end
    if event=="openingfunds" then return openingFunds or "" end
    if event=="waypoint" then
        if callbacks.waypoint and state(id).reportWaypoint then
            local x,y,z=value:match("^(%S+) (%S+) (%S+)$")
            callbacks.waypoint(id,tonumber(x),tonumber(y),tonumber(z))
        end
        return ""
    end
    if event=="waypointcommands" then
        local names={}
        for name in pairs(waypointCommands) do names[#names+1]=name end
        table.sort(names)
        return table.concat(names," ")
    end
    if event=="keys" or event=="driverkeys" or event=="vehiclekeys" then
        local keys={}
        local scope=({keys="global",driverkeys="driver",vehiclekeys="vehicle"})[event]
        for key in pairs(keyHandlers) do
            if keyScopes[key]==scope then keys[#keys+1]=key end
        end
        table.sort(keys)
        return table.concat(keys,event=="keys" and "" or " ")
    end
    if event=="keypress" then
        if capturesInput(id) then return "" end
        local s=state(id)
        local key,car,token=value:match("^(%S+) (%d+) (%d+)$")
        if key then
            local c=playerSeat(id)
            local target,role,position=api.getPlayerVehicleContext(id,nil,nearestVehicleKeys)
            if not s.dialog and target==tonumber(car) and (c and c.token or 0)==tonumber(token) and
                (keyScopes[key]=="vehicle" or (keyScopes[key]=="driver" and role=="driver")) then
                keyHandlers[key](id,target,role,position)
            end
            return ""
        end
        if keyScopes[value]=="global" and not s.dialog and not s.ui then keyHandlers[value](id) end
        return ""
    end
    if event=="phone" then
        local s=state(id)
        if not callbacks.phone or not s.phoneEnabled then return "disabled" end
        local action,revision,number=value:match("^(%a+) (%d+) (%d*)$")
        if action~="dial" and action~="lookup" and
            (not s.phoneStatus or tonumber(revision)~=s.phoneStatus.seq) then return "expired" end
        callbacks.phone(id,action,number)
        return ""
    end
    if event=="chat" then return callbacks.chat(id,value)==false and "handled" or "" end
    if event == "ready" then
        syncPublicModels=value=="publicmodels"
        return (physics.pushEnabled() and "push " or "") ..
            (callbacks.pausedVehicleImpact and "vehicleImpact " or "") .. ((callbacks.activity or carryTransfers) and "activity " or "") .. (callbacks.phone and "phone " or "") .. ((callbacks.damageObserved or callbacks.death or callbacks.respawn) and "damageObserved " or "") .. (callbacks.chat and "chat " or "") .. (passwordAccounts and "accounts " or "") .. (callbacks.progress and "progress " or "") .. (callbacks.move and "move " or "") .. ((callbacks.visibility or ranges.player or ranges.vehicle) and "visibility " or "") .. ((callbacks.objectEnterView or callbacks.objectLeaveView) and "objectview" or "")
    end
    if event == "visibility" then
        local flags = {}
        local viewer=state(id)
        if not viewer.streamedPlayers then viewer.streamedPlayers,viewer.playerDeadlines={},{} end
        local seen,deadlines=viewer.streamedPlayers,viewer.playerDeadlines
        for line in value:gmatch("([^\n]+)") do
            local target,xy,dz,vehicle=line:match("^(%S+) (%S+) (%S+) ?(%d*)$")
            xy,dz,vehicle=tonumber(xy),tonumber(dz),tonumber(vehicle) or 0
            local body,name=true,true
            if callbacks.visibility then
                body,name=callbacks.visibility(id,target,xy,dz)
                assert(type(body)=="boolean" and type(name)=="boolean")
            end
            if body and ranges.vehicle and vehicle~=0 then
                body=viewer.streamedVehicles and viewer.streamedVehicles[vehicle] or false
                deadlines[target]=nil
            elseif body and ranges.player then
                body=withinRange(ranges.player,xy,seen[target],deadlines,target)
            elseif body and not callbacks.visibility then
                body=xy*xy+dz*dz<=128^2
            end
            if ranges.player then
                seen[target]=body or nil
                if not body then deadlines[target]=nil end
            end
            flags[#flags+1]=body and (name and "2" or "1") or "0"
        end
        return table.concat(flags)
    end
    if event == "move" then
        local health=value:match(" hp=(%S+)$")
        if health then value=value:sub(1,-(#health+5)) end
        local x,y,z,driving,view,fx,fy,walk = value:match("^(%S+) (%S+) (%S+) (%d+)%s*(%d*)%s*(%S*)%s*(%S*)%s*(%d*)$")
        x,y,z=tonumber(x),tonumber(y),tonumber(z)
        -- Movement callbacks and spatial queries must see the same accepted pose, even after a gap between packets.
        local s=state(id)
        s.viewPose={x,y,z,nowMs,pending=true}
        if s.stationaryScenario and s.stationaryScenario.station then station.refresh(s) end
        callbacks.move(id,x,y,z,tonumber(driving),tonumber(view) or 0,tonumber(fx),tonumber(fy),tonumber(walk),tonumber(health))
        return ""
    end
    if event == "spawn" then
        local s=visuals[id]
        if s then
            station.release(s)
            if s.viewPose then s.viewPose.pending=true end
        end
        local pose = callbacks.spawn(id)
        assert(type(pose) == "table" and #pose == 5)
        local fields = {}
        for i=1,5 do
            assert(type(pose[i]) == "number")
            fields[i] = string.format("%.17g", pose[i])
        end
        return table.concat(fields, " ")
    end
    if event == "command" then
        local waypoint
        local x,y,z,rest=value:match("^@(%S+) (%S+) (%S+)\n(.*)$")
        if rest then waypoint={tonumber(x),tonumber(y),tonumber(z)}; value=rest end
        local receipt,body=value:match("^([a-f0-9]+)\n(.*)$")
        if receipt then value=body end
        local name, args = value:match("^/(%S+)%s*(.*)$")
        local fn = name and commands[name:lower()]
        local reply = fn and fn(id,args,receipt,waypointCommands[name:lower()] and waypoint or nil) or "Неизвестная команда"
        assert(type(reply) == "string" and #reply <= 2048)
        return (reply:gsub(".", function(c) return string.format("%02x", c:byte()) end))
    end
    if event=="screencover" then
        local s=state(id)
        local seq=tonumber(value)
        if seq==0 then s.coverSupported=true
        elseif seq==s.cover then s.coverReady=seq end
        return ""
    end
    if event=="inventoryread" then
        local seq,raw=value:match("^(%d+) (.*)$")
        local s=state(id)
        if tonumber(seq)~=s.inventorySeq or not s.inventoryAsked or nowMs-s.inventoryAsked>3000 then return "expired" end
        local items={}
        for hash,clip,reserve in raw:gmatch("(%d+):(-?%d+):(-?%d+);") do
            hash,clip,reserve=tonumber(hash),tonumber(clip),tonumber(reserve)
            if hash<=0 or hash>0xffffffff or clip< -1 or clip>255 or reserve< -1 or reserve>100000 then return "invalid" end
            items[#items+1]={hash=hash,clip=clip>=0 and clip or nil,reserve=reserve>=0 and reserve or nil}
        end
        local current={}
        for _,item in ipairs(items) do current[item.hash]=item end
        for _,order in ipairs(s.weaponOrders or {}) do
            if not order.remove then order.sample=current[order.hash] end
        end
        s.inventoryItems,s.inventoryAt=items,nowMs
        return ""
    end
    if event=="weaponobs" then
        local s=state(id)
        for seq,hash,clip,reserve in value:gmatch("(%d+):(%d+):(-?%d+):(-?%d+);") do
            seq,hash,clip,reserve=tonumber(seq),tonumber(hash),tonumber(clip),tonumber(reserve)
            for i,order in ipairs(s.weaponOrders or {}) do
                if order.seq==seq and order.hash==hash then
                    if order.remove then
                        local failed=clip==-258 and reserve==-100003
                        local removed=clip<=-2 and clip>=-257 and reserve<=-2 and reserve>=-100002
                        if removed or failed then
                            table.remove(s.weaponOrders,i)
                            s.inventoryItems,s.inventoryAt=nil,nil
                            requestInventory(s)
                            if removed and callbacks.weaponRemoved then callbacks.weaponRemoved(id,hash,-2-clip,-2-reserve) end
                            if failed and callbacks.weaponRemovalFailed then callbacks.weaponRemovalFailed(id,hash) end
                        end
                    elseif clip>=0 and clip<=255 and reserve>=0 and reserve<=100000 then
                        order.sample={clip=clip,reserve=reserve}
                    end
                    break
                end
            end
        end
        return ""
    end
    if event=="serverstart" then if callbacks.serverStart then callbacks.serverStart() end; return "" end
    if event=="uimissing" then
        local seq,kind,resource=value:match("^(%d+) (%a+) ([a-z][a-z0-9_-]*)$")
        local s=state(id)
        local function matches(panel)
            return panel and panel.seq==tonumber(seq) and panel.resource==resource
        end
        if kind=="ui" and matches(s.ui) then api.closeUI(id)
        elseif kind=="hud" then
            local found=false
            for slot,p in pairs(s.hudPages or {}) do
                if matches(p) then s.hudPages[slot]=nil; found=true; break end
            end
            if not found then return "expired" end
            s.missingHUD=s.missingHUD or {}
            s.missingHUD[resource]=true
        else return "expired" end
        if callbacks.uiMissing then callbacks.uiMissing(id,resource) end
        return ""
    end
    if event == "uiimage" then
        local ui=state(id).ui
        return ui and ui.seq==tonumber(value) and ui.resource or ""
    end
    if event == "dialogimage" then
        local seq,root,key=value:match("^(%d+) (%d+) ([a-z0-9][a-z0-9_-]*)$")
        local d=state(id).dialog
        if d and d.seq==tonumber(seq) and d.root==tonumber(root) and d.resource and d.images then
            for _,shown in ipairs(d.images) do
                if key==shown then return d.resource end
            end
        end
        return ""
    end
    if event == "uiaction" then
        local seq,action,text=value:match("^(%d+) ([a-z][a-z0-9_-]*) (.*)$")
        local ui=state(id).ui
        if not ui or ui.seq~=tonumber(seq) then return "expired" end
        local handler=nuiActions[ui.resource.."/"..action]
        if not handler and action=="close" then api.closeUI(id); return "" end
        if not handler then return "unknown" end
        handler(id,text)
        return ""
    end
    if event == "dialog" then
        local seq,choice=value:match("^(%d+) (%d+)$")
        local s=state(id)
        local d=s.dialog
        choice=tonumber(choice)
        if not d or d.seq~=tonumber(seq) or not choice or choice>#d.items then return "expired" end
        local action=d.actions[choice]
        if action==-1 or action==-2 then
            dialogPage(s,d,d.page+(action==-1 and -1 or 1))
        else
            s.dialog=nil
            if callbacks.dialog and (action or (choice==0 and d.notifyCancel)) then callbacks.dialog(id,d.root,action or 0) end
        end
        return ""
    end
    if event == "visuals" then return sampleVisuals(id,value) end
    if event == "language" then
        if not visuals[id] or not value:match("^%l%l$") then return "" end
        visuals[id].language=value
    end
    if event == "join" then
        local slot,automatic,seconds,language,name=value:match("^(%d+) ([01]) ?(%d*) ?(%l*)\n(.*)$")
        station.release(visuals[id])
        visuals[id]={markers={},inside={},seq=0,slot=tonumber(slot),automatic=automatic=="1",playSeconds=tonumber(seconds) or 0,
            language=language~="" and language or nil}
        value=name or value
    end
    if event == "leave" then
        station.release(visuals[id])
        resetStream(id)
        for viewer,s in pairs(visuals) do if s.spectating==id then api.spectatePlayer(viewer,nil) end end
        releaseSeat(id,false,"leave")
        local ok,err = pcall(function() if callbacks.leave then callbacks.leave(id,value) end end)
        releaseVoice(id)
        clearPlayerEntities(id)
        visuals[id] = nil
        if not ok then error(err) end
    elseif callbacks[event] then callbacks[event](id, value) end
    return ""
end
-- A client that has gone completely silent may only be stalled (network or a busy frame
-- loop). The Go server keeps its world slot for gameLease; keep a confirmed seat for the same
-- time instead of releasing it after the usual heartbeat window. A client that still sends
-- poses but no seat heartbeat loses the seat as before.
local seatStallSilence,seatStallLease=2000,30000
local lastSeatHold=0
local function holdStalledSeats()
    if nowMs-lastSeatHold<250 then return end
    lastSeatHold=nowMs
    for _,s in pairs(visuals) do
        local c,p=s.seat,s.viewPose
        if c and p and c.occupied and not c.exiting and not c.displaced then
            local silent=nowMs-p[4]
            if silent>=seatStallSilence and silent<seatStallLease and c.expires<p[4]+seatStallLease then
                c.expires=p[4]+seatStallLease
            end
        end
    end
end
local function interruptHandler()
    error("Lua handler instruction limit exceeded",0)
end
for line in io.lines() do
    local event, id, hex, timestamp = line:match("^(%a+) ([%w%-]*) (%x*) (%d+)$")
    nowMs=assert(tonumber(timestamp))
    local value = (hex:gsub("%x%x", function(b) return string.char(tonumber(b,16)) end))
    chatLines={}
    kicks={}
    watchChanges={}
    voiceChanges={}
    dimensionChanges={}
    seatChanges={}
    debug.sethook(interruptHandler,"",5000000)
    local ok, result = pcall(function()
        holdStalledSeats()
        locomotion.expire()
        objectMotion.finishDue()
        return dispatch(event,id,value)
    end)
    debug.sethook()
    if ok then
        for _,line in ipairs(chatLines) do
            io.write("chat ",line[1]," ",line[2]," ",(line[3]:gsub(".",function(c) return string.format("%02x",c:byte()) end)),"\n")
        end
        for viewer,d in pairs(dimensionChanges) do io.write("dimension ",viewer," ",d,"\n") end
        for player,key in pairs(modelChanges) do io.write("publicmodel ",player," ",key,"\n") end
        for player in pairs(seatChanges) do
            local s=visuals[player]
            local seat=s and s.seat
            io.write("seatstate ",player," ",publicSeat(seat and seat.expires>nowMs and seat),"\n")
        end
        for player,peer in pairs(voiceChanges) do
            if visuals[player] then visuals[player].voicePeer=peer~="-" and peer or nil end
            io.write("voicepeer ",player," ",peer,"\n")
        end
        for viewer,target in pairs(watchChanges) do io.write("watch ",viewer," ",target,"\n") end
        for target,reason in pairs(kicks) do
            io.write("kick ",target," ",(reason:gsub(".",function(c) return string.format("%02x",c:byte()) end)),"\n")
        end
        io.write("ok ",result,"\n")
    else io.stderr:write("Lua ",event,": ",tostring(result),"\n"); io.write("error\n") end
    if next(modelChanges) then modelChanges={} end
    io.flush()
end
