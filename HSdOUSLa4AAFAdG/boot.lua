-- mapfleet: /startup.lua on every fleet turtle. Gets the newest turtle program from
-- the dispatcher, then runs it.
local PROTO = "mapfleet"
for _, s in ipairs({ "left", "right" }) do
  if peripheral.getType(s) == "modem" then rednet.open(s) end
end
local id = rednet.lookup(PROTO, "dispatch")
if id then
  rednet.send(id, { t = "code" }, PROTO)
  local deadline = os.clock() + 10
  while os.clock() < deadline do
    local from, r = rednet.receive(PROTO, deadline - os.clock())
    if from == id and type(r) == "table" and r.code then
      if #r.code > 0 then
        local h = fs.open("/fleet.lua", "w"); h.write(r.code); h.close()
      end
      break
    end
  end
end
shell.run("/fleet.lua")
