-- mapfleet turtle: builds map-art jobs handed out by the dispatcher.
-- Needs: a modem (ender modem recommended) and a pickaxe as its two upgrades.
local VERSION = 1
local PROTO = "mapfleet"

-- ------------------------------------------------------------------ comms
local modem
for _, s in ipairs({ "left", "right" }) do
  if peripheral.getType(s) == "modem" then modem = s end
end
if not modem then error("this turtle has no modem upgrade") end
rednet.open(modem)

local dispatcher
local seq = 0
local function findDispatcher()
  while not dispatcher do
    dispatcher = rednet.lookup(PROTO, "dispatch")
    if not dispatcher then print("waiting for the dispatcher..."); sleep(5) end
  end
end

-- send a request and wait for the reply that answers it; retries forever
local function request(msg, timeout)
  findDispatcher()
  seq = seq + 1
  msg.seq = seq
  msg.v = VERSION
  while true do
    rednet.send(dispatcher, msg, PROTO)
    local deadline = os.clock() + (timeout or 10)
    while true do
      local left = deadline - os.clock()
      if left <= 0 then break end
      local id, reply = rednet.receive(PROTO, left)
      if id == dispatcher and type(reply) == "table" and reply.seq == seq then return reply end
      if id == dispatcher and type(reply) == "table" and reply.o == "reboot" then os.reboot() end
    end
    dispatcher = rednet.lookup(PROTO, "dispatch") or dispatcher
  end
end

local function notify(msg)
  findDispatcher()
  msg.v = VERSION
  rednet.send(dispatcher, msg, PROTO)
end

-- ------------------------------------------------------------------- pose
-- facing: 0 north (-z), 1 east (+x), 2 south (+z), 3 west (-x)
local DX = { [0] = 0, 1, 0, -1 }
local DZ = { [0] = -1, 0, 1, 0 }
local FACE = { north = 0, east = 1, south = 2, west = 3 }
local pos = { x = 0, y = 0, z = 0 }
local face = 0
local persist = true          -- write the pose to disk after every move (only without GPS)
local POSE = "/fleet_pose"

local function savePose(pending)
  if not persist then return end
  local h = fs.open(POSE, "w")
  h.write(textutils.serialize({ x = pos.x, y = pos.y, z = pos.z, f = face, p = pending }))
  h.close()
end

local function loadPose()
  if not fs.exists(POSE) then return nil end
  local h = fs.open(POSE, "r")
  local t = textutils.unserialize(h.readAll())
  h.close()
  return t
end

-- the area this turtle may dig in: set from the plan (art footprint below the travel layers)
local area      -- {x0, z0, x1, z1, y0, y1}
local L0        -- lowest travel layer

local function mayDig(x, y, z)
  return area and x >= area.x0 and x <= area.x1 and z >= area.z0 and z <= area.z1
     and y >= area.y0 and y <= area.y1
end

local function isTurtle(ok, data)
  return ok and type(data) == "table" and type(data.name) == "string"
     and data.name:find("computercraft:turtle", 1, true) ~= nil
end

-- burn only the dispatcher's fuel item, and never the part of it a job needs as a block
local fuelItem                 -- {name, damage}
local keepFuel = 0
local function refuelFromInventory()
  if not fuelItem then return end
  local spare = -keepFuel
  for s = 1, 16 do
    local d = turtle.getItemDetail(s)
    if d and d.name == fuelItem[1] and d.damage == fuelItem[2] then spare = spare + d.count end
  end
  for s = 16, 1, -1 do
    if spare <= 0 then break end
    local d = turtle.getItemDetail(s)
    if d and d.name == fuelItem[1] and d.damage == fuelItem[2] then
      turtle.select(s)
      local n = math.min(spare, d.count)
      if turtle.refuel(n) then spare = spare - n end
    end
  end
  turtle.select(1)
end

local stuckSince
local function blocked(what)
  if not stuckSince then stuckSince = os.clock() end
  if os.clock() - stuckSince > 120 then
    notify({ t = "stuck", x = pos.x, y = pos.y, z = pos.z, what = what })
    stuckSince = os.clock()
  end
  sleep(0.2 + math.random() * 0.8)
end

-- one step: dir is "f", "u" or "d". sidestep() is tried when another turtle sits in
-- the way for a long time (used at corners, see travel()).
local MOVE = { f = turtle.forward, u = turtle.up, d = turtle.down, b = turtle.back }
local INSPECT = { f = turtle.inspect, u = turtle.inspectUp, d = turtle.inspectDown,
                  b = function() return false end }
local DIG = { f = turtle.dig, u = turtle.digUp, d = turtle.digDown }

local function nextPos(dir)
  if dir == "u" then return pos.x, pos.y + 1, pos.z end
  if dir == "d" then return pos.x, pos.y - 1, pos.z end
  if dir == "b" then return pos.x - DX[face], pos.y, pos.z - DZ[face] end
  return pos.x + DX[face], pos.y, pos.z + DZ[face]
end

local function step(dir, giveUp)
  stuckSince = nil
  local waitedOnTurtle = 0
  while true do
    if turtle.getFuelLevel() == 0 then
      refuelFromInventory()
      if turtle.getFuelLevel() == 0 then blocked("no fuel") end
    end
    savePose(dir)
    if MOVE[dir]() then
      pos.x, pos.y, pos.z = nextPos(dir)
      savePose(nil)
      return true
    end
    local ok, data = INSPECT[dir]()
    local nx, ny, nz = nextPos(dir)
    if isTurtle(ok, data) then
      waitedOnTurtle = waitedOnTurtle + 1
      if giveUp and waitedOnTurtle > giveUp then return false end
      blocked("turtle")
    elseif ok and DIG[dir] and mayDig(nx, ny, nz) then
      DIG[dir]()
    else
      blocked(ok and data.name or "entity")
    end
  end
end

local function turnTo(f)
  local d = (f - face) % 4
  if d == 1 then turtle.turnRight()
  elseif d == 2 then turtle.turnRight(); turtle.turnRight()
  elseif d == 3 then turtle.turnLeft() end
  face = f
  savePose(nil)
end

local function vto(y, giveUp)
  while pos.y < y do if not step("u", giveUp) then return false end end
  while pos.y > y do if not step("d", giveUp) then return false end end
  return true
end

local function hto(x, z)
  if x ~= pos.x then
    turnTo(x > pos.x and 1 or 3)
    while pos.x ~= x do step("f") end
  end
  if z ~= pos.z then
    turnTo(z > pos.z and 2 or 0)
    while pos.z ~= z do step("f") end
  end
end

-- Long trips run on four one-way layers: +x on L0, -x on L0+1, +z on L0+2, -z on L0+3.
-- Nobody ever meets head-on there. X first, then Z, then straight down.
local function layerX(dx) return dx > 0 and L0 or L0 + 1 end
local function layerZ(dz) return dz > 0 and L0 + 2 or L0 + 3 end

local function travel(tx, ty, tz)
  local xdir
  if pos.x ~= tx then
    xdir = tx > pos.x and 1 or 3
    vto(layerX(tx - pos.x))
    turnTo(xdir)
    while pos.x ~= tx do step("f") end
  end
  if pos.z ~= tz then
    -- Climb to the Z layer at the corner. A turtle that stays above us here for long is
    -- descending into this column (its job or bay), so it has right of way: slide one
    -- block further along X and climb there instead; the overshoot is undone below.
    while not vto(layerZ(tz - pos.z), 40) do
      if xdir then
        vto(layerX(DX[xdir]))
        turnTo(xdir)
        step("f")
      else
        sleep(1)
      end
    end
    turnTo(tz > pos.z and 2 or 0)
    while pos.z ~= tz do step("f") end
    if pos.x ~= tx then
      vto(layerX(tx - pos.x))
      turnTo(tx > pos.x and 1 or 3)
      while pos.x ~= tx do step("f") end
    end
  end
  vto(ty)
end

-- --------------------------------------------------------------- locating
local function locate()
  local x, y, z = gps.locate(2)
  if not x then return false end
  pos.x, pos.y, pos.z = math.floor(x + 0.5), math.floor(y + 0.5), math.floor(z + 0.5)
  persist = false
  local saved = loadPose()
  if saved and saved.x == pos.x and saved.y == pos.y and saved.z == pos.z and not saved.p then
    face = saved.f
    return true
  end
  -- find the facing by moving one block and asking GPS again
  for _ = 1, 4 do
    if turtle.forward() then
      local x2, y2, z2 = gps.locate(2)
      if not x2 then
        turtle.back()
        return false
      end
      x2, y2, z2 = math.floor(x2 + 0.5), math.floor(y2 + 0.5), math.floor(z2 + 0.5)
      local dx, dz = x2 - pos.x, z2 - pos.z
      for f = 0, 3 do if DX[f] == dx and DZ[f] == dz then face = f end end
      -- the spot behind may have filled up meanwhile (the spawner's next turtle)
      if not turtle.back() then pos.x, pos.y, pos.z = x2, y2, z2 end
      return true
    end
    turtle.turnRight()
  end
  return false
end

local function initPose()
  if locate() then return end
  local saved = loadPose()
  if saved then
    pos.x, pos.y, pos.z, face = saved.x, saved.y, saved.z, saved.f
    if saved.p then print("warning: rebooted mid-move without GPS; position may be off by one") end
    return
  end
  error("no GPS and no saved position: set up GPS hosts or start from the spawner")
end

-- ------------------------------------------------------------- inventory
local items = {}               -- item idx -> {name, damage}

local function findItem(idx)
  local want = items[idx]
  if not want then return nil end
  for s = 1, 16 do
    local d = turtle.getItemDetail(s)
    if d and d.name == want[1] and d.damage == want[2] then return s end
  end
end

local function inventorySummary()
  local n = 0
  for s = 1, 16 do n = n + turtle.getItemCount(s) end
  return n
end

local function dumpForward()
  for s = 1, 16 do
    while turtle.getItemCount(s) > 0 do
      turtle.select(s)
      if not turtle.drop() then sleep(1) end
    end
  end
  turtle.select(1)
end

local function suckAll()
  while turtle.suck() do end
  refuelFromInventory()
end

-- ------------------------------------------------------------------ work
local origin                    -- world position of art (0, 0, 0)

local function digDownIfBlock()
  local ok, data = turtle.inspectDown()
  if ok and not isTurtle(ok, data) then turtle.digDown() end
end

local function placeDown(idx)
  local slot = findItem(idx)
  if not slot then return false end
  turtle.select(slot)
  for _ = 1, 10 do
    if turtle.placeDown() then return true end
    local ok, data = turtle.inspectDown()
    if ok and data.name == items[idx][1] then return true end
    if ok and not isTurtle(ok, data) then turtle.digDown() end
    sleep(0.5)
  end
  return false
end

-- dig the column down to its lowest changed block, then rebuild it upward
local function workColumn(c, misses, ci)
  local low = origin.y + c.l
  while pos.y > low + 1 do
    digDownIfBlock()
    step("d")
  end
  if pos.y < low + 1 then vto(low + 1) end
  digDownIfBlock()
  local ok = true
  for _, t in ipairs(c.t) do
    vto(origin.y + t[1] + 1)
    if not placeDown(t[2]) then ok = false end
  end
  if not ok then misses[#misses + 1] = ci end
end

local function runJob(job)
  local misses = {}
  local first = job.cols[1]
  travel(origin.x + first.x, origin.y + first.e, origin.z + first.z)
  for ci, c in ipairs(job.cols) do
    local tx, tz, ey = origin.x + c.x, origin.z + c.z, origin.y + c.e
    if pos.x ~= tx or pos.z ~= tz then
      if math.abs(pos.x - tx) + math.abs(pos.z - tz) == 1 and not job.sparse then
        -- next column on the path: climb first if it stands higher, then one step over
        if ey > pos.y then vto(ey) end
        hto(tx, tz)
      else
        travel(tx, ey, tz)
      end
    end
    if c.l then workColumn(c, misses, ci) end
  end
  return misses
end

-- --------------------------------------------------------------- main loop
local function main()
  initPose()
  print(("mapfleet turtle %d at %d %d %d"):format(os.getComputerID(), pos.x, pos.y, pos.z))
  local hello = request({ t = "hello", x = pos.x, y = pos.y, z = pos.z, fuel = turtle.getFuelLevel() })
  origin, items, L0, area, fuelItem = hello.origin, hello.items, hello.L0, hello.area, hello.fuel

  local where = "start"
  while true do
    local r = request({ t = "ready", x = pos.x, y = pos.y, z = pos.z,
                        fuel = turtle.getFuelLevel(), where = where, n = inventorySummary() })
    if r.items then items = r.items end
    if r.L0 then L0, area = r.L0, r.area end
    if r.origin then origin = r.origin end

    if r.o == "bay" then
      -- the column above the dock is this bay's queue: fly over it and sink down it;
      -- the turtles ahead are below and move on one at a time
      travel(r.x, r.y, r.z)
      turnTo(FACE[r.f])
      where = "bay"
      dumpForward()
      local l = request({ t = "docked", bay = r.bay, fuel = turtle.getFuelLevel() }, 120)
      if l.o == "load" then
        keepFuel = 0
        for idx, n in pairs(l.job.kit or {}) do
          local it = items[idx]
          if it and fuelItem and it[1] == fuelItem[1] and it[2] == fuelItem[2] then keepFuel = n end
        end
        suckAll()
        -- leave by the exit column behind the dock (the queue is above us)
        step("b")
        notify({ t = "left", bay = r.bay })
        vto(L0)
        where = "job"
        local misses = runJob(l.job)
        keepFuel = 0
        request({ t = "done", job = l.job.id, misses = misses, x = pos.x, y = pos.y, z = pos.z })
      else
        step("b")
        notify({ t = "left", bay = r.bay })
        vto(L0)
        where = "away"
      end
    elseif r.o == "park" then
      if pos.x ~= r.x or pos.y ~= r.y or pos.z ~= r.z then travel(r.x, r.y, r.z) end
      where = "park"
      sleep(r.s or 5)
    elseif r.o == "wait" then
      sleep(r.s or 3)
    elseif r.o == "reboot" then
      os.reboot()
    elseif r.o == "stop" then
      print("stopped by the dispatcher")
      return
    end
  end
end

main()
