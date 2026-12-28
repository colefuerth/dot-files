"""Keep FLOOR free on /HDD4TB: below it, delete the Jellyfin titles (a movie, or
one season of a show) with the oldest activity until it's back, and email cole
what went.

A title's activity is the latest of when it arrived and when anyone last played
it; a season takes its whole show's (someone on season 2 keeps season 3).
Never-played titles age from their arrival: the latest of the file's birth
time, its ctime (when media-sort linked it into the library, maybe weeks after
the download) and Jellyfin's DateCreated (the mtime, which an unpacked rar or a
copy keeps from years back). Nothing active within GRACE is deleted.

Sonarr/Radarr's imports are one file under three names (seeding torrent,
staging, library), so the library name alone frees nothing. A video is deleted
only when every name of it goes: its staging name through Sonarr/Radarr (after
unmonitoring it, so it isn't downloaded again) and its torrent, with its data,
once that has seeded MIN_SEED. A video that can't be freed stays in the library.
shortcut: a rar release's torrent holds the archives, not the unpacked video's
inode, so it keeps seeding after its title goes; map torrents through
Sonarr/Radarr's history (downloadId) if rar imports become common.

Each deleted title is written to STATE_DIRECTORY/unsent first and mailed at the
end of the run; what a failed or killed run leaves there is mailed by the next.
Nothing is deleted while mail doesn't work.

media-prune [--dry-run | --self-test]"""

import ctypes
import errno
import json
import os
import shutil
import smtplib
import ssl
import sys
import tempfile
import urllib.parse
import urllib.request
from collections import Counter, defaultdict
from datetime import datetime, timedelta, timezone
from email.message import EmailMessage
from pathlib import Path

DRY = "--dry-run" in sys.argv
FLOOR = 300 * 10**9  # bytes free on /HDD4TB (df -H)
GRACE = timedelta(days=30)  # arrived or played this recently: never deleted
MIN_SEED = (14 * 86400, 1.0)  # seconds seeded or ratio before a torrent goes (private trackers' hit-and-run rules)
LIBRARIES = [Path("/HDD4TB/TV"), Path("/HDD4TB/Movies")]
STAGING = [Path("/HDD4TB/TV/.sonarr"), Path("/HDD4TB/Movies/.radarr")]
JELLYFIN_PATHS = {"/media/tv/": "/HDD4TB/TV/", "/media/movies/": "/HDD4TB/Movies/"}  # its BindPaths
ARR_PATHS = {"/tv/": "/HDD4TB/TV/", "/movies/": "/HDD4TB/Movies/"}  # Sonarr/Radarr/qBittorrent's
JELLYFIN, SONARR, RADARR = "http://127.0.0.1:8096", "http://127.0.0.1:8989/api/v3", "http://127.0.0.1:7878/api/v3"
QBT = "http://192.168.69.5:8085/api/v2"  # skips its login for this host's LAN address, not 127.0.0.1
VIDEO = {".mkv", ".mp4", ".avi", ".m4v", ".ts", ".m2ts", ".wmv", ".mov", ".mpg", ".mpeg", ".iso", ".webm"}
EPOCH = datetime.min.replace(tzinfo=timezone.utc)
KEEP = [Path("/HDD4TB/TV/Frontier House"), Path("/HDD4TB/Movies/Other/Fly Away Home (1996).mp4")]  # old, maybe not to be had again: never deleted


def call(url, headers, method="GET", body=None, form=None):
    data = json.dumps(body).encode() if body is not None else urllib.parse.urlencode(form).encode() if form else None
    kind = "application/json" if body is not None else "application/x-www-form-urlencoded"
    req = urllib.request.Request(url, data, {**headers, "Content-Type": kind}, method=method)
    with urllib.request.urlopen(req, timeout=300) as r:  # keys go in headers: errors never show them
        raw = r.read()
    return json.loads(raw) if raw.strip()[:1] in (b"[", b"{") else None


def jf(path, **q):
    return call(f"{JELLYFIN}{path}?{urllib.parse.urlencode(q)}", {"Authorization": f'MediaBrowser Token="{os.environ["JELLYFIN_API_KEY"]}"'})


def arr(base, path, body=None, method="GET"):
    key = os.environ["SONARR_API_KEY" if base == SONARR else "RADARR_API_KEY"]
    return call(base + path, {"X-Api-Key": key}, method, body)


def qbt(path, form=None):
    return call(QBT + path, {}, "POST" if form else "GET", form=form)


def host(path, table):
    """A path as Jellyfin or Sonarr/Radarr/qBittorrent sees it, on this host; None elsewhere."""
    return next((Path(v + path[len(k):]) for k, v in table.items() if path.startswith(k)), None)


def when(s):
    return datetime.strptime(s[:19], "%Y-%m-%dT%H:%M:%S").replace(tzinfo=timezone.utc) if s else EPOCH


def jellyfin_items():
    """Movies and episodes: "played" is the last time anyone played one, "paths"
    its files (other versions and CD2s too, which Jellyfin lists under one item)."""
    items = {}
    for user in jf("/Users"):
        # collapseBoxSetItems: with "group movies into collections" on, a collection would stand in for its movies
        q = {"userId": user["Id"], "recursive": "true", "includeItemTypes": "Movie,Episode", "fields": "Path,DateCreated,MediaSourceCount", "enableUserData": "true", "collapseBoxSetItems": "false"}
        for it in jf("/Items", **q)["Items"]:
            seen = items.setdefault(it["Id"], {**it, "played": None, "user": user["Id"], "extra": False})
            last = (it.get("UserData") or {}).get("LastPlayedDate")
            seen["played"] = max(filter(None, [seen["played"], last]), key=when, default=None)
            seen["extra"] |= (it.get("MediaSourceCount") or 1) > 1 or (it.get("PartCount") or 1) > 1
    if items and not any(it["played"] for it in items.values()):  # an API change, not a server nobody watches
        raise SystemExit("Jellyfin returned no play history at all: deleting by it would delete what people watch")
    for it in items.values():
        it["paths"] = [it.get("Path")]
        if it["extra"]:
            it["paths"] += [m.get("Path") for r in jf("/Items", ids=it["Id"], userId=it["user"], fields="MediaSources")["Items"] for m in r.get("MediaSources") or []]
            it["paths"] += [r.get("Path") for r in jf(f"/Videos/{it['Id']}/AdditionalParts", userId=it["user"])["Items"]]
    return list(items.values())


class Statx(ctypes.Structure):  # <linux/stat.h>, 256 bytes; Python's os.stat has no birth time on Linux
    _fields_ = [("mask", ctypes.c_uint32), ("blksize", ctypes.c_uint32), ("attributes", ctypes.c_uint64),
                ("nlink", ctypes.c_uint32), ("uid", ctypes.c_uint32), ("gid", ctypes.c_uint32), ("mode", ctypes.c_uint16),
                ("spare0", ctypes.c_uint16), ("ino", ctypes.c_uint64), ("size", ctypes.c_uint64), ("blocks", ctypes.c_uint64),
                ("attributes_mask", ctypes.c_uint64), ("atime", ctypes.c_int64 * 2), ("btime_sec", ctypes.c_int64),
                ("btime_nsec", ctypes.c_uint32), ("reserved", ctypes.c_int32), ("rest", ctypes.c_uint64 * 20)]


def arrived(path, libc=ctypes.CDLL(None, use_errno=True)):
    """When the file came into the library: its birth time (a download, unpack or
    copy) or its ctime (a link, e.g. media-sort's late one), whichever is later.
    None when the file is gone."""
    buf = Statx()
    if libc.statx(-100, os.fsencode(path), 0x100, 0x800, ctypes.byref(buf)):  # AT_FDCWD, AT_SYMLINK_NOFOLLOW, STATX_BTIME
        err = ctypes.get_errno()
        if err == errno.ENOENT:
            return None
        raise OSError(err, os.strerror(err), str(path))
    birth = datetime.fromtimestamp(buf.btime_sec, timezone.utc) if buf.mask & 0x800 else EPOCH
    # ponytail: ctime also moves on chmod/chown: a recursive chown holds everything GRACE longer (safe side)
    return max(birth, datetime.fromtimestamp(os.lstat(path).st_ctime, timezone.utc))


def titles(items, now, arrived=arrived):
    """(titles least recently active first, leaving out those active within GRACE;
    every library path Jellyfin has). A title is {"name", "active", "paths"}."""
    units, shows, everything = {}, defaultdict(lambda: EPOCH), set()
    for it in items:
        # not .torrents or staging, even if Jellyfin listed them; not virtual (missing) episodes or other libraries
        paths = {p for p in (host(x or "", JELLYFIN_PATHS) for x in it["paths"]) if p and not any(part.startswith(".") for part in p.parts)}
        everything |= paths
        paths = {p for p in paths if not any(p.is_relative_to(k) for k in KEEP)}
        times = {p: arrived(p) for p in paths}
        paths = {p for p in paths if times[p]}
        if not paths:
            continue
        # no DateCreated: treat as new rather than as the oldest thing there is
        active = max([when(it.get("DateCreated")) if it.get("DateCreated") else now, when(it.get("played"))] + [times[p] for p in paths])
        if it["Type"] == "Episode":
            key, name = (it.get("SeriesId"), it.get("ParentIndexNumber")), f"{it.get('SeriesName')} season {it.get('ParentIndexNumber')}"
            shows[key[0]] = max(shows[key[0]], active)
        else:
            key, name = (it["Id"],), f"{it.get('Name')} ({it.get('ProductionYear')})"
        u = units.setdefault(key, {"name": name, "active": EPOCH, "paths": set()})
        u["active"] = max(u["active"], active)
        u["paths"] |= paths
    for key, u in units.items():
        if len(key) == 2:
            u["active"] = shows[key[0]]
    old = [u for u in units.values() if u["active"] < now - GRACE]
    return sorted(old, key=lambda u: (u["active"], u["name"])), everything


def staging_names():
    """{inode: [staging paths]}"""
    names = defaultdict(list)
    for root in STAGING:
        for d, _, files in os.walk(root):
            for f in files:
                st = os.lstat(os.path.join(d, f))
                names[st.st_ino].append(Path(d, f))
    return names


def torrents():
    """qBittorrent's torrents on /HDD4TB: {hash: {"name", "seeding_time", "ratio", "files"}}"""
    out = {}
    for t in qbt("/torrents/info"):
        save = host(t["save_path"].rstrip("/") + "/", ARR_PATHS)
        if save:
            files = [save / f["name"] for f in qbt("/torrents/files?" + urllib.parse.urlencode({"hash": t["hash"]}))]
            out[t["hash"]] = {**{k: t[k] for k in ("name", "seeding_time", "ratio")}, "files": files}
    return out


def arr_files():
    """{staging path: (app, file id, [episode or movie ids])}"""
    out = {}
    for s in arr(SONARR, "/series"):
        files = {f["id"]: host(f["path"], ARR_PATHS) for f in arr(SONARR, f"/episodefile?seriesId={s['id']}")}
        for e in arr(SONARR, f"/episode?seriesId={s['id']}"):
            if e.get("episodeFileId") in files:
                out.setdefault(files[e["episodeFileId"]], (SONARR, e["episodeFileId"], []))[2].append(e["id"])
    for m in arr(RADARR, "/movie"):
        if m.get("movieFile"):
            out[host(m["movieFile"]["path"], ARR_PATHS)] = (RADARR, m["movieFile"]["id"], [m["id"]])
    return out


def plan(paths, staged, tors):
    """What deleting these library videos frees: (videos, torrent hashes, staging
    paths, bytes). Only videos none of whose names would be left, and torrents
    that have seeded MIN_SEED and none of whose files are linked from elsewhere."""
    stat = {}

    def st(p):
        if p not in stat:
            try:
                stat[p] = os.lstat(p)
            except FileNotFoundError:
                stat[p] = None
        return stat[p]

    holders = defaultdict(set)  # inode -> torrents with a file of it
    shared = Counter(f for t in tors.values() for f in t["files"])  # cross-seeded: removing one breaks the other
    for h, t in tors.items():
        for f in t["files"]:
            if st(f):
                holders[st(f).st_ino].add(h)
    videos = {p for p in paths if st(p) and os.path.isfile(p) and not os.path.islink(p)}
    while True:  # dropping a video can make its torrent's other videos unfreeable: repeat until stable
        lib = Counter(st(p).st_ino for p in videos)
        seeded = {h for p in videos for h in holders[st(p).st_ino] if (tors[h]["seeding_time"] >= MIN_SEED[0] or tors[h]["ratio"] >= MIN_SEED[1]) and all(shared[f] == 1 for f in tors[h]["files"])}
        # a torrent goes when each of its files' names is its own, staging's or a video's going
        gone = {h for h in seeded if all(not st(f) or st(f).st_nlink == 1 + len(staged[st(f).st_ino]) + lib[st(f).st_ino] for f in tors[h]["files"])}
        keep = {p for p in videos if st(p).st_nlink == lib[st(p).st_ino] + len(staged[st(p).st_ino]) + sum(h in gone for h in holders[st(p).st_ino])}
        if keep == videos:
            break
        videos = keep
    inodes = {st(p).st_ino: st(p).st_size for p in videos}
    inodes.update({st(f).st_ino: st(f).st_size for h in gone for f in tors[h]["files"] if st(f)})
    staging = sorted({s for i in inodes for s in staged[i]})
    return sorted(videos), sorted(gone), staging, sum(inodes.values())


def sidecars(video, deleted):
    """Jellyfin's and FileBot's files named after the video: .nfo, -thumb.jpg, .trickplay, .en.srt;
    not those a video that stays claims too (Dune (2021).srt beside Dune (2021).mkv and .mp4)"""
    claims = lambda v: (v.stem + ".", v.stem + "-")  # noqa: E731
    files = list(video.parent.iterdir())
    others = [f for f in files if f.suffix.lower() in VIDEO and f not in deleted]
    return sorted(p for p in files if p != video and p.name.startswith(claims(video)) and p.suffix.lower() not in VIDEO and not any(p.name.startswith(claims(o)) for o in others))


def emptied(video, kept, deleted):
    """The outermost folder above video, inside its library, holding no video
    once the deleted ones are gone (kept: every other path Jellyfin has)."""
    root = next(r for r in LIBRARIES if video.is_relative_to(r))
    out, d = None, video.parent
    while d != root:
        if any(p.is_relative_to(d) for p in kept) or any(
                f.suffix.lower() in VIDEO and f not in deleted for dp, _, fs in os.walk(d) for f in (Path(dp, x) for x in fs)):
            break
        out, d = d, d.parent
    return out


def prune(units, everything, free, staged, tors, files, act, note):
    """Delete units in order until FLOOR is free; act(what, arg) does each step.
    note(line) gets a line per title before anything of it goes."""
    deleted = set()
    for u in units:
        if free >= FLOOR:
            break
        videos, gone, staging, size = plan(u["paths"], staged, tors)
        if not videos:
            print(f"[KEEP] {u['name']}: deleting it would free nothing (torrent not seeded {MIN_SEED[0] // 86400} days, or linked elsewhere)")
            continue
        line = f"{u['name']}: {size / 1e9:.1f} GB, last active {u['active'].date()}" + ("" if len(videos) == len(u["paths"]) else f" ({len(videos)} of {len(u['paths'])} files)")
        print(f"[DELETE] {line}")
        by_app = defaultdict(lambda: ([], []))
        for s in staging:
            if s in files:
                app, fid, ids = files[s]
                by_app[app][0].append(fid)
                by_app[app][1].extend(ids)
        for app, (fids, ids) in by_app.items():
            act("unmonitor", (app, ids))  # first: Sonarr/Radarr search for a monitored episode or movie whose file is gone
        note(line)  # before the first deletion: a run that dies from here on still gets it mailed
        # then the torrents: a run that fails after this leaves only library and
        # staging names, which the next run frees again; a lone torrent it would never find
        for h in gone:
            print(f"  torrent: {tors[h]['name']}")
            act("torrent", h)
        for app, (fids, ids) in by_app.items():
            act("delete files", (app, fids))
        for s in staging:
            if s not in files:
                act("unlink", s)
        if staging:
            act("forget", staging)
        deleted.update(videos)
        for v in videos:
            for s in sidecars(v, deleted):
                act("remove", s)
            act("unlink", v)
        kept = everything - deleted
        for d in sorted({e for e in (emptied(v, kept, deleted) for v in videos) if e}):
            act("remove", d)
        free += size
    if free < FLOOR:
        print(f"[WARN] {free / 1e9:.0f} GB free, under {FLOOR / 1e9:.0f} GB, and nothing left that can go")


def act(what, arg):
    print(f"  [{what.upper()}] {arg}")
    if DRY:
        return
    if what == "unlink":
        Path(arg).unlink(missing_ok=True)  # Sonarr may already have taken a staging extra with its episode
    elif what == "remove":
        shutil.rmtree(arg) if os.path.isdir(arg) and not os.path.islink(arg) else os.unlink(arg)
    elif what == "unmonitor":
        app, ids = arg
        if app == SONARR:
            arr(SONARR, "/episode/monitor", {"episodeIds": ids, "monitored": False}, "PUT")
        else:
            arr(RADARR, "/movie/editor", {"movieIds": ids, "monitored": False}, "PUT")
    elif what == "delete files":
        app, fids = arg
        for fid in fids:  # one by one: Sonarr's bulk delete looks every file up under the first one's series
            arr(app, f"/{'episodefile' if app == SONARR else 'moviefile'}/{fid}", method="DELETE")
    elif what == "torrent":
        qbt("/torrents/delete", {"hashes": arg, "deleteFiles": "true"})
    elif what == "forget":
        # media-sort's done list: a re-download to the same staging path gets sorted again.
        # Rewritten in place: it's a bind mount, which a rename can't replace
        # Also every staging path no longer there, which a run that died midway left behind
        drop, staging = {str(p) for p in arg}, tuple(f"{r}/" for r in STAGING)
        with open(os.environ["DONE_LIST"], "r+", encoding="utf-8", errors="surrogateescape") as f:
            keep = [line for line in f.read().splitlines() if line not in drop and not (line.startswith(staging) and not os.path.lexists(line))]
            f.seek(0)
            f.write("".join(line + "\n" for line in keep))
            f.truncate()


def smtp():
    ctx = ssl.create_default_context()  # smtplib's own default checks no certificate
    host_, port = os.environ["SMTP_HOST"], int(os.environ.get("SMTP_PORT", "587"))
    s = smtplib.SMTP_SSL(host_, port, timeout=60, context=ctx) if port == 465 else smtplib.SMTP(host_, port, timeout=60)
    if port != 465:
        s.starttls(context=ctx)
    s.login(os.environ["SMTP_USER"], os.environ["SMTP_PASSWORD"])
    return s


def mail(lines, intro):
    msg = EmailMessage()
    msg["Subject"] = f"cole-server: deleted {len(lines)} titles to keep {FLOOR / 1e9:.0f} GB free"
    msg["From"], msg["To"] = os.environ["SMTP_USER"], os.environ["MAIL_TO"]
    msg.set_content(intro + "\n\n" + "\n".join(lines) + "\n")
    with smtp() as s:
        s.send_message(msg)


def free_space():
    v = os.statvfs(LIBRARIES[0])
    return v.f_bavail * v.f_frsize


def main():
    unsent = None if DRY else Path(os.environ["STATE_DIRECTORY"], "unsent")
    if unsent and unsent.exists():  # from a run that failed or was killed after deleting
        lines = unsent.read_text().splitlines()
        if lines:
            mail(lines, "An earlier run stopped or couldn't mail while deleting these (the last may be only partly gone):")
        unsent.unlink()
    free = free_space()
    if free >= FLOOR and not DRY:
        return False
    units, everything = titles(jellyfin_items(), datetime.now(timezone.utc))
    if free >= FLOOR:  # dry run with room to spare: show what would go next
        print(f"{free / 1e9:.0f} GB free, over {FLOOR / 1e9:.0f} GB: nothing to delete. Next in line:")
        free = FLOOR - 50 * 10**9
    elif not DRY:
        smtp().quit()  # mail works before anything goes: cole hears of every deletion
        act("forget", [])
    lines = []

    def note(line):
        lines.append(line)
        if unsent:
            with unsent.open("a") as f:
                f.write(line + "\n")

    prune(units, everything, free, staging_names(), torrents(), arr_files(), act, note)
    if lines and not DRY:
        mail(lines, f"/HDD4TB had {free / 1e9:.0f} GB free, now about {free_space() / 1e9:.0f} GB. Deleted, least recently active first:")
        unsent.unlink()
    return False


def self_test():
    global LIBRARIES, STAGING, DRY
    DRY = True  # act() is only ever run on the forget step below
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        tv = tmp / "TV"
        LIBRARIES, STAGING = [tv, tmp / "Movies"], [tv / ".sonarr"]

        def mk(rel, size=10):
            p = tmp / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(b"x" * size)
            return p

        # titles: a show's activity is its latest; never played ages from arrival (ctime, or DateCreated if later)
        now = datetime(2026, 12, 28, tzinfo=timezone.utc)
        ep = lambda s, n, created, played=None, sid="a": {  # noqa: E731
            "Id": f"{sid}{s}{n}", "Type": "Episode", "SeriesId": sid, "SeriesName": sid, "ParentIndexNumber": s,
            "paths": [f"/media/tv/{sid}/Season {s}/{sid} {s}x{n:02d}.mkv"], "DateCreated": created, "played": played}
        items = [
            ep(1, 1, "2020-01-01T00:00:00.0000000Z"), ep(2, 1, "2020-02-01T00:00:00Z", "2026-12-20T00:00:00Z"),  # a: watched last week
            ep(1, 1, "2021-01-01T00:00:00Z", sid="b"), ep(2, 1, "2019-01-01T00:00:00Z", "2022-01-01T00:00:00Z", sid="b"),
            {"Id": "m", "Type": "Movie", "Name": "M", "ProductionYear": 1999, "paths": ["/media/movies/M (1999)/M (1999).mkv", "/media/movies/M (1999)/M (1999) - 4K.mkv"], "DateCreated": "2018-05-01T00:00:00Z", "played": None},
            {"Id": "n", "Type": "Movie", "Name": "N", "paths": ["/media/movies/N.mkv"], "DateCreated": None, "played": None},  # no date: new
            {"Id": "r", "Type": "Movie", "Name": "R", "paths": ["/media/movies/R.mkv"], "DateCreated": "2010-01-01T00:00:00Z", "played": None},  # a rar's old mtime, arrived yesterday
            {"Id": "g", "Type": "Movie", "Name": "G", "paths": ["/media/movies/G.mkv"], "DateCreated": "2010-01-01T00:00:00Z", "played": None},  # gone from disk
            ep(1, 2, "2017-01-01T00:00:00Z", sid="v") | {"paths": [None]},  # virtual
            {"Id": "k", "Type": "Movie", "Name": "K", "paths": ["/media/movies/Other/Fly Away Home (1996).mp4"], "DateCreated": "2001-01-01T00:00:00Z", "played": None},  # KEEP
        ]
        arrival = defaultdict(lambda: datetime(2015, 1, 1, tzinfo=timezone.utc), {Path("/HDD4TB/Movies/R.mkv"): now - timedelta(days=1), Path("/HDD4TB/Movies/G.mkv"): None})
        units, everything = titles(items, now, arrival.__getitem__)
        born = arrived(tmp)  # the real one: a new file's birth (or EPOCH where the filesystem keeps none); gone is None
        assert arrived(tmp / "nope") is None and (born == EPOCH or abs(born - datetime.now(timezone.utc)) < timedelta(hours=1)), born
        assert [u["name"] for u in units] == ["M (1999)", "b season 1", "b season 2"], [u["name"] for u in units]
        assert units[1]["active"] == datetime(2022, 1, 1, tzinfo=timezone.utc) and len(units[0]["paths"]) == 2 and len(everything) == 10

        # plan: an old copy frees its size; an import (library, staging, torrent) only with its torrent
        old = mk("TV/Old/Season 1/Old 1x01.mkv", 100)
        lib = mk("TV/New/Season 1/New 1x01.mkv", 200)
        tor = tmp / "TV/.torrents/New.S01E01/New.S01E01.mkv"
        nfo = mk("TV/.torrents/New.S01E01/New.S01E01.nfo", 1)
        stg = tv / ".sonarr/New/New.S01E01.mkv"
        for p in (tor, stg):
            p.parent.mkdir(parents=True, exist_ok=True)
            os.link(lib, p)
        tors = {"h1": {"name": "New.S01E01", "seeding_time": 30 * 86400, "ratio": 0.2, "files": [tor, nfo]}}
        staged = staging_names()
        assert plan([old], staged, tors) == ([old], [], [], 100)
        assert plan([lib], staged, tors) == ([lib], ["h1"], [stg], 201)
        tors["h1"]["seeding_time"] = 86400  # not seeded long enough: keep it all
        assert plan([lib, old], staged, tors) == ([old], [], [], 100)
        tors["h1"]["ratio"] = 1.0
        assert plan([lib], staged, tors)[1] == ["h1"]
        # a season pack goes only with all of its episodes
        lib2 = mk("TV/New/Season 1/New 1x02.mkv", 300)
        tor2 = tor.parent / "New.S01E02.mkv"
        os.link(lib2, tor2)
        tors["h1"]["files"].append(tor2)
        assert plan([lib], staged, tors) == ([], [], [], 0)
        assert plan([lib, lib2], staged, tors) == ([lib, lib2], ["h1"], [stg], 501)
        tors["x"] = {"name": "cross-seed", "seeding_time": 0, "ratio": 0, "files": [tor]}  # shares a file: neither goes
        assert plan([lib, lib2], staged, tors) == ([], [], [], 0)
        del tors["x"]
        extra = tmp / "elsewhere.mkv"  # linked from somewhere unknown: never freed
        os.link(old, extra)
        assert plan([old], staging_names(), tors) == ([], [], [], 0)
        extra.unlink()

        # prune: unmonitor, the torrent, staging through Sonarr, the done list, sidecars, the videos, emptied folders
        mk("TV/New/Season 1/New 1x01.nfo")
        mk("TV/New/Season 1/New 1x01-thumb.jpg")
        mk("TV/New/Season 1/New 1x01.trickplay/320 - 10x10/0.jpg")
        mk("TV/New/Season 1/New 1x010 - Other.nfo")  # another episode's: stays
        mk("TV/New/Season 1/season.nfo")
        mk("TV/New/tvshow.nfo")
        steps, report = [], []
        record = lambda w, a: steps.append((w, a))  # noqa: E731
        unit = {"name": "New season 1", "active": EPOCH, "paths": {lib, lib2}}
        prune([unit], {lib, lib2, old}, FLOOR - 400, staging_names(), tors, {stg: (SONARR, 7, [70])}, record, report.append)
        assert report == ["New season 1: 0.0 GB, last active 0001-01-01"], report
        assert steps == [
            ("unmonitor", (SONARR, [70])), ("torrent", "h1"), ("delete files", (SONARR, [7])), ("forget", [stg]),
            ("remove", tv / "New/Season 1/New 1x01-thumb.jpg"), ("remove", tv / "New/Season 1/New 1x01.nfo"),
            ("remove", tv / "New/Season 1/New 1x01.trickplay"), ("unlink", lib), ("unlink", lib2),
            ("remove", tv / "New"),
        ], steps
        # an old copy goes; its season keeps another episode (on disk, or one Jellyfin lists), so stays
        old2 = mk("TV/Old/Season 1/Old 1x02.mkv")
        steps.clear()
        prune([unit | {"paths": {old}}], {old, old2}, FLOOR - 1, staging_names(), {}, {}, record, report.append)
        assert steps == [("unlink", old)], steps
        old2.unlink()
        steps.clear()
        prune([unit | {"paths": {old}}], {old, tv / "Old/Season 1/Old 1x03.strm"}, FLOOR - 1, staging_names(), {}, {}, record, report.append)
        assert steps == [("unlink", old)], steps
        steps.clear()  # the last one: its show folder goes, never the library
        prune([unit | {"paths": {old}}], {old}, FLOOR - 1, staging_names(), {}, {}, record, report.append)
        assert steps == [("unlink", old), ("remove", tv / "Old")], steps
        # a subtitle two videos claim stays with the one that stays
        mp4, mkv, srt = mk("Movies/D (2021).mp4"), mk("Movies/D (2021).mkv"), mk("Movies/D (2021).srt")
        assert sidecars(mp4, {mp4}) == [] and sidecars(mp4, {mp4, mkv}) == [srt]
        # stops at FLOOR; a title that would free nothing is kept, and later ones still go
        steps.clear()
        report.clear()
        prune([unit], set(), FLOOR, {}, {}, {}, record, report.append)
        assert steps == [] and report == []
        tors["h1"].update(seeding_time=0, ratio=0)
        prune([unit, unit | {"name": "Old", "paths": {old}}], {old}, FLOOR - 1, staging_names(), tors, {}, record, report.append)
        assert report == ["Old: 0.0 GB, last active 0001-01-01"] and ("unlink", lib) not in steps, (report, steps)
        # a staging file Sonarr doesn't know is unlinked; the done list loses exactly the deleted staging paths
        steps.clear()
        tors["h1"].update(seeding_time=30 * 86400)
        prune([unit], {lib, lib2}, FLOOR - 1, staging_names(), tors, {}, record, report.append)
        assert ("unlink", stg) in steps and ("forget", [stg]) in steps, steps
        done = mk("done.txt")
        done.write_text(f"/watch/x.mkv\n{stg}\n{stg}.other\n{tv}/.sonarr/gone.mkv\n/watch/gone.mkv\n")
        mk(f"{stg.relative_to(tmp)}.other")
        DRY, os.environ["DONE_LIST"] = False, str(done)
        try:
            act("forget", [stg])
        finally:
            DRY = True
        assert done.read_text() == f"/watch/x.mkv\n{stg}.other\n/watch/gone.mkv\n", done.read_text()
    print("self-test passed")


if __name__ == "__main__":
    sys.exit(self_test() if "--self-test" in sys.argv else main())
