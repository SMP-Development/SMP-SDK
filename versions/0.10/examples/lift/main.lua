-- Isolated exercise for a shared cabin. Stay in the cabin at the upper stop.
local lift=smp.loadModule("lift")(-2828.68,-250.50,4.35,0)
smp.on("spawn",function(id)
    return {-2828.68,-254.50,4.84,0,1}
end)
local messages={
    floor="Use /lift 1 or /lift 2.",
    outside="Stand inside the cabin or call it from your landing.",
    unavailable="This lift is unavailable.",
    busy="Wait for the current trip to finish.",
    here="The cabin is already here.",
    moving="Lift moving. Stay inside the cabin."
}
smp.command("lift",function(id,arg)
    return messages[lift.request(id,tonumber(arg))]
end)
