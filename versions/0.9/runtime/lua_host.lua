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
local passwordAccounts, automaticName = false, ""
local initialPlayerData={}
function api.setInitialPlayerData(key,value)
    assert(not keyRegistrationClosed and type(key)=="string" and #key<=48 and key:match("^[a-z][a-z0-9_]*$"))
    assert(type(value)=="string" and #value<=256 and utf8.len(value) and not value:find("[%c]"))
    local count=0
    for _ in pairs(initialPlayerData) do count=count+1 end
    assert(initialPlayerData[key] or count<32,"too many initial fields")
    initialPlayerData[key]=value
end
function api.usePasswordAccounts(localCharacter)
    assert(localCharacter == nil or (type(localCharacter)=="string" and #localCharacter<=96))
    passwordAccounts, automaticName = true, localCharacter or ""
end
function api.on(event, fn)
    if event=="pausedVehicleImpact" then
        assert(type(fn)=="function" and not callbacks[event],"invalid or duplicate handler")
        callbacks[event]=fn
        return
    end
    assert(event == "activity" or event == "phone" or event == "meleeMove" or event == "join" or event == "leave" or event == "despawn" or event == "spawn" or event == "move" or event == "visibility" or event=="vehicleVisibility" or event=="objectVisibility" or event=="objectEnterView" or event=="objectLeaveView" or event == "markerEnter" or event == "markerLeave" or event == "dialog" or event=="weaponRemoved" or event=="weaponRemovalFailed" or event=="serverStart" or event=="uiMissing" or event=="progress" or event=="chat" or event=="waypoint" or event=="seatChanged" or event=="seatRequest" or event=="death" or event=="respawn" or event=="damageObserved", "unknown event")
    assert(type(fn) == "function" and not callbacks[event], "invalid or duplicate handler")
    callbacks[event] = fn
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
local function resetStream(id)
    local s=visuals[id]
    if s then
        s.streamedPlayers,s.playerDeadlines=nil,nil
        s.streamedVehicles,s.streamedObjects,s.entityDeadlines=nil,nil,nil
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
function api.spectatePlayer(viewer,target)
    local s=visuals[viewer]
    if not s or (target~=nil and (target==viewer or not visuals[target] or visuals[target].spectating or
        not visuals[target].viewPose or visuals[target].dimension~=s.dimension)) then return false end
    if s.spectating==target then return true end
    resetStream(viewer)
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
function api.setPlayerOutfit(id,model,items)
    assert(type(model)=="string" and model:match("^0x%x+$") and #model==18)
    assert(type(items)=="table" and #items>=1 and #items<=64)
    local encoded={}
    for i,item in ipairs(items) do
        assert(type(item)=="table" and math.type(item.hash)=="integer" and item.hash>0 and item.hash<=0xffffffff)
        local variant=item.variant or 0
        assert(math.type(variant)=="integer" and variant>=0 and variant<=0xffffffff)
        encoded[i]=string.format("[%u,%u]",item.hash,variant)
    end
    local s=state(id)
    api.setPlayerModel(id,model,s.authoritativeModel and s.playerModel==model:lower())
    s.outfitModel=s.playerModel
    s.outfit=string.format('{"model":"%s","seq":%u,"items":[%s]}',s.playerModel,s.modelRequest,table.concat(encoded,","))
end
function api.showPlayerBalances(id,on)
    assert(type(on)=="boolean")
    state(id).showFunds=on
end
function api.setPlayerFrozen(id,on)
    assert(type(on)=="boolean")
    state(id).frozen=on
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
local function key(value, maxLength)
    assert(type(value) == "string" and #value > 0 and #value <= (maxLength or 64) and value:match("^[%w_@%.:%-]+$"), "invalid asset or key")
    return value
end
local function number(value, bound)
    assert(type(value) == "number" and math.abs(value) <= bound, "invalid coordinate")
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
function api.playAnimation(id, dictionary, clip, loop, upper)
    assert(type(loop)=="boolean" and (upper==nil or type(upper)=="boolean"))
    local s = state(id)
    s.seq = s.seq + 1
    s.anim = {dict=key(dictionary,animationDictionaryLimit),clip=key(clip),loop=loop,seq=s.seq,upper=upper or nil}
    s.gestureUntil=nil
end
function api.playScenario(id,name,duration)
    if type(name)=="string" then name=key(name)
    else assert(math.type(name)=="integer" and name>=1 and name<=0xffffffff,"invalid scenario hash") end
    duration=duration or -1
    assert(math.type(duration)=="integer" and (duration==-1 or duration>=1 and duration<=3600000))
    local s=state(id)
    s.seq=s.seq+1
    s.anim={scenario=name,duration=duration,seq=s.seq}
    s.scenarioUntil=duration>0 and api.timeMs()+duration or nil
end
function api.playUpperBodyGesture(id,dictionary,clip,duration)
    assert(math.type(duration)=="integer" and duration>0 and duration<=10000)
    local s=state(id)
    if s.anim and (not s.anim.upper or s.anim.loop) then return false end
    api.playAnimation(id,dictionary,clip,false,true)
    s.gestureUntil=api.timeMs()+duration
    return true
end
function api.stopAnimation(id) state(id).anim = nil end
function api.attachObject(id, model, bone, x,y,z, rx,ry,rz)
    if type(model)=="string" then
        assert(#model==18 and model:match("^0x%x+$") and tonumber(model:sub(3),16)~=0,"expected a full model key")
    else
        assert(math.type(model) == "integer" and model > 0 and model <= 0xffffffff)
    end
    state(id).prop = {model=model,bone=key(bone),x=number(x,10),y=number(y,10),z=number(z,10),
        rx=number(rx,360),ry=number(ry,360),rz=number(rz,360)}
end
function api.detachObject(id) state(id).prop = nil end

local function quote(s)
    return '"' .. s:gsub('["\\]', function(c) return '\\' .. c end) .. '"'
end
local function record(t)
    local fields = {}
    for k,v in pairs(t) do
        fields[#fields+1] = quote(k) .. ":" .. (type(v) == "string" and quote(v) or tostring(v))
    end
    return "{" .. table.concat(fields,",") .. "}"
end
local objects, nextObject = {}, 0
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
local seatChanges={}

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
local viewers,owners={},{}
local carried,carryGround={},{}
local function releaseObject(o)
    if o.holder then carried[o.holder]=nil end
    o.holder,o.thrower,o.thrownAt,o.vx,o.vy,o.vz=nil,nil,nil,nil,nil,nil
    o.carrySeq=(o.carrySeq or 0)%0x7ffffffe+1
end
function api.setObjectCarryable(handle,enabled)
    local o=assert(objects[handle],"unknown object")
    assert(o.kind=="object" and type(o.model)=="string" and type(enabled)=="boolean")
    if enabled~=(o.carryable==true) then
        releaseObject(o)
        o.carryable=enabled or nil
    end
end
function api.setObjectFrozen(handle,enabled)
    local o=assert(objects[handle],"unknown object")
    assert(o.kind=="object" and type(o.model)=="string" and type(enabled)=="boolean")
    o.frozen=enabled or nil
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
        if o.thrower==id and dt>=.25 and dt<=12 and
            (a-o.x)^2+(b-o.y)^2<=(2+16*dt)^2 and math.abs(c-o.z)<=2+16*dt+5*dt^2 then
            o.x,o.y,o.z=a,b,c
            releaseObject(o)
            carryGround[o.id]=nil
            if action=="gone" then api.destroyObject(o.id) end
        end
    elseif not capturesInput(id) and s.onFoot and not s.seat and not s.spectating then
        if action=="pickup" and not carried[id] and not o.holder and not o.thrower and
            s.streamedObjects and s.streamedObjects[o.id] and (o.x-p[1])^2+(o.y-p[2])^2+(o.z-p[3])^2<=2.5^2 then
            releaseObject(o)
            carryGround[o.id]={o.x,o.y,o.z}
            o.holder,carried[id]=id,o.id
        elseif action=="throw" and o.holder==id and math.abs(a*a+b*b+c*c-1)<.05 then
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
function api.setEntityDimension(entity,value)
    local o=assert(objects[entity],"unknown entity")
    local d=dimension(value)
    if o.dimension==d then return end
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
    viewers[entity]=viewer
    if viewer then
        for id,s in pairs(visuals) do if id~=viewer then forgetStreamEntity(s,entity) end end
    end
end
local function createEntity(kind,model,x,y,z,rx,ry,rz)
    if type(model)=="string" then
        assert(#model==18 and model:match("^0x%x+$") and model:sub(3)~=string.rep("0",16),"expected a full model key")
        model=model:lower()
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
    if o and o.kind=="object" then return o.x,o.y,o.z,o.rx,o.ry,o.rz end
end
function api.setObjectTransform(id,x,y,z,rx,ry,rz)
    local o=objects[id]
    if not o or o.kind~="object" then return false end
    -- Validate all six fields before publishing a changed pose.
    o.x,o.y,o.z,o.rx,o.ry,o.rz=number(x,100000),number(y,100000),number(z,100000),
        number(rx,360),number(ry,360),number(rz,360)
    if o.holder or o.thrower then releaseObject(o) end
    return true
end
function api.setPlayerObjectTransform(player,id,x,y,z,rx,ry,rz)
    local s=state(player)
    local o=objects[id]
    if not o or o.kind~="object" then return false end
    local pose={x=number(x,100000),y=number(y,100000),z=number(z,100000),
        rx=number(rx,360),ry=number(ry,360),rz=number(rz,360)}
    s.objectTransforms=s.objectTransforms or {}
    s.objectTransforms[id]=pose
    return true
end
function api.clearPlayerObjectTransform(player,id)
    local s=state(player)
    if s.objectTransforms then s.objectTransforms[id]=nil end
end
function api.createPed(model,x,y,z,heading) return createEntity("ped",model,x,y,z,0,0,heading) end
function api.createVehicle(model,x,y,z,heading,engineOn,modelSet)
    assert(engineOn==nil or type(engineOn)=="boolean","expected boolean engine state")
    assert(modelSet==nil or (math.type(modelSet)=="integer" and modelSet>0 and modelSet<=0xffffffff),"invalid vehicle model set")
    local id=createEntity("vehicle",model,x,y,z,0,0,heading)
    objects[id].modelSet=modelSet
    objects[id].locked=false
    objects[id].engineOn=engineOn==true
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
local damageSources,vehicleTransfers={},{}
local resolvedVehicleModels={}
local function occupiedDriver(handle)
    local driver=seats[handle] and seats[handle][-1]
    if driver and driver.occupied and driver.expires>nowMs then return driver end
end
function api.isVehicleDamaged(handle)
    local car=assert(objects[handle],"unknown vehicle")
    assert(car.kind=="vehicle" or car.kind=="resident_vehicle")
    return (car.damageA or 0)~=0 or (car.damageB or 0)~=0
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
    car.damageA,car.damageB=nil,nil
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
        o[k]=move.from[i]+t*delta
    end
    if t==1 then
        trajectories[o.id]=nil
        scriptedVehicles[o.id]=nowMs+350
    end
end
function api.moveVehicle(id,x,y,z,rx,ry,rz,duration)
    local o=assert(objects[id],"unknown vehicle")
    assert(o.kind=="vehicle" and math.type(duration)=="integer" and duration>=1 and duration<=600000)
    local target={number(x,100000),number(y,100000),number(z,100000),number(rx,360),number(ry,360),number(rz,360)}
    vehicleTransfers[id]=nil
    advanceVehicle(o)
    o.bx,o.by,o.bz=o.bx or o.x,o.by or o.y,o.bz or o.z
    o.anchored,o.driven=true,true
    physics[id],scriptedVehicles[id]=nil,true
    trajectories[id]={start=nowMs,duration=duration,from={o.x,o.y,o.z,o.rx,o.ry,o.rz},to=target}
end
function api.setPlayerCamera(id,x,y,z,target,fov,duration)
    assert(objects[target] and type(objects[target].model)=="string","unknown camera target")
    assert(math.type(duration)=="integer" and duration>=1 and duration<=600000 and number(fov,120)>=10)
    state(id).camera={x=number(x,100000),y=number(y,100000),z=number(z,100000),target=target,fov=fov,expires=nowMs+duration}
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
local function removeEntity(handle)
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
        if s.seat and removed[s.seat.vehicle] then s.seat=nil;seatChanges[id]=true end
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
        if old.occupied and callbacks.seatChanged then callbacks.seatChanged(old.player,nil,nil) end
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

releaseSeat=function(id,keepTakeover)
    local c=playerSeat(id)
    if c then
        local slots=seats[c.vehicle]
        if slots.takeover==c then cancelTakeover(slots);return end
        if c.displaced and not keepTakeover then cancelTakeover(slots) end
        slots[c.seat]=nil; state(id).seat=nil
        seatChanges[id]=true
        if c.occupied and c.seat==-1 and not slots.takeover then giveReleasedPhysics(id,c.vehicle) end
        if c.occupied and callbacks.seatChanged then callbacks.seatChanged(id,nil,nil) end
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
function api.getVehicleLocked(id) return vehicle(id).locked==true end
function api.getVehicleEngine(id) return vehicle(id).engineOn end
function api.getVehicleLights(id) return vehicle(id).lightsOn end
function api.getVehicleIndicators(id) return vehicle(id).indicators or 0 end
function api.setVehicleIndicators(id,mask)
    assert(math.type(mask)=="integer" and mask>=0 and mask<=3,"expected indicator mask 0..3")
    vehicle(id).indicators=mask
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
    car.dimension=d
    for _,player in ipairs(riders) do changePlayerDimension(player,value,true) end
    return riders
end
function api.getVehicleHeading(entity) return vehicle(entity).rz end

-- A driver's last physical sample may arrive after the server changes worlds.
-- Keep the ordered pose until the same vehicle reports its destination.
function api.transferVehicle(entity,value,x,y,z,heading)
    local car=vehicle(entity)
    x,y,z,heading=number(x,100000),number(y,100000),number(z,100000),number(heading,360)
    local riders=api.setVehicleDimensionWithOccupants(entity,value)
    if objects[entity]~=car then return riders end
    car.bx,car.by,car.bz=car.bx or car.x,car.by or car.y,car.bz or car.z
    car.x,car.y,car.z,car.rx,car.ry,car.rz=x,y,z,0,0,heading
    car.anchored,car.driven,car.stopped=true,true,true
    trajectories[entity],physics[entity],scriptedVehicles[entity]=nil,nil,nil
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
    if o then advanceVehicle(o); return o.x,o.y,o.z end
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
        takeover=c.takeover,displaced=c.displaced,entry_seq=c.entrySequence}) or "null"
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
            if op=="release" then releaseSeat(id,true); return "null" end
            if op=="exiting" then
                if current.occupied then current.exiting=true; current.expires=nowMs+3500 end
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
                if slots[-1] then releaseSeat(slots[-1].player,true) end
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
            if entering and callbacks.seatChanged then callbacks.seatChanged(id,vehicle,current.seat) end
        end
        return publicSeat(playerSeat(id))
    end
    if current or capturesInput(id) then return publicSeat(current) end
    if not car or car.destroyed or car.dimension~=state(id).dimension or car.locked or (viewers[vehicle] and viewers[vehicle]~=id) or (car.kind~="resident_vehicle" and car.kind~="vehicle") or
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
                slots.takeover=c; old.displaced=true
                seatChanges[old.player]=true
            else slots[seat]=c end
            seats[vehicle]=slots
            state(id).seat=c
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
        if grant.expires<=nowMs or not physicsViewer(grant.player,car) or
           (holder.streamedVehicles and not holder.streamedVehicles[car.id]) then
            physics[car.id]=nil
            grant=nil
        end
    end
    if not grant and physicsViewer(viewer,car) then grant=grantPhysics(car.id,viewer) end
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
        advanceVehicle(o)
        if o.dimension==s.dimension and (not viewers[o.id] or viewers[o.id]==viewer) then
            local pose=not o.carryable and s.objectTransforms and s.objectTransforms[o.id]
            if pose then
                o={}
                for k,v in pairs(entity) do o[k]=v end
                for k,v in pairs(pose) do o[k]=v end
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
    for _,entry in ipairs(nearby) do
        local o=entry.o
        if type(o.model)=="number" then
            if #legacy<12 then legacy[#legacy+1]=record(o) end
        elseif #entities<math.min(sceneLimit,s.sceneCapacity or 12) then
            local row={}
            for k,v in pairs(o) do if k~="deadline" then row[k]=v end end
            if o.thrownAt then
                row.throwAge=nowMs-o.thrownAt
                row.reportLanding=o.thrower==viewer
                row.thrownAt,row.thrower=nil,nil
            end
            if o.task then
                row.duration=math.min(o.duration,o.deadline-nowMs)
                if row.duration<=0 then row.task=nil; row.target=nil; row.duration=nil end
            end
            if o.kind=="object" then streamedObjects[o.id]=true end
            if o.kind=="vehicle" or o.kind=="resident_vehicle" then
                streamed[o.id]=true
                for seat,claim in pairs(seats[o.id] or {}) do
                    if type(seat)=="number" and claim.occupied and not claim.displaced and claim.expires>nowMs then
                        row.occupied=true
                        break
                    end
                end
                row.physicsToken=physicsToken(o,viewer)
                if vehicleTransfers[o.id] then row.transferPoseV1=true end
                if trajectories[o.id] or scriptedVehicles[o.id] then row.scriptedMotionV1=true end
                local preview=s.customPreview
                if preview and preview.vehicle==o.id and c and c.occupied and c.vehicle==o.id and c.seat==-1 then
                    row.customization=customizationList(o.customization,preview.slot,preview.item)
                    row.previewSlot,row.previewItem=preview.slot,preview.item
                end
            end
            entities[#entities+1]=record(row)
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
    local onFoot,rest=report:match("^!([01])%s*(.*)$")
    s.onFoot=onFoot=="1"
    if rest then report=rest end
    local markers = {}
    s.viewPose={x,y,z,nowMs}
    if s.downed then stillDowned(id,s) end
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
        .. ',"tag":'..(s.tag and quote(s.tag) or "null")..',"tagHealth":'..tostring(s.tagHealth==nil and "null" or s.tagHealth)
        .. ',"listColor":'..(s.listColor and quote(s.listColor) or "null")..',"listModifier":'..(s.listModifier or 0)
        .. ',"mapIcons":['..table.concat(mapIcons,",")..']'
        .. ',"mapDoors":'..nearbyMapDoors(s.dimension,tx,ty,tz)
        .. ',"tagSpans":['..table.concat(tagSpans,",")..'],"meleeEnabled":'..tostring(s.meleeEnabled==true)
        .. ',"outfit":'..(s.outfit or "null")..',"playerModel":'..modelOrder..',"texts":['..table.concat(texts,",")..'],"bars":['..table.concat(bars,",")..'],"weaponOrders":['..table.concat(weaponOrders,",")..']'
        .. (callbacks.phone and (',"phoneEnabled":'..tostring(s.phoneEnabled==true)..',"phoneStatus":'..(s.phoneStatus and record(s.phoneStatus) or '{"state":"idle","display":"","seq":0}')) or "")
        .. ',"inventoryRead":'..(s.inventoryAsked and nowMs-s.inventoryAsked<=3000 and s.inventorySeq or 0)
        .. ',"reportWaypoint":'..tostring(s.reportWaypoint==true)..',"waypointWatchId":'..(s.waypointEdits and s.waypointSerial or 0)..',"showFunds":'..tostring(s.showFunds==true)..',"frozen":'..tostring(s.frozen==true or s.downed~=nil)..',"invincible":'..tostring(s.invincible==true)..',"loadout":'..(s.loadout or 0)..',"loadoutSeq":'..(s.loadoutSeq or 0)
        .. ',"vitals":{'..table.concat(vitals,",")..'}'
        .. ',"vehicleContext":'..ctx..',"environment":'..(environment() or "null")..',"warp":'..(s.warp and record(s.warp) or "null")
        .. ',"stockShopsDisabled":'..tostring(s.stockShopsDisabled==true)
        .. ',"idleCameraDisabled":'..tostring(s.idleCameraDisabled==true).. ',"screenCover":'..tostring(s.cover or 0).. ',"spectating":'..(s.spectating and quote(s.spectating) or "null")..',"camera":'..(camera and record(camera) or "null")..',"seat":'..publicSeat(seat)..',"attachment":' .. (s.prop and record(s.prop) or "null") .. '}'
end

local env = {smp=api, assert=assert, error=error, ipairs=ipairs, pairs=pairs,
    tonumber=tonumber, tostring=tostring, type=type, math=math, string=string,
    table=table, utf8=utf8, select=select, next=next}
local directory = arg[1]:match("^(.*[/\\])") or "./"
function api.loadModule(name)
    assert(type(name)=="string" and name:match("^[a-zA-Z][a-zA-Z0-9_]*$"))
    return assert(loadfile(directory..name..".lua","t",env))()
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
assert(loadfile(arg[1], "t", env))()
keyRegistrationClosed=true
assert(callbacks.spawn, "missing spawn handler")
-- Only the current driver or the host of a parked vehicle can publish damage.
-- Keep losses on the vehicle. A fresh local instance starts undamaged and must
-- never erase a broken component while it is applying the first snapshot.
local function acceptVehicleDamage(car,id,token,a,b,doors,opened,revision,dead)
    local driver=occupiedDriver(car.id)
    local authority=driver or physics[car.id]
    if not authority or authority.player~=id or authority.token~=token or authority.expires<=nowMs
        or vehicleTransfers[car.id] or (not driver and (hasDriver(car.id) or scriptedVehicles[car.id] or not physicsViewer(id,car))) then return end
    if (revision or 0)~=(car.repairRevision or 0) then return end
    -- The incumbent is still the physical driver until the challenger occupies the seat.
    -- Its final death observation can cancel the handover, but it no longer controls damage.
    if driver and driver.displaced and not (dead and revision~=nil) then return end
    if dead and revision~=nil and not car.destroyed then
        car.destroyed,car.engineOn=true,false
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

local function dispatch(event, id, value)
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
            s.vitals=nil
            releaseSeat(id)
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
        return tostring(s.shotDamage and s.shotDamage[tonumber(value)] or 0)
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
        for v,model,doors,opened,indicators,token,a,b,rev,dead in value:gmatch("(%d+) (0x%x+) (%d+) (%d+) (%d+) (%d+) (%d+) (%d+) ?(%d*) ?(%d*);") do
            local carID=tonumber(v)
            local car=objects[carID]
            local driver=occupiedDriver(carID)
            if car and s.streamedVehicles and s.streamedVehicles[carID] and car.dimension==s.dimension and
                (not viewers[carID] or viewers[carID]==id) and
                (resolvedVehicleModels[carID]==model or (not resolvedVehicleModels[carID] and
                    (car.model==model or (car.resolve and model:sub(-8)==car.model:sub(-8))))) then
                local old=vehicleParts[carID]
                local d=(car.x-p[1])^2+(car.y-p[2])^2+(car.z-p[3])^2
                local owner=physics[carID]
                local authorized=token~="0" and acceptVehicleDamage(car,id,tonumber(token),tonumber(a),tonumber(b),
                    tonumber(doors),tonumber(opened),tonumber(rev),dead=="1")
                if authorized and car.resolve and model:sub(3,10)~="00000000" then resolvedVehicleModels[carID]=model end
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
        if capturesInput(id) then return "" end
        local v,x,y,z,rx,ry,rz=value:match("^(%d+) (%S+) (%S+) (%S+) (%S+) (%S+) (%S+)$")
        local c=playerSeat(id)
        if c and c.occupied and not c.displaced and c.seat==-1 and c.vehicle==tonumber(v) then
            if not c.exiting then c.expires=nowMs+8000 end
            local car=objects[c.vehicle]
            local hold=vehicleTransfers[c.vehicle]
            if hold then
                if nowMs<hold or (tonumber(x)-car.x)^2+(tonumber(y)-car.y)^2+(tonumber(z)-car.z)^2>3^2 then return "" end
                vehicleTransfers[c.vehicle]=nil
                c.motionAt=nil
            end
            trajectories[c.vehicle],physics[c.vehicle],scriptedVehicles[c.vehicle]=nil,nil,nil
            if not car.anchored then car.bx,car.by,car.bz=car.x,car.y,car.z; car.anchored=true end
            car.x,car.y,car.z=number(tonumber(x),100000),number(tonumber(y),100000),number(tonumber(z),100000)
            car.rx,car.ry,car.rz=number(tonumber(rx),360),number(tonumber(ry),360),number(tonumber(rz),360)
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
        end
        return ""
    end
    if event=="physics" then
        local s=state(id)
        s.physicsSeen=nowMs
        for line in value:gmatch("([^;]+);") do
            local v,key,x,y,z,rx,ry,rz,speed=line:match("^(%d+) (%d+) (%S+) (%S+) (%S+) (%S+) (%S+) (%S+) (%S+)$")
            v=tonumber(v)
            local grant=physics[v]
            local car=objects[v]
            if grant and grant.player==id and grant.token==tonumber(key) and nowMs<grant.expires and
                    s.streamedVehicles and s.streamedVehicles[v] and car and not hasDriver(v) and
                    not scriptedVehicles[v] and physicsViewer(id,car) then
                x,y,z,rx,ry,rz,speed=tonumber(x),tonumber(y),tonumber(z),tonumber(rx),tonumber(ry),tonumber(rz),tonumber(speed)
                local elapsed=nowMs-grant.sample
                local change=(x-car.x)^2+(y-car.y)^2+(z-car.z)^2
                if elapsed>=65 and change<=(1+math.min(elapsed,600)*.25)^2 then
                    grant.expires,grant.sample=nowMs+1600,nowMs
                    if not car.anchored then car.bx,car.by,car.bz=car.x,car.y,car.z;car.anchored=true end
                    car.x,car.y,car.z=x,y,z
                    car.rx,car.ry,car.rz=rx,ry,rz
                    local turning=vehicleTurning(grant,rx,ry,rz)
                    car.driven,car.stopped=true,speed<.12 and not turning
                    car.poseSampleMs=nowMs%0x40000000
                end
            end
        end
        return ""
    end
    if event=="seat" then return seatEvent(id,value) end
    if event=="seatcheck" then
        local s=state(id)
        if value=="pause" then
            -- Preserve the latest pending state while a live frontend suspends
            -- native frames. Superseded orders retain their usual sequence rules.
            if s.warp and s.warp.expires>nowMs then s.warp.expires=nowMs+35000 end
            for _,v in pairs(s.vitals or {}) do
                if v.expires>nowMs then v.expires=nowMs+10000 end
            end
            if s.viewPose then s.viewPose[4]=nowMs end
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
        s.pausedPassenger=nil
        s.warp,s.health,s.armour,s.vitals,s.dead,s.lastRespawn,s.downed=nil,nil,nil,nil,nil,nil,nil
        releaseSeat(id)
        local ok,err=pcall(function() if callbacks.despawn then callbacks.despawn(id) end end)
        releaseVoice(id)
        clearPlayerEntities(id)
        if not ok then error(err) end
        return ""
    end
    if event=="activity" then
        local paused,stamp=value:match("^(%a+) (%d+)$")
        callbacks.activity(id,paused=="true",assert(tonumber(stamp)))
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
    if event=="channels" then return (chatText and "1" or "0").." "..(chatVoice and "1" or "0") end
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
        return (callbacks.pausedVehicleImpact and "vehicleImpact " or "") .. (callbacks.activity and "activity " or "") .. (callbacks.phone and "phone " or "") .. ((callbacks.damageObserved or callbacks.death or callbacks.respawn) and "damageObserved " or "") .. (callbacks.chat and "chat " or "") .. (passwordAccounts and "accounts " or "") .. (callbacks.progress and "progress " or "") .. (callbacks.move and "move " or "") .. ((callbacks.visibility or ranges.player or ranges.vehicle) and "visibility " or "") .. ((callbacks.objectEnterView or callbacks.objectLeaveView) and "objectview" or "")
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
        state(id).viewPose={x,y,z,nowMs}
        callbacks.move(id,x,y,z,tonumber(driving),tonumber(view) or 0,tonumber(fx),tonumber(fy),tonumber(walk),tonumber(health))
        return ""
    end
    if event == "spawn" then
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
    if event == "join" then
        local slot,automatic,seconds,name=value:match("^(%d+) ([01]) ?(%d*)\n(.*)$")
        visuals[id]={markers={},inside={},seq=0,slot=tonumber(slot),automatic=automatic=="1",playSeconds=tonumber(seconds) or 0}
        value=name or value
    end
    if event == "leave" then
        resetStream(id)
        for viewer,s in pairs(visuals) do if s.spectating==id then api.spectatePlayer(viewer,nil) end end
        releaseSeat(id)
        local ok,err = pcall(function() if callbacks.leave then callbacks.leave(id,value) end end)
        releaseVoice(id)
        clearPlayerEntities(id)
        visuals[id] = nil
        if not ok then error(err) end
    elseif callbacks[event] then callbacks[event](id, value) end
    return ""
end
local function interruptHandler()
    error("превышен бюджет инструкций Lua-обработчика",0)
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
    local ok, result = pcall(dispatch,event,id,value)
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
