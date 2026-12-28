--[[
    Auto-Stack Bale Area (FS25)

    A placeable with two marked ground areas:
      * DROP area  (yellow posts, 12 x 4 m): put a bale down here and leave it.
      * STACK area (green posts):  the bale is moved into the next free spot
                                   of a neat grid stack and held in place.

    While "stacking" is ON the stacked bales are held still (kinematic), like
    bales on an autoload trailer. Switch stacking OFF ("Release bales") and every
    stacked bale becomes a normal physics bale you can grab with a spear, fork
    or grab. Switch it back ON and any bales still sitting in their spots are
    locked again, and new drops go into the free spots.

    All bales stay normal map bales the whole time (they save with the map as
    usual), the placeable only remembers whether stacking is on or off.
]]

PlaceableAutoStackBaleArea = {}

PlaceableAutoStackBaleArea.MOD_NAME = g_currentModName
PlaceableAutoStackBaleArea.SPEC_NAME = string.format("spec_%s.autoStackBaleArea", g_currentModName)

PlaceableAutoStackBaleArea.SCAN_INTERVAL = 100        -- ms between drop-area checks
PlaceableAutoStackBaleArea.MAX_SETTLED_SPEED = 0.25   -- m/s
PlaceableAutoStackBaleArea.SLOT_FREE_DISTANCE = 1.0   -- a released bale moved further than this frees its spot
PlaceableAutoStackBaleArea.ADOPT_DISTANCE = 0.3       -- loose bales this close to a free spot get snapped in (after loading / turning stacking on)
PlaceableAutoStackBaleArea.INTERACT_MARGIN = 6        -- m around the areas where the toggle is offered
PlaceableAutoStackBaleArea.LABEL_DISTANCE = 30        -- m within which the area labels are drawn
PlaceableAutoStackBaleArea.SIZE_TOLERANCE = 0.05      -- m, bale size match tolerance
PlaceableAutoStackBaleArea.CURB_HALF_THICKNESS = 0.05 -- curb blocks in the i3d are 0.1 m thick
PlaceableAutoStackBaleArea.CURB_MODEL_LENGTH = 10      -- and 10 m long (scaled to the stack area)
PlaceableAutoStackBaleArea.CURB_HEIGHT = 0.45          -- and 0.45 m high
PlaceableAutoStackBaleArea.SELL_RADIUS = 2.5          -- m around the sell spot (outer left corner of the drop area)

local function getSpec(placeable)
    return placeable[PlaceableAutoStackBaleArea.SPEC_NAME]
end

-- text from translations/translation_<lang>.xml, with the English text as fallback
local function getText(key, fallback)
    if g_i18n ~= nil and g_i18n.hasText ~= nil and g_i18n:hasText(key) then
        return g_i18n:getText(key)
    end
    return fallback
end

-- every shape with a rigid body at or below this node (a curb can be one shape
-- or a group of blocks, e.g. made in GIANTS Editor)
local function collectCollisionShapes(node, list)
    list = list or {}
    if getHasClassId(node, ClassIds.SHAPE) and getRigidBodyType(node) ~= RigidBodyType.NONE then
        table.insert(list, node)
    end
    for i = 0, getNumOfChildren(node) - 1 do
        collectCollisionShapes(getChildAt(node, i), list)
    end
    return list
end

local function findChildByName(node, name)
    if getName(node) == name then
        return node
    end
    for i = 0, getNumOfChildren(node) - 1 do
        local found = findChildByName(getChildAt(node, i), name)
        if found ~= nil then
            return found
        end
    end
    return nil
end

local function getTerrainHeight(x, z)
    local terrain = g_terrainNode
    if terrain == nil and g_currentMission ~= nil then
        terrain = g_currentMission.terrainRootNode
    end
    if terrain == nil or terrain == 0 then
        return 0
    end
    return getTerrainHeightAtWorldPos(terrain, x, 0, z)
end

local function getDynamicObjectMask()
    if CollisionFlag ~= nil and CollisionFlag.DYNAMIC_OBJECT ~= nil then
        return CollisionFlag.DYNAMIC_OBJECT
    end
    return nil -- overlapBox default = all bits
end

local function isBaleValid(bale)
    return bale ~= nil and not bale.isDeleted and bale.nodeId ~= nil and bale.nodeId ~= 0 and entityExists(bale.nodeId)
end

local function isBaleMountedElsewhere(bale)
    if bale.dynamicMountObject ~= nil or bale.mountObject ~= nil then
        return true
    end
    if bale.dynamicMountType ~= nil and MountableObject ~= nil and MountableObject.MOUNT_TYPE_NONE ~= nil then
        return bale.dynamicMountType ~= MountableObject.MOUNT_TYPE_NONE
    end
    return false
end

local function markBaleDirty(bale)
    if bale.raiseDirtyFlags ~= nil and bale.physicsObjectDirtyFlag ~= nil then
        bale:raiseDirtyFlags(bale.physicsObjectDirtyFlag)
    end
    if bale.raiseActive ~= nil then
        bale:raiseActive()
    end
end

-- Another vehicle or mod (e.g. an autoload trailer) took one of our held bales.
-- If we leave it kinematic, anything jointed to it (trailer, spear) gets
-- anchored to an immovable bale. Hand it back to normal physics unless the
-- taker is carrying it kinematically itself (base-game mount or linked to a vehicle).
local function releaseTakenBale(bale)
    -- base-game kinematic mounts (mountObject) manage the body type themselves
    if not isBaleValid(bale) or bale.mountObject ~= nil then
        return
    end
    -- Universal Autoload re-adds bales to physics without resetting the body
    -- type, and in bale-collection mode links them to the trailer first, so
    -- always hand the bale back as a normal dynamic body here.
    if getRigidBodyType(bale.nodeId) == RigidBodyType.KINEMATIC then
        setRigidBodyType(bale.nodeId, RigidBodyType.DYNAMIC)
        markBaleDirty(bale)
    end
end

-- Autoload mods (Universal Autoload) remember bales that entered their pickup
-- zone and only forget them when the bale physically leaves it. We teleport
-- bales into the stack, so no "leave" happens and the trailer would later pull
-- them in from any distance. Tell every such trailer to forget the bale.
local function forgetBaleInAutoloaders(bale)
    local vehicleSystem = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
    if vehicleSystem == nil or vehicleSystem.vehicles == nil then
        return
    end
    for _, vehicle in pairs(vehicleSystem.vehicles) do
        local ual = vehicle.spec_universalAutoload
        if ual ~= nil then
            local inAvailable = ual.availableObjects ~= nil and ual.availableObjects[bale] ~= nil
            local inAutoLoading = ual.autoLoadingObjects ~= nil and ual.autoLoadingObjects[bale] ~= nil
            -- bales on the trailer bed (straps off, driven through the drop area)
            local inLoaded = ual.loadedObjects ~= nil and ual.loadedObjects[bale] ~= nil

            if inAvailable or inAutoLoading or inLoaded then
                -- prefer UAL's own functions so its counters and "trailer empty -> reset" logic run
                for _, specClass in pairs(vehicle.specializations or {}) do
                    if type(specClass) == "table" then
                        if inAvailable and type(specClass.removeAvailableObject) == "function" then
                            inAvailable = not pcall(specClass.removeAvailableObject, vehicle, bale)
                        end
                        if inAutoLoading and type(specClass.removeAutoLoadingObject) == "function" then
                            inAutoLoading = not pcall(specClass.removeAutoLoadingObject, vehicle, bale)
                        end
                        if inLoaded and type(specClass.removeLoadedObject) == "function" then
                            inLoaded = not pcall(specClass.removeLoadedObject, vehicle, bale)
                        end
                    end
                end

                -- fallback if the functions weren't found: drop the entries directly
                if inAvailable and ual.availableObjects ~= nil then
                    ual.availableObjects[bale] = nil
                    if ual.totalAvailableCount ~= nil then
                        ual.totalAvailableCount = math.max(0, ual.totalAvailableCount - 1)
                    end
                    if bale.isRoundbale ~= nil and ual.availableBaleCount ~= nil then
                        ual.availableBaleCount = math.max(0, ual.availableBaleCount - 1)
                    end
                end
                if inAutoLoading and ual.autoLoadingObjects ~= nil then
                    ual.autoLoadingObjects[bale] = nil
                end
                if inLoaded and ual.loadedObjects ~= nil then
                    ual.loadedObjects[bale] = nil
                    if ual.totalUnloadCount ~= nil then
                        ual.totalUnloadCount = math.max(0, ual.totalUnloadCount - 1)
                    end
                    if bale.removeDeleteListener ~= nil then
                        bale:removeDeleteListener(vehicle, "ualOnDeleteLoadedObject_Callback")
                    end
                    if next(ual.loadedObjects) == nil then
                        -- trailer is empty: same reset UAL does itself
                        for _, specClass in pairs(vehicle.specializations or {}) do
                            if type(specClass) == "table" and type(specClass.resetLoadingArea) == "function" then
                                pcall(specClass.resetLoadingArea, vehicle)
                                break
                            end
                        end
                    else
                        ual.partiallyUnloaded = true
                    end
                end
            end
        end
    end
end

local function isLocalPlayerOnFoot()
    local player = g_localPlayer
    if player == nil then
        return false
    end
    if player.getIsInVehicle ~= nil then
        return not player:getIsInVehicle()
    end
    return true
end

-- Bale footprint as it sits in the stack. Base-game orientation at rotation 0:
--   round bale : diameter along X, diameter up (Y), width along Z (lying on its side)
--   square bale: width along X, height up (Y), length along Z
local function getBaleDef(bale, uprightRoundBales)
    if bale.isRoundbale then
        local d, w = bale.diameter, bale.width
        if d == nil or w == nil or d <= 0 or w <= 0 then
            return nil
        end
        if uprightRoundBales then
            -- rotate 90 deg around X so the bale stands on its flat end
            return { isRound = true, sizeX = d, sizeY = w, sizeZ = d, rotX = math.pi * 0.5 }
        end
        return { isRound = true, sizeX = d, sizeY = d, sizeZ = w, rotX = 0 }
    end

    local w, h, l = bale.width, bale.height, bale.length
    if w == nil or h == nil or l == nil or w <= 0 or h <= 0 or l <= 0 then
        return nil
    end
    return { isRound = false, sizeX = w, sizeY = h, sizeZ = l, rotX = 0 }
end

local function getDefsMatch(a, b)
    local tol = PlaceableAutoStackBaleArea.SIZE_TOLERANCE
    return a.isRound == b.isRound
        and math.abs(a.sizeX - b.sizeX) < tol
        and math.abs(a.sizeY - b.sizeY) < tol
        and math.abs(a.sizeZ - b.sizeZ) < tol
end

local function getLocalPlayerPosition()
    local player = g_localPlayer
    if player == nil then
        return nil
    end
    if player.getCurrentVehicle ~= nil then
        local vehicle = player:getCurrentVehicle()
        if vehicle ~= nil and vehicle.rootNode ~= nil then
            return getWorldTranslation(vehicle.rootNode)
        end
    end
    if player.rootNode ~= nil and player.rootNode ~= 0 then
        return getWorldTranslation(player.rootNode)
    end
    return nil
end

local function isPointInArea(area, x, y, z, margin)
    local lx, _, lz = worldToLocal(area.node, x, y, z)
    return math.abs(lx) <= area.width * 0.5 + margin and math.abs(lz) <= area.length * 0.5 + margin
end

local function combineFlags(names)
    local value = 0
    if CollisionFlag == nil then
        return value
    end
    for _, name in ipairs(names) do
        local flag = CollisionFlag[name]
        if type(flag) == "number" then
            value = bit32.bor(value, flag)
        end
    end
    return value
end

PlaceableAutoStackBaleArea.loggedCollision = false

function PlaceableAutoStackBaleArea.setupPostCollision(rootNode)
    -- group = what raycasts (construction selection) can hit
    -- posts: mask 0 = never physically block anything (drive/walk through them)
    -- curbs: solid against bales, vehicles, players and animals
    local group = combineFlags({ "STATIC_OBJECT", "BUILDING" })
    local curbMask = combineFlags({ "VEHICLE", "PLAYER", "DYNAMIC_OBJECT", "ANIMAL" })
    if group == 0 then
        return
    end

    local function apply(node, inCurb)
        -- everything under a node named curb... (curbLeft, curbRight) counts as curb,
        -- whatever the blocks themselves are called
        inCurb = inCurb or string.sub(getName(node), 1, 4) == "curb"
        if getHasClassId(node, ClassIds.SHAPE) and getRigidBodyType(node) ~= RigidBodyType.NONE then
            local oldGroup, oldMask = getCollisionFilter(node)
            local newGroup = bit32.bor(oldGroup or 0, group)
            local newMask = 0
            if inCurb then
                newMask = bit32.bor(oldMask or 0, curbMask)
            end
            setCollisionFilter(node, newGroup, newMask)
            if not PlaceableAutoStackBaleArea.loggedCollision then
                PlaceableAutoStackBaleArea.loggedCollision = true
                print(string.format("AutoStackBaleArea: corner post collision group %s -> %s, mask %s -> %s",
                    tostring(oldGroup), tostring(newGroup), tostring(oldMask), tostring(newMask)))
            end
        end
        for i = 0, getNumOfChildren(node) - 1 do
            apply(getChildAt(node, i), inCurb)
        end
    end
    apply(rootNode, false)
end

------------------------------------------------------------------------------------------
-- Specialization setup
------------------------------------------------------------------------------------------

function PlaceableAutoStackBaleArea.prerequisitesPresent(specializations)
    return true
end

function PlaceableAutoStackBaleArea.registerFunctions(placeableType)
    SpecializationUtil.registerFunction(placeableType, "setBaleStackingActive", PlaceableAutoStackBaleArea.setBaleStackingActive)
    SpecializationUtil.registerFunction(placeableType, "getBaleStackingActive", PlaceableAutoStackBaleArea.getBaleStackingActive)
    SpecializationUtil.registerFunction(placeableType, "asbaOverlapCallback", PlaceableAutoStackBaleArea.asbaOverlapCallback)
    SpecializationUtil.registerFunction(placeableType, "asbaScanDropArea", PlaceableAutoStackBaleArea.asbaScanDropArea)
    SpecializationUtil.registerFunction(placeableType, "asbaTryStackBale", PlaceableAutoStackBaleArea.asbaTryStackBale)
    SpecializationUtil.registerFunction(placeableType, "asbaBuildSlots", PlaceableAutoStackBaleArea.asbaBuildSlots)
    SpecializationUtil.registerFunction(placeableType, "asbaGetSlotWorldTransform", PlaceableAutoStackBaleArea.asbaGetSlotWorldTransform)
    SpecializationUtil.registerFunction(placeableType, "asbaPutBaleInSlot", PlaceableAutoStackBaleArea.asbaPutBaleInSlot)
    SpecializationUtil.registerFunction(placeableType, "asbaFreeSlot", PlaceableAutoStackBaleArea.asbaFreeSlot)
    SpecializationUtil.registerFunction(placeableType, "asbaTrackBaleInSlot", PlaceableAutoStackBaleArea.asbaTrackBaleInSlot)
    SpecializationUtil.registerFunction(placeableType, "asbaHoldCoveredInPlace", PlaceableAutoStackBaleArea.asbaHoldCoveredInPlace)
    SpecializationUtil.registerFunction(placeableType, "asbaPruneSlots", PlaceableAutoStackBaleArea.asbaPruneSlots)
    SpecializationUtil.registerFunction(placeableType, "asbaAdoptBales", PlaceableAutoStackBaleArea.asbaAdoptBales)
    SpecializationUtil.registerFunction(placeableType, "asbaGetStackedCount", PlaceableAutoStackBaleArea.asbaGetStackedCount)
    SpecializationUtil.registerFunction(placeableType, "asbaShowWarning", PlaceableAutoStackBaleArea.asbaShowWarning)
    SpecializationUtil.registerFunction(placeableType, "asbaPositionCurbs", PlaceableAutoStackBaleArea.asbaPositionCurbs)
    SpecializationUtil.registerFunction(placeableType, "asbaSnapPostsToGround", PlaceableAutoStackBaleArea.asbaSnapPostsToGround)
    SpecializationUtil.registerFunction(placeableType, "asbaMatchCurbsToBale", PlaceableAutoStackBaleArea.asbaMatchCurbsToBale)
    SpecializationUtil.registerFunction(placeableType, "asbaSetCurbHalfWidth", PlaceableAutoStackBaleArea.asbaSetCurbHalfWidth)
    SpecializationUtil.registerFunction(placeableType, "asbaIsSlotCovered", PlaceableAutoStackBaleArea.asbaIsSlotCovered)
    SpecializationUtil.registerFunction(placeableType, "asbaReleaseUncovered", PlaceableAutoStackBaleArea.asbaReleaseUncovered)
    SpecializationUtil.registerFunction(placeableType, "asbaOccupiedCallback", PlaceableAutoStackBaleArea.asbaOccupiedCallback)
    SpecializationUtil.registerFunction(placeableType, "asbaIsSlotBlocked", PlaceableAutoStackBaleArea.asbaIsSlotBlocked)
    SpecializationUtil.registerFunction(placeableType, "asbaGetSellPoint", PlaceableAutoStackBaleArea.asbaGetSellPoint)
    SpecializationUtil.registerFunction(placeableType, "asbaSellArea", PlaceableAutoStackBaleArea.asbaSellArea)
end

function PlaceableAutoStackBaleArea.registerEventListeners(placeableType)
    SpecializationUtil.registerEventListener(placeableType, "onLoad", PlaceableAutoStackBaleArea)
    SpecializationUtil.registerEventListener(placeableType, "onFinalizePlacement", PlaceableAutoStackBaleArea)
    SpecializationUtil.registerEventListener(placeableType, "onDelete", PlaceableAutoStackBaleArea)
    SpecializationUtil.registerEventListener(placeableType, "onUpdate", PlaceableAutoStackBaleArea)
    SpecializationUtil.registerEventListener(placeableType, "onDraw", PlaceableAutoStackBaleArea)
    SpecializationUtil.registerEventListener(placeableType, "onReadStream", PlaceableAutoStackBaleArea)
    SpecializationUtil.registerEventListener(placeableType, "onWriteStream", PlaceableAutoStackBaleArea)
end

function PlaceableAutoStackBaleArea.registerXMLPaths(schema, basePath)
    schema:setXMLSpecializationType("AutoStackBaleArea")
    local key = basePath .. ".autoStackBaleArea"
    schema:register(XMLValueType.FLOAT, key .. ".dropArea#x", "Drop area center X (local)", 0)
    schema:register(XMLValueType.FLOAT, key .. ".dropArea#z", "Drop area center Z (local)", 8)
    schema:register(XMLValueType.FLOAT, key .. ".dropArea#width", "Drop area width (X)", 12)
    schema:register(XMLValueType.FLOAT, key .. ".dropArea#length", "Drop area length (Z)", 4)
    schema:register(XMLValueType.FLOAT, key .. ".stackArea#x", "Stack area center X (local)", 0)
    schema:register(XMLValueType.FLOAT, key .. ".stackArea#z", "Stack area center Z (local)", 0)
    schema:register(XMLValueType.FLOAT, key .. ".stackArea#width", "Stack area width (X)", 12)
    schema:register(XMLValueType.FLOAT, key .. ".stackArea#length", "Stack area length (Z)", 10)
    schema:register(XMLValueType.FLOAT, key .. ".stackArea#maxHeight", "Max stack height in m", 5)
    schema:register(XMLValueType.INT, key .. ".stackArea#maxLayers", "Max number of layers", 4)
    schema:register(XMLValueType.FLOAT, key .. ".stackArea#spacing", "Side-to-side gap between bales in m (negative = slight overlap)", 0.01)
    schema:register(XMLValueType.FLOAT, key .. ".stackArea#rowSpacing", "Front-to-back gap between rows in m (negative = slight overlap)", 0.01)
    schema:register(XMLValueType.FLOAT, key .. ".stackArea#layerGap", "Vertical gap between layers in m", 0.005)
    schema:register(XMLValueType.BOOL, key .. "#roundBalePyramid", "Stack lying round bales as a pyramid (upper bales sit in the grooves)", true)
    schema:register(XMLValueType.FLOAT, key .. ".stackArea#floorOffset", "Extra height above terrain for the bottom layer", 0.02)
    schema:register(XMLValueType.BOOL, key .. "#uprightRoundBales", "Stand round bales on their flat end", false)
    schema:register(XMLValueType.BOOL, key .. "#showLabels", "Show floating area labels when nearby", true)
    schema:register(XMLValueType.BOOL, key .. ".curbs#enabled", "Concrete curbs along both sides of the stack that stop the bottom round bales rolling out", true)
    schema:register(XMLValueType.FLOAT, key .. ".curbs#height", "Curb height above ground in m", 0.45)
    schema:register(XMLValueType.FLOAT, key .. ".curbs#thickness", "Curb thickness in m", 0.1)
    schema:register(XMLValueType.FLOAT, key .. ".curbs#modelLength", "Length of the curb as modelled in the i3d (it is stretched to the stack area length)", 10)
    schema:register(XMLValueType.FLOAT, key .. ".curbs#gap", "Gap between the curb's top edge and the outermost bales in m", 0.02)
    schema:register(XMLValueType.BOOL, key .. "#releaseFromTop", "When released, only free bales with nothing resting on them; lower bales free up as the ones above are taken", false)
    schema:register(XMLValueType.BOOL, key .. "#requireStill", "Only stack bales that have stopped moving", false)
    schema:register(XMLValueType.INT, key .. "#settleTime", "ms a bale must be in the drop area before it is stacked", 0)
    schema:register(XMLValueType.INT, key .. "#balesPerStep", "How many bales may be stacked per check (every 0.1 s)", 8)
    schema:setXMLSpecializationType()
end

function PlaceableAutoStackBaleArea.registerSavegameXMLPaths(schema, basePath)
    schema:register(XMLValueType.BOOL, basePath .. "#stackingActive", "Bale stacking active (bales held in place)", true)
    schema:register(XMLValueType.FLOAT, basePath .. "#curbHalfWidth", "Where the curbs were moved to", nil)
    schema:register(XMLValueType.INT, basePath .. "#curbGroup", "Curb collision group matched to the bales", nil)
    schema:register(XMLValueType.INT, basePath .. "#curbMask", "Curb collision mask matched to the bales", nil)
end

------------------------------------------------------------------------------------------
-- Lifecycle
------------------------------------------------------------------------------------------

function PlaceableAutoStackBaleArea:onLoad(savegame)
    local spec = getSpec(self)
    local xmlFile = self.xmlFile
    local key = "placeable.autoStackBaleArea"

    local function loadArea(areaKey, name, defX, defZ, defW, defL)
        local area = {}
        area.x = xmlFile:getValue(areaKey .. "#x", defX)
        area.z = xmlFile:getValue(areaKey .. "#z", defZ)
        area.width = xmlFile:getValue(areaKey .. "#width", defW)
        area.length = xmlFile:getValue(areaKey .. "#length", defL)
        area.node = createTransformGroup(name)
        link(self.rootNode, area.node)
        setTranslation(area.node, area.x, 0, area.z)
        return area
    end

    spec.dropArea = loadArea(key .. ".dropArea", "asbaDropArea", 0, 8, 12, 4)
    spec.stackArea = loadArea(key .. ".stackArea", "asbaStackArea", 0, 0, 12, 10)
    spec.maxHeight = xmlFile:getValue(key .. ".stackArea#maxHeight", 5)
    spec.maxLayers = math.max(1, xmlFile:getValue(key .. ".stackArea#maxLayers", 4))
    spec.spacing = math.max(-0.15, xmlFile:getValue(key .. ".stackArea#spacing", 0.01))
    spec.rowSpacing = math.max(-0.15, xmlFile:getValue(key .. ".stackArea#rowSpacing", 0.01))
    spec.layerGap = math.max(0, xmlFile:getValue(key .. ".stackArea#layerGap", 0.005))
    spec.roundBalePyramid = xmlFile:getValue(key .. "#roundBalePyramid", true)
    spec.floorOffset = xmlFile:getValue(key .. ".stackArea#floorOffset", 0.02)
    spec.uprightRoundBales = xmlFile:getValue(key .. "#uprightRoundBales", false)
    spec.showLabels = xmlFile:getValue(key .. "#showLabels", true)
    spec.settleTime = math.max(0, xmlFile:getValue(key .. "#settleTime", 0))
    spec.requireStill = xmlFile:getValue(key .. "#requireStill", false)
    spec.releaseFromTop = xmlFile:getValue(key .. "#releaseFromTop", false)

    -- concrete curbs along the left/right sides of the stack
    spec.curbGap = math.max(-0.1, xmlFile:getValue(key .. ".curbs#gap", 0.02))
    spec.curbHeight = xmlFile:getValue(key .. ".curbs#height", PlaceableAutoStackBaleArea.CURB_HEIGHT)
    spec.curbHalfThickness = xmlFile:getValue(key .. ".curbs#thickness", PlaceableAutoStackBaleArea.CURB_HALF_THICKNESS * 2) * 0.5
    spec.curbModelLength = math.max(0.1, xmlFile:getValue(key .. ".curbs#modelLength", PlaceableAutoStackBaleArea.CURB_MODEL_LENGTH))
    spec.curbHalfWidth = spec.stackArea.width * 0.5 + spec.curbHalfThickness
    spec.posts = {}
    for _, prefix in ipairs({ "dropCorner", "stackCorner" }) do
        for i = 1, 4 do
            local node = findChildByName(self.rootNode, prefix .. i)
            if node ~= nil then
                table.insert(spec.posts, node)
            end
        end
    end

    local curbsEnabled = xmlFile:getValue(key .. ".curbs#enabled", true)
    local left = findChildByName(self.rootNode, "curbLeft")
    local right = findChildByName(self.rootNode, "curbRight")
    if left ~= nil and right ~= nil then
        if curbsEnabled then
            spec.curbs = {
                { node = left, shapes = collectCollisionShapes(left) },
                { node = right, shapes = collectCollisionShapes(right) }
            }
        else
            for _, node in ipairs({ left, right }) do
                setVisibility(node, false)
                for _, shape in ipairs(collectCollisionShapes(node)) do
                    removeFromPhysics(shape)
                end
            end
        end
    end
    spec.balesPerStep = math.max(1, xmlFile:getValue(key .. "#balesPerStep", 8))

    -- the stack fills from the side furthest from the drop area towards it
    spec.farSign = (spec.dropArea.z >= spec.stackArea.z) and -1 or 1

    -- The construction screen only lets you select/sell a placeable by clicking
    -- one of its collision shapes, and it only "sees" shapes in the building /
    -- static-object collision groups. The hand-written posts have no group set,
    -- so put them in those groups here.
    PlaceableAutoStackBaleArea.setupPostCollision(self.rootNode)

    spec.slotHelper = createTransformGroup("asbaSlotHelper")
    link(spec.stackArea.node, spec.slotHelper)

    spec.stackingActive = true
    spec.isPlaced = false
    spec.slots = {}
    spec.slotDef = nil
    spec.baleToSlot = {}
    spec.foundBales = {}
    spec.settleTimers = {}
    spec.scanTimer = 0
    spec.adoptPending = false
    spec.warningTimer = 0
    spec.playerInRange = false
    spec.drawableAdded = false
    spec.sellMode = false

    if self.isClient then
        spec.activatable = AutoStackBaleAreaActivatable.new(self)
        spec.activatable:updateText()
    end
end

function PlaceableAutoStackBaleArea:loadFromXMLFile(xmlFile, key)
    local spec = getSpec(self)
    spec.stackingActive = xmlFile:getValue(key .. "#stackingActive", true)
    spec.curbHalfWidth = xmlFile:getValue(key .. "#curbHalfWidth", spec.curbHalfWidth)
    local group = xmlFile:getValue(key .. "#curbGroup")
    local mask = xmlFile:getValue(key .. "#curbMask")
    if group ~= nil and mask ~= nil then
        spec.curbGroup, spec.curbMask = group, mask
    end
    if spec.activatable ~= nil then
        spec.activatable:updateText()
    end
end

function PlaceableAutoStackBaleArea:saveToXMLFile(xmlFile, key, usedModNames)
    local spec = getSpec(self)
    xmlFile:setValue(key .. "#stackingActive", spec.stackingActive)
    if spec.curbs ~= nil then
        xmlFile:setValue(key .. "#curbHalfWidth", spec.curbHalfWidth)
        if spec.curbGroup ~= nil and spec.curbMask ~= nil then
            xmlFile:setValue(key .. "#curbGroup", spec.curbGroup)
            xmlFile:setValue(key .. "#curbMask", spec.curbMask)
        end
    end
end

function PlaceableAutoStackBaleArea:onFinalizePlacement()
    local spec = getSpec(self)
    spec.isPlaced = true
    self:asbaSnapPostsToGround()
    self:asbaPositionCurbs()
    -- bales from the savegame are loaded by now or on the next frames; pick up
    -- whatever already sits in the stack spots on the first server update
    spec.adoptPending = true
    spec.adoptDelay = 0
    self:raiseActive()
end

function PlaceableAutoStackBaleArea:onDelete()
    local spec = getSpec(self)
    if spec == nil then
        return
    end

    if self.isServer and spec.slots ~= nil then
        for _, slot in ipairs(spec.slots) do
            if slot.bale ~= nil then
                local bale = slot.bale
                self:asbaFreeSlot(slot)
                if isBaleValid(bale) then
                    setRigidBodyType(bale.nodeId, RigidBodyType.DYNAMIC)
                    markBaleDirty(bale)
                end
            end
        end
    end

    if spec.activatable ~= nil and spec.playerInRange then
        g_currentMission.activatableObjectsSystem:removeActivatable(spec.activatable)
        spec.playerInRange = false
    end
    if spec.drawableAdded then
        g_currentMission:removeDrawable(self)
        spec.drawableAdded = false
    spec.sellMode = false
    end
end

function PlaceableAutoStackBaleArea:onReadStream(streamId, connection)
    local spec = getSpec(self)
    spec.stackingActive = streamReadBool(streamId)
    spec.curbHalfWidth = streamReadFloat32(streamId)
    self:asbaPositionCurbs()
    if spec.activatable ~= nil then
        spec.activatable:updateText()
    end
end

function PlaceableAutoStackBaleArea:onWriteStream(streamId, connection)
    local spec = getSpec(self)
    streamWriteBool(streamId, spec.stackingActive)
    streamWriteFloat32(streamId, spec.curbHalfWidth)
end

function PlaceableAutoStackBaleArea:onUpdate(dt)
    local spec = getSpec(self)
    if not spec.isPlaced then
        return
    end

    if self.isServer then
        if spec.adoptPending then
            spec.adoptDelay = spec.adoptDelay - dt
            if spec.adoptDelay <= 0 then
                spec.adoptPending = false
                if spec.stackingActive then
                    -- held stack: snap every bale exactly into its spot and hold it
                    self:asbaAdoptBales(true, true)
                else
                    -- released stack: never move the bales (they have settled
                    -- against each other, moving them makes them push apart),
                    -- just remember which spot each one is in
                    self:asbaAdoptBales(false, false)
                    if spec.releaseFromTop then
                        self:asbaHoldCoveredInPlace()
                    end
                end
            end
        end

        spec.scanTimer = spec.scanTimer + dt
        if spec.scanTimer >= PlaceableAutoStackBaleArea.SCAN_INTERVAL then
            local elapsed = spec.scanTimer
            spec.scanTimer = 0
            self:asbaPruneSlots()
            if not spec.stackingActive then
                self:asbaReleaseUncovered()
            end
            if spec.stackingActive then
                self:asbaScanDropArea(elapsed)
            end
        end
    end

    if spec.warningTimer > 0 then
        spec.warningTimer = spec.warningTimer - dt
    end

    if self.isClient then
        local inRange = false
        local x, y, z = getLocalPlayerPosition()
        if x ~= nil and g_currentMission.accessHandler:canPlayerAccess(self) then
            local margin = PlaceableAutoStackBaleArea.INTERACT_MARGIN
            inRange = isPointInArea(spec.dropArea, x, y, z, margin) or isPointInArea(spec.stackArea, x, y, z, margin)
        end

        local sellMode = false
        if inRange and isLocalPlayerOnFoot() then
            local px, py, pz = self:asbaGetSellPoint()
            sellMode = MathUtil.vector3Length(x - px, 0, z - pz) <= PlaceableAutoStackBaleArea.SELL_RADIUS
        end
        if sellMode ~= spec.sellMode then
            spec.sellMode = sellMode
            spec.activatable:updateText()
        end

        if inRange ~= spec.playerInRange then
            spec.playerInRange = inRange
            if inRange then
                g_currentMission.activatableObjectsSystem:addActivatable(spec.activatable)
            else
                g_currentMission.activatableObjectsSystem:removeActivatable(spec.activatable)
            end
        end

        local showLabels = false
        if spec.showLabels and x ~= nil then
            local cx, cy, cz = getWorldTranslation(spec.stackArea.node)
            showLabels = MathUtil.vector3Length(x - cx, y - cy, z - cz) < PlaceableAutoStackBaleArea.LABEL_DISTANCE
        end
        if showLabels ~= spec.drawableAdded then
            spec.drawableAdded = showLabels
            if showLabels then
                g_currentMission:addDrawable(self)
            else
                g_currentMission:removeDrawable(self)
            end
        end
    end

    self:raiseActive()
end

function PlaceableAutoStackBaleArea:onDraw()
    local spec = getSpec(self)
    if not spec.drawableAdded or Utils.renderTextAtWorldPosition == nil then
        return
    end

    local x, _, z = getWorldTranslation(spec.dropArea.node)
    Utils.renderTextAtWorldPosition(x, getTerrainHeight(x, z) + 1.2, z, getText("asba_label_drop", "BALE DROP"), getCorrectTextSize(0.016), 0)

    local sx, _, sz = getWorldTranslation(spec.stackArea.node)
    local state = getText("asba_state_locked", "STACKING (bales locked)")
    if not spec.stackingActive then
        if spec.releaseFromTop then
            state = getText("asba_state_releasedTop", "RELEASED (top bales free)")
        else
            state = getText("asba_state_released", "RELEASED (bales free)")
        end
    end
    local text = string.format(getText("asba_label_stack", "BALE STACK - %s"), state)
    if self.isServer then
        local count, total = self:asbaGetStackedCount()
        if total > 0 then
            text = string.format("%s  %d/%d", text, count, total)
        end
    end
    Utils.renderTextAtWorldPosition(sx, getTerrainHeight(sx, sz) + 1.2, sz, text, getCorrectTextSize(0.016), 0)

    local px, py, pz = self:asbaGetSellPoint()
    Utils.renderTextAtWorldPosition(px, py + 1.0, pz, getText("asba_label_sell", "SELL SPOT (on foot)"), getCorrectTextSize(0.012), 0)
end

-- outer left corner of the drop area, on the side away from the stack
function PlaceableAutoStackBaleArea:asbaGetSellPoint()
    local spec = getSpec(self)
    local area = spec.dropArea
    local outer = (area.z >= spec.stackArea.z) and 1 or -1
    local x, _, z = localToWorld(area.node, -area.width * 0.5, 0, outer * area.length * 0.5)
    return x, getTerrainHeight(x, z), z
end

-- server side: pay out like the construction screen would and remove the placeable
function PlaceableAutoStackBaleArea:asbaSellArea()
    if not self.isServer or self.isDeleted or self.isDeleting then
        return
    end
    local canSell = true
    if self.canBeSold ~= nil then
        canSell = self:canBeSold()
    end
    if not canSell then
        return
    end

    local price = 0
    if self.getSellPrice ~= nil then
        price = self:getSellPrice() or 0
    end
    local moneyType = MoneyType.SHOP_PROPERTY_SELL or MoneyType.SHOP_VEHICLE_SELL or MoneyType.OTHER
    if price > 0 then
        g_currentMission:addMoney(price, self:getOwnerFarmId(), moneyType, true, true)
    end
    if self.onSell ~= nil then
        self:onSell()
    end
    self:delete()
end

------------------------------------------------------------------------------------------
-- Stacking state
------------------------------------------------------------------------------------------

function PlaceableAutoStackBaleArea:getBaleStackingActive()
    return getSpec(self).stackingActive
end

function PlaceableAutoStackBaleArea:setBaleStackingActive(isActive, noEventSend)
    local spec = getSpec(self)
    spec.stackingActive = isActive

    AutoStackBaleAreaStateEvent.sendEvent(self, isActive, noEventSend)

    if self.isServer then
        if isActive then
            -- lock every bale still in its spot and snap nearby loose ones in
            self:asbaPruneSlots()
            for _, slot in ipairs(spec.slots) do
                if slot.bale ~= nil then
                    self:asbaPutBaleInSlot(slot.bale, slot, true)
                end
            end
            self:asbaAdoptBales(true)
        else
            self:asbaReleaseUncovered()
            table.clear(spec.settleTimers)
        end
    end

    if spec.activatable ~= nil then
        spec.activatable:updateText()
    end
end

------------------------------------------------------------------------------------------
-- Slot grid
------------------------------------------------------------------------------------------

function PlaceableAutoStackBaleArea:asbaBuildSlots(def)
    local spec = getSpec(self)
    local area = spec.stackArea
    local gapX = spec.spacing
    local gapZ = spec.rowSpacing
    local pitchX = def.sizeX + gapX
    local pitchZ = def.sizeZ + gapZ

    local cols = math.floor((area.width + gapX) / pitchX)
    local rows = math.floor((area.length + gapZ) / pitchZ)

    -- lying round bales can nest in the grooves of the layer below (pyramid)
    local pyramid = def.isRound and def.rotX == 0 and spec.roundBalePyramid
    local rise
    if pyramid then
        -- centre-to-centre distance of two touching round bales = diameter
        local half = pitchX * 0.5
        rise = math.sqrt(math.max(0, def.sizeY * def.sizeY - half * half)) + spec.layerGap
    else
        rise = def.sizeY + spec.layerGap
    end
    local layers = 1 + math.floor((spec.maxHeight - def.sizeY) / rise + 0.0001)
    layers = math.max(1, math.min(spec.maxLayers, layers))
    if pyramid then
        layers = math.min(layers, cols)
    end

    spec.slots = {}
    spec.slotDef = def

    if cols < 1 or rows < 1 then
        return
    end

    -- centre the grid inside the area
    local usedX = cols * def.sizeX + (cols - 1) * gapX
    local usedZ = rows * def.sizeZ + (rows - 1) * gapZ
    local startX = -usedX * 0.5 + def.sizeX * 0.5

    -- slide the curbs in so their top edge touches the outermost bottom bales.
    -- A lying round bale curves away towards the ground, so at curb height its
    -- side is further in than its widest point: move the curb in by that much.
    local inset = 0
    if def.isRound and def.rotX == 0 then
        local r = def.sizeY * 0.5
        local below = r + spec.floorOffset - spec.curbHeight -- curb top below bale centre
        if below > 0 and below < r then
            inset = r - math.sqrt(r * r - below * below)
        end
    end
    self:asbaSetCurbHalfWidth(usedX * 0.5 - inset + spec.curbGap + spec.curbHalfThickness)

    local function terrainUnder(lx, lz, halfX, halfZ)
        local h = -math.huge
        for _, corner in ipairs({ { -1, -1 }, { 1, -1 }, { -1, 1 }, { 1, 1 }, { 0, 0 } }) do
            local wx, _, wz = localToWorld(area.node, lx + corner[1] * halfX, 0, lz + corner[2] * halfZ)
            h = math.max(h, getTerrainHeight(wx, wz))
        end
        return h + spec.floorOffset
    end

    for r = 1, rows do
        -- row 1 is the far side (away from the drop area)
        local offsetFromFar = (r - 1) * pitchZ + def.sizeZ * 0.5
        local lz = spec.farSign * (usedZ * 0.5 - offsetFromFar)

        -- a pyramid row needs one common floor height so the bales nest properly
        local rowBaseY = nil
        if pyramid then
            rowBaseY = terrainUnder(0, lz, usedX * 0.5, def.sizeZ * 0.5)
        end

        for layer = 1, layers do
            local layerCols = cols
            local layerOffsetX = 0
            if pyramid then
                layerCols = cols - (layer - 1)
                layerOffsetX = (layer - 1) * pitchX * 0.5
            end

            for c = 1, layerCols do
                local lx = startX + (c - 1) * pitchX + layerOffsetX
                local baseY = rowBaseY or terrainUnder(lx, lz, def.sizeX * 0.5, def.sizeZ * 0.5)
                table.insert(spec.slots, {
                    row = r, col = c, layer = layer,
                    lx = lx, lz = lz,
                    baseY = baseY,
                    yOffset = (layer - 1) * rise,
                    bale = nil
                })
            end
        end
    end

    -- fill order: far row first, bottom layer to top, left to right
    table.sort(spec.slots, function(a, b)
        if a.row ~= b.row then return a.row < b.row end
        if a.layer ~= b.layer then return a.layer < b.layer end
        return a.col < b.col
    end)

    setTranslation(spec.slotHelper, 0, 0, 0)
    setRotation(spec.slotHelper, def.rotX, 0, 0)
    spec.slotRotX, spec.slotRotY, spec.slotRotZ = getWorldRotation(spec.slotHelper)
end

function PlaceableAutoStackBaleArea:asbaGetSlotWorldTransform(slot)
    local spec = getSpec(self)
    local def = spec.slotDef
    local wx, _, wz = localToWorld(spec.stackArea.node, slot.lx, 0, slot.lz)
    local wy = slot.baseY + slot.yOffset + def.sizeY * 0.5
    return wx, wy, wz, spec.slotRotX, spec.slotRotY, spec.slotRotZ
end

function PlaceableAutoStackBaleArea:asbaGetStackedCount()
    local spec = getSpec(self)
    local count = 0
    for _, slot in ipairs(spec.slots) do
        if slot.bale ~= nil then
            count = count + 1
        end
    end
    return count, #spec.slots
end

function PlaceableAutoStackBaleArea.onStackedBaleDeleted(self, bale)
    local spec = getSpec(self)
    local slot = spec.baleToSlot[bale]
    if slot ~= nil then
        slot.bale = nil
        spec.baleToSlot[bale] = nil
    end
end

-- Base-game bale loaders (e.g. Anderson RBM2000) keep the platform in the unload
-- position while unloadingMover.balesInTrigger isn't empty, and their trigger
-- ignores bales that aren't DYNAMIC. We teleport the bale and make it kinematic,
-- so its "leave" never registers. Drop it from every loader's list ourselves,
-- the same way BaleLoader:mountBale does.
local function forgetBaleInBaleLoaders(bale)
    local vehicleSystem = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
    if vehicleSystem == nil or vehicleSystem.vehicles == nil then
        return
    end
    for _, vehicle in pairs(vehicleSystem.vehicles) do
        local loaderSpec = vehicle.spec_baleLoader
        local mover = loaderSpec ~= nil and loaderSpec.unloadingMover or nil

        -- Some loaders join the unloaded bales together until the unload is
        -- finished. Moving one of them would yank the whole group, so drop
        -- those joins now (the loader does the same when it finishes).
        if loaderSpec ~= nil and loaderSpec.baleJoints ~= nil and #loaderSpec.baleJoints > 0 then
            local ownsBale = mover ~= nil and mover.balesInTrigger ~= nil and mover.balesInTrigger[bale] ~= nil
            if not ownsBale and vehicle.rootNode ~= nil and bale.nodeId ~= nil then
                local vx, vy, vz = getWorldTranslation(vehicle.rootNode)
                local bx, by, bz = getWorldTranslation(bale.nodeId)
                ownsBale = MathUtil.vector3Length(vx - bx, vy - by, vz - bz) < 25
            end
            if ownsBale then
                for i = #loaderSpec.baleJoints, 1, -1 do
                    removeJoint(loaderSpec.baleJoints[i])
                    loaderSpec.baleJoints[i] = nil
                end
            end
        end

        if mover ~= nil and mover.balesInTrigger ~= nil and mover.balesInTrigger[bale] ~= nil then
            mover.balesInTrigger[bale] = nil
            if bale.removeDeleteListener ~= nil then
                bale:removeDeleteListener(vehicle, "onBaleMoverBaleRemoved")
            end
        end
    end
end

function PlaceableAutoStackBaleArea:asbaPutBaleInSlot(bale, slot, lock)
    local spec = getSpec(self)
    local x, y, z, rx, ry, rz = self:asbaGetSlotWorldTransform(slot)

    self:asbaMatchCurbsToBale(bale)
    forgetBaleInBaleLoaders(bale)
    removeFromPhysics(bale.nodeId)
    setTranslation(bale.nodeId, x, y, z)
    setWorldRotation(bale.nodeId, rx, ry, rz)
    addToPhysics(bale.nodeId)

    if lock then
        setRigidBodyType(bale.nodeId, RigidBodyType.KINEMATIC)
    else
        setLinearVelocity(bale.nodeId, 0, 0, 0)
        setAngularVelocity(bale.nodeId, 0, 0, 0)
    end

    forgetBaleInAutoloaders(bale)

    if slot.bale ~= bale then
        slot.bale = bale
        spec.baleToSlot[bale] = slot
        if bale.addDeleteListener ~= nil then
            bale:addDeleteListener(self, PlaceableAutoStackBaleArea.onStackedBaleDeleted)
        end
    end

    markBaleDirty(bale)
end

-- remember that a bale sits in this spot without touching it
function PlaceableAutoStackBaleArea:asbaTrackBaleInSlot(bale, slot)
    local spec = getSpec(self)
    self:asbaMatchCurbsToBale(bale)
    slot.bale = bale
    spec.baleToSlot[bale] = slot
    if bale.addDeleteListener ~= nil then
        bale:addDeleteListener(self, PlaceableAutoStackBaleArea.onStackedBaleDeleted)
    end
end

-- top-down release after loading: hold the covered bales where they lie
function PlaceableAutoStackBaleArea:asbaHoldCoveredInPlace()
    local spec = getSpec(self)
    if spec.slotDef == nil then
        return
    end
    for _, slot in ipairs(spec.slots) do
        local bale = slot.bale
        if bale ~= nil and isBaleValid(bale) and self:asbaIsSlotCovered(slot) then
            setRigidBodyType(bale.nodeId, RigidBodyType.KINEMATIC)
            markBaleDirty(bale)
        end
    end
end

function PlaceableAutoStackBaleArea:asbaFreeSlot(slot)
    local spec = getSpec(self)
    local bale = slot.bale
    if bale ~= nil then
        spec.baleToSlot[bale] = nil
        if bale.removeDeleteListener ~= nil and not bale.isDeleted then
            bale:removeDeleteListener(self, PlaceableAutoStackBaleArea.onStackedBaleDeleted)
        end
    end
    slot.bale = nil
end

-- free spots whose bale is gone or was carried away; reset the grid once empty
local function moveStaticShape(node, x, y, z, sx, sy, sz, group, mask)
    local oldGroup, oldMask = getCollisionFilter(node)
    removeFromPhysics(node)
    setTranslation(node, x, y, z)
    if sx ~= nil then
        setScale(node, sx, sy, sz)
    end
    addToPhysics(node)
    setCollisionFilter(node, group or oldGroup, mask or oldMask)
end

-- the placeable sits at the terrain height of its centre; on uneven ground a
-- corner can be lower, so put every post on the ground right where it stands
function PlaceableAutoStackBaleArea:asbaSnapPostsToGround()
    local spec = getSpec(self)
    for _, node in ipairs(spec.posts or {}) do
        local lx, _, lz = getTranslation(node)
        local wx, _, wz = localToWorld(getParent(node), lx, 0, lz)
        local _, ly, _ = worldToLocal(getParent(node), wx, getTerrainHeight(wx, wz), wz)
        moveStaticShape(node, lx, ly, lz)
    end
end

-- Make sure the curbs and bales really collide: copy the bale's own collision
-- bits into the curbs (curb group must be in the bale's mask and vice versa).
function PlaceableAutoStackBaleArea:asbaMatchCurbsToBale(bale)
    local spec = getSpec(self)
    if spec.curbs == nil or spec.curbsMatched or not isBaleValid(bale) then
        return
    end
    spec.curbsMatched = true

    local baleGroup, baleMask = getCollisionFilter(bale.nodeId)
    local staticBits = combineFlags({ "STATIC_OBJECT", "BUILDING" })
    local count = 0
    for _, curb in ipairs(spec.curbs) do
        for _, shape in ipairs(curb.shapes) do
            local group, mask = getCollisionFilter(shape)
            local newGroup = bit32.bor(group, bit32.band(baleMask, staticBits))
            if bit32.band(newGroup, baleMask) == 0 then
                -- bales don't collide with either static bit: use whatever they do collide with
                newGroup = bit32.bor(newGroup, bit32.band(baleMask, bit32.bnot(baleGroup)))
            end
            local newMask = bit32.bor(mask, baleGroup)
            setCollisionFilter(shape, newGroup, newMask)
            spec.curbGroup, spec.curbMask = newGroup, newMask
            count = count + 1
        end
    end
    if count == 0 then
        print("AutoStackBaleArea: WARNING curbLeft/curbRight contain no collision shapes - check 'static' and 'collision' on the blocks in GIANTS Editor")
        return
    end
    print(string.format("AutoStackBaleArea: bale collision group 0x%x mask 0x%x -> %d curb shapes now group 0x%x mask 0x%x",
        baleGroup, baleMask, count, spec.curbGroup, spec.curbMask))
end

function PlaceableAutoStackBaleArea:asbaPositionCurbs()
    local spec = getSpec(self)
    if spec.curbs == nil then
        return
    end
    local area = spec.stackArea
    local scaleZ = area.length / spec.curbModelLength
    for i, curb in ipairs(spec.curbs) do
        local side = (i == 1) and -1 or 1
        local parent = getParent(curb.node)
        local lx, lz = area.x + side * spec.curbHalfWidth, area.z
        local wx, _, wz = localToWorld(parent, lx, 0, lz)
        local _, ly, _ = worldToLocal(parent, wx, getTerrainHeight(wx, wz), wz)

        local filters = {}
        for j, shape in ipairs(curb.shapes) do
            local g, m = getCollisionFilter(shape)
            filters[j] = { spec.curbGroup or g, spec.curbMask or m }
            removeFromPhysics(shape)
        end
        setTranslation(curb.node, lx, ly - 0.02, lz)
        setScale(curb.node, 1, 1, scaleZ)
        for j, shape in ipairs(curb.shapes) do
            addToPhysics(shape)
            setCollisionFilter(shape, filters[j][1], filters[j][2])
        end
    end
end

function PlaceableAutoStackBaleArea:asbaSetCurbHalfWidth(halfWidth, noEventSend)
    local spec = getSpec(self)
    if spec.curbs == nil then
        return
    end
    halfWidth = math.min(halfWidth, spec.stackArea.width * 0.5 + spec.curbHalfThickness)
    if math.abs(halfWidth - spec.curbHalfWidth) < 0.005 then
        return
    end
    spec.curbHalfWidth = halfWidth
    self:asbaPositionCurbs()
    print(string.format("AutoStackBaleArea: curbs moved to %.2f m either side of the stack centre", halfWidth))
    if self.isServer and not noEventSend and AutoStackBaleAreaCurbEvent ~= nil then
        g_server:broadcastEvent(AutoStackBaleAreaCurbEvent.new(self, halfWidth), nil, nil, self)
    end
end

-- Is any bale in this stack resting on the bale in this slot?
-- Pyramid: the two bales half a spot to each side one layer up.
-- Columns: the bale straight above.
function PlaceableAutoStackBaleArea:asbaIsSlotCovered(slot)
    local spec = getSpec(self)
    local reach = spec.slotDef.sizeX * 0.9
    for _, other in ipairs(spec.slots) do
        if other.bale ~= nil and other.row == slot.row and other.layer == slot.layer + 1
            and math.abs(other.lx - slot.lx) < reach then
            return true
        end
    end
    return false
end

-- Releasing a whole pyramid at once lets the upper bales wedge the outer
-- bottom ones apart and everything rolls off. Instead only free bales with
-- nothing on top of them; the ones underneath stay held until the bales
-- above them are taken away (checked every update while released).
function PlaceableAutoStackBaleArea:asbaReleaseUncovered()
    local spec = getSpec(self)
    if spec.slotDef == nil then
        return
    end
    for _, slot in ipairs(spec.slots) do
        local bale = slot.bale
        if bale ~= nil and isBaleValid(bale) and getRigidBodyType(bale.nodeId) == RigidBodyType.KINEMATIC
            and (not spec.releaseFromTop or not self:asbaIsSlotCovered(slot)) then
            setRigidBodyType(bale.nodeId, RigidBodyType.DYNAMIC)
            markBaleDirty(bale)
        end
    end
end

function PlaceableAutoStackBaleArea:asbaPruneSlots()
    local spec = getSpec(self)
    if spec.slotDef == nil then
        return
    end

    local anyUsed = false
    for _, slot in ipairs(spec.slots) do
        local bale = slot.bale
        if bale ~= nil then
            if not isBaleValid(bale) then
                self:asbaFreeSlot(slot)
            elseif isBaleMountedElsewhere(bale) then
                -- picked up by a spear/fork/grab or loaded on a trailer
                self:asbaFreeSlot(slot)
                releaseTakenBale(bale)
            else
                local sx, sy, sz = self:asbaGetSlotWorldTransform(slot)
                local bx, by, bz = getWorldTranslation(bale.nodeId)
                if MathUtil.vector3Length(bx - sx, by - sy, bz - sz) > PlaceableAutoStackBaleArea.SLOT_FREE_DISTANCE then
                    self:asbaFreeSlot(slot)
                    releaseTakenBale(bale)
                else
                    anyUsed = true
                end
            end
        end
    end

    if not anyUsed then
        spec.slots = {}
        spec.slotDef = nil
    end
end

function PlaceableAutoStackBaleArea:asbaShowWarning(text)
    local spec = getSpec(self)
    if self.isClient and spec.warningTimer <= 0 and spec.playerInRange then
        g_currentMission:showBlinkingWarning(text, 2000)
        spec.warningTimer = 3000
    end
end

------------------------------------------------------------------------------------------
-- Drop area / adopting
------------------------------------------------------------------------------------------

function PlaceableAutoStackBaleArea:asbaOverlapCallback(nodeId)
    if nodeId ~= nil and nodeId ~= 0 then
        local object = g_currentMission:getNodeObject(nodeId)
        if object ~= nil and object.isa ~= nil and object:isa(Bale) then
            getSpec(self).foundBales[object] = true
        end
    end
    return true -- keep checking
end

local function overlapArea(self, area, height)
    local spec = getSpec(self)
    table.clear(spec.foundBales)
    local x, _, z = getWorldTranslation(area.node)
    local rx, ry, rz = getWorldRotation(area.node)
    local y = getTerrainHeight(x, z) + height * 0.5
    -- dynamic bodies only: bales we already locked (kinematic) and bales mounted
    -- on trailers are skipped automatically
    overlapBox(x, y, z, rx, ry, rz, area.width * 0.5, height * 0.5, area.length * 0.5,
        "asbaOverlapCallback", self, getDynamicObjectMask(), true, false, false, false)
    return spec.foundBales
end

local function canUseBale(self, bale)
    if not isBaleValid(bale) or isBaleMountedElsewhere(bale) then
        return false
    end
    if bale.getAllowPickup ~= nil and not bale:getAllowPickup() then
        return false
    end
    if g_currentMission.accessHandler ~= nil and not g_currentMission.accessHandler:canFarmAccess(self:getOwnerFarmId(), bale) then
        return false
    end
    return true
end

function PlaceableAutoStackBaleArea:asbaScanDropArea(elapsed)
    local spec = getSpec(self)
    local found = overlapArea(self, spec.dropArea, 4)

    -- forget bales that left the drop area
    for bale, _ in pairs(spec.settleTimers) do
        if not found[bale] then
            spec.settleTimers[bale] = nil
        end
    end

    local stackedCount = 0
    for bale, _ in pairs(found) do
        if spec.baleToSlot[bale] == nil and canUseBale(self, bale) then
            local vx, vy, vz = getLinearVelocity(bale.nodeId)
            local speed = MathUtil.vector3Length(vx, vy, vz)
            if not spec.requireStill or speed <= PlaceableAutoStackBaleArea.MAX_SETTLED_SPEED then
                spec.settleTimers[bale] = (spec.settleTimers[bale] or 0) + elapsed
            else
                spec.settleTimers[bale] = 0
            end

            if stackedCount < spec.balesPerStep and spec.settleTimers[bale] >= spec.settleTime then
                if self:asbaTryStackBale(bale) then
                    spec.settleTimers[bale] = nil
                    stackedCount = stackedCount + 1
                end
            end
        end
    end
end

function PlaceableAutoStackBaleArea:asbaTryStackBale(bale)
    local spec = getSpec(self)
    local def = getBaleDef(bale, spec.uprightRoundBales)
    if def == nil then
        return false
    end

    if spec.slotDef == nil then
        self:asbaBuildSlots(def)
        if #spec.slots == 0 then
            spec.slotDef = nil
            self:asbaShowWarning(getText("asba_warn_tooBig", "This bale is too big for the stack area"))
            return false
        end
    elseif not getDefsMatch(def, spec.slotDef) then
        self:asbaShowWarning(getText("asba_warn_sizeMismatch", "Bale size doesn't match the bales already stacked here"))
        return false
    end

    for _, slot in ipairs(spec.slots) do
        if slot.bale == nil and not self:asbaIsSlotBlocked(slot, bale) then
            self:asbaPutBaleInSlot(bale, slot, spec.stackingActive)
            return true
        end
    end

    self:asbaShowWarning(getText("asba_warn_full", "Bale stack area is full (or the free spots are blocked)"))
    return false
end

function PlaceableAutoStackBaleArea:asbaOccupiedCallback(nodeId)
    local spec = getSpec(self)
    if nodeId ~= nil and nodeId ~= 0 and nodeId ~= spec.occupiedIgnoreNode then
        local object = g_currentMission:getNodeObject(nodeId)
        if object ~= nil and object ~= self then
            spec.occupiedHit = true
            return false -- stop checking
        end
    end
    return true
end

-- Is something (a loose bale, a vehicle...) already sitting in this spot?
-- Uses a box around the middle of the spot so touching neighbours don't count.
function PlaceableAutoStackBaleArea:asbaIsSlotBlocked(slot, ignoreBale)
    local spec = getSpec(self)
    local def = spec.slotDef
    local x, y, z, rx, ry, rz = self:asbaGetSlotWorldTransform(slot)
    spec.occupiedHit = false
    spec.occupiedIgnoreNode = ignoreBale ~= nil and ignoreBale.nodeId or nil
    overlapBox(x, y, z, rx, ry, rz, def.sizeX * 0.3, def.sizeY * 0.3, def.sizeZ * 0.3,
        "asbaOccupiedCallback", self, nil, true, true, false, true)
    spec.occupiedIgnoreNode = nil
    return spec.occupiedHit
end

-- pick up bales that already sit in (or very near) stack spots, e.g. after loading a save
function PlaceableAutoStackBaleArea:asbaAdoptBales(lock, moveBales)
    if moveBales == nil then
        moveBales = true
    end
    local spec = getSpec(self)
    local found = overlapArea(self, spec.stackArea, spec.maxHeight + 1)

    local candidates = {}
    for bale, _ in pairs(found) do
        if spec.baleToSlot[bale] == nil and canUseBale(self, bale) then
            table.insert(candidates, bale)
        end
    end

    for _, bale in ipairs(candidates) do
        local def = getBaleDef(bale, spec.uprightRoundBales)
        if def ~= nil then
            if spec.slotDef == nil then
                self:asbaBuildSlots(def)
            end

            if spec.slotDef ~= nil and getDefsMatch(def, spec.slotDef) then
                local bx, by, bz = getWorldTranslation(bale.nodeId)
                local bestSlot, bestDist = nil, PlaceableAutoStackBaleArea.ADOPT_DISTANCE
                for _, slot in ipairs(spec.slots) do
                    if slot.bale == nil then
                        local sx, sy, sz = self:asbaGetSlotWorldTransform(slot)
                        local dist = MathUtil.vector3Length(bx - sx, by - sy, bz - sz)
                        if dist < bestDist then
                            bestSlot, bestDist = slot, dist
                        end
                    end
                end
                if bestSlot ~= nil then
                    if moveBales then
                        self:asbaPutBaleInSlot(bale, bestSlot, lock)
                    else
                        self:asbaTrackBaleInSlot(bale, bestSlot)
                    end
                end
            end
        end
    end

    if spec.slotDef ~= nil and self:asbaGetStackedCount() == 0 then
        spec.slots = {}
        spec.slotDef = nil
    end
end

------------------------------------------------------------------------------------------
-- Activatable (the "press E" style prompt near the areas)
------------------------------------------------------------------------------------------

AutoStackBaleAreaActivatable = {}
local AutoStackBaleAreaActivatable_mt = Class(AutoStackBaleAreaActivatable)

function AutoStackBaleAreaActivatable.new(placeable)
    local self = setmetatable({}, AutoStackBaleAreaActivatable_mt)
    self.placeable = placeable
    self.activateText = ""
    return self
end

function AutoStackBaleAreaActivatable:updateText()
    local spec = getSpec(self.placeable)
    if spec ~= nil and spec.sellMode then
        local price = 0
        if self.placeable.getSellPrice ~= nil then
            price = self.placeable:getSellPrice() or 0
        end
        self.activateText = string.format(getText("asba_action_sell", "Sell bale area (%s)"), g_i18n:formatMoney(price, 0, true))
    elseif self.placeable:getBaleStackingActive() then
        self.activateText = getText("asba_action_release", "Release stacked bales")
    else
        self.activateText = getText("asba_action_start", "Start bale stacking")
    end
end

function AutoStackBaleAreaActivatable:getIsActivatable()
    local spec = getSpec(self.placeable)
    return spec ~= nil and spec.isPlaced and g_currentMission.accessHandler:canPlayerAccess(self.placeable)
end

function AutoStackBaleAreaActivatable:getDistance(x, y, z)
    local spec = getSpec(self.placeable)
    local cx, cy, cz = getWorldTranslation(spec.stackArea.node)
    return MathUtil.vector3Length(x - cx, y - cy, z - cz)
end

function AutoStackBaleAreaActivatable:run()
    local spec = getSpec(self.placeable)
    if spec ~= nil and spec.sellMode then
        YesNoDialog.show(AutoStackBaleAreaActivatable.onSellConfirmed, self,
            getText("asba_dialog_sell", "Sell this bale area? Any stacked bales are released and stay where they are."))
        return
    end
    self.placeable:setBaleStackingActive(not self.placeable:getBaleStackingActive())
end

function AutoStackBaleAreaActivatable:onSellConfirmed(yes)
    if yes then
        g_client:getServerConnection():sendEvent(AutoStackBaleAreaSellEvent.new(self.placeable))
    end
end
