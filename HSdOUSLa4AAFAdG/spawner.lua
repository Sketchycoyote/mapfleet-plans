-- mapfleet spawner turtle. It faces the spawn spot; the disk drive with the mapfleet
-- floppy is right under that spot; a chest above the spawner holds new turtles and fuel.
-- Each new turtle is placed, given fuel, switched on, and boots from the floppy.
local PROTO = "mapfleet"
for _, s in ipairs({ "left", "right" }) do
  if peripheral.getType(s) == "modem" then rednet.open(s) end
end

local function ask()
  local id = rednet.lookup(PROTO, "dispatch")
  if not id then return nil end
  rednet.send(id, { t = "spawn" }, PROTO)
  local from, r = rednet.receive(PROTO, 5)
  if from == id and type(r) == "table" then return r end
end

local function find(pred)
  for s = 1, 16 do
    local d = turtle.getItemDetail(s)
    if d and pred(d) then return s end
  end
end

local function isTurtleItem(d) return d.name:find("computercraft:turtle", 1, true) ~= nil end

local made = 0
while true do
  if turtle.detect() then
    sleep(2)                                   -- the last one has not flown off yet
  else
    local r = ask()
    if not r or not r.ok then
      sleep(10)
    else
      local slot = find(isTurtleItem)
      if not slot then
        turtle.select(1)
        while turtle.suckUp() do end
        slot = find(isTurtleItem)
      end
      local fuelSlot = r.fuel and find(function(d) return d.name == r.fuel[1] and d.damage == r.fuel[2] end)
      if not slot then
        print("no turtles in the chest above me"); sleep(30)
      elseif not fuelSlot then
        print("no " .. tostring(r.fuel and r.fuel[1]) .. " for the new turtles"); sleep(30)
      else
        turtle.select(slot)
        if turtle.place() then
          sleep(0.5)
          turtle.select(fuelSlot)
          turtle.drop(2)
          peripheral.call("front", "turnOn")
          made = made + 1
          print("turtle " .. made .. " out")
          local t0 = os.clock()
          while turtle.detect() and os.clock() - t0 < 120 do sleep(1) end
        else
          sleep(5)
        end
      end
    end
  end
end
