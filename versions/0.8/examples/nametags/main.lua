-- Independent SDK example. Synthetic spawn is for host tests, not a GTA VI location.
smp.on("spawn", function() return {0, 0, 0, 0, 1} end)
smp.on("join", function(id, name)
    smp.setPlayerNameTag(id, name, true) -- white by default
end)
smp.command("tagcolor", function(id)
    smp.setPlayerNameTag(id, "Игрок", true, "66CCFF")
end)
smp.command("tagletters", function(id)
    smp.setPlayerNameTag(id, {
        {text="А", color="FF0000"},
        {text="н", color="00FF00"},
        {text="я"}, -- FFFFFF
    }, true)
end)
smp.command("tagwhite", function(id)
    smp.setPlayerNameTag(id, "Игрок", true)
end)
