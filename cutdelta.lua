-- CutDelta: CSP online script (the server pushes it to every client through a [SCRIPT_...] block in the CSP extra options).
-- Delta-based track limits. When a car leaves the track (more tyres outside than the server allows), the script measures how much
-- time it gained against a reference lap scaled to this driver's own pace, from just before it left the track until a moment after
-- it rejoined (a shortcut's advantage keeps growing on the exit; longer while the car is faster than the ghost). The driver is then told to give back GAIN_MULT x that gain within a
-- period that grows with the amount; time already lost (a trip through the gravel) counts. Not given back in time: the driver gets a
-- message and signed-in admins get a report (file + message). Nothing else happens to the car (report only, the user's choice).
-- Reference, first found: a fixed lap file for this track/layout/car from REFERENCE_URL (driven in advance), the driver's own fastest
-- clean lap of this connection, a ghost that keeps the car's speed from just before the cut.
-- Race sessions are judged only after tetematete's startLights.lua lights go out (formation laps are not judged), START_LIGHTS=0 off.
-- Settings: a [CUTDELTA] section in the same extra options (all optional, see `cfg` below for the defaults).
-- Trust: every driver's PC judges its own car; nothing is enforced by a stock server.
local sim = ac.getSim()
local car = ac.getCar(0)

local cfg = {
  gainMult = 1.25,    -- give back this many times the time gained off track
  minGain = 0.01,     -- s: a smaller gain owes nothing (0.01 = the messages' resolution: every visible gain counts)
  measure = 2.5,      -- s after rejoining during which the gain is still measured (it grows on the exit of a cut corner)
  measureMax = 10,    -- s after rejoining: measuring goes on past `measure` while the car is faster than the ghost, at most this long
  fasterKmh = 2,      -- km/h: faster than the ghost by more than this keeps the measuring going (speed carried out of the cut)
  maxGiveBack = 3,    -- s: more than this to give back is not asked for (it would mean a long lift in traffic): reported instead
  period = 30,        -- s: period to give the time back, the same however much is owed
  sessions = 'RACE',  -- sessions in which cuts are judged: PRACTICE, QUALIFY, RACE (upper case, separated by commas)
  startLights = true, -- race sessions: judge only after startLights.lua's lights went out
  refUrl = '',        -- base URL of the reference lap files, <base><track>__<layout>__<car>.csv; empty: no fixed reference
  paceS = 15,         -- s of clean driving before the cut that set the driver's pace against the reference
  paceMinS = 5,       -- s: a shorter clean stretch uses the last pace factor (1 at first)
  settle = 5,         -- s after a disturbance (pit lane, slow, off track, owing, not judged) before driving counts as clean
  minKmh = 40,        -- a car slower than this does not cut (spins, crawling back)
  tyresOut = -1,      -- tyres that may be outside; -1: the server's value (sim.allowedTyresOut), 2 if the server gives none
  outS = 0.15,        -- s the car must be outside before it counts as a cut (kerb flicker)
  backS = 0.5,        -- s the car must be back on track before the excursion is over
  anchorS = 0.75,     -- s before the cut where the measuring starts
  pitLookback = 8,    -- s: time lost this long before entering the pit lane (slowing for it) is not time given back
  collect = false,    -- COLLECT_LAPS=1: every driver's script sends its best clean lap to the others; DEBUG PCs log them (tools/make_reference.py)
  debug = false,      -- status line on screen and CutDelta lines in the CSP log (incl. every clean lap's points); DEBUG_STEAM_IDS limits it to those PCs
}

local VERSION = 'v0.7'
local N = 1000 -- reference points per lap (about 4 m on a 4 km track)
local SLOW_KMH = 30 -- slower than this the driving is not clean (standing starts, crawling)
local F_MIN, F_MAX = 0.85, 1.5 -- pace factor limits
local SLOW_RATIO = 1.4 -- taking this many times the reference's time over a 0.25 s stretch is cruising, not the driver's pace

local clock = 0 -- s the script has run
local u, sPrev, jump = nil, nil, 0 -- unwrapped track progress (laps + spline position), last spline position, last frame's step
local stPrev, stBase, clockBase = nil, 0, 0 -- session time (ms) last frame, and session time + clock at the last rebase
local pPrev = nil -- the car's world position last frame {x, y, z}: tells a teleport (moved far) from a jump of the spline position
local ref, refSource = nil, nil -- ref[k + 1] = s from the line to spline position k / N, ref[N + 1] = lap time; 'file' or 'own'
local lap = nil -- lap being recorded: {times = {}, t0 = clock at the line, bad = reason or nil}
local hist, histN, histI = {}, 180, 1 -- {clock, u, speed} at most every 1/60 s: the last 3 s (the anchor)
for i = 1, histN do hist[i] = { -1e9, 0, 0 } end
local pace, paceN, paceI = {}, 120, 1 -- {clock, u, clean} every 0.25 s: the last 30 s (the pace factor)
for i = 1, paceN do pace[i] = { -1e9, 0, false } end
local outFor, inFor, disturbedAt = 0, 0, 0
local lastF = 1
local recentLaps = {} -- the last 3 clean lap times (s): the driver's own pace in the current conditions
local lightsOut = nil -- session time (ms) when startLights.lua's lights go out
local debt = nil -- the excursion or what is owed, see startCut
local given = nil -- {d = debt, at = clock}: time just given back, looked at again if the car enters the pit lane within pitLookback
local pendingRef = nil -- {times, source}: a new reference that waits until no cut is being judged (it would shift the lead)
local nextAlive = 0 -- DEBUG: clock of the next status line in the log
local lastLapCount = nil -- to see the car cross the line
local lastNotice, lastError = nil, nil
local web_ = { tries = 0, nextTry = 0, busy = false }
local outbox = {}
local reportEvent, lapEvent
local CHUNK, CHUNKS = 60, 17 -- COLLECT_LAPS: a lap goes out as 17 messages of 60 steps (ms between points, int16): under 175 bytes each
local lapOut, nextLapSend, sentBest, sentMs = {}, 0, nil, nil -- the chunks still to send, the next send, the lap they belong to
local incoming = {} -- laps being received, by sender index: {lapMs, steps = {[chunk] = {60 steps}}, got}
local COL_OWE, COL_OK, COL_TXT = rgbm(1, 0.62, 0.15, 1), rgbm(0.3, 0.9, 0.45, 1), rgbm(1, 1, 1, 1)
local COL_BAD, COL_DIM, COL_BG, COL_TRACK = rgbm(1, 0.3, 0.28, 1), rgbm(0.72, 0.74, 0.78, 1), rgbm(0.06, 0.07, 0.09, 0.86), rgbm(1, 1, 1, 0.14)
local hudFlash = nil -- {text, color, until clock}: the outcome, shown for 3 s

pcall(ac.log, string.format('CutDelta %s loaded, CSP build %s, physics allowed %s', VERSION,
  tostring(select(2, pcall(ac.getPatchVersionCode))), tostring(select(2, pcall(physics.allowed)))))

local function dlog(...)
  if not cfg.debug then return end
  local ok, text = pcall(string.format, ...)
  pcall(ac.log, string.format('CutDelta: t=%.0f %s', sim.currentSessionTime, ok and text or ('log format error: ' .. tostring(text))))
end

-- a stock server accepts about one event per 200 ms and the send function answers false when it refuses: queue and retry
local function send(event, data)
  if #outbox < 20 then outbox[#outbox + 1] = { event = event, data = data } end
end
local function flush()
  local item = outbox[1]
  if item then
    if item.event(item.data) then table.remove(outbox, 1) end
  elseif lapOut[1] and clock >= nextLapSend then -- a lap's chunks go only when no report waits, one every 0.25 s
    if lapEvent(lapOut[1]) then table.remove(lapOut, 1) nextLapSend = clock + 0.25 end
  end
end

local function allowedOut()
  if cfg.tyresOut >= 0 then return cfg.tyresOut end
  local v = sim.allowedTyresOut
  return (v and v >= 0) and v or 2
end

local SESSION_NAMES = { [1] = 'PRACTICE', [2] = 'QUALIFY', [3] = 'RACE' }
local function judgedHere()
  local name = SESSION_NAMES[sim.raceSessionType]
  if not name or not (',' .. cfg.sessions .. ','):find(',' .. name .. ',', 1, true) then return false end
  if name == 'RACE' and car.isRaceFinished then return false end -- the cool-down lap is not judged
  if name == 'RACE' and cfg.startLights then return lightsOut ~= nil and sim.currentSessionTime >= lightsOut end
  return true
end

-- reference time from the line to unwrapped progress x (whole laps count as full reference laps)
local function refAt(x)
  local whole = math.floor(x)
  local p = (x - whole) * N
  local k = math.floor(p)
  if k >= N then k = N - 1 end
  return whole * ref[N + 1] + ref[k + 1] + (p - k) * (ref[k + 2] - ref[k + 1])
end

-- seconds the car has lost from the anchor to (c, x) (default: now) against the reference scaled to the driver's pace (f), or
-- against the ghost; negative = gained
local function lost(c, x)
  c, x = c or clock, x or u
  if debt.ghost then return c - debt.aClock - (x - debt.aU) * sim.trackLengthM / debt.aSpeed end
  return c - debt.aClock - debt.f * (refAt(x) - refAt(debt.aU))
end

-- seconds to have lost since the anchor once the excursion is over: what was carried, plus (gainMult - 1) x a gain that counts
local function target(d) return d.carried + (d.G >= cfg.minGain and (cfg.gainMult - 1) * d.G or 0) end

-- the car's and the ghost's speed ALONG THE TRACK (km/h) between two moments {clock, u}: the car's own speedKmh is along its
-- line, which is longer than the track's around the outside of a corner, so comparing it with the ghost would read 'faster'
local function alongTrack(h0, c1, u1)
  local dt, du = c1 - h0[1], u1 - h0[2]
  if dt < 0.1 or du <= 0 then return nil end
  local carKmh = du * sim.trackLengthM / dt * 3.6
  if debt.ghost then return carKmh, debt.aSpeed * 3.6 end
  local refDt = debt.f * (refAt(u1) - refAt(h0[2]))
  return carKmh, refDt > 0 and du * sim.trackLengthM / refDt * 3.6 or carKmh
end

-- DEBUG: one line of the cut's trace: time from the anchor, lead over the ghost, the car's speed, both speeds along the track
local function trace(c, x, kmh, what, h0)
  local ck, gk = nil, nil
  if h0 then ck, gk = alongTrack(h0, c, x) end
  dlog('trace %+.2f s: lead %+.3f s, %.0f km/h, along track car %s ghost %s km/h, s=%.4f, %s', c - debt.aClock, -lost(c, x), kmh,
    ck and string.format('%.0f', ck) or '-', gk and string.format('%.0f', gk) or '-', x - math.floor(x), what)
end

-- the history entry closest to `ago` seconds back (the oldest one if the buffer is shorter)
local function past(ago)
  local want, best = clock - ago, nil
  for i = 1, histN do
    local h = hist[i]
    if h[1] > -1e8 and (not best or math.abs(h[1] - want) < math.abs(best[1] - want)) then best = h end
  end
  return best
end

-- the driver's pace against the reference: their time / the reference's time over the clean stretch (up to paceS) that ends at the
-- anchor. A disturbed stretch (standing start, pit exit, an earlier cut) would make a slow factor and invent a gain, so it is cut off.
local function paceFactor(aClock, aU)
  local from, i = nil, paceI
  for _ = 1, paceN do
    local p = pace[i]
    if p[1] < -1e8 or p[1] < aClock - cfg.paceS then break end
    if p[1] <= aClock then
      if not p[3] then break end
      from = p
    end
    i = (i - 2) % paceN + 1
  end
  -- no fresh clean stretch (cuts in quick succession): the last factor may be stale, never let it make the ghost slower than the
  -- reference (in game: 1.147 from the out lap reused minutes later made a 0.73 s 'gain' that was mostly the driver being faster)
  local f, span = math.min(lastF, 1), 0
  if from and aClock - from[1] >= cfg.paceMinS then
    local refDt = refAt(aU) - refAt(from[2])
    if refDt > 0 then f, span = math.max(F_MIN, math.min(F_MAX, (aClock - from[1]) / refDt)), aClock - from[1] end
  end
  -- never slower than the driver's own recent laps: a stretch held up in traffic would make the factor too high, and speeding up
  -- again (passing, with a cut) would then look like a gain (in game: 1.485 after slow driving, a 1.55 s 'gain' that was none)
  if #recentLaps > 0 then
    local best = recentLaps[1]
    for k = 2, #recentLaps do best = math.min(best, recentLaps[k]) end
    f = math.min(f, math.max(F_MIN, math.min(F_MAX, best / ref[N + 1])))
  end
  lastF = f
  return f, span
end

-- reference laps --------------------------------------------------------------------------------------------------------
local function ids()
  local ok1, track = pcall(ac.getTrackID)
  local ok2, layout = pcall(ac.getTrackLayout)
  local ok3, carId = pcall(ac.getCarID, 0)
  if not (ok1 and ok2 and ok3) or type(track) ~= 'string' or type(carId) ~= 'string' then return nil end
  return track, type(layout) == 'string' and layout or '', carId
end

-- a reference file: lines of numbers separated by commas (ms from the line at spline 0, 1/N, ... 1), '#' lines are comments
local function parseReference(body)
  if type(body) ~= 'string' then return nil, 'no body' end
  local t = {}
  for line in body:gmatch('[^\r\n]+') do
    if not line:match('^%s*#') and line:match('%S') then
      for item in line:gmatch('[^,%s]+') do
        local v = tonumber(item)
        if not v then return nil, 'not a reference file' end
        t[#t + 1] = v / 1000
      end
    end
  end
  if #t ~= N + 1 then return nil, string.format('%d points, %d expected', #t, N + 1) end
  if t[1] ~= 0 then return nil, 'does not start at 0' end
  for k = 2, N + 1 do if t[k] <= t[k - 1] then return nil, 'times not increasing at point ' .. (k - 1) end end
  return t
end

local function referenceUrl()
  local track, layout, carId = ids()
  if not track then return nil end
  return string.format('%s%s__%s__%s.csv', cfg.refUrl, track, layout, carId)
end

-- a new reference is used only when no cut is being judged: switching mid-cut would move the lead and invent a gain
local function setRef(t, source)
  if debt then
    pendingRef = { t, source }
    dlog('reference (%s, %.3f s) waits until the cut is settled', source, t[N + 1])
    return
  end
  ref, refSource = t, source
end
local function fileRefSet() return refSource == 'file' or (pendingRef ~= nil and pendingRef[2] == 'file') end

local function requestReference()
  local url = referenceUrl()
  if not url then pcall(ac.log, 'CutDelta: reference not loaded: track or car id unavailable') web_.tries = 99 return end
  web_.busy, web_.tries = true, web_.tries + 1
  if web_.tries > 1 then url = url .. '?try=' .. web_.tries end -- a retry must not be answered from a cache
  web.get(url, function(err, res)
    web_.busy = false
    local t, why
    if err and err ~= '' then why = tostring(err)
    elseif not res or res.status ~= 200 then why = 'HTTP ' .. tostring(res and res.status)
    else t, why = parseReference(res.body) end
    if t then
      setRef(t, 'file')
      pcall(ac.log, string.format('CutDelta: reference loaded from %s (lap %.3f s)', url, t[N + 1]))
    else
      -- 3 tries (10 s, 30 s apart); with DEBUG it keeps trying every 30 s, so a file made during a test session is picked up
      web_.nextTry = clock + (web_.tries >= 3 and 30 or 10 * 3 ^ (web_.tries - 1))
      pcall(ac.log, string.format('CutDelta: reference not loaded from %s: %s (try %d%s)', url, why, web_.tries,
        cfg.debug and ', DEBUG keeps trying every 30 s' or ' of 3'))
    end
  end)
end

local function toMs(times)
  local ms = {}
  for k = 1, N + 1 do ms[k] = math.floor(times[k] * 1000 + 0.5) end
  return ms
end

-- DEBUG: every clean lap goes to the CSP log in ms (a header, then 10 lines of 100 points), tools/make_reference.py makes a
-- reference file of it. A lap received from another driver (COLLECT_LAPS) names the driver; all lines in one frame (never mixed)
local function logLap(ms, carId, driver)
  if not cfg.debug then return end
  local track, layout, ownCar = ids()
  dlog('clean lap %.3f s on %s/%s/%s, %d points follow%s', ms[N + 1] / 1000, tostring(track), tostring(layout), tostring(carId or ownCar), N + 1,
    driver and (', driver ' .. driver) or '')
  for part = 0, 9 do
    local row = {}
    for k = part * 100 + 1, part * 100 + 100 + (part == 9 and 1 or 0) do row[#row + 1] = ms[k] end
    dlog('lap points %d: %s', part + 1, table.concat(row, ','))
  end
end

-- COLLECT_LAPS: this driver's best clean lap of the connection goes out in chunks (a newer best replaces what is still unsent)
local function queueLap(ms)
  local steps = {}
  for k = 1, N do
    steps[k] = ms[k + 1] - ms[k]
    if steps[k] <= 0 or steps[k] > 32767 then return end -- does not fit an int16 (never on a real lap)
  end
  lapOut, sentMs = {}, ms
  for c = 0, CHUNKS - 1 do
    local m = { lapMs = ms[N + 1], chunk = c }
    for i = 1, CHUNK do m['d' .. i] = steps[c * CHUNK + i] or 0 end
    lapOut[#lapOut + 1] = m
  end
end

local function finishLap(tLine)
  if lap and not lap.bad then
    local filled = 0
    for k = 1, N - 1 do if lap.times[k + 1] then filled = filled + 1 end end
    local total = tLine - lap.t0
    if filled < N - 1 then
      dlog('lap not used as reference: %d of %d points', filled, N - 1)
    else
      lap.times[1], lap.times[N + 1] = 0, total
      local ms = toMs(lap.times)
      logLap(ms)
      if cfg.collect and (not sentBest or total < sentBest) then sentBest = total queueLap(ms) end
      recentLaps[#recentLaps + 1] = total
      if #recentLaps > 3 then table.remove(recentLaps, 1) end
      local cur = pendingRef and pendingRef[1] or ref
      if not fileRefSet() and (not cur or total < cur[N + 1]) then -- a fixed lap file is never replaced
        setRef(lap.times, 'own')
        dlog('new reference lap (own) %.3f s', total)
      end
    end
  elseif lap then
    dlog('lap %.3f s not used as reference: %s', tLine - lap.t0, lap.bad)
  end
  lap = { times = {}, t0 = tLine }
end

-- the car moved linearly from progress p0 (one frame ago) to p1 (now): the clock when it passed p
local function timeAt(p, p0, p1, dt) return clock - dt + (p - p0) / (p1 - p0) * dt end

local function record(s, dt)
  if not sPrev then return end
  local ds = s - sPrev
  if ds < -0.5 then -- crossed the line forwards: p runs from sPrev to s + 1 in this frame
    if lap then
      for k = math.floor(sPrev * N) + 1, N - 1 do lap.times[k + 1] = timeAt(k / N, sPrev, s + 1, dt) - lap.t0 end
    end
    finishLap(timeAt(1, sPrev, s + 1, dt))
    for k = 1, math.floor(s * N) do lap.times[k + 1] = timeAt(1 + k / N, sPrev, s + 1, dt) - lap.t0 end
  elseif ds > 0.5 or ds < -0.01 then -- backwards over the line or a big jump back: not a clean lap
    if lap then lap.bad = lap.bad or 'went backwards' end
  elseif lap and ds > 0 then
    if ds > 0.05 then lap.bad = lap.bad or 'jumped (teleport?)' end
    for k = math.floor(sPrev * N) + 1, math.min(N - 1, math.floor(s * N)) do lap.times[k + 1] = timeAt(k / N, sPrev, s, dt) - lap.t0 end
  end
end

-- the cut logic ---------------------------------------------------------------------------------------------------------
-- debt.phase: 'out' (off track), 'measure' (back, the gain is still measured), 'owing' (told to give time back)
-- debt.T: seconds to have lost since the anchor when owing (the gain counts negative there, so this is gainMult x gain from the peak)
local function notice(text) lastNotice = text ac.setMessage('Track limits', text) dlog('message: %s', text) end
local function flash(text, col) hudFlash = { text, col, clock + 3 } end
local ms = function(v) return math.max(-32000, math.min(32000, math.floor(v * 1000 + 0.5))) end

local function startCut()
  local a = past(cfg.anchorS + cfg.outS)
  -- a cut while still owing: what was still owed at the new anchor stacks (measured there, so the new gain counts once)
  -- its deadline stays too (only newly owed time extends it), so a small cut cannot restart the clock
  local carried, deadline = 0, nil
  if debt and debt.T then carried, deadline = math.max(0, debt.T - lost(a[1], a[2])), debt.deadline or debt.carriedDeadline end
  local f, span = 1, 0
  if ref then f, span = paceFactor(a[1], a[2]) end
  debt = { phase = 'out', aClock = a[1], aU = a[2], aSpeed = math.max(10, a[3] / 3.6), ghost = ref == nil, f = f, G = 0, carried = carried,
    carriedDeadline = carried > 0 and deadline or nil }
  dlog('cut at s=%.4f lap %d: %d tyres out at %.1f km/h, %s, pace factor %.3f from %.1f s of clean driving, still owed %.2f s',
    car.splinePosition, (car.lapCount or 0) + 1, car.wheelsOutside, car.speedKmh, debt.ghost and string.format('ghost at %.0f km/h', a[3]) or string.format('%s reference lap %.3f s', refSource,
    ref[N + 1]), f, span, carried)
  if cfg.debug then -- the 2 s before the anchor too: when did the gain really start (later braking)?
    for ago = 3, 0.25, -0.25 do
      local h, h0 = past(ago), past(ago + 0.5)
      if h and h[1] > -1e8 then trace(h[1], h[2], h[3], 'before', h0 ~= h and h0 or nil) end
    end
    debt.nextTrace = clock
  end
end

local function report(kind, owed, short)
  send(reportEvent, { kind = kind, gain = ms(debt.G), owed = ms(owed), missing = ms(short), lap = math.min(32000, car.lapCount or 0) })
end

local function fail()
  local short = debt.T - lost()
  dlog('report sent: not given back, %.3f s short', short)
  notice(string.format('Time not given back (%.2f s short): reported', short))
  flash(string.format('NOT GIVEN BACK  ·  %.2f s SHORT  ·  REPORTED', short), COL_BAD)
  report(1, debt.owed, short)
  dlog('not given back: %.3f s short of %.3f s owed', short, debt.owed)
  debt = nil
end

-- the gain is known: tell the driver what to give back (or nothing)
local function settle()
  local gain = debt.G
  local T = target(debt)
  local left = T - lost()
  dlog('excursion over: gained %.3f s (peak), measured %.1f s after rejoining, pace factor %.3f, still owed before %.2f s, now owes %.3f s',
    gain, clock - debt.rejoin, debt.f, debt.carried, math.max(0, left))
  if left <= 0 or T <= 0 then
    if debt.carried > 0 then notice('Time given back') flash('TIME GIVEN BACK', COL_OK) end
    if T > 0 then given = { d = debt, at = clock } end
    debt = nil
  elseif left > cfg.maxGiveBack then
    notice(string.format('Gained %.2f s off track: too much to give back, reported', gain))
    flash(string.format('GAINED %.2f s  ·  TOO MUCH  ·  REPORTED', gain), COL_BAD)
    report(2, left, left)
    dlog('report sent: too much to give back (%.3f s)', left)
    debt = nil
  else
    local newOwed = gain >= cfg.minGain and cfg.gainMult * gain or 0
    -- a stacked cut that gained gets a full period from now for all it owes (measuring it can outlast the first deadline); one
    -- without gain keeps the old deadline (no restarting the clock)
    -- shortcut: a deliberate tiny-gain cut near each deadline extends it, accepted: it adds to what is owed, shows in the log, and
    -- whatever is still owed at the race finish is reported (user decision 2026-12-08)
    local deadline = clock + cfg.period
    if debt.carriedDeadline and newOwed <= 0 then deadline = debt.carriedDeadline end
    debt.phase, debt.T, debt.owed, debt.deadline, debt.shownAt = 'owing', T, left, deadline, clock
    local within = math.max(0, math.floor(deadline - clock + 0.5)) -- a no-gain cut measured past the old deadline: 0, reported next frame
    if newOwed > 0 then
      notice(string.format('Gained %.2f s off track: give back %.2f s within %d s', gain, left, within))
    else
      notice(string.format('Still to give back %.2f s within %d s', left, within))
    end
  end
end

-- entering the pit lane: the pit stop is not a give-back (everyone loses it), so what is still owed is reported; time lost in the
-- last pitLookback s (slowing for the pit entry) does not count as given back, also when it just completed the give-back
local function pitEntry()
  local fresh = debt ~= nil
  debt, given = debt or given.d, nil
  local s0 = math.max(clock - cfg.pitLookback, debt.aClock)
  local p = nil -- the last 0.25 s sample at or before s0
  for i = 1, paceN do
    local q = pace[i]
    if q[1] > -1e8 and q[1] <= s0 + 1e-6 and (not p or q[1] > p[1]) then p = q end
  end
  local T = debt.T or target(debt)
  local credited = p and lost(p[1], p[2]) or -debt.G
  -- s0 before the gain was final (still measured then): nothing was given back yet
  if s0 < (debt.shownAt or math.huge) then credited = math.min(credited, -debt.G) end
  local left = T - credited
  dlog('pit lane entered (%s): gained %.3f s, %.3f s lost up to %.1f s before the pit lane, %.3f s lost since then not counted, %.3f s still owed',
    debt.phase, debt.G, credited, clock - s0, lost() - credited, math.max(0, left))
  if T > 0 and left > 0.005 then
    notice(string.format('Entered the pit lane owing %.2f s: reported', left))
    flash(string.format('PIT ENTRY OWING %.2f s  ·  REPORTED', left), COL_BAD)
    report(4, left, left)
    dlog('report sent: entered the pit lane owing %.3f s', left)
  elseif fresh and debt.phase == 'owing' then
    notice('Time given back') flash('TIME GIVEN BACK', COL_OK)
  end
  debt = nil
end

local function tick(dt)
  -- a frozen screen can give the script less time than really passed while the car kept moving (seen: 2.4 s missing in 30 s), so the
  -- session clock is a floor. Compared as totals, never per frame: the session clock stalls and catches up in steps, and adding
  -- those steps made the clock run 4.7 % fast (seen in game). A step back or over 5 s (new session, long freeze) starts over.
  local st = sim.currentSessionTime
  if not stPrev or st < stPrev or st - stPrev > 5000 then stBase, clockBase = st, clock + dt end -- st already includes this frame
  local behind = clockBase + (st - stBase) / 1000 - (clock + dt)
  if behind > 0 then dt = dt + behind end
  clock, stPrev = clock + dt, st
  if given and clock - given.at > cfg.pitLookback then given = nil end
  flush()
  if pendingRef and not debt then
    ref, refSource, pendingRef = pendingRef[1], pendingRef[2], nil
    dlog('reference switched to %s lap %.3f s', refSource, ref[N + 1])
  end
  if cfg.refUrl ~= '' and not fileRefSet() and not web_.busy and (web_.tries < 3 or cfg.debug) and clock >= web_.nextTry then
    requestReference()
  end
  local s = car.splinePosition
  if sPrev then
    local ds = s - sPrev
    if ds < -0.5 then ds = ds + 1 elseif ds > 0.5 then ds = ds - 1 end
    u, jump = u + ds, ds
  else
    u = s
  end
  local uPrev = u - jump
  -- a teleport moves the car far in one frame; a spline jump without one is real driving (an infield shortcut) and counts
  local pos, moved = car.position, 0
  if pPrev then moved = math.sqrt((pos.x - pPrev[1]) ^ 2 + (pos.y - pPrev[2]) ^ 2 + (pos.z - pPrev[3]) ^ 2) else pPrev = {} end
  pPrev[1], pPrev[2], pPrev[3] = pos.x, pos.y, pos.z
  local teleported = moved > 30 + 2 * car.speedKmh / 3.6 * dt
  if teleported then -- what came before is somewhere else: no anchor or pace window across it
    for i = 1, histN do local q = hist[i] q[1], q[2], q[3] = clock, u, car.speedKmh end
    for i = 1, paceN do pace[i][3] = false end
    if lap then lap.bad = lap.bad or 'teleport' end
  end
  local pit = car.isInPitlane
  -- one rule for a cut, used for the reference laps too (a kerb flicker must not spoil a lap it does not penalise)
  local out = car.wheelsOutside > allowedOut() and not pit and car.speedKmh >= cfg.minKmh
  if out then outFor, inFor = outFor + dt, 0 else inFor, outFor = inFor + dt, 0 end
  local cut = out and outFor >= cfg.outS
  if lap and (pit or cut) then lap.bad = lap.bad or (pit and 'pit lane' or 'cut') end
  record(s, dt)
  sPrev = s
  local judging = judgedHere()
  if pit or teleported or car.speedKmh < SLOW_KMH or cut or debt or not judging then disturbedAt = clock end
  -- a new entry every 1/60 s; written only then (rewriting the newest every frame kept its time fresh, so above 60 fps the history
  -- never advanced: one entry, the anchor at the cut itself and no speed comparison, found in game)
  if clock - hist[histI][1] >= 1 / 60 - 1e-6 then
    histI = histI % histN + 1
    local h = hist[histI]
    h[1], h[2], h[3] = clock, u, car.speedKmh
  end
  if clock - pace[paceI][1] >= 0.25 - 1e-6 then
    local q = pace[paceI] -- the last sample: much slower than the reference since then is cruising, not the driver's pace
    if ref and q[1] > -1e8 then
      local refDt = refAt(u) - refAt(q[2])
      if refDt > 0 and clock - q[1] > SLOW_RATIO * refDt then disturbedAt = clock end
    end
    paceI = paceI % paceN + 1
    local p = pace[paceI]
    p[1], p[2], p[3] = clock, u, clock - disturbedAt >= cfg.settle
  end

  if cfg.debug and clock >= nextAlive then
    nextAlive = clock + 30
    dlog('alive: s=%.4f lap %d, %.0f km/h, session %s, judged %s, ref %s, pace %.3f, clean for %.0f s, %s', s, (car.lapCount or 0) + 1,
      car.speedKmh, tostring(sim.raceSessionType), tostring(judging), ref and string.format('%s %.3f s', refSource, ref[N + 1]) or 'none',
      lastF, clock - disturbedAt, debt and debt.phase or 'nothing owed')
  end
  if pit and (debt or given) then
    if judging then pitEntry() else debt, given = nil, nil end
    return
  end
  -- crossing the line while a cut is judged or time is owed: always logged (a last-corner cut runs its deadline past the line)
  local laps = car.lapCount or 0
  local function owedNow() -- what is still to give back now, as settle() would count it
    local T = debt.T or target(debt)
    if T <= 0 then return 0 end -- a gain under the minimum owes nothing (settle() clears it too)
    return T - lost()
  end
  if debt and lastLapCount and laps > lastLapCount then
    pcall(ac.log, string.format('CutDelta: crossed the line (lap %d done) while %s: gained %.3f s, %.3f s still to give back, %s', laps,
      debt.phase == 'owing' and 'owing time' or 'a cut was still measured', debt.G, math.max(0, owedNow()),
      debt.deadline and string.format('%.1f s to the deadline', debt.deadline - clock) or 'no deadline yet'))
  end
  lastLapCount = laps
  -- the race is over for this car: what is owed can never be given back, so it is reported now instead of silently dropped
  if debt and car.isRaceFinished then
    local left = owedNow()
    if left > 0.005 then
      notice(string.format('Finished the race owing %.2f s: reported', left))
      flash(string.format('FINISHED OWING %.2f s  ·  REPORTED', left), COL_BAD)
      report(3, left, left)
      pcall(ac.log, string.format('CutDelta: finished the race owing %.3f s (gained %.3f s): reported', left, debt.G))
    end
    debt = nil
  end
  if not judging then debt = nil return end
  if debt and teleported then
    if debt.phase ~= 'owing' then
      dlog('excursion cancelled: the car was moved %.0f m in one frame (teleport)', moved)
      debt = nil
    else -- what is owed carries over unchanged: a teleport is neither a gain nor a give-back
      debt.aClock = debt.aClock + lost(clock, u) - lost(clock, uPrev)
      dlog('teleport while owing (moved %.0f m): %.3f s still owed, deadline unchanged', moved, debt.T - lost())
    end
  elseif debt and debt.phase ~= 'owing' and math.abs(jump) > 0.05 then
    -- the spline position jumped while the car drove (a part of the track that runs close by): forwards it counts as gain;
    -- jumping back again before rejoining was only the position flipping to the nearer part, so that peak does not count
    if jump > 0 then
      debt.preJumpG = debt.preJumpG or debt.G
    elseif debt.preJumpG then
      debt.G, debt.preJumpG = math.max(debt.preJumpG, -lost()), nil
    end
    dlog('spline jump %+.3f of a lap while off track at %.0f km/h (moved %.1f m): %s', jump, car.speedKmh, moved,
      jump > 0 and 'counts as gain if the car goes on from there' or 'back again: the jump forward did not count')
  end
  -- a new cut: none going on, or the last excursion is over (back on track); one that is still measured is settled silently first
  if cut and (not debt or debt.phase ~= 'out') then
    if debt and debt.phase == 'measure' then debt.T = target(debt) end
    startCut()
  end
  if not debt then return end
  if debt.phase ~= 'owing' then
    debt.G = math.max(debt.G, -lost())
    if debt.phase == 'out' and inFor >= cfg.backS then debt.phase, debt.rejoin = 'measure', clock - inFor end
    local h0 = past(0.5)
    if cfg.debug and clock >= (debt.nextTrace or 0) then
      trace(clock, u, car.speedKmh, debt.phase, h0)
      debt.nextTrace = clock + 0.25
    end
    -- speed carried out of the cut turns into time only later (a car that rejoins behind the ghost but faster overtakes it down
    -- the straight): keep measuring while the car is faster than the ghost along the track (last 0.5 s), up to measureMax
    if debt.phase == 'measure' then
      local since = clock - debt.rejoin
      if since >= cfg.measure then
        local carKmh, ghostKmh = alongTrack(h0, clock, u)
        if since >= cfg.measureMax or not carKmh or carKmh <= ghostKmh + cfg.fasterKmh then settle() end
      end
    end
  else
    if cfg.debug and clock >= (debt.nextTrace or 0) then -- the give-back too, so a test drive shows the whole cut against the ghost
      trace(clock, u, car.speedKmh, 'owing', past(0.5))
      debt.nextTrace = clock + 0.25
    end
  end
  if not debt or debt.phase ~= 'owing' then return end -- settle() may have cleared it
  if lost() >= debt.T then
    dlog('given back: %.3f s lost since the anchor, %.3f needed, %.1f s before the deadline', lost(), debt.T, debt.deadline - clock)
    given = { d = debt, at = clock }
    debt = nil notice('Time given back') flash('TIME GIVEN BACK', COL_OK)
  elseif clock > debt.deadline then
    fail()
  end
end

function script.update(dt)
  local ok, err = pcall(tick, dt)
  if not ok and err ~= lastError then lastError = err pcall(ac.log, 'CutDelta error: ' .. tostring(err)) end
end

local function drawUI()
  if cfg.debug then
    local line = string.format('CutDelta %s  ref=%s  f=%.3f  judged=%s  out=%d/%d  s=%.4f  %s%s', VERSION,
      ref and string.format('%s %.3f', refSource, ref[N + 1]) or 'none', debt and debt.f or lastF, tostring(judgedHere()),
      car.wheelsOutside, allowedOut(), car.splinePosition,
      debt and string.format('%s gain %.2f lost %.2f', debt.phase, debt.G, lost()) or 'clear',
      lastError and ('  ERROR ' .. tostring(lastError)) or '')
    local size = ui.measureDWriteText(line, 17)
    ui.transparentWindow('CutDeltaDebug', vec2(20, 108), vec2(size.x + 20, size.y + 10), true, false, function()
      ui.drawRectFilled(vec2(0, 0), vec2(size.x + 20, size.y + 10), rgbm(0, 0, 0, 1), 4)
      ui.dwriteDrawText(line, 17, vec2(10, 5), COL_TXT)
    end)
  end
  -- the driver's panel: top centre, under the debug line
  local W = 400
  local function panel(h, accent, content)
    local x = sim.windowWidth / ac.getUI().uiScale / 2 - W / 2
    ui.transparentWindow('CutDeltaHud', vec2(x, 150), vec2(W, h), true, false, function()
      ui.drawRectFilled(vec2(0, 0), vec2(W, h), COL_BG, 8)
      ui.drawRectFilled(vec2(0, 0), vec2(5, h), accent, 0)
      content()
    end)
  end
  local function text(t, size, x, y, col, alignRight)
    if alignRight then x = x - ui.measureDWriteText(t, size).x end
    ui.dwriteDrawText(t, size, vec2(x, y), col)
    return x + ui.measureDWriteText(t, size).x
  end
  if not debt or debt.phase == 'done' then
    if hudFlash and clock < hudFlash[3] then
      panel(46, hudFlash[2], function() text(hudFlash[1], 18, 20, 12, hudFlash[2]) end)
    end
    return
  end
  if debt.phase == 'owing' then
    local left = math.max(0, debt.T - lost())
    local secs = math.max(0, debt.deadline - clock)
    local urgent = secs < 3
    panel(84, COL_OWE, function()
      local x = text('SLOW DOWN', 26, 20, 10, COL_TXT)
      text(string.format('%.2f s', left), 26, x + 10, 10, COL_OWE)
      text(string.format('%d s', math.ceil(secs)), 26, W - 18, 10, urgent and COL_BAD or COL_TXT, true)
      text('lift to give the time back', 13, 20, 44, COL_DIM)
      text('left', 13, W - 18, 44, COL_DIM, true)
      local done = debt.owed > 0 and math.min(1, math.max(0, 1 - left / debt.owed)) or 1
      ui.drawRectFilled(vec2(20, 66), vec2(W - 18, 72), COL_TRACK, 3)
      if done > 0 then ui.drawRectFilled(vec2(20, 66), vec2(20 + (W - 38) * done, 72), COL_OWE, 3) end
      local span = math.max(0.1, debt.deadline - (debt.shownAt or clock))
      ui.drawRectFilled(vec2(20, 76), vec2(20 + (W - 38) * math.min(1, secs / span), 78), urgent and COL_BAD or COL_DIM, 1)
    end)
  else
    local gained = math.max(0, debt.G)
    panel(46, gained >= cfg.minGain and COL_OWE or COL_DIM, function()
      text('OFF TRACK', 20, 20, 11, COL_TXT)
      text(string.format('+%.2f s', gained), 20, W - 18, 11, gained >= cfg.minGain and COL_OWE or COL_DIM, true)
    end)
  end
end

function script.drawUI()
  local ok, err = pcall(drawUI)
  if not ok and err ~= lastError then lastError = err pcall(ac.log, 'CutDelta error (HUD): ' .. tostring(err)) end
end

-- events ---------------------------------------------------------------------------------------------------------------
-- the reports: only the clients of signed-in admins keep them (file via ac.storage + a message on screen)
local function stamp() return os.date('%Y-%m-%d %H:%M:%S') end
reportEvent = ac.OnlineEvent({
  key = ac.StructItem.key('CutDeltaReport'),
  kind = ac.StructItem.int16(), -- 1 not given back in time, 2 gained too much to ask for it back, 3 finished the race owing, 4 entered the pit lane owing
  gain = ac.StructItem.int16(),
  owed = ac.StructItem.int16(),
  missing = ac.StructItem.int16(), -- not 'short': the event becomes a C struct, C keywords break it
  lap = ac.StructItem.int16(),
}, function(sender, m)
  if not sim.isAdmin or not sender then return end
  local what = m.kind == 4 and string.format('gained %.2f s off track and entered the pit lane owing %.2f s', m.gain / 1000, m.owed / 1000)
    or m.kind == 3 and string.format('gained %.2f s off track and finished the race owing %.2f s', m.gain / 1000, m.owed / 1000)
    or m.kind == 2 and string.format('gained %.2f s off track, too much to give back (%.2f s)', m.gain / 1000, m.owed / 1000)
    or string.format('gained %.2f s off track, did not give back %.2f s in time (%.2f s short)', m.gain / 1000, m.owed / 1000, m.missing / 1000)
  local line = string.format('%s  %s  lap %d  %s', stamp(), sender:driverName(), m.lap + 1, what)
  pcall(function()
    ac.storageSetPath('cutdelta')
    local n = (tonumber(ac.storage.reports) or 0) + 1
    ac.storage[string.format('report_%03d', n % 1000)] = line
    ac.storage.reports = tostring(n)
  end)
  dlog('report received and stored (admin): %s', line)
  if sender.index ~= 0 then ac.setMessage('Track limits', line:sub(21)) end
end, ac.SharedNamespace.ServerScript)

-- COLLECT_LAPS: other drivers' best clean laps. Only DEBUG PCs log them, and only complete and valid; the own lap comes back from
-- the server too: it is not logged again, only compared with what was sent (a check of the whole way)
local lapLayout = { key = ac.StructItem.key('CutDeltaLap'), lapMs = ac.StructItem.int32(), chunk = ac.StructItem.int16() }
for i = 1, CHUNK do lapLayout['d' .. i] = ac.StructItem.int16() end
lapEvent = ac.OnlineEvent(lapLayout, function(sender, m)
  if not cfg.debug or not sender or m.chunk < 0 or m.chunk >= CHUNKS then return end
  local r = incoming[sender.index]
  if not r or r.lapMs ~= m.lapMs then r = { lapMs = m.lapMs, steps = {}, got = 0 } incoming[sender.index] = r end
  if r.steps[m.chunk] then return end
  local steps = {}
  for i = 1, CHUNK do steps[i] = m['d' .. i] end -- copied: the message may be reused
  r.steps[m.chunk], r.got = steps, r.got + 1
  if r.got < CHUNKS then return end
  incoming[sender.index] = nil
  local ms = { 0 }
  for k = 1, N do
    local step = r.steps[math.floor((k - 1) / CHUNK)][(k - 1) % CHUNK + 1]
    if step <= 0 then dlog('lap from car %d dropped: step %d is %d ms', sender.index, k, step) return end
    ms[k + 1] = ms[k] + step
  end
  if ms[N + 1] ~= r.lapMs then dlog('lap from car %d dropped: points add up to %d ms, not %d', sender.index, ms[N + 1], r.lapMs) return end
  if sender.index == 0 then
    local same = sentMs ~= nil
    for k = 1, N + 1 do same = same and sentMs[k] == ms[k] end
    dlog('own lap %.3f s came back from the server %s', r.lapMs / 1000, same and 'intact (lap sharing works)' or 'CHANGED (lap sharing is broken)')
    return
  end
  local okCar, carId = pcall(ac.getCarID, sender.index)
  logLap(ms, okCar and carId or nil, sender:driverName())
end, ac.SharedNamespace.ServerScript)

-- tetematete's startLights.lua (same key and layout, so both scripts receive it): the lights go out at startTime + delayTime on the
-- session clock; the latest message wins (an F1-style hold sends a second one, a restart a new one)
ac.OnlineEvent({
  key = ac.StructItem.key('Start Lights'),
  startTime = ac.StructItem.float(),
  delayTime = ac.StructItem.float(),
}, function(sender, m)
  lightsOut = m.startTime + m.delayTime
  dlog('start lights: lights out at %.0f', lightsOut)
end, ac.SharedNamespace.ServerScript)

-- a new session: nothing owed, wait for the lights again; the reference stays (practice laps serve the race)
ac.onSessionStart(function()
  debt, given, outFor, inFor, lightsOut, disturbedAt = nil, nil, 0, 0, nil, clock
  dlog('session start: type %s (1 practice, 2 qualify, 3 race), judged sessions %s', tostring(sim.raceSessionType), cfg.sessions)
end)

ac.onOnlineWelcome(function(message, config)
  local function num(key, v) return config:get('CUTDELTA', key, v) end
  cfg.gainMult = num('GAIN_MULT', cfg.gainMult)
  cfg.minGain = num('MIN_GAIN_S', cfg.minGain)
  cfg.measure = num('MEASURE_S', cfg.measure)
  cfg.measureMax = num('MEASURE_MAX_S', cfg.measureMax)
  cfg.fasterKmh = num('FASTER_KMH', cfg.fasterKmh)
  cfg.maxGiveBack = num('MAX_GIVE_BACK_S', cfg.maxGiveBack)
  cfg.period = num('PERIOD_S', cfg.period)
  cfg.startLights = num('START_LIGHTS', 1) == 1
  cfg.refUrl = tostring(num('REFERENCE_URL', cfg.refUrl)):gsub('^%s*"(.*)"%s*$', '%1') -- quoted (needed for '//'): drop the quotes if the reader keeps them
  if tostring(cfg.refUrl):match('^%a+:$') then -- an unquoted http://... is cut at '//' (ini comment): say so instead of failing quietly
    pcall(ac.log, 'CutDelta: REFERENCE_URL reads "' .. cfg.refUrl .. '": the server ini cut it at "//", put the URL in quotes')
    cfg.refUrl = ''
  end
  cfg.paceS = num('PACE_S', cfg.paceS)
  cfg.paceMinS = num('PACE_MIN_S', cfg.paceMinS)
  cfg.settle = num('SETTLE_S', cfg.settle)
  cfg.minKmh = num('MIN_KMH', cfg.minKmh)
  cfg.tyresOut = num('TYRES_OUT', cfg.tyresOut)
  cfg.outS = num('OUT_S', cfg.outS)
  cfg.backS = num('BACK_S', cfg.backS)
  cfg.anchorS = num('ANCHOR_S', cfg.anchorS)
  cfg.pitLookback = math.max(0, math.min(28, num('PIT_LOOKBACK_S', cfg.pitLookback))) -- the 0.25 s samples reach 30 s back
  cfg.collect = num('COLLECT_LAPS', 0) == 1
  cfg.debug = num('DEBUG', 0) == 1
  -- DEBUG_STEAM_IDS: debug only on these players' PCs; everyone else runs quiet. Read as text, like SESSIONS (a list), because a
  -- 17-digit Steam ID loses its last digits as a number
  local debugIds, me = {}, nil
  for i = 1, 8 do
    local id = tostring(config:get('CUTDELTA', 'DEBUG_STEAM_IDS', '', i)):match('^%s*(%d+)%s*$')
    if id then debugIds[#debugIds + 1] = id end
  end
  if cfg.debug and #debugIds > 0 then
    local ok, id = pcall(ac.getUserSteamID)
    me = ok and id and tostring(id) or '?'
    cfg.debug = false
    for _, id in ipairs(debugIds) do cfg.debug = cfg.debug or id == me end
  end
  -- SESSIONS=QUALIFY,RACE is a list for CSP: get() returns only the first item, the others come with the offset argument
  local list = {}
  for i = 1, 3 do
    local item = config:get('CUTDELTA', 'SESSIONS', '', i)
    if item ~= '' then list[#list + 1] = item end
  end
  if #list > 0 then cfg.sessions = table.concat(list, ','):upper() end
  pcall(ac.log, string.format('CutDelta %s: welcome received, gain-mult=%.2f min-gain=%.2f sessions=%s start-lights=%s tyres-out=%d collect-laps=%s reference=%s debug=%s',
    VERSION, cfg.gainMult, cfg.minGain, cfg.sessions, tostring(cfg.startLights), allowedOut(), tostring(cfg.collect), cfg.refUrl ~= '' and (referenceUrl() or '?') or 'none',
    tostring(cfg.debug) .. (me and string.format(' (only for DEBUG_STEAM_IDS %s; this PC is %s)', table.concat(debugIds, ','), me) or '')))
  if cfg.debug then
    local keys = {}
    for k in pairs(cfg) do keys[#keys + 1] = k end
    table.sort(keys)
    local parts = {}
    for _, k in ipairs(keys) do parts[#parts + 1] = k .. '=' .. tostring(cfg[k]) end
    dlog('settings: %s', table.concat(parts, ' '))
  end
end)

-- tests only: the headless test harness sets __TEST before loading the file (never set in the game)
if __TEST then
  __TEST.setRef = setRef
  __TEST.state = function() return { ref = ref, refSource = refSource, debt = debt, cfg = cfg, lost = debt and lost(), lastF = lastF, clock = clock } end
  __TEST.parse = parseReference
  __TEST.report = function(d) send(reportEvent, d) end
end
