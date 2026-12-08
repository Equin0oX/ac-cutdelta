# Makes a CutDelta reference lap file from the CSP log of a DEBUG=1 session: every clean lap was logged as a header line
# ("clean lap 83.123 s on <track>/<layout>/<car>") and 10 lines of points. Lists the laps, writes the fastest (or --lap N) to
# references/<track>__<layout>__<car>.csv, the name the script asks REFERENCE_URL for.
# usage: python tools/make_reference.py [csp log] [--lap N] [--car ID] [--out DIR]
#   --car: write it for another car id than the one driven (for example the event's car when the lap was driven on a test copy);
#          ids are used verbatim, raw GitHub URLs are case-sensitive
import argparse, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))


def documents():
    """the Windows Documents folder, wherever it was moved (OneDrive, another drive); the default one otherwise"""
    try:
        import winreg
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders") as k:
            return os.path.expandvars(winreg.QueryValueEx(k, "Personal")[0])
    except (ImportError, OSError):
        return os.path.expanduser(r"~\Documents")


LOGS = [os.path.join(documents(), "Assetto Corsa", "logs", "custom_shaders_patch.log")]
HEAD = re.compile(r"CutDelta: t=\S+ clean lap ([\d.]+) s on ([^/\s]*)/([^/\s]*)/([^,\s]*), (\d+) points follow(?:, driver (.+?))?\s*$")
PART = re.compile(r"CutDelta: t=\S+ lap points (\d+): ([\d,]+)\s*$")
N = 1000


def read_laps(path):
    laps, cur = [], None
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            m = HEAD.search(line)
            if m:
                cur = {"time": float(m.group(1)), "track": m.group(2), "layout": m.group(3), "car": m.group(4), "driver": m.group(6), "points": [], "next": 1}
                laps.append(cur)
                continue
            m = PART.search(line)
            if m and cur and int(m.group(1)) == cur["next"]:
                cur["points"] += [int(v) for v in m.group(2).split(",")]
                cur["next"] += 1
    return [l for l in laps if valid(l["points"])]


def noise(lap, ref, pace_ms=15000, window_ms=4500):
    """The largest 'gain' a clean lap shows against the reference the way the script measures it: scaled by the pace of the
    15 s before, the peak over any 4.5 s stretch (a cut's measuring time). MIN_GAIN_S must be above this, or clean driving
    that is merely quicker than the reference in one corner reads as a gain when the car runs wide there.
    Returns (gain in s, where as a fraction of the lap)."""
    best, at = 0.0, 0.0
    for k0 in range(len(lap)):
        kb = k0
        while kb > 0 and lap[k0] - lap[kb] < pace_ms:
            kb -= 1
        if lap[k0] - lap[kb] < pace_ms:
            continue  # not 15 s into the lap yet
        f = (lap[k0] - lap[kb]) / (ref[k0] - ref[kb])
        k1 = k0 + 1
        while k1 < len(lap) and lap[k1] - lap[k0] <= window_ms:
            g = (f * (ref[k1] - ref[k0]) - (lap[k1] - lap[k0])) / 1000
            if g > best:
                best, at = g, k0 / (len(lap) - 1)
            k1 += 1
    return best, at


def valid(p):
    return len(p) == N + 1 and p[0] == 0 and all(b > a for a, b in zip(p, p[1:]))


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("log", nargs="?")
    ap.add_argument("--lap", type=int, help="lap number from the list (default: the fastest)")
    ap.add_argument("--car", help="car id to write the file for (default: the car driven)")
    ap.add_argument("--out", default=os.path.join(HERE, "..", "references"))
    a = ap.parse_args(argv)
    path = a.log or next((p for p in LOGS if os.path.exists(p)), None)
    if not path or not os.path.exists(path):
        sys.exit("no CSP log found, give its path")
    laps = read_laps(path)
    if not laps:
        sys.exit("no complete clean lap in %s (DEBUG=1 on the server? the game wipes the log when it starts)" % path)
    for i, l in enumerate(laps, 1):
        print("%2d  %8.3f s  %s/%s/%s  %s" % (i, l["time"], l["track"], l["layout"], l["car"], l["driver"] or "own lap"))
    pick = laps[a.lap - 1] if a.lap else min(laps, key=lambda l: l["time"])
    others = [l for l in laps if l is not pick and (l["track"], l["layout"]) == (pick["track"], pick["layout"])]
    if others:
        print("noise: the largest gain a clean lap shows against the chosen lap (set MIN_GAIN_S above the largest):")
        for l in others:
            g, at = noise(l["points"], pick["points"])
            print("  %8.3f s lap (%s): %.3f s at %.0f %% of the lap" % (l["time"], l["driver"] or "own", g, at * 100))
    car = a.car or pick["car"]
    os.makedirs(a.out, exist_ok=True)
    out = os.path.join(a.out, "%s__%s__%s.csv" % (pick["track"], pick["layout"], car))
    rows = [",".join(str(v) for v in pick["points"][i:i + 100]) for i in range(0, N + 1, 100)]
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        f.write("# CutDelta reference: lap %.3f s on %s/%s driven with %s%s, from %s\n" % (pick["time"], pick["track"], pick["layout"], pick["car"],
                                                                                      " by " + pick["driver"] if pick["driver"] else "", os.path.basename(path)))
        f.write("\n".join(rows) + "\n")
    print("wrote", os.path.abspath(out), "(lap %.3f s)" % pick["time"])
    return out


if __name__ == "__main__":
    main()
