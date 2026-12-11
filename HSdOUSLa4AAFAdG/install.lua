-- mapfleet installer.
--   install <url>            on the dispatcher computer: programs + config template
--   install disk             on the dispatcher, floppy in an attached drive: writes the
--                            spawn floppy (put it in the drive under the spawn spot)
--   install spawner <url>    on the spawner turtle
-- <url> is the folder the planner's output was uploaded to, ending in "/".
local args = { ... }

local function get(url)
  local h, err = http.get(url)
  if not h then error("could not download " .. url .. ": " .. tostring(err), 0) end
  local s = h.readAll(); h.close(); return s
end

local function put(path, s)
  local h = fs.open(path, "w"); h.write(s); h.close()
end

local function read(path)
  local h = fs.open(path, "r"); local s = h.readAll(); h.close(); return s
end

if args[1] == "disk" then
  local mount, drive
  for _, n in ipairs(peripheral.getNames()) do
    if peripheral.getType(n) == "drive" and disk.hasData(n) then mount, drive = disk.getMountPath(n), n end
  end
  if not mount then error("put a floppy in a disk drive attached to this computer", 0) end
  put(fs.combine(mount, "fleet.lua"), read("/fleet.lua"))
  put(fs.combine(mount, "boot.lua"), read("/boot.lua"))
  put(fs.combine(mount, "startup.lua"), [[
-- mapfleet: first boot of a new turtle placed on top of this drive
local here = fs.getDir(shell.getRunningProgram())
if fs.exists("/startup.lua") then fs.delete("/startup.lua") end
fs.copy(fs.combine(here, "boot.lua"), "/startup.lua")
if not fs.exists("/fleet.lua") then fs.copy(fs.combine(here, "fleet.lua"), "/fleet.lua") end
for s = 1, 16 do
  if turtle.getItemCount(s) > 0 then turtle.select(s); turtle.refuel() end
end
turtle.select(1)
shell.run("/startup.lua")
]])
  disk.setLabel(drive, "mapfleet")
  print("Floppy written to " .. mount .. ". Put it in the drive under the spawn spot.")
  return
end

if args[1] == "spawner" then
  local base = args[2] or error("usage: install spawner <url>", 0)
  put("/startup.lua", get(base .. "spawner.lua"))
  print("Spawner installed; reboot to start it.")
  return
end

local base = args[1] or error("usage: install <url> | install disk | install spawner <url>", 0)
if base:sub(-1) ~= "/" then base = base .. "/" end
for _, f in ipairs({ "dispatch.lua", "fleet.lua", "boot.lua", "spawner.lua", "baysetup.lua" }) do
  put("/" .. f, get(base .. f))
  print("got " .. f)
end
if not fs.exists("/config.lua") then
  local c = get(base .. "config.lua"):gsub("BASE_URL", base)
  put("/config.lua", c)
  print("wrote config.lua: edit it with  edit config.lua")
else
  print("kept your config.lua")
end
print("Next: edit config.lua, run baysetup, then dispatch")
