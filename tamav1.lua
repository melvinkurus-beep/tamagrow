-- ==========================================================
--  PNB SMART ENGINE (GrowLauncher - Modular Lua Murni)
--  Credit / Author : jian.ig_
--  Arsitektur modular tanpa library eksternal / AI Vision:
--    1. M.guard   : Smart Guard (jeda reaksi alami + Mod invis)
--    2. M.fatigue : Adaptive Fatigue (micro, coffee & batas sesi)
--    3. M.hazard  : Hazard Awareness (anti-lava & BFS aman)
--    4. M.learn   : Auto-Learn & pemilih block dari tas/target
--    5. M.collect : Smart Collect Sweep (112px, urut terdekat)
--    6. M.storage : Smart Warehouse Seed Drop (aman & partial)
--  Top-level local < 40 (aman jauh di bawah batas 200 Lua 5.1)
-- ==========================================================

local C = {
  FIST = 18, GEMS = 112, DOOR = 6, BEDROCK = 8, LAVA = 4, PLATFORM = 102,
  SKIP_DETECT = {
    [6] = true, [8] = true, [18] = true, [32] = true, [98] = true,
    [112] = true, [202] = true, [204] = true, [206] = true,
    [242] = true, [1796] = true, [4994] = true, [7188] = true,
  },
  PROTECTED_FG = {
    [6] = true, [8] = true, [202] = true, [204] = true,
    [206] = true, [242] = true, [1796] = true, [4994] = true,
  },
  HAZARD_FG = { [4] = true }, -- Lava
  KNOWN_NAMES = { [2] = "Dirt", [14] = "Cave BG", [102] = "Platform" },
  UP_OFFSETS = {
    [1] = { 0 },
    [2] = { 0, 1 },
    [3] = { -1, 0, 1 },
    [4] = { -1, 0, 1, 2 },
    [5] = { -2, -1, 0, 1, 2 },
  },
  DIRS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } },
  MODES = {
    { "CEPAT", 195, 185 },
    { "SEDANG", 220, 200 },
    { "AMAN", 260, 230 },
  },
  HUM_JITTER = 40,
  HUM_BREAK_EVERY = 180,
  HUM_BREAK_SEC = 3,
  COFFEE_MIN = 12,
  COFFEE_SEC = 25,
  COLLECT_MAX = 2,
  STOP = "__SPNB_STOP__",
  REJOIN = "__SPNB_REJOIN__",
  LOST = "__SPNB_LOST__",
}

local cfg = {
  blockId = 5666,
  seedId = 0,
  isBg = false,
  dir = 1,            -- 1 = kanan (2 block), -1 = kiri (2 block), 0 = atas (1-5 block)
  upCount = 5,        -- jumlah block saat mode ATAS (1-5)
  punch = 220,        -- 190-400 ms
  place = 200,        -- 180-400 ms
  maxHits = 20,       -- 4-30
  autoCollect = true,
  autoDrop = true,
  dropAt = 185,       -- 50-199
  storageWorld = "",
  returnWorld = "",
  smartGuard = true,  -- Modul 1
  guardExit = false,  -- false = PAUSE + langkah alami, true = EXIT & tunggu
  modForceExit = true,
  whitelist = "",
  fatigue = true,     -- Modul 2 (micro-break + coffee break)
  sessionMin = 60,    -- 0 = bebas, 1-360 menit
  hazardCheck = true, -- Modul 3
  autoLearn = true,   -- Modul 4
  workMin = 30,       -- kerja berapa menit sebelum rest panjang
  restMin = 5,        -- lama rest panjang (menit), 0 = mati
  panel = true,
}

math.randomseed(os.time())

local S = {
  status = { stage = "Siap", broken = 0, dropped = 0, gems = 0, seedsGained = 0 },
  running = false,
  runId = 0,
  paused = false,
  pausedByGuard = false,
  pauseReason = "",
  pausedAt = nil,
  pausedTotal = 0,
  pausedPrevStage = nil,
  W = 100,
  H = 60,
  world = "",
  seenWorld = "",
  lostCount = 0,
  anchorX = -1,
  anchorY = -1,
  fails = 0,
  idleFails = 0,
  dropFails = 0,
  actions = 0,
  nextMicroAt = 0,
  nextCoffeeAt = 0,
  collectTick = 0,
  lastAskedClear = 0,
  asked = {},
  lastLocalGems = nil,
  lastSeedCount = nil,
  pendingGems = {},
  warnedNoStorage = false,
  otherPlayers = {},
  guardTriggered = false,
  guardReason = "",
  guardIsMod = false,
  inGuard = false,
  startedAt = nil,
  finishedAt = nil,
  captureMode = false,
  manualBlockPicked = false,
}

local U = {}
local M = {
  guard = {},
  fatigue = {},
  hazard = {},
  learn = {},
  collect = {},
  storage = {},
  pnb = {},
}

-- ---------------- shared helpers (U) ----------------
function U.toBool(val, fallback)
  if type(val) == "boolean" then return val end
  if type(val) == "number" then return val ~= 0 end
  if type(val) == "string" then
    local low = val:gsub("^%s+", ""):gsub("%s+$", ""):lower()
    if low == "true" or low == "1" then return true end
    if low == "false" or low == "0" then return false end
  end
  return fallback
end

function U.clampNum(val, lo, hi, fallback)
  local n = tonumber(val)
  if not n then return fallback end
  return math.max(lo, math.min(n, hi))
end

local saved
do
  local defaults = {}
  for k, v in pairs(cfg) do defaults[k] = v end
  local ok, pref = pcall(require, "preferences")
  if ok and pref then saved = pref:new("pnb_smart_v1.json") end
  if saved then
    for k, v in pairs(cfg) do cfg[k] = saved:get(k, v) end
  end
  local numRules = {
    blockId = { 1, 30000 }, seedId = { 0, 30000 },
    dir = { -1, 1 }, upCount = { 1, 5 },
    punch = { 190, 400 }, place = { 180, 400 },
    maxHits = { 4, 30 }, dropAt = { 50, 199 },
    sessionMin = { 0, 360 },
    workMin = { 1, 180 }, restMin = { 0, 60 },
  }
  for k, r in pairs(numRules) do
    cfg[k] = math.floor(U.clampNum(cfg[k], r[1], r[2], defaults[k]))
  end
  for _, k in ipairs({
    "isBg", "autoCollect", "autoDrop", "smartGuard", "guardExit",
    "modForceExit", "fatigue", "hazardCheck", "autoLearn", "panel",
  }) do
    cfg[k] = U.toBool(cfg[k], defaults[k])
  end
  for _, k in ipairs({ "storageWorld", "returnWorld", "whitelist" }) do
    cfg[k] = tostring(cfg[k] or "")
  end
end

function U.remember(key, value)
  cfg[key] = value
  if key == "storageWorld" or key == "returnWorld" then S.warnedNoStorage = false end
  if key == "blockId" or key == "seedId" then S.lastSeedCount = nil end
  if key == "dir" or key == "blockId" or key == "isBg" or key == "upCount" then S.fails, S.idleFails = 0, 0 end
  if saved then
    pcall(function()
      saved:set(key, value)
      saved:save()
    end)
  end
end

function U.say(msg)
  LogToConsole("`2[PNB Smart] `o" .. tostring(msg))
end

function U.halt(msg)
  if msg then U.say(msg); sendNotification(msg) end
  error(C.STOP, 0)
end

function U.trim(s)
  return tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

function U.stripColor(s)
  return U.trim(tostring(s or ""):gsub("`.", ""))
end

function U.baseName(entry)
  local s = U.trim(entry):upper()
  return s:match("^([^|]+)") or s
end

function U.normalizeWorld(raw)
  local s = U.trim(raw):upper()
  if s == "" then return nil end
  if not s:find("|", 1, true) then
    s = s:gsub(":", "|", 1)
  end
  local name = s:match("^([^|]+)") or ""
  if name == "" or name == "EXIT" then return nil end
  return s
end

function U.worldUpper()
  local wn = GetWorldName()
  if not wn then return "" end
  return U.trim(wn):upper()
end

function U.seedId()
  if cfg.seedId > 0 then return cfg.seedId end
  return cfg.blockId + 1
end

function U.jitterMs(base, spread)
  local eff = cfg.fatigue and math.max(20, spread or 0) or 20
  local low = -math.floor(eff * 0.35)
  return math.max(60, base + math.random(low, eff))
end

function U.disableFeatures()
  for _, name in ipairs({ "ModFly", "Antibounce", "AntiLava", "Anti Lava" }) do
    pcall(editToggle, name, false)
  end
end

function U.safeInventory()
  local ok, inv = pcall(getInventory)
  return (ok and type(inv) == "table") and inv or {}
end

function U.safeObjects()
  local objs = getObjectList()
  return type(objs) == "table" and objs or {}
end

local EMPTY_TILE = { fg = 0, bg = 0 }
function U.safeTile(x, y)
  local t = getTile(x, y)
  if type(t) == "table" then
    if t.fg ~= nil and t.bg ~= nil then return t end
    return { fg = t.fg or 0, bg = t.bg or 0 }
  end
  return EMPTY_TILE
end

function U.invMap()
  local m = {}
  for _, it in pairs(U.safeInventory()) do
    if it and it.id then
      m[it.id] = (m[it.id] or 0) + (tonumber(it.amount or it.count) or 0)
    end
  end
  return m
end

function U.count(itemId)
  local total = 0
  for _, it in pairs(U.safeInventory()) do
    if it and it.id == itemId then total = total + (tonumber(it.amount or it.count) or 0) end
  end
  return total
end

function U.lag()
  local ping = getPing and getPing() or 0
  if type(ping) ~= "number" then ping = 0 end
  return math.max(0, math.min(ping - 250, 400))
end

function U.refreshBounds()
  local ok, map = pcall(getWorldTileMap)
  if ok and map and map.size and map.size.x >= 10 and map.size.y >= 10 then
    S.W, S.H = map.size.x, map.size.y
  else
    S.W, S.H = 100, 60
  end
end

function U.inside(x, y)
  return x >= 0 and y >= 0 and x < S.W and y < S.H
end

function U.myTile()
  local me = getLocal()
  if not me or not me.pos then return nil, nil end
  return math.floor((me.pos.x + 10) / 32), math.floor((me.pos.y + 15) / 32)
end

function U.readGems()
  local ok, g = pcall(function()
    local me = getLocal()
    if me and type(me.gems) == "number" then return me.gems end
    return nil
  end)
  if ok and type(g) == "number" then return g end
  return nil
end

function U.syncGems(objs)
  local cur = U.readGems()
  if cur ~= nil then
    if S.lastLocalGems ~= nil and cur > S.lastLocalGems then
      S.status.gems = S.status.gems + (cur - S.lastLocalGems)
    end
    S.lastLocalGems = cur
    S.pendingGems = {}
    return
  end
  local list = objs or U.safeObjects()
  local present = {}
  for _, o in pairs(list) do
    if o and o.id then present[o.id] = true end
  end
  for oid, info in pairs(S.pendingGems) do
    if not present[oid] then
      S.status.gems = S.status.gems + info.amt
      S.pendingGems[oid] = nil
    elseif S.actions - info.at > 40 then
      S.pendingGems[oid] = nil
    end
  end
end

function U.syncSeeds()
  local cur = U.count(U.seedId())
  if S.lastSeedCount ~= nil and cur > S.lastSeedCount then
    S.status.seedsGained = S.status.seedsGained + (cur - S.lastSeedCount)
  end
  S.lastSeedCount = cur
end

function U.dirLabel(d)
  if d == -1 then return "KIRI"
  elseif d == 0 then return "ATAS"
  else return "KANAN" end
end

function U.speedIdx()
  if cfg.punch <= 205 then return 1
  elseif cfg.punch <= 240 then return 2
  else return 3 end
end

function U.speedLabel()
  return C.MODES[U.speedIdx()][1]
end

function U.setSpeed(idx)
  local m = C.MODES[idx]
  if not m then return end
  U.remember("punch", m[2])
  U.remember("place", m[3])
  U.say("Kecepatan: " .. m[1] .. " (" .. m[2] .. "/" .. m[3] .. " ms)")
  sendNotification("Speed: " .. m[1])
end

function U.elapsedSec()
  if not S.startedAt then return 0 end
  local now = S.finishedAt or os.time()
  local curPause = (S.paused and S.pausedAt and not S.finishedAt) and math.max(0, now - S.pausedAt) or 0
  return math.max(0, (now - S.startedAt) - S.pausedTotal - curPause)
end

function U.duration()
  local t = U.elapsedSec()
  return string.format("%02d:%02d:%02d", math.floor(t / 3600), math.floor(t / 60) % 60, t % 60)
end

function U.setPaused(state, reason, byGuard)
  if state then
    if S.paused then return end
    S.paused = true
    S.pausedByGuard = byGuard == true
    S.pauseReason = reason or "Manual"
    S.pausedAt = os.time()
    S.pausedPrevStage = S.status.stage
    S.status.stage = "Dijeda: " .. S.pauseReason
    U.disableFeatures()
    U.say("Dijeda (" .. S.pauseReason .. ")")
    sendNotification("Dijeda: " .. S.pauseReason)
  else
    if not S.paused then return end
    if S.pausedAt then
      S.pausedTotal = S.pausedTotal + math.max(0, os.time() - S.pausedAt)
    end
    S.paused, S.pausedByGuard, S.pauseReason, S.pausedAt = false, false, "", nil
    S.captureMode = false
    S.guardTriggered, S.guardReason, S.guardIsMod = false, "", false
    S.status.stage = S.pausedPrevStage or "Lanjut"
    S.pausedPrevStage = nil
    U.say("Dilanjutkan.")
    sendNotification("PNB dilanjutkan")
  end
end

function U.togglePause()
  if not S.running then U.say("Script belum jalan."); return end
  if S.paused then U.setPaused(false) else U.setPaused(true, "Manual", false) end
end

function U.wait(ms)
  local id = S.runId
  local rem = math.max(0, tonumber(ms) or 0)
  repeat
    local step = math.min(250, rem)
    if step > 0 then sleep(step) end
    rem = rem - step
    if not S.running or id ~= S.runId then error(C.STOP, 0) end
    while S.paused and not S.inGuard do
      sleep(200)
      if not S.running or id ~= S.runId then error(C.STOP, 0) end
    end
  until rem <= 0
end

function U.pause(ms)
  local id = S.runId
  local rem = math.max(0, tonumber(ms) or 0)
  repeat
    local step = math.min(250, rem)
    U.wait(step)
    rem = rem - step
    M.guard.checkAndReact(id)
    if not getLocal() then error(C.LOST, 0) end
  until rem <= 0
end

-- ---------------- Modul 3: Hazard Awareness ----------------
function M.hazard.isHazard(fg)
  return C.HAZARD_FG[fg] == true
end

function M.hazard.isProtected(fg)
  return C.PROTECTED_FG[fg] == true
end

function M.hazard.spotPassable(x, y)
  if not U.inside(x, y) then return false end
  local fg = U.safeTile(x, y).fg
  if M.hazard.isHazard(fg) then return false end
  return fg == 0 or fg == C.DOOR or fg == C.PLATFORM
end

function M.hazard.spotSafe(x, y)
  if not M.hazard.spotPassable(x, y) or not U.inside(x, y + 1) then return false end
  local below = U.safeTile(x, y + 1).fg
  return below ~= 0 and below ~= C.DOOR and not M.hazard.isHazard(below)
end

function M.hazard.checkStandingSafe(cx, cy)
  if not cfg.hazardCheck then return true end
  local here = U.safeTile(cx, cy).fg
  local below = U.inside(cx, cy + 1) and U.safeTile(cx, cy + 1).fg or 0
  if M.hazard.isHazard(here) or M.hazard.isHazard(below) then
    U.halt("Hazard terdeteksi (Lava) di posisi " .. cx .. "," .. cy .. ". Pindah dulu ke lantai aman.")
  end
  return true
end

function M.hazard.route(sx, sy, tx, ty)
  local start, goal = sy * S.W + sx, ty * S.W + tx
  local from, qlist, head = { [start] = start }, { start }, 1
  while head <= #qlist do
    local k = qlist[head]
    head = head + 1
    if k == goal then
      local rev = {}
      while k ~= start do
        rev[#rev + 1] = k
        k = from[k]
      end
      local path = {}
      for i = #rev, 1, -1 do path[#path + 1] = rev[i] end
      return path
    end
    local x, y = k % S.W, math.floor(k / S.W)
    for _, d in ipairs(C.DIRS) do
      local dx, dy = d[1], d[2]
      local nx, ny = x + dx, y + dy
      local n = ny * S.W + nx
      if U.inside(nx, ny) and not from[n] and M.hazard.spotPassable(nx, ny) then
        local allowed = true
        if dy == 0 then
          allowed = M.hazard.spotSafe(nx, ny) or M.hazard.spotSafe(x, y)
            or U.safeTile(x, y).fg == C.PLATFORM or U.safeTile(nx, ny).fg == C.PLATFORM
        elseif dy == -1 then
          allowed = M.hazard.spotSafe(x, y) or U.safeTile(x, y).fg == C.PLATFORM
            or (y + 2 < S.H and M.hazard.spotPassable(x, y + 1) and M.hazard.spotSafe(x, y + 1))
        end
        if allowed then
          from[n] = k
          qlist[#qlist + 1] = n
        end
      end
    end
  end
  return nil
end

function M.hazard.goPath(x, y)
  local cx, cy = U.myTile()
  if not cx then return false end
  if cx == x and cy == y then return true end
  FindPath(x, y)
  for _ = 1, 60 do
    U.pause(20)
    cx, cy = U.myTile()
    if not cx then return false end
    if cx == x and cy == y then
      U.pause(cfg.fatigue and (40 + math.random(0, 30)) or 40)
      return true
    end
  end
  return false
end

function M.hazard.walkTo(tx, ty)
  if not U.inside(tx, ty) then return false end
  local cx, cy = U.myTile()
  if not cx then return false end
  if cx == tx and cy == ty then return true end
  local dist = math.abs(tx - cx) + math.abs(ty - cy)
  if dist > 1 or ty < cy then
    local path = M.hazard.route(cx, cy, tx, ty)
    if not path then
      if dist <= 3 and M.hazard.spotPassable(tx, ty) then return M.hazard.goPath(tx, ty) end
      return false
    end
    local idx = 0
    while idx < #path - 1 do
      local chosen = nil
      local maxBack = math.min(idx + 3, #path - 1)
      for i = maxBack, idx + 1, -1 do
        local wx, wy = path[i] % S.W, math.floor(path[i] / S.W)
        if M.hazard.spotSafe(wx, wy) then chosen = i; break end
      end
      if not chosen then
        local maxFwd = math.min(idx + 6, #path)
        for i = maxBack + 1, maxFwd do
          local wx, wy = path[i] % S.W, math.floor(path[i] / S.W)
          if M.hazard.spotSafe(wx, wy) then chosen = i; break end
        end
      end
      if not chosen or chosen >= #path then break end
      local wx, wy = path[chosen] % S.W, math.floor(path[chosen] / S.W)
      if not M.hazard.goPath(wx, wy) then return false end
      U.pause(U.jitterMs(220, C.HUM_JITTER))
      idx = chosen
    end
  end
  if not M.hazard.spotPassable(tx, ty) then return false end
  return M.hazard.goPath(tx, ty)
end

-- ---------------- Modul 1: Smart Guard (Reaksi Manusiawi) ----------------
function M.guard.isWhitelisted(cleanName)
  local target = U.trim(cleanName):upper()
  if target == "" then return false end
  for tok in tostring(cfg.whitelist or ""):gmatch("[^,%s;\r\n]+") do
    if U.trim(tok):upper() == target then return true end
  end
  return false
end

function M.guard.parseSpawn(raw)
  local text = tostring(raw or "")
  if not text:find("spawn|avatar", 1, true) then return nil end
  if text:find("type|local", 1, true) then return nil end
  local netId = text:match("netID|(%-?%d+)")
  if not netId then return nil end
  local rawName = text:match("name|([^\r\n]+)") or "Unknown"
  local cleanName = U.stripColor(rawName)
  local mstate = tonumber(text:match("mstate|(%d+)") or "0") or 0
  local smstate = tonumber(text:match("smstate|(%d+)") or "0") or 0
  local invis = tonumber(text:match("invis|(%d+)") or "0") or 0
  local isMod = (mstate > 0) or (smstate > 0) or (invis > 0)
    or (cleanName:sub(1, 1) == "@")
    or (cleanName:upper():find("[MOD]", 1, true) ~= nil)
  return netId, { name = rawName, cleanName = cleanName, isMod = isMod }
end

function M.guard.countOthers()
  local total, intruders, hasMod, sample = 0, 0, false, ""
  for _, p in pairs(S.otherPlayers) do
    if type(p) == "table" then
      total = total + 1
      if p.isMod then
        hasMod = true
        intruders = intruders + 1
        if sample == "" then sample = "MOD " .. p.cleanName end
      elseif not M.guard.isWhitelisted(p.cleanName) then
        intruders = intruders + 1
        if sample == "" then sample = p.cleanName end
      end
    end
  end
  return total, intruders, hasMod, sample
end

function M.guard.scanOptionalPlayers()
  if type(getPlayerList) ~= "function" then return 0, false, "" end
  local intruders, hasMod, sample = 0, false, ""
  local ok = pcall(function()
    local me = getLocal()
    local myNet = me and (me.netid or me.netID or me.userid or me.userID) or nil
    local myName = me and U.stripColor(me.name or "") or ""
    if myNet == nil and myName == "" then return end
    local list = getPlayerList()
    if type(list) ~= "table" then return end
    for _, pl in pairs(list) do
      if type(pl) == "table" then
        local pNet = pl.netid or pl.netID or pl.userid or pl.userID
        local cname = U.stripColor(pl.name or "Unknown")
        local isSelf = (myNet ~= nil and pNet ~= nil and pNet == myNet)
          or (myName ~= "" and cname ~= "" and cname:upper() == myName:upper())
        if not isSelf then
          local mstate = tonumber(pl.mstate or 0) or 0
          local smstate = tonumber(pl.smstate or 0) or 0
          local invis = tonumber(pl.invis or 0) or 0
          local isMod = (mstate > 0) or (smstate > 0) or (invis > 0)
            or (cname:sub(1, 1) == "@")
            or (cname:upper():find("[MOD]", 1, true) ~= nil)
          if isMod then
            hasMod = true
            intruders = intruders + 1
            if sample == "" then sample = "MOD " .. cname end
          elseif cname ~= "" and not M.guard.isWhitelisted(cname) then
            intruders = intruders + 1
            if sample == "" then sample = cname end
          end
        end
      end
    end
  end)
  if not ok then return 0, false, "" end
  return intruders, hasMod, sample
end

-- Beri reaksi geser kecil alami saat pause untuk pemain biasa
function M.guard.naturalStep()
  local cx, cy = U.myTile()
  if not cx then return false end
  local dir = (math.random(0, 1) == 0) and -1 or 1
  local tx = cx + dir
  if M.hazard.spotSafe(tx, cy) then
    pcall(FindPath, tx, cy)
    return true
  end
  return false
end

function M.guard.checkAndReact(id)
  if S.inGuard then return end
  local returnSpotX, returnSpotY = nil, nil
  local curWorld = U.worldUpper()
  local activeWorld = (S.world ~= "" and curWorld ~= "" and curWorld ~= "EXIT")

  if cfg.smartGuard and activeWorld and not S.paused then
    local _, intr, hasMod, sample = M.guard.countOthers()
    local optIntr, optMod, optSample = M.guard.scanOptionalPlayers()
    local modHit = S.guardIsMod or hasMod or optMod
    local totalIntr = intr + optIntr
    local who = (S.guardReason ~= "" and S.guardReason) or (sample ~= "" and sample) or optSample or "Pemain lain"

    if S.guardTriggered or modHit or totalIntr > 0 then
      S.inGuard = true
      -- Jeda reaksi manusiawi (hindari keluar 0 ms yang mencurigakan)
      local reactMs = modHit and math.random(600, 1200) or math.random(800, 1800)
      local prevStage = S.status.stage
      S.status.stage = "Waspada: " .. who
      sleep(reactMs)
      if not S.running or id ~= S.runId then S.inGuard = false; error(C.STOP, 0) end

      if modHit and cfg.modForceExit then
        S.inGuard = false
        U.disableFeatures()
        sendPacket(3, "action|quit_to_exit")
        S.world = ""
        S.seenWorld = ""
        S.otherPlayers = {}
        S.guardTriggered, S.guardReason, S.guardIsMod = false, "", false
        U.halt("MOD terdeteksi (" .. who .. ")! Keluar & berhenti.")
      elseif cfg.guardExit then
        U.disableFeatures()
        sendPacket(3, "action|quit_to_exit")
        S.world = ""
        S.seenWorld = ""
        S.otherPlayers = {}
        S.guardTriggered, S.guardReason, S.guardIsMod = false, "", false
        local waitSec = math.random(45, 75)
        local remaining = waitSec * 1000
        S.status.stage = "Smart EXIT (" .. waitSec .. "s)"
        U.say("Smart Guard EXIT " .. waitSec .. "s karena " .. who)
        sendNotification("Smart EXIT " .. waitSec .. "s")
        while remaining > 0 do
          sleep(500)
          if not S.running or id ~= S.runId then S.inGuard = false; error(C.STOP, 0) end
          if not S.paused then
            remaining = remaining - 500
            S.status.stage = "Smart EXIT (" .. math.ceil(remaining / 1000) .. "s)"
          end
        end
        S.inGuard = false
        error(C.REJOIN, 0)
      else
        if modHit then S.guardIsMod = true end
        if not modHit then
          local bx, by = U.myTile()
          if bx and by and M.guard.naturalStep() then
            returnSpotX, returnSpotY = bx, by
          end
        end
        S.status.stage = prevStage
        U.setPaused(true, (modHit and "MOD: " or "Pemain: ") .. who, true)
        S.inGuard = false
      end
    end
  end

  if S.paused then
    S.inGuard = true
    local clearTicks = 0
    while S.paused do
      sleep(200)
      if not S.running or id ~= S.runId then S.inGuard = false; error(C.STOP, 0) end
      if S.pausedByGuard and not cfg.smartGuard then
        U.setPaused(false)
        break
      end
      if S.pausedByGuard and not S.guardIsMod and cfg.smartGuard and U.worldUpper() ~= "" and U.worldUpper() ~= "EXIT" then
        local _, intr, hasMod = M.guard.countOthers()
        local optIntr, optMod = M.guard.scanOptionalPlayers()
        if intr == 0 and optIntr == 0 and not hasMod and not optMod then
          clearTicks = clearTicks + 1
          if clearTicks >= 15 then
            U.say("World sudah sepi, lanjut otomatis.")
            U.setPaused(false)
            break
          end
        else
          clearTicks = 0
        end
      end
    end
    S.inGuard = false
    if returnSpotX and returnSpotY and S.running and not S.paused and id == S.runId then
      local rx, ry = U.myTile()
      if rx and (rx ~= returnSpotX or ry ~= returnSpotY) then
        M.hazard.walkTo(returnSpotX, returnSpotY)
      end
    end
  end
end

-- ---------------- Modul 2: Adaptive Fatigue & Session Limiter ----------------
function M.fatigue.schedule()
  S.nextMicroAt = S.actions + math.random(math.floor(C.HUM_BREAK_EVERY * 0.75), math.floor(C.HUM_BREAK_EVERY * 1.25))
  local coffeeBase = C.COFFEE_MIN * 60
  S.nextCoffeeAt = U.elapsedSec() + math.random(math.floor(coffeeBase * 0.8), math.floor(coffeeBase * 1.25))
end

-- angka acak sekitar 80% - 120% dari menit yang diisi, hasilnya detik
function M.fatigue.randomSec(minutes)
  local base = math.floor(minutes * 60)
  return math.random(math.floor(base * 0.8), math.floor(base * 1.2))
end

-- diam selama sekian detik sambil menampilkan hitung mundur
function M.fatigue.rest(sec, label)
  local prev = S.status.stage
  U.say(label .. " " .. sec .. " detik...")
  sendNotification(label .. " " .. sec .. " detik")
  for left = sec, 1, -1 do
    S.status.stage = string.format("%s %02d:%02d", label, math.floor(left / 60), left % 60)
    U.pause(1000)
  end
  S.status.stage = prev
  U.say("Selesai " .. label .. ", lanjut kerja.")
end

function M.fatigue.tick(allowCoffee)
  if cfg.sessionMin > 0 and U.elapsedSec() >= cfg.sessionMin * 60 then
    S.status.stage = "Batas sesi"
    U.halt("Batas sesi " .. cfg.sessionMin .. " menit tercapai. Istirahat dulu.")
  end

  -- Rest panjang: kerja workMin menit, lalu diam restMin menit
  if cfg.restMin > 0 and cfg.workMin > 0 and allowCoffee ~= false then
    if (S.nextRestAt or 0) <= 0 then
      S.nextRestAt = U.elapsedSec() + M.fatigue.randomSec(cfg.workMin)
    elseif U.elapsedSec() >= S.nextRestAt then
      M.fatigue.rest(M.fatigue.randomSec(cfg.restMin), "Rest")
      S.nextRestAt = U.elapsedSec() + M.fatigue.randomSec(cfg.workMin)
      M.fatigue.schedule() -- biar tidak langsung kena coffee break lagi
      return
    end
  end

  if not cfg.fatigue then return end
  if S.nextCoffeeAt <= 0 or S.nextMicroAt <= 0 then
    M.fatigue.schedule()
    return
  end
  if allowCoffee ~= false and U.elapsedSec() >= S.nextCoffeeAt then
    M.fatigue.rest(math.random(math.floor(C.COFFEE_SEC * 0.7), math.floor(C.COFFEE_SEC * 1.5)), "Coffee break")
    M.fatigue.schedule()
  elseif S.actions >= S.nextMicroAt then
    local dur = math.random(C.HUM_BREAK_SEC * 600, C.HUM_BREAK_SEC * 1400)
    local prev = S.status.stage
    S.status.stage = "Istirahat (" .. string.format("%.1f", dur / 1000) .. "s)"
    U.pause(dur)
    S.status.stage = prev
    S.nextMicroAt = S.actions + math.random(math.floor(C.HUM_BREAK_EVERY * 0.75), math.floor(C.HUM_BREAK_EVERY * 1.25))
  end
end

-- ---------------- Modul 4: Auto-Learn & Pemilih Block ----------------
function M.learn.label(id, name)
  if type(name) == "string" and name ~= "" then return name .. " [" .. id .. "]" end
  if C.KNOWN_NAMES[id] then return C.KNOWN_NAMES[id] .. " [" .. id .. "]" end
  return "ID " .. id
end

function M.learn.invList()
  local byId = {}
  for _, it in pairs(U.safeInventory()) do
    if it and it.id and it.id % 2 == 0 and not C.SKIP_DETECT[it.id] then
      local amt = tonumber(it.amount or it.count) or 0
      if amt > 0 then
        local nm = (type(it.name) == "string" and it.name ~= "") and it.name or nil
        local entry = byId[it.id]
        if not entry then
          byId[it.id] = { id = it.id, amt = amt, name = nm }
        else
          entry.amt = entry.amt + amt
          if not entry.name and nm then entry.name = nm end
        end
      end
    end
  end
  local list = {}
  for _, e in pairs(byId) do list[#list + 1] = e end
  table.sort(list, function(a, b)
    if a.amt ~= b.amt then return a.amt > b.amt end
    return a.id < b.id
  end)
  return list
end

function M.learn.select(id, name, asBg, isManual)
  if asBg == nil then
    if id == 14 then asBg = true
    elseif id == 2 or id == 102 or id == 5666 then asBg = false end
  end
  if isManual ~= false then S.manualBlockPicked = true end
  U.remember("blockId", id)
  U.remember("seedId", 0)
  if asBg ~= nil then U.remember("isBg", asBg) end
  local lbl = M.learn.label(id, name)
  U.say("Block dipilih: " .. lbl .. (cfg.isBg and " (BG)" or " (FG)"))
  sendNotification("Block: " .. lbl)
end

function M.learn.cycle(step)
  local list = M.learn.invList()
  if #list == 0 then
    U.say("Tidak ada block di tas.")
    sendNotification("Tas kosong / tidak ada block")
    return false
  end
  local idx = 1
  for i, it in ipairs(list) do
    if it.id == cfg.blockId then
      idx = ((i - 1 + step) % #list) + 1
      break
    end
  end
  M.learn.select(list[idx].id, list[idx].name, nil, true)
  return true
end

function M.learn.detect(isManual)
  local list = M.learn.invList()
  if #list == 0 then
    U.say("Tidak ada block yang bisa dideteksi di tas.")
    sendNotification("Tas kosong")
    return false
  end
  M.learn.select(list[1].id, list[1].name, nil, isManual)
  return true
end

function M.learn.fromTargets(targets, requireInInv, isManual)
  local inv = U.invMap()
  for _, t in ipairs(targets) do
    local tl = U.safeTile(t.x, t.y)
    if tl.fg ~= 0 and not C.PROTECTED_FG[tl.fg] and not C.SKIP_DETECT[tl.fg] then
      if not requireInInv or (inv[tl.fg] or 0) > 0 then
        M.learn.select(tl.fg, nil, false, isManual)
        return true
      end
    end
    if tl.fg == 0 and tl.bg ~= 0 and not C.SKIP_DETECT[tl.bg] then
      if not requireInInv or (inv[tl.bg] or 0) > 0 then
        M.learn.select(tl.bg, nil, true, isManual)
        return true
      end
    end
  end
  return false
end

function M.learn.hint()
  local list = M.learn.invList()
  if #list == 0 then return "tas kosong" end
  local parts = {}
  for i = 1, math.min(#list, 3) do
    parts[#parts + 1] = list[i].id .. ":" .. list[i].amt
  end
  return table.concat(parts, ", ")
end

function M.learn.findNameInInv(id)
  for _, it in pairs(U.safeInventory()) do
    if it and it.id == id and type(it.name) == "string" and it.name ~= "" then
      return it.name
    end
  end
  return nil
end

function M.learn.toggleCapture(forceState)
  local want
  if forceState ~= nil then
    want = (forceState == true)
  else
    want = (not S.captureMode)
  end
  if want and S.running and not S.paused then
    U.say("Jeda (PAUSE) atau hentikan PNB dulu sebelum tangkap block.")
    sendNotification("Pause PNB dulu untuk tangkap block")
    return
  end
  S.captureMode = want
  if S.captureMode then
    U.say("Mode Tangkap aktif: klik block di BP lalu tekan Drop atau Pasang 1x.")
    sendNotification("Klik Drop / Pasang block 1x")
  else
    U.say("Mode Tangkap dibatalkan.")
  end
end

function M.learn.onCaptured(id, name)
  id = tonumber(id)
  if not id or id <= 0 then return false end
  if id == C.FIST then return false end
  if id % 2 ~= 0 then
    U.say("Itu Seed (ID " .. id .. "), pilih Block-nya!")
    sendNotification("Itu Seed, pilih Block-nya")
    return false
  end
  if C.SKIP_DETECT[id] then
    U.say("Item ID " .. id .. " tidak bisa dipakai untuk PNB. Pilih block lain.")
    sendNotification("Item tidak valid untuk PNB")
    return false
  end
  local nm = (type(name) == "string" and name ~= "") and name or M.learn.findNameInInv(id)
  local asBg = (id == 14)
  S.captureMode = false
  M.learn.select(id, nm, asBg, true)
  return true
end

-- ---------------- Modul 5: Smart Collect Sweep ----------------
function M.collect.step(forceSweep)
  if not cfg.autoCollect then
    U.syncGems(nil)
    U.syncSeeds()
    return 0
  end
  S.collectTick = S.collectTick + 1
  if S.collectTick - S.lastAskedClear >= 200 then
    S.asked = {}
    S.lastAskedClear = S.collectTick
  end
  local me = getLocal()
  if not me or not me.pos then return 0 end
  local p = me.pos
  local objs = U.safeObjects()
  U.syncGems(objs)
  U.syncSeeds()
  local inv = nil
  local candidates = {}

  for _, o in pairs(objs) do
    if o and o.id and o.itemid and o.pos then
      local canRetry = (not S.asked[o.id])
        or (forceSweep and (S.collectTick - S.asked[o.id] >= 2))
        or (S.collectTick - S.asked[o.id] >= 3)
      if canRetry then
        local dx, dy = o.pos.x - p.x, o.pos.y - p.y
        if math.abs(dx) <= 112 and math.abs(dy) <= 112 then
          local canTake = (o.itemid == C.GEMS)
          if not canTake then
            if not inv then inv = U.invMap() end
            canTake = (inv[o.itemid] or 0) < 200
          end
          if canTake then
            candidates[#candidates + 1] = { obj = o, d2 = dx * dx + dy * dy }
          end
        end
      end
    end
  end

  if #candidates == 0 then return 0 end
  if #candidates > 1 then
    table.sort(candidates, function(a, b) return a.d2 < b.d2 end)
  end

  local sent = 0
  for _, item in ipairs(candidates) do
    if sent >= C.COLLECT_MAX then break end
    local o = item.obj
    if sent > 0 then U.pause(35 + math.random(0, 35)) end
    S.asked[o.id] = S.collectTick
    if o.itemid == C.GEMS and S.lastLocalGems == nil then
      S.pendingGems[o.id] = { amt = math.max(1, tonumber(o.amount or o.count) or 1), at = S.actions }
    end
    sendPacketRaw(false, { type = 11, value = o.id, x = o.pos.x, y = o.pos.y })
    sent = sent + 1
  end
  return sent
end

function M.collect.sweep()
  if not cfg.autoCollect then
    U.syncGems(nil)
    U.syncSeeds()
    return
  end
  U.pause(110)
  for _ = 1, 6 do
    if M.collect.step(true) == 0 then break end
    U.pause(90 + math.random(0, 40))
  end
  U.syncGems(nil)
  U.syncSeeds()
end

-- ---------------- Modul 6: Smart Warehouse Seed Drop ----------------
function M.storage.joinWorld(entry)
  local name = U.baseName(entry)
  if getLocal() and U.worldUpper() == name then
    U.refreshBounds()
    S.world = GetWorldName() or entry
    S.seenWorld = name
    return true
  end
  S.world = ""
  S.seenWorld = ""
  S.otherPlayers = {}
  S.guardTriggered, S.guardReason, S.guardIsMod = false, "", false
  for try = 1, 4 do
    local cur = U.worldUpper()
    if try >= 2 and getLocal() and cur ~= "" and cur ~= "EXIT" and cur ~= name then
      sendPacket(3, "action|quit_to_exit")
      for _ = 1, 20 do
        U.wait(250)
        local now = U.worldUpper()
        if not getLocal() or now == "" or now == "EXIT" then break end
      end
      U.wait(1000)
    end
    U.say("Warp ke " .. name .. " (" .. try .. "/4)")
    sendPacket(3, "action|join_request\nname|" .. entry .. "\ninvitedWorld|0\n")
    for _ = 1, 30 do
      U.wait(500)
      if getLocal() and U.worldUpper() == name then
        U.wait(2000)
        U.refreshBounds()
        S.world = GetWorldName() or entry
        S.seenWorld = U.worldUpper()
        return true
      end
    end
  end
  return false
end

function M.storage.dropIfFull(cx, cy)
  if not cfg.autoDrop then return end
  local seedId = U.seedId()
  local amt = U.count(seedId)
  if amt < cfg.dropAt then return end

  local storageEntry = U.normalizeWorld(cfg.storageWorld)
  if not storageEntry then
    if not S.warnedNoStorage then
      S.warnedNoStorage = true
      U.say("Isi World Gudang Seed untuk auto drop seed.")
      sendNotification("Isi World Gudang Seed")
    end
    return
  end
  local retEntry = U.normalizeWorld(cfg.returnWorld) or U.normalizeWorld(GetWorldName())
  if not retEntry or U.baseName(retEntry) == U.baseName(storageEntry) then
    if not S.warnedNoStorage then
      S.warnedNoStorage = true
      U.say("World gudang harus berbeda dari world PNB.")
    end
    return
  end

  local savedX, savedY = cx, cy
  S.status.stage = "Ke gudang seed"
  U.say("Seed " .. amt .. " >= " .. cfg.dropAt .. ", menuju gudang " .. U.baseName(storageEntry))
  sendNotification("Drop seed ke " .. U.baseName(storageEntry))

  if not M.storage.joinWorld(storageEntry) then
    S.dropFails = S.dropFails + 1
    U.say("Gagal masuk gudang (" .. S.dropFails .. "/3)")
    local backOk = M.storage.joinWorld(retEntry)
    if backOk then
      for _ = 1, 10 do
        local rx = U.myTile()
        if rx then break end
        U.wait(300)
      end
      S.asked, S.pendingGems, S.lastAskedClear = {}, {}, S.collectTick
      S.lastLocalGems = U.readGems()
      U.syncSeeds()
      M.hazard.walkTo(savedX, savedY)
      local ax, ay = U.myTile()
      if not ax or ax ~= savedX or ay ~= savedY then
        U.pause(600)
        M.hazard.walkTo(savedX, savedY)
        ax, ay = U.myTile()
        if not ax or ax ~= savedX or ay ~= savedY then
          U.halt("Gagal kembali ke posisi PNB (" .. savedX .. "," .. savedY .. "). Cek jalur dari door.")
        end
      end
    end
    if S.dropFails >= 3 then U.halt("Gagal masuk world gudang 3x.") end
    if not backOk then error(C.LOST, 0) end
    return
  end

  U.syncSeeds()
  local sx, sy = nil, nil
  for _ = 1, 10 do
    sx, sy = U.myTile()
    if sx and sy then break end
    U.wait(300)
  end
  local totalDropped = 0
  if sx and sy then
    for _, off in ipairs({ 1, 2, 3, 4, 5, -1, -2, -3, -4, -5 }) do
      if U.count(seedId) <= 0 then break end
      local d = off > 0 and 1 or -1
      local tx = sx + off
      local stX = tx - d
      local floorFg = U.inside(tx, sy + 1) and U.safeTile(tx, sy + 1).fg or 0
      if U.inside(tx, sy) and U.safeTile(tx, sy).fg == 0
        and floorFg ~= 0 and not M.hazard.isHazard(floorFg) and M.hazard.spotSafe(stX, sy) then
        if M.hazard.walkTo(stX, sy) then
          local me = getLocal()
          if me and me.pos then
            local faceState = (tx > stX) and 32 or 48
            sendPacketRaw(false, { type = 0, state = faceState, x = me.pos.x, y = me.pos.y, px = -1, py = -1 })
            U.pause(U.jitterMs(280, 60) + U.lag())
            local before = U.count(seedId)
            if before <= 0 then break end
            sendPacket(2, "action|drop\n|itemID|" .. seedId)
            U.pause(U.jitterMs(520, 90) + U.lag())
            sendPacket(2, "action|dialog_return\ndialog_name|drop_item\nitemID|" .. seedId .. "|\ncount|" .. before .. "\n")
            U.pause(U.jitterMs(920, 120) + U.lag())
            local dropped = before - U.count(seedId)
            if dropped > 0 then
              S.dropFails = 0
              totalDropped = totalDropped + dropped
              S.status.dropped = S.status.dropped + dropped
              U.say("Drop " .. dropped .. " seed di gudang " .. U.baseName(storageEntry))
              if U.count(seedId) <= 0 then break end
            end
          end
        end
      end
    end
  end
  if totalDropped <= 0 then
    S.dropFails = S.dropFails + 1
    U.say("Gagal drop seed di gudang (" .. S.dropFails .. "/3)")
  end

  S.status.stage = "Kembali ke PNB"
  if not M.storage.joinWorld(retEntry) then
    U.halt("Gagal kembali ke world PNB " .. U.baseName(retEntry))
  end
  for _ = 1, 10 do
    local rx = U.myTile()
    if rx then break end
    U.wait(300)
  end
  S.asked, S.pendingGems, S.lastAskedClear = {}, {}, S.collectTick
  S.lastLocalGems = U.readGems()
  U.syncSeeds()
  M.hazard.walkTo(savedX, savedY)
  local ax, ay = U.myTile()
  if not ax or ax ~= savedX or ay ~= savedY then
    U.pause(600)
    M.hazard.walkTo(savedX, savedY)
    ax, ay = U.myTile()
    if not ax or ax ~= savedX or ay ~= savedY then
      U.halt("Gagal kembali ke posisi PNB (" .. savedX .. "," .. savedY .. "). Cek jalur dari door.")
    end
  end
  if S.dropFails >= 3 then
    U.halt("Gagal drop seed 3x di gudang. Cek space/akses world gudang.")
  end
end

-- ---------------- Core PNB Engine (M.pnb) ----------------
function M.pnb.targets(cx, cy)
  local raw = {}
  if cfg.dir == 1 then
    raw[1] = { x = cx + 1, y = cy }
    raw[2] = { x = cx + 2, y = cy }
  elseif cfg.dir == -1 then
    raw[1] = { x = cx - 1, y = cy }
    raw[2] = { x = cx - 2, y = cy }
  else
    local offsets = C.UP_OFFSETS[math.max(1, math.min(cfg.upCount, 5))] or C.UP_OFFSETS[5]
    for _, dx in ipairs(offsets) do
      raw[#raw + 1] = { x = cx + dx, y = cy - 1 }
    end
  end
  local out = {}
  for _, t in ipairs(raw) do
    if U.inside(t.x, t.y) then out[#out + 1] = t end
  end
  return out
end

function M.pnb.faceHorizontal()
  if cfg.dir ~= 1 and cfg.dir ~= -1 then return end
  local me = getLocal()
  if not me or not me.pos then return end
  local faceState = (cfg.dir == 1) and 32 or 48
  sendPacketRaw(false, { type = 0, state = faceState, x = me.pos.x, y = me.pos.y, px = -1, py = -1 })
end

function M.pnb.hasBlock(t)
  if cfg.isBg then return t.bg == cfg.blockId end
  return t.fg == cfg.blockId
end

function M.pnb.hasBreakable(t)
  if cfg.isBg then return t.bg ~= 0 and not M.hazard.isProtected(t.fg) end
  return t.fg ~= 0 and not M.hazard.isProtected(t.fg)
end

function M.pnb.canPlace(t)
  if cfg.isBg then return t.bg == 0 and not M.hazard.isProtected(t.fg) end
  return t.fg == 0
end

function M.pnb.hit(x, y, itemId)
  local me = getLocal()
  if not me or not me.pos then error(C.LOST, 0) end
  sendPacketRaw(false, { type = 3, value = itemId, x = me.pos.x, y = me.pos.y, px = x, py = y })
  S.actions = S.actions + 1
end

function M.pnb.placeBatch(targets)
  S.status.stage = "Pasang block"
  M.pnb.faceHorizontal()
  local placed, batchFails = 0, 0
  local order = {}
  if cfg.dir ~= 0 then
    if not cfg.isBg and #targets >= 2 and U.safeTile(targets[1].x, targets[1].y).fg ~= 0 then
      order[#order + 1] = targets[1]
    else
      for i = #targets, 1, -1 do order[#order + 1] = targets[i] end
    end
  else
    for i = 1, #targets do order[#order + 1] = targets[i] end
  end
  for _, t in ipairs(order) do
    local bid, isBg = cfg.blockId, cfg.isBg
    local tl0 = U.safeTile(t.x, t.y)
    local canPl
    if isBg then
      canPl = (tl0.bg == 0 and not M.hazard.isProtected(tl0.fg))
    else
      canPl = (tl0.fg == 0)
    end
    if canPl then
      local before = U.count(bid)
      if before <= 0 then break end
      M.pnb.hit(t.x, t.y, bid)
      U.pause(U.jitterMs(cfg.place, math.floor(C.HUM_JITTER * 0.8)) + U.lag())
      local tl1 = U.safeTile(t.x, t.y)
      local okPlaced
      if isBg then okPlaced = (tl1.bg == bid) else okPlaced = (tl1.fg == bid) end
      if not okPlaced and U.count(bid) >= before then
        U.pause(60)
        tl1 = U.safeTile(t.x, t.y)
        if isBg then okPlaced = (tl1.bg == bid) else okPlaced = (tl1.fg == bid) end
      end
      if not okPlaced and U.count(bid) >= before then
        batchFails = batchFails + 1
        U.say("Gagal pasang di " .. t.x .. "," .. t.y)
      else
        placed = placed + 1
      end
    end
  end
  if placed > 0 then
    S.fails = 0
  elseif batchFails > 0 then
    S.fails = S.fails + batchFails
    if S.fails >= 10 then
      U.halt("Gagal pasang 10x. Cek akses tile, ID Block, atau mode BG/FG.")
    end
  end
  return placed
end

function M.pnb.breakBatch(targets)
  S.status.stage = "Break block"
  M.pnb.faceHorizontal()
  local totalHits = 0
  for _, t in ipairs(targets) do
    local hits = 0
    while M.pnb.hasBreakable(U.safeTile(t.x, t.y)) and hits < cfg.maxHits do
      M.pnb.hit(t.x, t.y, C.FIST)
      hits = hits + 1
      totalHits = totalHits + 1
      U.pause(U.jitterMs(cfg.punch, C.HUM_JITTER) + U.lag())
      M.collect.step(false)
    end
    if M.pnb.hasBreakable(U.safeTile(t.x, t.y)) then
      S.fails = S.fails + 1
      U.say("Gagal break di " .. t.x .. "," .. t.y .. " (" .. S.fails .. "/10)")
      if S.fails >= 10 then
        U.halt("Gagal break 10x. Cek akses tile atau naikkan delay.")
      end
    elseif hits > 0 then
      S.fails = 0
      S.status.broken = S.status.broken + 1
      M.collect.step(false)
      M.fatigue.tick(false)
    end
  end
  return totalHits
end

function M.pnb.loop()
  while true do
    local cx, cy = U.myTile()
    if not cx then error(C.LOST, 0) end
    M.hazard.checkStandingSafe(cx, cy)
    local targets = M.pnb.targets(cx, cy)
    if #targets == 0 then U.halt("Tile target di luar batas world.") end

    local hasForeign = false
    for _, t in ipairs(targets) do
      local tl = U.safeTile(t.x, t.y)
      if M.pnb.hasBreakable(tl) and not M.pnb.hasBlock(tl) then
        hasForeign = true
        break
      end
    end
    if hasForeign then
      M.pnb.breakBatch(targets)
      M.collect.sweep()
    end

    if U.count(cfg.blockId) <= 0 then
      M.pnb.breakBatch(targets)
      M.collect.sweep()
      M.storage.dropIfFull(cx, cy)
      if U.count(cfg.blockId) <= 0 then
        U.pause(200)
        U.syncGems(nil)
        U.syncSeeds()
        S.status.stage = "Selesai"
        U.say("Block ID " .. cfg.blockId .. " habis. Break: " .. S.status.broken .. ", Gems: " .. S.status.gems .. ", Seed: " .. S.status.seedsGained)
        sendNotification("PNB selesai (" .. S.status.broken .. " break)")
        return
      end
    end

    local placed = M.pnb.placeBatch(targets)
    local hits = M.pnb.breakBatch(targets)
    if placed == 0 and hits == 0 then
      S.idleFails = S.idleFails + 1
      U.pause(300)
      if S.idleFails >= 5 then
        U.halt("Tile target tidak bisa dipasang/di-break. Cek akses lock atau ID Block.")
      end
    else
      S.idleFails = 0
      S.lostCount = 0
      S.anchorX, S.anchorY = cx, cy
    end
    M.collect.sweep()
    M.storage.dropIfFull(cx, cy)
    M.fatigue.tick(true)
  end
end

function M.pnb.run()
  if not getLocal() then U.halt("Masuk ke world dulu sebelum mulai PNB.") end
  S.world = GetWorldName() or ""
  if U.trim(S.world) == "" then U.halt("Nama world tidak terbaca.") end
  local curW = U.worldUpper()
  if S.seenWorld ~= "" and S.seenWorld ~= curW then
    S.otherPlayers = {}
    S.guardTriggered, S.guardReason, S.guardIsMod = false, "", false
  end
  S.seenWorld = curW
  U.refreshBounds()
  local retEntry = U.normalizeWorld(cfg.returnWorld) or U.normalizeWorld(S.world)
  local ax, ay = U.myTile()
  if not ax then U.halt("Posisi karakter belum terbaca.") end
  S.anchorX, S.anchorY = ax, ay
  local initTargets = M.pnb.targets(ax, ay)

  if cfg.autoLearn then
    local learned = false
    if not S.manualBlockPicked then
      learned = M.learn.fromTargets(initTargets, true, false)
    end
    if not learned and U.count(cfg.blockId) <= 0 then
      local hasAny = false
      for _, t in ipairs(initTargets) do
        if M.pnb.hasBreakable(U.safeTile(t.x, t.y)) then hasAny = true; break end
      end
      if not hasAny then M.learn.detect(false) end
    end
  end
  if C.SKIP_DETECT[cfg.blockId] then U.halt("ID Block " .. cfg.blockId .. " tidak valid untuk PNB.") end
  if U.count(cfg.blockId) <= 0 then
    local hasAny = false
    for _, t in ipairs(initTargets) do
      if M.pnb.hasBreakable(U.safeTile(t.x, t.y)) then hasAny = true; break end
    end
    if not hasAny then
      U.halt("Block ID " .. cfg.blockId .. " tidak ada di tas. Tersedia: " .. M.learn.hint())
    end
  end

  local initCount = (cfg.dir == 0) and cfg.upCount or 2
  U.say("Mulai PNB Smart ID " .. cfg.blockId .. " (" .. U.dirLabel(cfg.dir) .. ", " .. initCount .. " block)")

  while true do
    local ok, err = pcall(function()
      local curRet = U.normalizeWorld(cfg.returnWorld) or retEntry
      if not getLocal() or (curRet and U.worldUpper() ~= U.baseName(curRet)) then
        if not curRet or not M.storage.joinWorld(curRet) then error(C.LOST, 0) end
        for _ = 1, 10 do
          local rx = U.myTile()
          if rx then break end
          U.wait(300)
        end
        S.asked, S.pendingGems, S.lastAskedClear = {}, {}, S.collectTick
        S.lastLocalGems = U.readGems()
        U.syncSeeds()
        M.hazard.walkTo(S.anchorX, S.anchorY)
        local cx, cy = U.myTile()
        if not cx or cx ~= S.anchorX or cy ~= S.anchorY then
          U.pause(600)
          M.hazard.walkTo(S.anchorX, S.anchorY)
          cx, cy = U.myTile()
          if not cx or cx ~= S.anchorX or cy ~= S.anchorY then
            U.halt("Gagal kembali ke spot PNB (" .. S.anchorX .. "," .. S.anchorY .. ").")
          end
        end
      end
      U.disableFeatures()
      M.pnb.loop()
    end)
    if ok then return end
    err = tostring(err)
    if err:find(C.STOP, 1, true) then error(C.STOP, 0) end
    if err:find(C.REJOIN, 1, true) then
      U.say("Kembali ke world PNB setelah Smart Guard EXIT.")
      U.wait(1000)
    elseif err:find(C.LOST, 1, true) then
      S.lostCount = S.lostCount + 1
      if S.lostCount > 5 then U.halt("Disconnect 5x berturut-turut, berhenti demi keamanan akun.") end
      local backoff = math.min(20000 + S.lostCount * 10000, 60000)
      S.status.stage = "DC, tunggu " .. math.floor(backoff / 1000) .. "s"
      U.say("Koneksi putus. Tunggu " .. math.floor(backoff / 1000) .. " detik (" .. S.lostCount .. "/5)")
      U.wait(backoff)
    else
      U.halt("Error PNB Smart: " .. err)
    end
  end
end

-- ---------------- start / stop ----------------
local function start()
  if S.running then
    if S.paused then U.setPaused(false) else U.say("PNB Smart sudah jalan.") end
    return
  end
  S.running = true
  S.runId = S.runId + 1
  local id = S.runId
  local prepOk, prepErr = pcall(function()
    S.paused, S.pausedByGuard, S.pauseReason, S.pausedAt, S.pausedTotal, S.pausedPrevStage = false, false, "", nil, 0, nil
    S.captureMode = false
    S.guardTriggered, S.guardReason, S.guardIsMod, S.inGuard = false, "", false, false
    S.fails, S.idleFails, S.dropFails, S.lostCount, S.actions, S.collectTick, S.lastAskedClear = 0, 0, 0, 0, 0, 0, 0
    S.warnedNoStorage = false
    S.status.broken, S.status.dropped, S.status.gems, S.status.seedsGained = 0, 0, 0, 0
    S.status.stage = "Memulai..."
    S.asked, S.pendingGems = {}, {}
    S.lastLocalGems = U.readGems()
    S.lastSeedCount = U.count(U.seedId())
    S.nextRestAt = 0
    M.fatigue.schedule()
    S.startedAt, S.finishedAt = os.time(), nil
    U.disableFeatures()
  end)
  if not prepOk then
    S.running, S.finishedAt = false, os.time()
    S.status.stage = "Error"
    U.say("Gagal mulai: " .. tostring(prepErr))
    return
  end
  runThread(function()
    local ok, err = pcall(M.pnb.run)
    if not ok and not tostring(err):find(C.STOP, 1, true) then
      U.say("Error: " .. tostring(err))
      S.status.stage = "Error"
    end
    if id == S.runId then
      S.running, S.finishedAt = false, os.time()
      S.paused, S.pausedByGuard, S.pausedAt, S.inGuard = false, false, nil, false
      U.disableFeatures()
      if not ok and S.status.stage ~= "Selesai" and S.status.stage ~= "Error" and S.status.stage ~= "Batas sesi" then
        S.status.stage = "Berhenti"
      end
    end
  end)
end

local function stop()
  if not S.running then
    if S.captureMode then
      S.captureMode = false
      U.say("Mode Tangkap dibatalkan.")
    end
    return
  end
  pcall(U.syncGems, nil)
  pcall(U.syncSeeds)
  S.running, S.finishedAt = false, os.time()
  S.runId = S.runId + 1
  S.paused, S.pausedByGuard, S.pausedAt, S.pausedPrevStage, S.inGuard = false, false, nil, nil, false
  S.otherPlayers = {}
  S.seenWorld = ""
  S.captureMode = false
  S.guardTriggered, S.guardReason, S.guardIsMod = false, "", false
  U.disableFeatures()
  S.status.stage = "Berhenti"
  U.say("PNB Smart dihentikan.")
end

-- ---------------- panel layar minimalis ----------------
-- Credit: jian.ig_
local function rgb(r, g, b, a) return ImVec4(r / 255, g / 255, b / 255, a or 1) end

local function colored(button)
  ImGui.PushStyleColor(ImGui.Col.Button, rgb(button[1], button[2], button[3]))
  ImGui.PushStyleColor(ImGui.Col.ButtonHovered, rgb(button[1], button[2], button[3], 0.85))
  ImGui.PushStyleColor(ImGui.Col.ButtonActive, rgb(button[1], button[2], button[3], 0.7))
end

local function styledButton(label, w, h, col)
  colored(col)
  local clicked = ImGui.Button(label, ImVec2(w, h))
  ImGui.PopStyleColor(3)
  return clicked
end

local function drawPanelBody(soft)
  local stCol = S.paused and rgb(245, 200, 80) or (S.running and rgb(110, 220, 140) or rgb(245, 190, 90))
  ImGui.TextColored(stCol, "Waktu: " .. U.duration() .. "  (" .. S.status.stage .. ")")
  ImGui.TextColored(rgb(140, 210, 255), "Gems: " .. S.status.gems)
  ImGui.TextColored(rgb(130, 225, 145), "Seed didapat: " .. S.status.seedsGained)
  ImGui.TextColored(rgb(235, 195, 125), "Block hancur: " .. S.status.broken)
  ImGui.Separator()

  local idle = { 58, 52, 82 }
  if styledButton("START##spstart", 104, 42, (not S.running) and { 56, 170, 100 } or idle) then start() end
  ImGui.SameLine()
  local pLabel = S.paused and "RESUME" or "PAUSE"
  local pCol = S.running and (S.paused and { 56, 170, 100 } or { 80, 130, 220 }) or idle
  if styledButton(pLabel .. "##sppause", 104, 42, pCol) then U.togglePause() end
  ImGui.SameLine()
  if styledButton("OFF##spstop", 104, 42, S.running and { 214, 69, 86 } or idle) then stop() end
  local capLabel = S.captureMode
    and "BATAL TANGKAP (Drop / Pasang 1x)##spcapbtn"
    or ("TANGKAP BLOCK [ID " .. cfg.blockId .. (cfg.isBg and " BG]" or " FG]") .. "##spcapbtn")
  local capCol = S.captureMode and { 164, 92, 22 } or { 106, 78, 212 }
  if styledButton(capLabel, -1, 40, capCol) then
    M.learn.toggleCapture()
  end
  ImGui.TextColored(soft, "Credit: jian.ig_")
end

function SPNB_onDrawImGui()
  if not cfg.panel then return end
  local purple, soft = rgb(124, 92, 246), rgb(170, 160, 200)

  ImGui.PushStyleVar(ImGui.StyleVar.WindowRounding, 14)
  ImGui.PushStyleVar(ImGui.StyleVar.FrameRounding, 8)
  ImGui.PushStyleVar(ImGui.StyleVar.WindowPadding, ImVec2(16, 12))
  ImGui.PushStyleColor(ImGui.Col.WindowBg, rgb(24, 22, 34, 1))
  ImGui.PushStyleColor(ImGui.Col.TitleBg, rgb(60, 44, 130))
  ImGui.PushStyleColor(ImGui.Col.TitleBgActive, rgb(124, 92, 246))
  ImGui.PushStyleColor(ImGui.Col.PlotHistogram, purple)
  ImGui.PushStyleColor(ImGui.Col.FrameBg, rgb(45, 40, 66))

  ImGui.SetNextWindowSize(ImVec2(360, 0), ImGui.Cond.Once)
  ImGui.Begin("PNB SMART ENGINE")

  local ok, err = pcall(drawPanelBody, soft)
  if not ok then
    ImGui.TextColored(rgb(245, 110, 110), "UI err: " .. tostring(err))
  end

  ImGui.End()
  ImGui.PopStyleColor(5)
  ImGui.PopStyleVar(3)
end

-- ---------------- menu GrowLauncher ----------------
-- Credit: jian.ig_
local CAT = "PNBSmart"
local ui = UserInterface.new("PNB Smart Engine", "Agriculture")

local function section(title, icon)
  ui:addDivider()
  ui:addLabelApp(title, icon)
end

local function child(box, alias, text, key, hint, icon)
  ui:addChildInputInt(box.list_child, text, tostring(cfg[key]), text, hint, icon, alias)
end

ui:addLabelApp("PNB SMART ENGINE", "Agriculture")
ui:addTooltip("Credit", "Script by jian.ig_", "Info", false)
ui:addTooltip("6 Modul", "Guard Alami, Adaptive Fatigue, Hazard Lava, Auto-Learn, Collect Sweep, Gudang Seed", "Info", true)
ui:addButton("MULAI PNB", "spnb_start")
ui:addButton("JEDA / LANJUT", "spnb_pause")
ui:addButton("BERHENTI (OFF)", "spnb_stop")
ui:addToggle("Panel di layar", cfg.panel, "spnb_panel")

section("Target Block", "Inventory")
ui:addButton("Tangkap Block dari BP (Drop/Pasang 1x)", "spnb_capture_block")
ui:addButton("Baca Block di Tile Target", "spnb_learn_tile")
ui:addButton("Deteksi Block di Tas", "spnb_detect_block")
ui:addButton("Block sebelumnya (Tas)", "spnb_prev_block")
ui:addButton("Block berikutnya (Tas)", "spnb_next_block")
ui:addInputInt("ID Block", tostring(cfg.blockId), "Contoh: 5666 (Lgrid)", "5666", "Inventory", "spnb_blockid")
ui:addInputInt("ID Seed (0=auto)", tostring(cfg.seedId), "0 = BlockID+1", "0", "Grass", "spnb_seedid")
ui:addToggle("Background Block", cfg.isBg, "spnb_isbg")
ui:addToggle("Auto-Learn Block saat mulai", cfg.autoLearn, "spnb_autolearn")

section("Arah PNB", "OpenWith")
ui:addButton("Arah: KIRI (2 block)", "spnb_dir_left")
ui:addButton("Arah: ATAS", "spnb_dir_up")
ui:addButton("Arah: KANAN (2 block)", "spnb_dir_right")
ui:addInputInt("Jumlah Block Atas (1-5)", tostring(cfg.upCount), "1-5", "5", "OpenWith", "spnb_up_count")

section("Kecepatan", "Speed")
ui:addTooltip("Aktif", U.speedLabel() .. " (" .. cfg.punch .. "/" .. cfg.place .. " ms)", "Speed", false)
ui:addButton("CEPAT (195/185 ms)", "spnb_mode1")
ui:addButton("SEDANG (220/200 ms)", "spnb_mode2")
ui:addButton("AMAN (260/230 ms)", "spnb_mode3")

section("Smart Modules", "Tune")
ui:addToggle("Auto Collect Sweep", cfg.autoCollect, "spnb_autocollect")
ui:addToggle("Smart Guard", cfg.smartGuard, "spnb_guard")
ui:addToggle("Guard EXIT (OFF = PAUSE)", cfg.guardExit, "spnb_guard_exit")
ui:addToggle("Auto-EXIT jika MOD masuk", cfg.modForceExit, "spnb_modexit")
ui:addInputString("Whitelist pemain", cfg.whitelist, "teman1, teman2", "teman1, teman2", "Public", "spnb_whitelist")
ui:addToggle("Adaptive Fatigue (Break Alami)", cfg.fatigue, "spnb_fatigue")
ui:addInputInt("Batas sesi menit (0=bebas)", tostring(cfg.sessionMin), "0-360", "60", "Speed", "spnb_session_min")
ui:addInputInt("Kerja sebelum rest (menit)", tostring(cfg.workMin), "1-180", "30", "Speed", "spnb_work_min")
ui:addInputInt("Lama rest (menit, 0=mati)", tostring(cfg.restMin), "0-60", "5", "Speed", "spnb_rest_min")
ui:addToggle("Hazard Check (Anti-Lava)", cfg.hazardCheck, "spnb_hazard")

section("Gudang Seed", "Grass")
ui:addToggle("Auto Drop Seed ke Gudang", cfg.autoDrop, "spnb_autodrop")
ui:addInputInt("Drop saat seed >=", tostring(cfg.dropAt), "50-199", "185", "Grass", "spnb_dropat")
ui:addInputString("World Gudang Seed", cfg.storageWorld, "GUDANG atau GUDANG|ID", "GUDANG|ID", "Public", "spnb_storage_world")
ui:addInputString("World PNB (opsional |ID)", cfg.returnWorld, "Kosong = world aktif", "WORLD|ID", "Public", "spnb_return_world")

local adv = ui:addExpandableToggle("Delay manual", false, "spnb_advanced", false, true)
child(adv, "spnb_punch", "Delay break (190-400 ms)", "punch", "220", "Speed")
child(adv, "spnb_place", "Delay place (180-400 ms)", "place", "200", "Speed")
child(adv, "spnb_maxhits", "Maks hit/tile (4-30)", "maxHits", "20", "Tune")

addCategory(CAT, "Agriculture")
addIntoModule(ui:generateJSON(), CAT)

local NUMBERS = {
  spnb_blockid = { "blockId", 1, 30000 },
  spnb_seedid = { "seedId", 0, 30000 },
  spnb_up_count = { "upCount", 1, 5 },
  spnb_session_min = { "sessionMin", 0, 360 },
  spnb_work_min = { "workMin", 1, 180 },
  spnb_rest_min = { "restMin", 0, 60 },
  spnb_dropat = { "dropAt", 50, 199 },
  spnb_punch = { "punch", 190, 400 },
  spnb_place = { "place", 180, 400 },
  spnb_maxhits = { "maxHits", 4, 30 },
}
local STRINGS = {
  spnb_whitelist = "whitelist",
  spnb_storage_world = "storageWorld",
  spnb_return_world = "returnWorld",
}
local BOOLEANS = {
  spnb_panel = "panel",
  spnb_isbg = "isBg",
  spnb_autolearn = "autoLearn",
  spnb_autocollect = "autoCollect",
  spnb_guard = "smartGuard",
  spnb_guard_exit = "guardExit",
  spnb_modexit = "modForceExit",
  spnb_fatigue = "fatigue",
  spnb_hazard = "hazardCheck",
  spnb_autodrop = "autoDrop",
}

function SPNB_onValue(vtype, name, value)
  if name == "spnb_start" then start()
  elseif name == "spnb_pause" then U.togglePause()
  elseif name == "spnb_stop" then stop()
  elseif name == "spnb_capture_block" then M.learn.toggleCapture()
  elseif name == "spnb_detect_block" then M.learn.detect()
  elseif name == "spnb_prev_block" then M.learn.cycle(-1)
  elseif name == "spnb_next_block" then M.learn.cycle(1)
  elseif name == "spnb_learn_tile" then
    local cx, cy = U.myTile()
    if cx and cy then
      U.refreshBounds()
      if not M.learn.fromTargets(M.pnb.targets(cx, cy), false) then
        U.say("Tidak ada block di tile target.")
        sendNotification("Target kosong")
      end
    else
      U.say("Masuk ke world dulu.")
    end
  elseif name == "spnb_dir_left" then U.remember("dir", -1); U.say("Arah: KIRI (2 block)"); sendNotification("Arah: KIRI (2 block)")
  elseif name == "spnb_dir_up" then U.remember("dir", 0); U.say("Arah: ATAS (" .. cfg.upCount .. " block)"); sendNotification("Arah: ATAS (" .. cfg.upCount .. " block)")
  elseif name == "spnb_dir_right" then U.remember("dir", 1); U.say("Arah: KANAN (2 block)"); sendNotification("Arah: KANAN (2 block)")
  elseif name == "spnb_mode1" or name == "spnb_mode2" or name == "spnb_mode3" then
    U.setSpeed(tonumber(name:sub(-1)))
  elseif NUMBERS[name] then
    local n, rule = tonumber(value), NUMBERS[name]
    if n then
      if rule[1] == "blockId" then S.manualBlockPicked = true end
      U.remember(rule[1], math.floor(math.max(rule[2], math.min(n, rule[3]))))
      if rule[1] == "workMin" or rule[1] == "restMin" then S.nextRestAt = 0 end
    end
  elseif STRINGS[name] then
    U.remember(STRINGS[name], tostring(value or ""))
  elseif BOOLEANS[name] then
    local key = BOOLEANS[name]
    local b = U.toBool(value, cfg[key])
    U.remember(key, b)
    if key == "smartGuard" and not b then
      S.guardTriggered, S.guardReason, S.guardIsMod = false, "", false
      if S.pausedByGuard then U.setPaused(false) end
    elseif key == "fatigue" and b then
      M.fatigue.schedule()
    end
  end
end

function SPNB_onVariant(var)
  if not var then return end
  local v1 = var.v1
  local v2 = tostring(var.v2 or "")
  if v1 == "OnRequestWorldSelectMenu" then
    S.otherPlayers = {}
    S.seenWorld = ""
    S.captureMode = false
    S.guardTriggered, S.guardReason, S.guardIsMod = false, "", false
    return
  elseif v1 == "OnSpawn" then
    local curW = U.worldUpper()
    if curW == "" or curW == "EXIT" then
      S.otherPlayers = {}
      S.seenWorld = ""
      S.guardTriggered, S.guardReason, S.guardIsMod = false, "", false
    elseif curW ~= S.seenWorld then
      S.otherPlayers = {}
      S.seenWorld = curW
      S.guardTriggered, S.guardReason, S.guardIsMod = false, "", false
    end
    local netId, info = M.guard.parseSpawn(v2)
    if netId and info then
      S.otherPlayers[netId] = info
      if S.running and cfg.smartGuard and (info.isMod or not M.guard.isWhitelisted(info.cleanName)) then
        S.guardTriggered = true
        S.guardReason = info.isMod and ("MOD " .. info.cleanName) or info.cleanName
        if info.isMod then S.guardIsMod = true end
      end
    end
  elseif v1 == "OnRemove" then
    local netId = v2:match("netID|(%-?%d+)")
    if netId then
      S.otherPlayers[netId] = nil
      if not S.guardIsMod and not S.pausedByGuard then
        local _, intr, hasMod = M.guard.countOthers()
        if intr == 0 and not hasMod then
          S.guardTriggered, S.guardReason = false, ""
        end
      end
    end
  elseif v1 == "OnConsoleMessage" then
    if S.running and cfg.smartGuard then
      local low = U.stripColor(v2):lower()
      local isChat = (low:find("<", 1, true) and low:find(">", 1, true))
        or low:find("sb from ", 1, true)
        or low:find("bc from ", 1, true)
        or low:find("msg from ", 1, true)
        or low:find("cp:", 1, true)
      if not isChat then
        for _, kw in ipairs({ "system message:", "you have been suspended", "you have been banned", "a moderator has", "please solve the captcha" }) do
          if low:find(kw, 1, true) then
            S.guardTriggered = true
            S.guardIsMod = true
            S.guardReason = "Pesan sistem/mod"
            break
          end
        end
      end
    end
  elseif S.captureMode and not (S.running and not S.paused) and v1 == "OnDialogRequest" and v2:find("drop_item", 1, true) then
    local dropId = tonumber(v2:match("embed_data|itemID|(%d+)") or v2:match("itemID|(%d+)"))
    local rawName = v2:match("add_label_with_icon|[^|\r\n]+|[^|\r\n]*Drop%s+([^|\r\n]+)")
    local cleanName = rawName and U.stripColor(rawName):gsub("%?+$", "") or nil
    if dropId then
      pcall(M.learn.onCaptured, dropId, cleanName)
    end
    return true
  elseif S.running and v1 == "OnDialogRequest" and v2:find("drop_item", 1, true) then
    return true
  end
end

function SPNB_onSendPacket(pktType, pkt)
  if not S.captureMode or (S.running and not S.paused) then return false end
  local text = (type(pkt) == "string") and pkt or tostring(pktType or "")
  local dropId = tonumber(text:match("action|drop.-itemID|(%d+)"))
  if dropId then
    pcall(M.learn.onCaptured, dropId, nil)
    return true
  end
  return false
end

function SPNB_onSendPacketRaw(a, b)
  if not S.captureMode or (S.running and not S.paused) then return false end
  local pkt = (type(a) == "table") and a or ((type(b) == "table") and b or nil)
  if not pkt then return false end
  if pkt.type == 3 then
    local placeId = tonumber(pkt.value or pkt.int_data)
    if placeId and placeId ~= C.FIST then
      pcall(M.learn.onCaptured, placeId, nil)
    end
  end
  return false
end

addHook(SPNB_onValue, "onvalue")
addHook(SPNB_onVariant, "onvariant")
addHook(SPNB_onDrawImGui, "ondrawimgui")
pcall(addHook, SPNB_onSendPacket, "onsendpacket")
pcall(addHook, SPNB_onSendPacketRaw, "onsendpacketraw")
applyHook()
U.say("PNB Smart Engine dimuat (Credit: jian.ig_). Buka menu PNBSmart.")
