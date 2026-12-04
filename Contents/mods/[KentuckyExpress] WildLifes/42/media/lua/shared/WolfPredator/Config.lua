WolfPredatorConfig = WolfPredatorConfig or {}

function WolfPredatorConfig.vars()
    if SandboxVars and SandboxVars.WolfPredator then return SandboxVars.WolfPredator end
    return nil
end

function WolfPredatorConfig.bool(name, default)
    local sv = WolfPredatorConfig.vars()
    if sv and sv[name] ~= nil then return sv[name] == true end
    return default
end

function WolfPredatorConfig.number(name, default)
    local sv = WolfPredatorConfig.vars()
    local value = sv and tonumber(sv[name]) or nil
    if value == nil then return default end
    return value
end

function WolfPredatorConfig.integer(name, default)
    return math.floor(WolfPredatorConfig.number(name, default))
end

return WolfPredatorConfig
