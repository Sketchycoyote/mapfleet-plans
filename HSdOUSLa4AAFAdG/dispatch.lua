-- mapfleet dispatcher: hands out jobs, loads kits at the bays, captures each map.
-- Run on a computer with a wired modem (to the bay chests and storage) and an
-- ender modem, next to a Plethora manipulator holding a bound introspection module.
local PROTO = "mapfleet"
local cfg = dofile("/config.lua")
local args = { ... }
for _, side in ipairs({ "top", "bottom", "left", "right", "front", "back" }) do
  if peripheral.getType(side) == "modem" then rednet.open(side) end
end
local PLAN_DIR = "/plan"

-- ------------------------------------------------------------- scheduler
-- a small parallel(): tasks can be added while running
local tasks = {}
local function spawn(fn, ...)
  local args = table.pack(...)
  tasks[#tasks + 1] = { co = coroutine.create(function() return fn(table.unpack(args, 1, args.n)) end) }
end

local function runTasks()
  local ev = { n = 0 }
  while true do
    local i = 1
    while i <= #tasks do
      local t = tasks[i]
      if t.filter == nil or t.filter == ev[1] or ev[1] == "terminate" then
        local ok, f = coroutine.resume(t.co, table.unpack(ev, 1, ev.n))
        if not ok then error(f, 0) end
        t.filter = f
      end
      if coroutine.status(t.co) == "dead" then table.remove(tasks, i) else i = i + 1 end
    end
    ev = table.pack(os.pullEventRaw())
    if ev[1] == "terminate" then print("dispatcher stopped"); return end
  end
end

local function yieldNow()
  os.queueEvent("mf_yield")
  os.pullEvent("mf_yield")
end

-- -------------------------------------------------------------- logging
local log = {}
local function say(fmt, ...)
  local line = string.format(fmt, ...)
  log[#log + 1] = line
  if #log > 200 then table.remove(log, 1) end
  print(line)
end

-- ----------------------------------------------------------------- files
local function readFile(p)
  if not fs.exists(p) then return nil end
  local h = fs.open(p, "r"); local s = h.readAll(); h.close(); return s
end

local function writeFile(p, s)
  local h = fs.open(p, "w"); h.write(s); h.close()
end

local function fetch(name)
  local local_ = readFile(fs.combine(PLAN_DIR, name))
  if local_ then return local_ end
  if not cfg.base then error("no " .. name .. " in " .. PLAN_DIR .. " and no cfg.base to download it from") end
  while true do
    local h, err = http.get(cfg.base .. name)
    if h then
      local s = h.readAll(); h.close(); return s
    end
    say("download %s failed (%s), retrying", name, tostring(err))
    sleep(10)
  end
end

-- ------------------------------------------------------------------ plan
local plan = { items = {}, tileInfo = {} }
do
  for line in fetch("plan.txt"):gmatch("[^\n]+") do
    local w = {}
    for t in line:gmatch("%S+") do w[#w + 1] = t end
    if w[1] == "size" then plan.size = tonumber(w[2])
    elseif w[1] == "grid" then plan.rows, plan.cols = tonumber(w[2]), tonumber(w[3])
    elseif w[1] == "tiles" then plan.tiles = tonumber(w[2])
    elseif w[1] == "height" then plan.height = tonumber(w[2])
    elseif w[1] == "name" then plan.name = w[2]
    elseif w[1] == "item" then plan.items[tonumber(w[2])] = { w[3], tonumber(w[4]) }
    elseif w[1] == "tile" then plan.tileInfo[tonumber(w[2])] = { r = tonumber(w[3]), c = tonumber(w[4]), jobs = tonumber(w[5]) }
    end
  end
end

local O = cfg.origin
local SIZE = plan.size
local L0 = cfg.layerBase or (O.y + plan.height + 2)
local AREA = { x0 = O.x, z0 = O.z - 1, x1 = O.x + SIZE - 1, z1 = O.z + SIZE - 1, y0 = O.y, y1 = L0 - 1 }
if SIZE == 128 and ((O.x + 64) % 128 ~= 0 or (O.z + 64) % 128 ~= 0) then
  say("WARNING: origin %d,%d is not the corner of a map square (x and z should be 128n-64)", O.x, O.z)
end

local function key(it) return it[1] .. "|" .. it[2] end
local FUEL = { cfg.fuel.item, cfg.fuel.damage or 0 }

-- ---------------------------------------------------------------- state
local S = textutils.unserialize(readFile("/state") or "") or {}
S.tile = S.tile or cfg.startTile or 1
S.phase = S.phase or "build"
S.done = S.done or {}
S.fix = S.fix or {}
S.parks = S.parks or {}
S.nextPark = S.nextPark or 1
local function saveState() writeFile("/state", textutils.serialize(S)) end

local turtles = {}     -- id -> {x,y,z,seen,job,bay,where,fuel,v}
local jobs = {}        -- id -> job
local queue = {}       -- job ids waiting for a turtle
local assigned = {}    -- job id -> turtle id
local missing = {}     -- item key -> count short, for the status screen

-- --------------------------------------------------------------- tiles
local function parseTile(k)
  local text = fetch("tile_" .. k .. ".txt")
  local list, cur = {}, nil
  local n = 0
  for line in text:gmatch("[^\n]+") do
    n = n + 1
    if n % 2000 == 0 then yieldNow() end
    local tag = line:sub(1, 1)
    if tag == "C" or tag == "W" then
      local w = {}
      for t in line:gmatch("%S+") do w[#w + 1] = t end
      local c = { x = tonumber(w[2]), z = tonumber(w[3]), e = tonumber(w[4]) }
      if tag == "C" then
        c.l = tonumber(w[5]); c.t = {}
        for i = 6, #w do
          local y, idx = w[i]:match("(%-?%d+):(%d+)")
          c.t[#c.t + 1] = { tonumber(y), tonumber(idx) }
        end
      end
      cur.cols[#cur.cols + 1] = c
    elseif tag == "J" then
      cur = { id = k .. "." .. line:match("J (%d+)"), cols = {}, kit = {} }
    elseif tag == "K" then
      for idx, cnt in line:gmatch("(%d+)x(%d+)") do cur.kit[tonumber(idx)] = tonumber(cnt) end
    elseif tag == "E" then
      list[#list + 1] = cur; cur = nil
    end
  end
  return list
end

local function loadTile(k)
  jobs, queue, assigned = {}, {}, {}
  for _, t in pairs(turtles) do t.job = nil end
  local list = parseTile(k)
  for _, f in pairs(S.fix) do list[#list + 1] = f end
  local open = 0
  for _, j in ipairs(list) do
    jobs[j.id] = j
    if not S.done[j.id] then queue[#queue + 1] = j.id; open = open + 1 end
  end
  local info = plan.tileInfo[k]
  say("tile %d/%d (row %d col %d): %d jobs, %d to do", k, plan.tiles, info.r, info.c, #list, open)
end

local function makeFixup(job, misses)
  local cols, kit = {}, {}
  for _, ci in ipairs(misses) do
    local c = job.cols[ci]
    if c and c.l then
      cols[#cols + 1] = c
      for _, t in ipairs(c.t) do kit[t[2]] = (kit[t[2]] or 0) + 1 end
    end
  end
  if #cols == 0 then return end
  local id = S.tile .. ".f" .. tostring(os.epoch and os.epoch("utc") or os.clock()) .. "." .. math.random(1000)
  local f = { id = id, cols = cols, kit = kit, sparse = true }
  S.fix[id] = f
  jobs[id] = f
  queue[#queue + 1] = id
  say("job %s missed %d columns; queued as %s", job.id, #cols, id)
end

-- -------------------------------------------------------------- storage
local bayNames = {}
do
  local extra = readFile("/bays.lua")
  local t = extra and textutils.unserialize(extra) or {}
  for i, b in ipairs(cfg.bays) do bayNames[i] = t[i] or b.chest end
end
local bays = {}
for i, b in ipairs(cfg.bays) do
  bays[i] = { i = i, x = b.x, y = b.y, z = b.z, f = b.face, chest = bayNames[i], q = {} }
end

local reserved = {}
for _, b in ipairs(bays) do if b.chest then reserved[b.chest] = true end end
for _, c in ipairs(cfg.capture and cfg.capture.chests or {}) do reserved[c] = true end
if cfg.spawner and cfg.spawner.chest then reserved[cfg.spawner.chest] = true end

local function storageNames()
  if cfg.storage then return cfg.storage end
  local out = {}
  for _, n in ipairs(peripheral.getNames()) do
    if n:find("_") and not reserved[n] then
      local m = peripheral.getMethods(n) or {}
      local has = {}
      for _, x in ipairs(m) do has[x] = true end
      if has.list and has.pushItems then out[#out + 1] = n end
    end
  end
  return out
end

local index, indexAt = {}, -1e9
local function refreshIndex(force)
  if not force and os.clock() - indexAt < 3 then return end
  local idx = {}
  for _, p in ipairs(storageNames()) do
    local ok, l = pcall(peripheral.call, p, "list")
    if ok and type(l) == "table" then
      for slot, it in pairs(l) do
        local k = it.name .. "|" .. (it.damage or 0)
        idx[k] = idx[k] or {}
        table.insert(idx[k], { p = p, slot = slot, n = it.count })
      end
    end
  end
  index, indexAt = idx, os.clock()
end

local function have(k)
  local n = 0
  for _, e in ipairs(index[k] or {}) do n = n + e.n end
  return n
end

-- move n of item k from storage into inventory `dest`; returns how many moved
local function pull(k, n, dest)
  local moved = 0
  for attempt = 1, 2 do
    for _, e in ipairs(index[k] or {}) do
      while moved < n and e.n > 0 do
        local ok, m = pcall(peripheral.call, e.p, "pushItems", dest, e.slot, math.min(64, n - moved))
        m = ok and m or 0
        if m == 0 then e.n = 0; break end
        e.n = e.n - m
        moved = moved + m
      end
      if moved >= n then return moved end
    end
    refreshIndex(true)
  end
  return moved
end

-- empty an inventory back into storage
local function drain(src)
  local ok, l = pcall(peripheral.call, src, "list")
  if not ok or type(l) ~= "table" then return end
  local names = storageNames()
  for slot, it in pairs(l) do
    local k = it.name .. "|" .. (it.damage or 0)
    local left = it.count
    local order = {}
    for _, e in ipairs(index[k] or {}) do order[#order + 1] = e.p end
    for _, p in ipairs(names) do order[#order + 1] = p end
    for _, p in ipairs(order) do
      if left <= 0 then break end
      local ok2, m = pcall(peripheral.call, src, "pushItems", p, slot)
      if ok2 and m then left = left - m end
    end
    if left > 0 then say("storage full: %d %s left in %s", left, k, src) end
  end
  indexAt = -1e9
end

-- ---------------------------------------------------------------- turtles
local function now() return os.clock() end
local function live(t) return now() - t.seen < (cfg.lostAfter or 300) end

local function liveCount()
  local n = 0
  for _, t in pairs(turtles) do if live(t) then n = n + 1 end end
  return n
end

local function inMap(x, z)
  return x >= O.x and x <= O.x + SIZE - 1 and z >= O.z and z <= O.z + SIZE - 1
end

local function parkSpot(id)
  local slot = S.parks[id]
  if not slot then
    slot = S.nextPark; S.parks[id] = slot; S.nextPark = slot + 1; saveState()
  end
  local p = cfg.parking
  local i = (slot - 1) % (p.w * p.d)
  if slot > p.w * p.d then say("parking grid is full: turtle %d shares a spot (make the grid bigger)", id) end
  return p.x + (i % p.w), p.y, p.z + math.floor(i / p.w)
end

local function reply(id, msg, r)
  r.seq = msg.seq
  rednet.send(id, r, PROTO)
end

local function jobOut(j)
  return { id = j.id, cols = j.cols, kit = j.kit, sparse = j.sparse }
end

-- each bay keeps a queue: the turtles sinking down its shaft, first one at the dock
local function queued()
  local n = 0
  for _, b in ipairs(bays) do n = n + #b.q end
  return n
end

local function leaveBay(b, id)
  for i, q in ipairs(b.q) do
    if q == id then
      table.remove(b.q, i)
      if i == 1 then b.loaded, b.working, b.lastReply = nil, nil, nil end
      break
    end
  end
  local T = turtles[id]
  if T and T.bay == b.i then T.bay = nil end
end

local function bayCap(b) return cfg.bayQueue or math.max(1, L0 - b.y - 1) end

local function requeue(jid)
  if jid and jobs[jid] and not S.done[jid] then
    assigned[jid] = nil
    table.insert(queue, 1, jid)
  end
end

-- first queued job whose whole kit is in storage
local function takeJob()
  refreshIndex()
  for qi, jid in ipairs(queue) do
    local j = jobs[jid]
    local ok = true
    for idx, n in pairs(j.kit) do
      if have(key(plan.items[idx])) < n then
        ok = false
        missing[key(plan.items[idx])] = n - have(key(plan.items[idx]))
        break
      end
    end
    if ok then table.remove(queue, qi); return j end
  end
end

local function bayWork(id, b, msg)
  local T = turtles[id]
  b.working = true
  drain(b.chest)
  local job
  while true do
    if S.phase ~= "build" or #queue == 0 then
      b.working = false
      local r = { o = "none" }
      b.lastReply = r
      reply(id, msg, r)
      return
    end
    job = takeJob()
    if job then break end
    sleep(5)
    refreshIndex(true)
  end
  missing = {}
  -- load the kit; if storage turns out short, put everything back and wait
  local short = false
  for idx, n in pairs(job.kit) do
    if pull(key(plan.items[idx]), n, b.chest) < n then short = true; break end
  end
  if short then
    drain(b.chest)
    requeue(job.id)
    b.working = false
    say("bay %d: kit for %s came up short", b.i, job.id)
    reply(id, msg, { o = "none" })
    return
  end
  local fuel = T.fuel or 0
  if fuel < cfg.fuel.min then
    local want = math.ceil((cfg.fuel.fill - fuel) / cfg.fuel.value)
    if pull(key(FUEL), want, b.chest) < want then say("bay %d: low on fuel item %s", b.i, key(FUEL)) end
  end
  assigned[job.id] = id
  T.job = job.id
  b.loaded = true
  b.working = false
  local r = { o = "load", job = jobOut(job) }
  b.lastReply = r
  reply(id, msg, r)
end

-- ------------------------------------------------------------- messages
local fleetCode = readFile("/fleet.lua") or ""
local fleetVersion = tonumber(fleetCode:match("local VERSION = (%d+)")) or 0

local H = {}

function H.code(id, msg)
  rednet.send(id, { code = fleetCode, version = fleetVersion }, PROTO)
end

function H.hello(id, msg, T)
  reply(id, msg, { o = "hi", origin = O, items = plan.items, L0 = L0, area = AREA, fuel = FUEL })
end

function H.ready(id, msg, T)
  if msg.v and msg.v < fleetVersion then return reply(id, msg, { o = "reboot" }) end
  -- a turtle asking for work while it holds a job lost that job (reboot): give it out again
  if T.job and not S.done[T.job] then
    say("turtle %d dropped job %s", id, T.job)
    requeue(T.job)
  end
  T.job = nil
  -- a turtle that finds itself inside a bay shaft (dispatcher restarted) rejoins that bay
  if not T.bay and T.x then
    for _, b in ipairs(bays) do
      if T.x == b.x and T.z == b.z and T.y >= b.y and T.y < L0 then
        local at = #b.q + 1
        for i, q in ipairs(b.q) do
          local o = turtles[q]
          if o and o.y and o.y > T.y then at = i; break end
        end
        table.insert(b.q, at, id)
        T.bay = b.i
        break
      end
    end
  end
  if T.bay then
    local b = bays[T.bay]
    if b.q[1] == id and b.loaded then
      leaveBay(b, id)                                 -- loaded, then lost it: start over
    else
      return reply(id, msg, { o = "bay", bay = T.bay, x = b.x, y = b.y, z = b.z, f = b.f })
    end
  end
  if S.phase == "build" and #queue > queued() then
    local best
    for _, b in ipairs(bays) do
      if b.chest and #b.q < bayCap(b) and (not best or #b.q < #best.q) then best = b end
    end
    if best then
      best.q[#best.q + 1] = id
      T.bay = best.i
      return reply(id, msg, { o = "bay", bay = best.i, x = best.x, y = best.y, z = best.z, f = best.f })
    end
    return reply(id, msg, { o = "wait", s = 2 + math.random() * 3 })
  end
  local x, y, z = parkSpot(id)
  reply(id, msg, { o = "park", x = x, y = y, z = z, s = 4 + math.random() * 4 })
end

function H.docked(id, msg, T)
  local b = bays[msg.bay]
  if not b then return reply(id, msg, { o = "none" }) end
  -- whoever reports from the dock is at the dock: anyone listed ahead of it is gone
  local at
  for i, q in ipairs(b.q) do if q == id then at = i end end
  if not at then table.insert(b.q, 1, id); at = 1 end
  for _ = 1, at - 1 do
    local gone = table.remove(b.q, 1)
    if turtles[gone] then turtles[gone].bay = nil end
    b.loaded, b.working, b.lastReply = nil, nil, nil
  end
  T.bay = b.i
  if b.working then return end                     -- still loading; it will hear back
  if b.lastReply then return reply(id, msg, b.lastReply) end
  spawn(bayWork, id, b, msg)
end

function H.left(id, msg, T)
  local b = bays[msg.bay]
  if b then leaveBay(b, id) end
end

function H.done(id, msg, T)
  local job = jobs[msg.job]
  if job and not S.done[msg.job] then
    S.done[msg.job] = true
    assigned[msg.job] = nil
    if S.fix[msg.job] then S.fix[msg.job] = nil end
    if msg.misses and #msg.misses > 0 then makeFixup(job, msg.misses) end
    saveState()
  end
  if T.job == msg.job then T.job = nil end
  reply(id, msg, { o = "ok" })
end

function H.stuck(id, msg, T)
  say("turtle %d stuck at %d %d %d (%s)", id, msg.x or 0, msg.y or 0, msg.z or 0, tostring(msg.what))
end

function H.spawn(id, msg)
  reply(id, msg, { ok = S.phase ~= "done" and liveCount() < (cfg.fleetSize or 64), fuel = FUEL })
end

local function listener()
  rednet.host(PROTO, "dispatch")
  while true do
    local id, msg = rednet.receive(PROTO)
    if type(msg) == "table" and H[msg.t] then
      local T = turtles[id]
      if not T and msg.t ~= "code" and msg.t ~= "spawn" then
        T = { seen = now() }
        turtles[id] = T
      end
      if T then
        T.seen = now()
        if msg.x then T.x, T.y, T.z = msg.x, msg.y, msg.z end
        if msg.fuel then T.fuel = msg.fuel end
        if msg.where then T.where = msg.where end
        T.v = msg.v
      end
      H[msg.t](id, msg, T)
    end
  end
end

-- ----------------------------------------------------------- bay timeouts
local function janitor()
  while true do
    sleep(15)
    for _, b in ipairs(bays) do
      for i = #b.q, 1, -1 do
        local id = b.q[i]
        local T = turtles[id]
        if not (i == 1 and b.working) and (not T or now() - T.seen > 120) then
          say("bay %d: turtle %d went quiet; dropping it from the queue", b.i, id)
          leaveBay(b, id)
        end
      end
    end
    for id, T in pairs(turtles) do
      if T.job and not live(T) then
        say("turtle %d lost with job %s", id, T.job)
        requeue(T.job); T.job = nil
      end
    end
  end
end

-- ---------------------------------------------------------------- capture
local function mapSlot(k)
  local n = k
  for _, c in ipairs(cfg.capture.chests) do
    local size = peripheral.call(c, "size")
    if n <= size then return c, n end
    n = n - size
  end
  error("not enough slots in the map chests for tile " .. k)
end

local function capture(k)
  local man = peripheral.wrap(cfg.capture.manipulator)
  if not man or not man.getEquipment then
    error("no manipulator with a bound introspection module on '" .. tostring(cfg.capture.manipulator) .. "'")
  end
  local off = cfg.capture.offhandSlot or 2
  local chest, slot = mapSlot(k)
  while true do
    local eq = man.getEquipment()
    local l = eq.list()
    if l[off] then
      say("capture: your offhand holds %s; empty it", l[off].name)
    else
      local n = eq.pullItems(chest, slot, 1, off)
      if n == 1 then
        sleep(cfg.capture.seconds or 5)
        local back = eq.pushItems(chest, off, 1, slot)
        if back ~= 1 then say("capture: could not put map %d back; it is in your offhand", k) end
        say("tile %d captured (map in %s slot %d)", k, chest, slot)
        return
      end
      say("capture: no map in %s slot %d (is the player online?)", chest, slot)
    end
    sleep(10)
  end
end

-- every live turtle has reported from its parking spot (so none is still flying over
-- the map), and no lost one was last seen over it
local function allClear()
  local away, lost = 0, 0
  for _, t in pairs(turtles) do
    if live(t) then
      if t.where ~= "park" then away = away + 1 end
    elseif t.x and inMap(t.x, t.z) then
      lost = lost + 1
    end
  end
  return away == 0 and (lost == 0 or cfg.ignoreLost), away, lost
end

-- ------------------------------------------------------------------ main
local function conductor()
  while S.tile <= plan.tiles do
    if S.phase == "build" then
      loadTile(S.tile)
      while #queue > 0 or next(assigned) do sleep(2) end
      S.phase = "clear"; saveState()
      say("tile %d built; waiting for the turtles to leave the map", S.tile)
    end
    if S.phase == "clear" then
      while true do
        local ok, away, lost = allClear()
        if ok then break end
        if lost > 0 then say("%d lost turtle(s) last seen over the map; waiting (cfg.ignoreLost skips)", lost) end
        sleep(5)
      end
      sleep(cfg.capture.settle or 3)
      S.phase = "capture"; saveState()
    end
    if S.phase == "capture" then
      if cfg.capture.manipulator then capture(S.tile) end
      S.tile = S.tile + 1
      S.phase = "build"; S.done = {}; S.fix = {}
      saveState()
    end
  end
  S.phase = "done"; saveState()
  say("all %d tiles built and captured", plan.tiles)
end

local function status()
  while true do
    sleep(10)
    local busy = 0
    for _, b in ipairs(bays) do if #b.q > 0 then busy = busy + 1 end end
    local nAssigned = 0
    for _ in pairs(assigned) do nAssigned = nAssigned + 1 end
    local miss = {}
    for k, n in pairs(missing) do miss[#miss + 1] = k .. " x" .. n end
    print(("[tile %d/%d %s] queue %d, working %d, bays %d/%d, turtles %d%s"):format(
      S.tile, plan.tiles, S.phase, #queue, nAssigned, busy, #bays, liveCount(),
      #miss > 0 and (" | short: " .. table.concat(miss, ", ")) or ""))
  end
end

for i, b in ipairs(bays) do
  if not b.chest then say("bay %d has no chest set (run baysetup)", i) end
end
if cfg.parking.w * cfg.parking.d < (cfg.fleetSize or 64) then
  say("WARNING: parking has %d spots for a fleet of %d", cfg.parking.w * cfg.parking.d, cfg.fleetSize or 64)
end
if args[1] == "testcapture" then
  -- check the capture set-up without building: map N goes into your offhand and back
  local k = tonumber(args[2]) or 1
  say("test: map in slot %d goes to your offhand for %d s", k, cfg.capture.seconds or 5)
  capture(k)
  return
end
say("mapfleet dispatcher: %s, %d tiles, travel layers %d-%d", plan.name or "?", plan.tiles, L0, L0 + 3)
spawn(listener)
spawn(janitor)
spawn(status)
spawn(conductor)
runTasks()
