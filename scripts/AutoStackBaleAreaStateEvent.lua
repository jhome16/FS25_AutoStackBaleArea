-- Syncs the stacking on/off switch between server and clients.

AutoStackBaleAreaStateEvent = {}
local AutoStackBaleAreaStateEvent_mt = Class(AutoStackBaleAreaStateEvent, Event)

InitEventClass(AutoStackBaleAreaStateEvent, "AutoStackBaleAreaStateEvent")

function AutoStackBaleAreaStateEvent.emptyNew()
    return Event.new(AutoStackBaleAreaStateEvent_mt)
end

function AutoStackBaleAreaStateEvent.new(placeable, isActive)
    local self = AutoStackBaleAreaStateEvent.emptyNew()
    self.placeable = placeable
    self.isActive = isActive
    return self
end

function AutoStackBaleAreaStateEvent:readStream(streamId, connection)
    self.placeable = NetworkUtil.readNodeObject(streamId)
    self.isActive = streamReadBool(streamId)
    self:run(connection)
end

function AutoStackBaleAreaStateEvent:writeStream(streamId, connection)
    NetworkUtil.writeNodeObject(streamId, self.placeable)
    streamWriteBool(streamId, self.isActive)
end

function AutoStackBaleAreaStateEvent:run(connection)
    if not connection:getIsServer() then
        g_server:broadcastEvent(self, false, connection, self.placeable)
    end

    if self.placeable ~= nil and self.placeable:getIsSynchronized() and self.placeable.setBaleStackingActive ~= nil then
        self.placeable:setBaleStackingActive(self.isActive, true)
    end
end

function AutoStackBaleAreaStateEvent.sendEvent(placeable, isActive, noEventSend)
    if noEventSend == nil or noEventSend == false then
        if g_server ~= nil then
            g_server:broadcastEvent(AutoStackBaleAreaStateEvent.new(placeable, isActive), nil, nil, placeable)
        else
            g_client:getServerConnection():sendEvent(AutoStackBaleAreaStateEvent.new(placeable, isActive))
        end
    end
end


-- Client asks the server to sell the bale area (used instead of the construction screen).

AutoStackBaleAreaSellEvent = {}
local AutoStackBaleAreaSellEvent_mt = Class(AutoStackBaleAreaSellEvent, Event)

InitEventClass(AutoStackBaleAreaSellEvent, "AutoStackBaleAreaSellEvent")

function AutoStackBaleAreaSellEvent.emptyNew()
    return Event.new(AutoStackBaleAreaSellEvent_mt)
end

function AutoStackBaleAreaSellEvent.new(placeable)
    local self = AutoStackBaleAreaSellEvent.emptyNew()
    self.placeable = placeable
    return self
end

function AutoStackBaleAreaSellEvent:readStream(streamId, connection)
    self.placeable = NetworkUtil.readNodeObject(streamId)
    self:run(connection)
end

function AutoStackBaleAreaSellEvent:writeStream(streamId, connection)
    NetworkUtil.writeNodeObject(streamId, self.placeable)
end

function AutoStackBaleAreaSellEvent:run(connection)
    if not connection:getIsServer() then
        local placeable = self.placeable
        if placeable ~= nil and placeable:getIsSynchronized() and placeable.asbaSellArea ~= nil then
            placeable:asbaSellArea()
        end
    end
end


-- Server tells clients where the curbs moved to (they hug the current stack width).

AutoStackBaleAreaCurbEvent = {}
local AutoStackBaleAreaCurbEvent_mt = Class(AutoStackBaleAreaCurbEvent, Event)

InitEventClass(AutoStackBaleAreaCurbEvent, "AutoStackBaleAreaCurbEvent")

function AutoStackBaleAreaCurbEvent.emptyNew()
    return Event.new(AutoStackBaleAreaCurbEvent_mt)
end

function AutoStackBaleAreaCurbEvent.new(placeable, halfWidth)
    local self = AutoStackBaleAreaCurbEvent.emptyNew()
    self.placeable = placeable
    self.halfWidth = halfWidth
    return self
end

function AutoStackBaleAreaCurbEvent:readStream(streamId, connection)
    self.placeable = NetworkUtil.readNodeObject(streamId)
    self.halfWidth = streamReadFloat32(streamId)
    self:run(connection)
end

function AutoStackBaleAreaCurbEvent:writeStream(streamId, connection)
    NetworkUtil.writeNodeObject(streamId, self.placeable)
    streamWriteFloat32(streamId, self.halfWidth)
end

function AutoStackBaleAreaCurbEvent:run(connection)
    if connection:getIsServer() and self.placeable ~= nil and self.placeable.asbaSetCurbHalfWidth ~= nil then
        self.placeable:asbaSetCurbHalfWidth(self.halfWidth, true)
    end
end
