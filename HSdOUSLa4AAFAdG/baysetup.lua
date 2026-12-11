-- mapfleet: link each bay to its chest. Put one item into the chest of the bay it asks
-- for; it spots which chest on the network changed. Writes /bays.lua.
local cfg = dofile("/config.lua")

local function inventories()
  local out = {}
  for _, n in ipairs(peripheral.getNames()) do
    local m = peripheral.getMethods(n) or {}
    for _, x in ipairs(m) do if x == "list" and n:find("_") then out[#out + 1] = n; break end end
  end
  return out
end

local function counts()
  local c = {}
  for _, n in ipairs(inventories()) do
    local t = 0
    for _, it in pairs(peripheral.call(n, "list")) do t = t + it.count end
    c[n] = t
  end
  return c
end

local result = {}
local used = {}
for i, b in ipairs(cfg.bays) do
  print(("Bay %d: turtle spot %d %d %d facing %s."):format(i, b.x, b.y, b.z, b.face))
  print("  Put one item into that bay's chest...")
  local before = counts()
  local found
  while not found do
    sleep(0.5)
    for n, t in pairs(counts()) do
      if not used[n] and t > (before[n] or 0) then found = n end
    end
  end
  used[found] = true
  result[i] = found
  print("  -> " .. found)
end
local h = fs.open("/bays.lua", "w")
h.write(textutils.serialize(result))
h.close()
print("Saved /bays.lua. The items you put in go back to storage on the first dock.")
