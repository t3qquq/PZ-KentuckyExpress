require "BearMod_Config"
require "KentuckyExpress_AdminMenu"

local function command(player,action,x,y,z)
    if isClient() then
        sendClientCommand(player,"BearModWard",action,{x=x,y=y,z=z})
    else
        BearMod.SpawnWard.command("BearModWard",action,player,{x=x,y=y,z=z})
    end
end

local function menu(index,context,objects,test)
    if test or not BearMod.isEnabled() then return end
    local player=getSpecificPlayer(index)
    if not player then return end
    local adminTest=BearMod.isTestSpawnEnabled() and KentuckyExpress.isAdmin(player)
    local z=math.floor(player:getZ())
    if z~=0 or not screenToIsoX or not screenToIsoY then return end
    local x=math.floor(screenToIsoX(index,getMouseX(),getMouseY(),z))
    local y=math.floor(screenToIsoY(index,getMouseX(),getMouseY(),z))
    if (player:getX()-x-.5)^2+(player:getY()-y-.5)^2>4^2 then return end
    local sq=getCell():getGridSquare(x,y,z)
    if not sq then return end
    local ward=false
    for i=0,sq:getObjects():size()-1 do
        if sq:getObjects():get(i):getModData().BearModSpawnWard then ward=true; break end
    end
    if adminTest then
        -- [KentuckyExpress] Admin -> Wildlife -> Bear.
        KentuckyExpress.adminSubMenu(context, "IGUI_KentuckyExpress_Wildlife",
            "IGUI_KentuckyExpress_Bear"):addOption(getText(ward and "IGUI_BearMod_WardRemove" or "IGUI_BearMod_WardPlace"),
            player,command,ward and "remove" or "place",x,y,z)
    end
    local option=context:addOption(getText("IGUI_BearMod_WardInspect"),player,command,"inspect",x,y,z)
    local tooltip=ISWorldObjectContextMenu.addToolTip()
    tooltip.description=getText("IGUI_BearMod_WardDescription")
    option.toolTip=tooltip
end

Events.OnFillWorldObjectContextMenu.Add(menu)
Events.OnServerCommand.Add(function(module,action,args)
    if module=="BearModWard" and action=="status" and args and args.message then
        local player=getPlayer()
        if player then player:Say(args.message) end
    end
end)
