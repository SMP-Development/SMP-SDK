-- A two-stop cabin. Place its origin at the lower threshold, facing south.
-- The surrounding shaft, landing floors and access policy belong to the mode.
return function(x,y,z,world)
    local height,duration=4,7600
    local car=assert(smp.createObject("0x8e591d0ac88e4035",x,y,z,0,0,0))
    smp.setObjectFrozen(car,true)
    smp.setEntityDimension(car,world)
    local ready=0
    local function request(player,floor)
        if floor~=1 and floor~=2 then return "floor" end
        if smp.getPlayerDimension(player)~=world or smp.getPlayerVehicle(player) then return "outside" end
        local px,py,pz=smp.getPlayerPosition(player)
        if not px then return "outside" end
        local dx,dy=math.abs(px-x),py-y
        local _,_,base=smp.getObjectTransform(car)
        if not base then return "unavailable" end
        local target=z+(floor-1)*height
        -- A rider selects either floor. A caller can only summon the car
        -- to the landing they are standing on.
        local aboard=dx<=1.05 and dy>=.35 and dy<=2.85 and math.abs(pz-base-.95)<=.6
        local landing=dx<=1.7 and dy>=-2.5 and dy<.35 and math.abs(pz-target-.95)<=.8
        if not aboard and not landing then return "outside" end
        if smp.isObjectMoving(car) or smp.timeMs()<ready then return "busy" end
        if math.abs(target-base)<.001 then return "here" end
        if not smp.moveObject(car,x,y,target,0,0,0,duration) then return "unavailable" end
        ready=smp.timeMs()+duration+1200
        return "moving"
    end
    return {id=car,request=request}
end
