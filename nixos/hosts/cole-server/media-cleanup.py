"""While /HDD4TB has under 300 GB free, delete the oldest requested downloads that
have seeded 14 days and that everyone who requested them has watched.

A download is a torrent in Sonarr's or Radarr's qBittorrent category. Each of its
videos is one file under three names (hardlinks): the seeding copy in .torrents,
Sonarr/Radarr's in .sonarr/.radarr, media-sort's in the library. Space only comes
back when every name goes, so a torrent is taken only when each of its videos has
all its names under /HDD4TB/TV or /HDD4TB/Movies, exactly one in .torrents, and
one in the library that Jellyfin has as played for every user whose non-denied
Ombi or Seerr request covers the movie, or the episode's season. A requester it
can't find in Jellyfin keeps the file. Sonarr/Radarr unmonitor first (a missing
file of a monitored episode gets searched again), then the library and staging
names go, then qBittorrent removes the torrent and its copy. Sonarr/Radarr see
the files gone at their next refresh. Exits 1 while it can't reach 300 GB free.

Never touched: the library media-sort copied in from elsewhere (one name, no
torrent), torrents of packed releases (no video in the torrent), anything
unwatched, unrequested or seeded under 14 days.

media-cleanup [--dry-run | --self-test]    (--dry-run lists every candidate, in order, whatever is free)"""

import json
import os
import sys
import tempfile
import urllib.parse
import urllib.request
from pathlib import Path

DRY = "--dry-run" in sys.argv
SONARR, RADARR, OMBI, SEERR, JELLYFIN = "http://127.0.0.1:8989/api/v3", "http://127.0.0.1:7878/api/v3", "http://127.0.0.1:5000/api/v1", "http://127.0.0.1:5055/api/v1", "http://127.0.0.1:8096"
QBT = "http://192.168.69.5:8085/api/v2"  # qBittorrent skips its login for the LAN subnet, not for 127.0.0.1
KEYS = {SONARR: ("SONARR_API_KEY", "X-Api-Key"), RADARR: ("RADARR_API_KEY", "X-Api-Key"), OMBI: ("OMBI_API_KEY", "ApiKey"), SEERR: ("SEERR_API_KEY", "X-Api-Key"), JELLYFIN: ("JELLYFIN_API_KEY", "Authorization")}
TARGET = 300 * 10**9  # bytes to keep free on /HDD4TB; Sonarr/Radarr stop importing far below (20 GB)
SEED = 14 * 86400  # seconds seeded first: IPTorrents' and TorrentLeech's hit-and-run minimums are 14 days or less
VIDEO = {".mkv", ".mp4", ".avi", ".m4v", ".ts", ".wmv"}
SUBS = {".srt", ".ass", ".ssa"}  # media-sort puts a video's subtitle next to it as <stem><ext>
MIN_SIZE = 50 * 2**20  # smaller videos are samples
LIBS = (Path("/HDD4TB/TV"), Path("/HDD4TB/Movies"))
# the libraries as qBittorrent and Sonarr/Radarr (/tv, /movies) and Jellyfin (/media/...) see them
ROOTS = {"/tv": LIBS[0], "/movies": LIBS[1], "/media/tv": LIBS[0], "/media/movies": LIBS[1]}
STAGING = {".torrents", ".sonarr", ".radarr"}


def api(base, path, body=None, method="PUT"):
    env, header = KEYS[base]
    key = os.environ[env]
    data = None if body is None else json.dumps(body).encode()
    headers = {header: f'MediaBrowser Token="{key}"' if base == JELLYFIN else key, "Content-Type": "application/json"}
    req = urllib.request.Request(base + path, data, headers, method="GET" if body is None else method)
    with urllib.request.urlopen(req, timeout=120) as r:  # keys go in headers: errors never show them
        return json.load(r) if body is None else None


def qbt(path, form=None):
    data = None if form is None else urllib.parse.urlencode(form).encode()  # a form makes it a POST
    with urllib.request.urlopen(urllib.request.Request(QBT + path, data), timeout=120) as r:
        return json.load(r) if form is None else None


def host(path):
    """A path as qBittorrent, Sonarr, Radarr or Jellyfin gives it, on this host; None outside the libraries."""
    for prefix, root in ROOTS.items():
        if path.startswith(prefix + "/"):
            return root / path[len(prefix) + 1:]
    return None


def norm(uid):
    return uid.replace("-", "").lower() if uid else None


def asks(ombi_tv, ombi_movies, seerr, users):
    """Every non-denied request as (type, tvdbId, tmdbId, seasons, Jellyfin user id or None).
    users: {lower-case Jellyfin name: id}, for Ombi's local users and Seerr's without a Jellyfin id."""

    def who(uid, name):
        return norm(uid) if uid else users.get((name or "").lower())

    out = []
    for r in ombi_tv:
        for c in r["childRequests"]:
            u = c.get("requestedUser") or {}
            if not c.get("denied"):
                out.append(("tv", r["tvDbId"], r.get("externalProviderId") or None, {s["seasonNumber"] for s in c["seasonRequests"]}, who(u.get("providerUserId"), u.get("userName"))))
    for m in ombi_movies:
        u = m.get("requestedUser") or {}
        if not m.get("denied"):
            out.append(("movie", None, m["theMovieDbId"], set(), who(u.get("providerUserId"), u.get("userName"))))
    for r in seerr:
        u = r.get("requestedBy") or {}
        if r["status"] != 3:  # declined
            out.append((r["type"], r["media"].get("tvdbId"), r["media"]["tmdbId"], {s["seasonNumber"] for s in r["seasons"]}, who(u.get("jellyfinUserId"), u.get("jellyfinUsername"))))
    return out


def requesters(item, series, asked):
    """Jellyfin ids (None for one not found) of whoever requested item's movie, or its episode's season.
    series: {Jellyfin series id: its ProviderIds}."""
    if item["Type"] == "Movie":
        tmdb = (item.get("ProviderIds") or {}).get("Tmdb")
        return {u for t, _, tm, _, u in asked if t == "movie" and str(tm) == tmdb}
    ids = series.get(item.get("SeriesId"), {})
    return {u for t, tv, tm, seasons, u in asked if t == "tv" and item.get("ParentIndexNumber") in seasons and (str(tv) == ids.get("Tvdb") or str(tm) == ids.get("Tmdb"))}


def freed(names, ino, nlink, watched):
    """Whether deleting this video's names frees it: all nlink known, one the
    seeding copy (a second torrent would keep it), and a library one, watched."""
    ns = names.get(ino, [])
    lib = [p for p in ns if not STAGING & set(p.parts)]
    return len(ns) == nlink and sum(".torrents" in p.parts for p in ns) == 1 and bool(lib) and all(map(watched, lib))


def pick(torrents, names, watched):
    """The torrents whose deletion frees all their videos, oldest download first."""
    return [t for t in sorted(torrents, key=lambda t: t["completion_on"]) if t["videos"] and all(freed(names, i, n, watched) for i, n in t["videos"])]


def links():
    """{inode: [path]} of every file under the libraries with more than one name."""
    names = {}
    for lib in LIBS:
        for d, _, files in os.walk(lib):
            for f in files:
                p = Path(d, f)
                st = p.lstat()
                if st.st_nlink > 1:
                    names.setdefault(st.st_ino, []).append(p)
    return names


def prune(d):
    """Remove library dir d and its parents while empty, up to the library roots."""
    while d not in LIBS and d.parent != d and not any(d.iterdir()):
        d.rmdir()
        d = d.parent


def forget(staged, done):
    """Take deleted staging paths off media-sort's done list: the same release,
    requested and imported again, lands on the same path and must be sorted again."""
    gone = {str(p) for p in staged}
    lines = done.read_text().splitlines(keepends=True)
    keep = [x for x in lines if x.rstrip("\n") not in gone]
    if len(keep) != len(lines):
        done.write_text("".join(keep))  # in place: its dir isn't writable here; an append lost meanwhile is only sorted again


def delete(t, names, sonarr, radarr):
    paths = [p for i, _ in t["videos"] for p in names[i]]
    staged = [p for p in paths if {".sonarr", ".radarr"} & set(p.parts)]
    if any(p not in sonarr and p not in radarr for p in staged):
        print(f"[SKIP] {t['name']}: Sonarr/Radarr don't list all its imports")
        return False
    print(f"[DELETE] {t['name']} ({t['size'] / 1e9:.1f} GB)")
    for p in paths:
        if not STAGING & set(p.parts):
            print(f"  {p}")
    if DRY:
        return True
    eps = [e for p in staged for e in sonarr.get(p, ())]
    movies = [radarr[p] for p in staged if p in radarr]
    if eps:
        api(SONARR, "/episode/monitor", {"episodeIds": eps, "monitored": False})
    if movies:
        api(RADARR, "/movie/editor", {"movieIds": movies, "monitored": False})
    # qBittorrent first: should it fail, nothing is unlinked yet and the next run
    # retries (after the unlinks its copy would have one name left: never picked again)
    qbt("/torrents/delete", {"hashes": t["hash"], "deleteFiles": "true"})
    for p in paths:
        if ".torrents" not in p.parts:  # qBittorrent removed that one
            for x in [p] + [p.with_suffix(s) for s in SUBS]:
                x.unlink(missing_ok=True)
    forget(staged, Path(os.environ["DONE_LIST"]))
    for p in paths:
        if not STAGING & set(p.parts):
            prune(p.parent)
    return True


def main():
    missing = [env for env, _ in KEYS.values() if env not in os.environ]
    if missing:
        print(f"[SETTING] no {', '.join(missing)} in the environment file")
        return 1
    st = os.statvfs(LIBS[0])
    need = TARGET - st.f_bavail * st.f_frsize
    print(f"[FREE] {st.f_bavail * st.f_frsize / 1e9:.0f} GB, keeping {TARGET / 1e9:.0f} GB")
    if need <= 0 and not DRY:
        return 0
    torrents = []
    for t in qbt("/torrents/info"):
        if t["category"] in ("tv-sonarr", "movies-radarr") and t["progress"] == 1 and t["seeding_time"] >= SEED:
            try:
                files = [host(t["save_path"]) / f["name"] for f in qbt(f"/torrents/files?hash={t['hash']}") if f["priority"] and f["size"] >= MIN_SIZE and Path(f["name"]).suffix.lower() in VIDEO]
                t["videos"] = [(s.st_ino, s.st_nlink) for s in map(os.lstat, files)]
            except (FileNotFoundError, TypeError):  # a file gone, or a save path outside the libraries
                continue
            torrents.append(t)
    names = links()
    users = {u["Name"].lower(): norm(u["Id"]) for u in api(JELLYFIN, "/Users")}
    asked = asks(api(OMBI, "/Request/tv"), api(OMBI, "/Request/movie"), api(SEERR, "/request?take=1000000")["results"], users)
    played, items, series = {}, {}, {}
    for uid in set(users.values()):
        q = f"/Items?userId={uid}&recursive=true&enableImages=false&enableUserData=false&fields=Path,ProviderIds"
        for it in api(JELLYFIN, q + "&isPlayed=true&includeItemTypes=Movie,Episode")["Items"]:
            p = host(it.get("Path") or "")
            if p:
                played.setdefault(uid, set()).add(p)
                items[p] = it
        series.update((s["Id"], s.get("ProviderIds") or {}) for s in api(JELLYFIN, q + "&includeItemTypes=Series")["Items"])

    def watched(p):
        who = requesters(items[p], series, asked) if p in items else set()
        return bool(who) and all(p in played.get(u, ()) for u in who)

    sonarr = {}  # staging path: [episode id]
    for s in api(SONARR, "/series"):
        files = {f["id"]: host(f["path"]) for f in api(SONARR, f"/episodefile?seriesId={s['id']}")}
        for e in api(SONARR, f"/episode?seriesId={s['id']}"):
            if e.get("episodeFileId") in files:
                sonarr.setdefault(files[e["episodeFileId"]], []).append(e["id"])
    radarr = {host(m["movieFile"]["path"]): m["id"] for m in api(RADARR, "/movie") if m.get("movieFile")}
    deleted = False
    for t in pick(torrents, names, watched):
        if need <= 0 and not DRY:
            break
        if delete(t, names, sonarr, radarr):
            deleted, need = True, need - t["size"]
    if deleted and not DRY:
        api(JELLYFIN, "/Library/Refresh", {}, "POST")
    if need > 0:
        print(f"[STILL LOW] {need / 1e9:.0f} GB short: nothing else is requested, watched by its requesters and seeded {SEED // 86400} days")
        return 1
    return 0


def self_test():
    assert host("/tv/.torrents/x/a.mkv") == Path("/HDD4TB/TV/.torrents/x/a.mkv") and host("/media/movies/M (1)/M (1).mkv") == Path("/HDD4TB/Movies/M (1)/M (1).mkv")
    assert host("/data/x.mkv") is None and host("/television/x") is None
    users = {"karen": "aa", "cole": "bb"}
    asked = asks(
        [{"tvDbId": 1, "childRequests": [
            {"denied": None, "requestedUser": {"providerUserId": "AA-01", "userName": "Karen"}, "seasonRequests": [{"seasonNumber": 2}]},
            {"denied": True, "requestedUser": {"providerUserId": None, "userName": "cole"}, "seasonRequests": [{"seasonNumber": 3}]},
        ]}],
        [{"theMovieDbId": 7, "denied": False, "requestedUser": {"providerUserId": None, "userName": "Cole"}}, {"theMovieDbId": 8, "denied": False, "requestedUser": None}],
        [{"status": 2, "type": "tv", "media": {"tmdbId": 50, "tvdbId": None}, "seasons": [{"seasonNumber": 1}], "requestedBy": {"jellyfinUserId": "bb"}},
         {"status": 3, "type": "movie", "media": {"tmdbId": 9}, "seasons": [], "requestedBy": {"jellyfinUserId": "aa"}}],
        users,
    )
    # denied/declined go; Ombi's Jellyfin users by id, local ones by name; a requester nobody knows is None
    assert asked == [("tv", 1, None, {2}, "aa01"), ("movie", None, 7, set(), "bb"), ("movie", None, 8, set(), None), ("tv", None, 50, {1}, "bb")]
    series = {"s1": {"Tvdb": "1"}, "s2": {"Tmdb": "50"}}
    ep = lambda sid, season: {"Type": "Episode", "SeriesId": sid, "ParentIndexNumber": season}  # noqa: E731
    assert requesters(ep("s1", 2), series, asked) == {"aa01"} and requesters(ep("s1", 1), series, asked) == set()
    assert requesters(ep("s2", 1), series, asked) == {"bb"}  # Seerr's show had no TVDB id: matched by TMDB
    assert requesters({"Type": "Movie", "ProviderIds": {"Tmdb": "8"}}, series, asked) == {None}
    T, S, L = Path("/HDD4TB/TV/.torrents/r"), Path("/HDD4TB/TV/.sonarr/Show"), Path("/HDD4TB/TV/Show/Season 1")
    names = {
        1: [T / "e1.mkv", S / "e1.mkv", L / "Show 1x01.mkv"],
        2: [T / "e2.mkv", S / "e2.mkv", L / "Show 1x02.mkv"],
        3: [T / "e3.mkv", S / "e3.mkv"],  # media-sort never placed it
        4: [T / "e4.mkv", L / "Show 1x04.mkv", Path("/HDD4TB/TV/.torrents/other/e4.mkv")],  # seeded by two torrents
    }
    watched = {L / "Show 1x01.mkv", L / "Show 1x02.mkv", L / "Show 1x04.mkv"}.__contains__
    tor = lambda h, when, *videos: {"hash": h, "completion_on": when, "size": 1, "videos": list(videos)}  # noqa: E731
    torrents = [tor("new", 20, (2, 3)), tor("old", 10, (1, 3)), tor("unknown-link", 5, (1, 4)), tor("unsorted", 1, (3, 2)), tor("twice", 2, (4, 3)), tor("empty", 0)]
    # all names known, one seeding copy, a watched library name; oldest first
    assert [t["hash"] for t in pick(torrents, names, watched)] == ["old", "new"]
    assert pick([tor("unwatched", 1, (1, 3))], names, lambda p: False) == []
    # Ombi's TV request carries the show's TMDB id too: matched when Jellyfin's series has no TVDB id
    asked = asks([{"tvDbId": 0, "externalProviderId": 60, "childRequests": [{"requestedUser": {"providerUserId": "aa"}, "seasonRequests": [{"seasonNumber": 1}]}]}], [], [], users)
    assert requesters(ep("s3", 1), {"s3": {"Tmdb": "60"}}, asked) == {"aa"}
    with tempfile.TemporaryDirectory() as d:
        done = Path(d, "done")
        done.write_text(f"/watch/a.mkv\n{S / 'e1.mkv'}\n{S / 'e2.mkv'}\n")
        forget([S / "e1.mkv"], done)
        assert done.read_text() == f"/watch/a.mkv\n{S / 'e2.mkv'}\n"
    print("self-test passed")


if __name__ == "__main__":
    sys.exit(self_test() if "--self-test" in sys.argv else main())
