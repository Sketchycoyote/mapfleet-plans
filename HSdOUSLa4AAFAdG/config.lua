-- mapfleet dispatcher settings. Edit with:  edit config.lua
-- All positions are world coordinates (F3). The map area is x..x+127 east and
-- z..z+127 south of `origin`; the row just north of it (z-1) is the reference row.

-- helper: a straight row of bays, `n` of them, `step` blocks apart along `axis`
local function bayRow(t)
  local out = {}
  for i = 0, t.n - 1 do
    out[#out + 1] = {
      x = t.x + (t.axis == "x" and i * t.step or 0),
      y = t.y,
      z = t.z + (t.axis == "z" and i * t.step or 0),
      face = t.face,              -- the way the docked turtle faces: toward its chest
    }
  end
  return out
end

return {
  -- where plan.txt and tile_N.txt are downloaded from (install fills this in)
  base = "BASE_URL",

  -- the north-west map pixel at the lowest block level of the art.
  -- For a real map square x and z are 128n-64 (e.g. -64, 64, 192 ...).
  origin = { x = -64, y = 100, z = -64 },

  -- turtles fly on four layers starting here (default: art top + 2). Nothing but turtles
  -- may stand at these four heights anywhere around the map and the depot.
  layerBase = nil,

  -- docking bays: each is the spot a turtle parks on, facing its chest. The column above
  -- each spot must be open up to the travel layers. Run `baysetup` once to link chests.
  bays = bayRow({ x = -64, y = 95, z = -72, n = 16, step = 2, axis = "x", face = "north" }),

  -- one parking spot per turtle, a grid w by d, outside the map; the column above each
  -- spot must be open. A full grid stacks another floor one block lower.
  parking = { x = -64, y = 96, z = -100, w = 32, d = 16 },

  -- how many turtles the spawner keeps alive
  fleetSize = 256,

  -- the fuel the bays hand out (also what the spawner gives a new turtle)
  fuel = { item = "minecraft:coal_block", damage = 0, value = 800, min = 3000, fill = 12000 },

  -- the map maker: a Plethora manipulator touching this computer, holding an introspection
  -- module bound to you (shift-right-click the module). The chests touching this computer
  -- hold one map per tile, in tile order: slot 1 = tile 1, and so on across the chests.
  capture = { manipulator = "left", chests = { "top", "bottom" }, offhandSlot = 2, seconds = 5, settle = 3 },

  -- storage the kits come from; nil = every other inventory on the wired network
  storage = nil,

  -- the spawner's supply chest, if it is on the network (kept out of storage)
  spawner = { chest = nil },

  startTile = 1,
  lostAfter = 300,      -- seconds of silence before a turtle counts as lost
  ignoreLost = false,   -- capture even if a lost turtle was last seen over the map
}
