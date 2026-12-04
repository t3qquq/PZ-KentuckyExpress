--***********************************************************************
-- Railroader / RR_LocoDoors -- HER TWO CAB DOORS as RR_CarDoor swing doors on her own unit
-- (Task 3.H stage W3, owner 2026-11-02; docs/LOCO_WALK_DESIGN.md §7).
--
-- PURE. No engine call (hard rule 3). The adapter is client/Railroader/RR_LocoDoorsClient.lua; the
-- models are RR_Trucks' cab parts (rr_ldoorf / rr_ldoorr), which turn by RR_CarDoor.swingFacing.
--
-- ONE MECHANISM, NOT A COPY (owner's pick, 2026-11-02): the state is RR_CarDoor's, on her own unit
-- (the head of rec.units, kind "loco"), saved by RR_CarDoor.writeMd on HER animal's modData with the
-- caboose's own keys -- front door F = side -1 = rrDoorL (+ rrDoorHpL / MaxL / GoneL, wire bit 1),
-- rear door R = side +1 = rrDoorR (bit 2). An old save carries none of them: both shut and whole.
-- So the swing, the 900 hp, a broken door that stays open for good, the welded new one and the
-- shake under a blow are the caboose's code, run on her.
--
-- KINDS.loco.carDoors IS SET HERE, and it carries NO `animal` field on purpose: RR_Consist.isPartType
-- reads carDoors' animal types as CAR parts, and a multiplayer client would then sweep her cab doors
-- (RR_Trucks' own entities) as orphan car parts. The models stay RR_Trucks.CAB_PARTS'.
--
-- THE GEOMETRY is RR_LocoWalk's (LW.DOORS, mesh metres), turned into RR_CarDoor's frame in TILES:
--   u = -Y S (along her nose), w = X S (model +X = her left = (dirY, -dirX)), S = 1.5 x size --
-- the frame RR_LocoWalk.toLocal and RR_Trucks.cabPoint both use. Both doors open INTO THE CAB
-- (`openU`: the cab's middle from that wall), the leaf toward her middle line.
--***********************************************************************

RR = RR or {}
local LD = {}
RR.LocoDoors = LD

local LW = RR.LocoWalk or require("Railroader/RR_LocoWalk")
if not RR.Consist then pcall(require, "Railroader/RR_Consist") end

LD.SIDE  = { F = -1, R = 1 }         -- RR_CarDoor's side: F = rrDoorL / bit 1, R = rrDoorR / bit 2
LD.ID    = { [-1] = "F", [1] = "R" }
LD.NAME  = { F = "front", R = "rear" }   -- IGUI_RR_DoorName_<name> (the caboose's two strings)
LD.ORDER = { "F", "R" }

local function sgn(x) return (x < 0) and -1 or 1 end

-- specs(size) -> RR_CarDoor carDoors entries for her two doors, in tiles at `size`
function LD.specs(size)
    local S = 1.5 * (tonumber(size) or LW.SIZE)
    local D = LW.DOORS
    local midU = -((D.F.wallY + D.R.wallY) / 2) * S        -- the cab's middle along her, between its end walls
    local out = {}
    for _, id in ipairs(LD.ORDER) do
        local d = D[id]
        local width = math.abs(d.leafTo - d.hingeX) * S
        local wallU = -d.wallY * S
        out[#out + 1] = {
            side = LD.SIDE[id], id = id, type = "swing", name = LD.NAME[id],
            u = -d.hingeY * S, w = d.hingeX * S,               -- the hinge in plan
            leaf = sgn(d.leafTo - d.hingeX),                   -- the shut leaf runs across her, toward her middle
            width = width,
            c = wallU, half = width / 2,                       -- the doorway along her: its wall
            openU = sgn(midU - wallU),                         -- INTO the cab
            soundOpen = "MetalDoorOpen", soundClose = "MetalDoorClose",
        }
    end
    return out
end

LD.SPECS = LD.specs(LW.SIZE)

-- install(): hang the specs on KINDS.loco (idempotent; also called by unit(), in case RR_Consist was
-- loaded after this file)
function LD.install()
    local K = RR.Consist and RR.Consist.KINDS and RR.Consist.KINDS.loco
    if K and K.carDoors ~= LD.SPECS then K.carDoors = LD.SPECS end
    return K ~= nil
end
LD.install()

-- spec(id) -> her door's carDoors entry
function LD.spec(id)
    local side = LD.SIDE[id or ""]
    for _, s in ipairs(LD.SPECS) do if s.side == side then return s end end
    return nil
end

-- unit(rec) -> the unit table her door state lives on: the head of rec.units (kind "loco"), or, for a
-- bare locomotive whose record carries no rec.units yet, a stand-in { kind = "loco", animal } kept on
-- the record. Every change is written to her animal at once (the adapter), and a table met for the
-- first time is read back from it -- so a stand-in replaced by a real units list, or a head unit
-- rebuilt by a coupling, loses nothing but a swing in flight.
-- A standing cut has no locomotive: nil.
function LD.unit(rec)
    if not rec then return nil end
    LD.install()
    local units = rec.units
    if type(units) == "table" and #units > 0 then
        local C = RR.Consist
        local hi = C and C.headIndex and C.headIndex(units)
        local u = hi and units[hi]
        if not u then return nil end
        if u.kind == nil then u.kind = "loco" end
        if u.animal == nil then u.animal = rec.animal end
        return u
    end
    if rec.isCut then return nil end
    local u = rec._doorUnit
    if not u or u.animal ~= rec.animal then
        u = { kind = "loco", animal = rec.animal }
        rec._doorUnit = u
    end
    return u
end

-- doorPoint(pose, id, size) -> x, y: the doorway's middle in the world (where its sound plays)
function LD.doorPoint(pose, id, size)
    local s = LD.spec(id)
    if not (s and pose) then return nil end
    local k = (1.5 * (tonumber(size) or LW.SIZE)) / (1.5 * LW.SIZE)
    local u, w = s.c * k, (s.w + s.leaf * s.width / 2) * k
    local fx, fy = pose.dirX or 1, pose.dirY or 0
    return (pose.x or 0) + u * fx + w * fy, (pose.y or 0) + u * fy - w * fx
end

print("[Railroader] RR_LocoDoors.lua: loaded OK (her cab doors: RR_CarDoor swing doors on her own unit)")
return LD
