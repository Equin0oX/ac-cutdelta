# CutDelta

Track limits for Assetto Corsa servers, based on the time gained. When a driver leaves the track, the script measures how much time they gained against a reference lap and tells them to give back a bit more than that, for example `Gained 0.80 s off track: give back 1.00 s within 30 s`. If they don't, signed-in admins get a report. Nothing else happens to the car: no penalty, no slow-down forced by the game.

It is a CSP online script: the server sends it to every player, and each player's own game runs it for their car.

Status: v0.7. 141 automatic tests. Driven on a local test server (CSP 3749): reference download, give-back, not given back, pit-entry report, and the session clock and high-frame-rate fixes work in game. The newest rule (a stale pace factor is capped at 1, see "How it judges") and the 30 s period are not driven yet. Lap sharing (`COLLECT_LAPS`) works through a stock server for one driver (the own lap came back intact); not yet tried with a second driver. Not yet used in a race with several drivers.

## Install (server admin)

1. Use the raw link of one release of `cutdelta.lua`:
   `https://raw.githubusercontent.com/Equin0oX/ac-cutdelta/refs/tags/v0.7/cutdelta.lua`
   (or host the file somewhere public yourself and use that link).
2. Make a reference lap for each car and layout you race, and put the files online (see [Set up the reference lap](#set-up-the-reference-lap)). Without one the script still works, but less fairly.
3. In your server manager (ACSM: the event's CSP extra options box; Content Manager: the server preset's CSP extra options) add:

```ini
[SCRIPT_...]
SCRIPT = "https://raw.githubusercontent.com/Equin0oX/ac-cutdelta/refs/tags/v0.7/cutdelta.lua"

[CUTDELTA]
REFERENCE_URL = "https://raw.githubusercontent.com/Equin0oX/ac-cutdelta/refs/tags/v0.7/references/"
SESSIONS = RACE
```

4. Join and check (see [Check that it works](#check-that-it-works)).

Things that matter:

- **Quote every URL.** CSP's ini reader treats `//` as the start of a comment, so an unquoted `https://...` reaches the script as `https:`. The script then logs `REFERENCE_URL reads "https:"`.
- **Keep the section name exactly `[SCRIPT_...]`**, as for your other scripts.
- **Pin links to a tag** (`refs/tags/v0.7`), never to `refs/heads/main`. With `main`, the script changes whenever someone pushes, and it runs on every player's PC. Anyone who can edit the file behind the link runs code on every player's PC, so keep two-factor login on the account that owns it.
- **Turn off AC's own track-limit penalty** (or this script). With both, a driver is punished twice for one cut.
- **Race starts:** in race sessions the script waits for tetematete's startLights.lua lights to go out, so formation laps are not judged. Without startLights, set `START_LIGHTS = 0`, or nothing is judged in the race.
- **CSP version:** players need CSP with online scripts. It was tested on build 3749 on a CSP-only server (track name `csp/<build>/../<options>/../<track>`). Older builds back to 3465 run other online scripts; this one is untested there.
- Optional: add `REQUIRED = 1` to the `[SCRIPT_...]` block, and CSP closes the game of a player whose copy of the script cannot load.

## Set up the reference lap

The gain is measured against a lap driven in advance. One file per car and track layout, named `<track>__<layout>__<car>.csv`, in one folder that the server's `REFERENCE_URL` points to.

**1. Record laps.** Run a server (a private practice server is fine) with the script and debug logging on:

```ini
[SCRIPT_...]
SCRIPT = "https://raw.githubusercontent.com/Equin0oX/ac-cutdelta/refs/tags/v0.7/cutdelta.lua"

[CUTDELTA]
DEBUG = 1
```

Drive the event's car on the event's layout. Do 3 to 5 clean laps at a good, normal race pace: no tyres over the limit, no pit lane, no teleport, no slow laps. Laps don't have to be perfect: each driver's reference is scaled to their own pace. A clean lap logs `CutDelta: ... clean lap 85.760 s on <track>/<layout>/<car>`; a lap that is not clean logs why (`lap ... not used as reference: cut`). Lap logging works in every session, judged or not.

**2. Quit the game, then make the file before starting the game again.** CSP wipes its log (`Documents\Assetto Corsa\logs\custom_shaders_patch.log`) when the game starts. With Python 3 installed, in this repository's folder:

```
python tools/make_reference.py                  # lists the clean laps, writes the fastest to references/
python tools/make_reference.py --lap 3          # writes lap 3 of the list instead
python tools/make_reference.py --car ks_praga_r1   # writes it for another car id than the one driven
python tools/make_reference.py "D:\some\custom_shaders_patch.log"   # a log from somewhere else
```

The file name comes from the ids the game reports, so leave it as written. Case matters on GitHub. The game sometimes reports a layout in lower case: for example Mid-Ohio `nc_RR` became `nc_rr`.

The tool also prints, for each other clean lap, the largest gain it shows against the chosen lap. That is the noise of clean driving (a lap that was quicker in one corner). If it is above `MIN_GAIN_S` (0.01 s), clean laps would count as gains: raise `MIN_GAIN_S` above it, or drive a better reference.

**3. Put the files online.** Copy them into the `references/` folder of a GitHub repository (this one or your own), commit, and make a tag. Then set the server's `REFERENCE_URL` to the folder's raw link, ending in `/`, quoted and pinned to that tag:

```ini
REFERENCE_URL = "https://raw.githubusercontent.com/<user>/<repo>/refs/tags/<tag>/references/"
```

Any public HTTPS folder works: the script asks for `REFERENCE_URL` + the file name.

**4. Check it** (next section): the debug line should show `ref=file`.

### Laps from other drivers too (v0.7)

With `COLLECT_LAPS = 1`, every driver's script sends its best clean lap of the connection to the others (17 small messages over about 4 s, after any report). Only PCs with debug on write them to their log, so with `DEBUG_STEAM_IDS` set to your own ID, your log collects everyone's laps and the other drivers need nothing. `make_reference.py` lists each lap with the driver's name, picks the fastest of all, and shows the noise against everyone's laps.

```ini
[CUTDELTA]
DEBUG = 1
DEBUG_STEAM_IDS = <your Steam ID>
COLLECT_LAPS = 1
```

- Laps only reach your log while you are connected. A lap the others send while you are away is lost.
- Your own lap also comes back from the server. It is not logged twice: the log says `own lap ... came back from the server intact` when the sending works.
- Everyone must drive the same car for a shared reference: the file is per car.
- A driver could fake a lap. Fine among friends; leave `COLLECT_LAPS` off on race nights (the default), it only adds traffic.

A new car or layout only needs its own file in the same folder and a new tag. For a car without a file, the script uses the driver's own fastest clean lap since joining, and before that a ghost running at the car's own speed. Both are less fair than a file, so make a file for every car and layout you race.

## Check that it works

Join with `DEBUG = 1` for the check. It writes a lot to the log, so either remove it afterwards or limit it to your own PC with `DEBUG_STEAM_IDS` (next section).

**Debug on your PC only.** With `DEBUG = 1` alone, every player's game logs. Add your Steam ID and only your game does; everyone else's runs quiet:

```ini
[CUTDELTA]
DEBUG = 1
DEBUG_STEAM_IDS = 76561198000000000
```

Several IDs: separate them with commas. Your Steam ID (the 17-digit number, starting 7656) is on your Steam profile page (Account details), or in your own CSP log once you have joined with this setting: the line `CutDelta v0.7: welcome received ... debug=false (only for DEBUG_STEAM_IDS ...; this PC is 7656...)` shows the ID of the PC it ran on. A few short lines (`loaded`, `welcome received`, `reference loaded`) are always logged on every PC.

- A line at the top left: `CutDelta v0.7  ref=file 85.760  f=1.000  judged=...`. `ref=file` means the reference lap loaded. `ref=own` or `ref=none` means it did not.
- In the CSP log, on every client with or without DEBUG: `CutDelta: reference loaded from ...`, or `reference not loaded from ...: <why>`. The script tries 3 times, 10 s and 30 s apart; with `DEBUG = 1` it keeps trying every 30 s, so a file uploaded during the session is picked up without rejoining.
- `judged=true` only in the sessions listed in `SESSIONS` (and in a race, only after the start lights). For a quick test, use `SESSIONS = PRACTICE,RACE`.
- Cut a corner on purpose: the panel at the top centre shows `OFF TRACK +x s`, then `SLOW DOWN x s` with a countdown.

## How it judges

1. **Cut:** more tyres outside than the server allows (its `allowedTyresOut`, 2 if it gives none) for at least 0.15 s, at 40 km/h or more, outside the pit lane. Shorter kerb touches don't count.
2. **Gain:** the car's time against the reference lap over the same stretch, starting 0.75 s before the car left the track. Measuring goes on for at least 2.5 s after it is back, because a shortcut's advantage keeps growing on the exit. It continues while the car is faster than the reference: speed carried out of the cut turns into time only later. At most 10 s. The largest gain in that time counts.
3. **Pace scaling:** the reference is scaled to the driver's own pace, measured over up to 15 s of clean driving before the cut. So a driver 10 % slower than the reference isn't given time for free, and a faster one doesn't get a gain invented. The factor is fixed at the cut, so lifting can't change it. Driving is not clean after a pit exit, a standing start or an earlier cut, or when it takes more than 1.4 times the reference's time. Without 5 s of clean driving, the last factor is used, but never above 1: the reference is never slowed down on old information. The factor is also never above the driver's own pace from their last 3 clean laps.
4. **What's owed:** `GAIN_MULT` × the gain (default 1.25), counted from the moment of the largest gain. Time already lost, for example by lifting right after rejoining, counts toward it. Every gain of 0.01 s or more counts (`MIN_GAIN_S`). A slow trip through the gravel owes nothing.
5. **Period:** `PERIOD_S` seconds (default 30) to give it back, however much is owed. Lifting until the car is far enough behind the reference clears it.
6. **Too much:** more than `MAX_GIVE_BACK_S` (3 s) is not asked for, because it would mean a long lift in traffic. It is reported instead.
7. **Another cut while owing** adds to what is owed. If it gained time, all of it gets a fresh `PERIOD_S` from then. If it gained nothing, the old deadline stays, so a small cut can't restart the clock.
8. **Pit lane:** entering the pit lane while owing (or while a cut is still being measured) is reported. The pit stop is not a give-back, since everyone loses that time. Time lost in the last `PIT_LOOKBACK_S` (8 s) before the pit lane, slowing for the entry, doesn't count as given back.
9. **Teleport** (the car moved more than 30 m in one frame, for example back to the pits): a cut still being measured is cancelled; while owing, what is owed stays unchanged. A jump along the track without a teleport is real driving (a shortcut across the infield) and counts as gain.
10. **Finish line:** crossing it does not clear what is owed; the deadline runs on into the next lap. Finishing the race while owing can't be given back any more, so it is reported at once. The cool-down lap is not judged.

## Settings (`[CUTDELTA]`, all optional)

| Key | Default | Meaning |
|---|---|---|
| `REFERENCE_URL` | (empty) | base URL of the reference lap files, ending in `/`, in quotes. Empty: no file; the driver's own laps are used |
| `SESSIONS` | RACE | sessions that are judged: any of PRACTICE, QUALIFY, RACE, separated by commas |
| `START_LIGHTS` | 1 | race sessions: judge only after startLights.lua's lights went out. 0 = judge from the start of the session |
| `GAIN_MULT` | 1.25 | give back this many times the time gained |
| `MIN_GAIN_S` | 0.01 | a smaller gain owes nothing. 0.01 = every gain a message can show. Raise it if clean kerb riding gets flagged |
| `PERIOD_S` | 30 | seconds to give the time back |
| `MAX_GIVE_BACK_S` | 3 | owing more than this is reported instead of asked for |
| `PIT_LOOKBACK_S` | 8 | time lost this many seconds before entering the pit lane (slowing for it) is not time given back. 0 to 28 |
| `MEASURE_S` | 2.5 | seconds after rejoining during which the gain is always measured |
| `MEASURE_MAX_S` | 10 | measuring goes on past `MEASURE_S` while the car is faster than the reference, at most this long after rejoining |
| `FASTER_KMH` | 2 | faster than the reference by more than this (km/h) keeps the measuring going |
| `TYRES_OUT` | -1 | tyres allowed outside the track. -1 = the server's value |
| `MIN_KMH` | 40 | slower than this, being outside is not a cut (spins, crawling back) |
| `OUT_S` | 0.15 | seconds outside before it counts as a cut |
| `BACK_S` | 0.5 | seconds back on track before the trip off track is over |
| `ANCHOR_S` | 0.75 | measuring starts this many seconds before the cut |
| `PACE_S` | 15 | seconds of clean driving before the cut that set the driver's pace |
| `PACE_MIN_S` | 5 | a shorter clean stretch uses the last pace factor (capped at 1) |
| `SETTLE_S` | 5 | seconds after a disturbance (pit lane, slow, off track, owing, not judged) before driving counts as clean |
| `DEBUG` | 0 | 1 = status line on screen; `CutDelta:` lines in the CSP log, including every clean lap (needed to make a reference) and a trace every 0.25 s around each cut |
| `DEBUG_STEAM_IDS` | (empty) | with `DEBUG = 1`: debug only on the PCs of these Steam IDs (comma separated). Empty: on every PC |
| `COLLECT_LAPS` | 0 | 1 = every driver sends their best clean lap; debug PCs log them, for making a reference from everyone's laps |

## What the driver sees

A panel at the top centre of the screen:

- **Off track:** `OFF TRACK +0.42 s`, the time gained so far. It turns amber once it counts.
- **Owing:** `SLOW DOWN 0.53 s` and the seconds left (red under 3 s). A bar fills as time is given back, and a thin bar runs down to the deadline.
- **Outcome**, for 3 s: `TIME GIVEN BACK`, `NOT GIVEN BACK · 0.20 s SHORT · REPORTED`, `GAINED 3.10 s · TOO MUCH · REPORTED`, `PIT ENTRY OWING 0.40 s · REPORTED` or `FINISHED OWING 0.40 s · REPORTED`.

The same messages show in AC's message bar.

## Reports

Reports go to signed-in admins (`/admin <password>` in the chat). An admin's game writes each one to `Documents\Assetto Corsa\cfg\extension\state\lua\shared-cutdelta` (keys `report_NNN` plus a `reports` count; each line starts with a time stamp) and shows it on screen. There are four kinds: did not give back X s in time (Y s short), too much to give back, finished the race owing X s, and entered the pit lane owing X s.

A driver's own game does not receive its own reports, so an admin who is also racing sees only the reports about other drivers.

## Trust

Each driver's own PC judges their own car. Nothing is checked on the server, and anyone could change the script on their own PC. Use the reports as evidence to look at (with a replay), not as automatic verdicts.

## Limits

- The pace factor assumes the driver keeps a similar pace through the 15 s before the cut. Traffic or a lift just before a cut makes the reference slower, so the gain reads bigger. It is capped by the driver's own recent laps.
- A reference lap driven with another car copy (for example a test copy) is scaled for pace, but not for handling differences.
- Not yet used in a race with several drivers.

## Versions

- **v0.7:** `COLLECT_LAPS`: a reference from the laps of every driver on the server, collected on your PC.
- **v0.6:** `DEBUG_STEAM_IDS`: debug logging on chosen PCs only. A message never says a negative number of seconds left.
- **v0.5:** the period is a constant 30 s (`PERIOD_S`, was 10 s + 5 s per second owed). The script's clock follows the session clock (it ran 4.7 % fast). The measuring start works above 60 fps (before, most gains read 0). A stale pace factor is capped at 1.
- **v0.4:** first version driven in game. On-screen panel, pit-entry report, teleports, infield shortcuts, repeated cuts, frozen screens.

## License

MIT.
