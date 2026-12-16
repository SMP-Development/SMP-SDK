smp.on("spawn", function(id)
    return {-2352.71, -5522.37, 7.018, 0, 1}
end)

local names, routes = {}, {}
smp.on("join", function(id, name) names[id] = name end)
smp.on("leave", function(id) names[id], routes[id] = nil, nil end)
smp.command("hello", function(id)
    return "Добро пожаловать, " .. names[id] .. "!"
end)
smp.on("visibility", function(viewer, target, xy)
    return xy <= 100, xy <= 15
end)

local destinations = {coast="Побережье", city="Город"}

smp.command("route", function(id)
    smp.openUI(id, "welcome")
    smp.sendUI(id, {prompt="Ваш маршрут: " .. (routes[id] or "ещё не выбран")})
    return "Открыт выбор маршрута."
end)
smp.onUI("welcome","select",function(id,value)
    if value=="close" then smp.closeUI(id); return end
    if destinations[value] then
        routes[id]=destinations[value]
        smp.closeUI(id)
    end
end)
