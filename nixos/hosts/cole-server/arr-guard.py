"""Sonarr and Radarr may only monitor what was requested in Ombi or Seerr.

Each run unmonitors every Sonarr episode and Radarr movie that no (non-denied)
Ombi or Seerr request asked for (Ombi asks for episodes, Seerr for whole
seasons), every Sonarr season with no requested episode (episodes added to it
later would be monitored and searched at once), and turns Sonarr's "monitor new
seasons" off: Ombi and Seerr leave it at "all", so a requested show would grab
every later season. It never monitors, searches or deletes anything. Then it lists settings that would
let downloads outgrow the requests, and exits 1 if there are any.

arr-guard [--dry-run | --self-test]"""

import json
import os
import sys
import urllib.request

DRY = "--dry-run" in sys.argv
SONARR, RADARR, OMBI, SEERR = "http://127.0.0.1:8989/api/v3", "http://127.0.0.1:7878/api/v3", "http://127.0.0.1:5000/api/v1", "http://127.0.0.1:5055/api/v1"
KEYS = {SONARR: ("SONARR_API_KEY", "X-Api-Key"), RADARR: ("RADARR_API_KEY", "X-Api-Key"), OMBI: ("OMBI_API_KEY", "ApiKey"), SEERR: ("SEERR_API_KEY", "X-Api-Key")}
MIN_FREE_MB = 150_000  # Sonarr/Radarr refuse grabs that would leave less free on /HDD4TB
CLEAN_MB = 300_000  # media-prune frees space below this, so grabs must still run there
MAX_SIZE_MB = 60_000  # and any single release bigger than this


def api(base, path, body=None, method="PUT"):
    env, header = KEYS[base]
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(base + path, data, {header: os.environ[env], "Content-Type": "application/json"}, method="GET" if body is None else method)
    with urllib.request.urlopen(req, timeout=60) as r:  # keys go in headers: errors never show them
        return json.load(r) if body is None else None


def requested(tv, movies):
    """Ombi's non-denied requests: {tvdbId: {(season, episode)}} and {tmdbId}."""
    eps = {}
    for r in tv:
        for c in r["childRequests"]:
            if not c.get("denied"):
                for s in c["seasonRequests"]:
                    eps.setdefault(r["tvDbId"], set()).update((s["seasonNumber"], e["episodeNumber"]) for e in s["episodes"])
    return eps, {m["theMovieDbId"] for m in movies if not m.get("denied")}


def seerr_requested(reqs):
    """Seerr's non-declined requests: {key: {season}} and {tmdbId}. A show's key is
    ("tvdb", id) and, once Seerr has added it to Sonarr, ("sonarr", series id):
    Seerr sends Sonarr the TVDB id TMDB has at approval, which media.tvdbId (taken
    at request time) can lack or contradict for a brand-new show."""
    seasons, movies = {}, set()
    for r in reqs:
        if r["status"] == 3:  # declined; the rest (pending, approved, failed, completed) count
            continue
        m = r["media"]
        if r["type"] == "movie":
            movies.add(m["tmdbId"])
            continue
        for key in (("tvdb", m.get("tvdbId")), ("sonarr", m.get("externalServiceId"))):
            if key[1]:
                seasons.setdefault(key, set()).update(s["seasonNumber"] for s in r["seasons"])
    return seasons, movies


def seerr_seasons(s, seasons):
    """The seasons of Sonarr series s that Seerr requests asked for."""
    return seasons.get(("tvdb", s["tvdbId"]), set()) | seasons.get(("sonarr", s["id"]), set())


def strays(series, episodes, eps, seasons):
    """Monitored Sonarr episodes nobody requested; episodes is {seriesId: [episode]}."""
    return [
        (s, e)
        for s in series
        for e in episodes[s["id"]]
        if e["monitored"] and (e["seasonNumber"], e["episodeNumber"]) not in eps.get(s["tvdbId"], ()) and e["seasonNumber"] not in seerr_seasons(s, seasons)
    ]


def stray_seasons(series, eps, seasons):
    """Monitored Sonarr seasons without a requested episode. Seasons that hold one
    stay monitored: Ombi re-monitoring a season unmonitors all its episodes."""
    return [
        (s, n["seasonNumber"])
        for s in series
        for n in s["seasons"]
        if n["monitored"] and all(k != n["seasonNumber"] for k, _ in eps.get(s["tvdbId"], ())) and n["seasonNumber"] not in seerr_seasons(s, seasons)
    ]


def seasonpass(stray_s):
    """Sonarr's /seasonpass body unmonitoring stray_s: each series once (Sonarr
    answers 500 when an id repeats, as it would for two stray seasons of a show)."""
    by = {}
    for s, n in stray_s:
        by.setdefault(s["id"], []).append({"seasonNumber": n, "monitored": False})
    return {"series": [{"id": i, "seasons": v} for i, v in by.items()]}


def problems(app, base):
    """Settings that would let Sonarr/Radarr download more, or more often, than asked."""
    mm = api(base, "/config/mediamanagement")
    # Sonarr 5 checks grabs apart from imports (hardlinks, which free space can't
    # block usefully: the download already took it); Radarr 7's one flag skips both
    skip_grab_check = mm.get("skipFreeSpaceCheckWhenGrabbing", mm["skipFreeSpaceCheckWhenImporting"])
    checks = {
        f"Minimum Free Space not {MIN_FREE_MB}..{CLEAN_MB} MB, or its grab check skipped": not MIN_FREE_MB <= mm["minimumFreeSpaceWhenImporting"] < CLEAN_MB or skip_grab_check,
        "hardlinks off (every import is a full copy)": not mm["copyUsingHardlinks"],
        "propers/repacks replace existing files": mm["downloadPropersAndRepacks"] == "preferAndUpgrade",
        f"indexer Maximum Size not 1..{MAX_SIZE_MB} MB": not 0 < api(base, "/config/indexer")["maximumSize"] <= MAX_SIZE_MB,
    }
    bad = [msg for msg, failed in checks.items() if failed]
    bad += [f"quality profile {p['name']} allows upgrades" for p in api(base, "/qualityprofile") if p["upgradeAllowed"]]
    bad += [f"download client {c['name']} removes completed torrents" for c in api(base, "/downloadclient") if c["removeCompletedDownloads"]]
    # seedRatio, seedTime, seasonPackSeedTime: what Prowlarr's Full Sync copies from its indexers.
    # Selects are skipped: Sonarr 5's seasonPackSeedGoal dropdown always has a value and limits nothing.
    bad += [f"indexer {i['name']} stops seeding ({f['name']})" for i in api(base, "/indexer") for f in i["fields"] if f["name"].startswith("seedCriteria.") and f.get("type") != "select" and f.get("value") is not None]  # 0 stops at once
    bad += [f"import list {x['name']}" for x in api(base, "/importlist")]
    if base == RADARR:
        bad += [f"collection {c['title']} monitored (adds its movies)" for c in api(base, "/collection") if c["monitored"]]
    return [f"[SETTING] {app}: {b}" for b in bad]


def main():
    series = api(SONARR, "/series")
    episodes = {s["id"]: api(SONARR, f"/episode?seriesId={s['id']}") for s in series}
    radarr = api(RADARR, "/movie")
    # Ombi and Seerr after Sonarr/Radarr: they save a request before monitoring it there, so
    # a request made during this run can't look unrequested. Either down: exit before changing anything.
    # Ombi stays for the requests made there: Seerr can't import them
    eps, movie_ids = requested(api(OMBI, "/Request/tv"), api(OMBI, "/Request/movie"))
    # every request, one page: no paging to skip one deleted mid-run (default filter: all but blocklisted)
    seasons, seerr_movies = seerr_requested(api(SEERR, "/request?take=1000000")["results"])
    movie_ids |= seerr_movies
    new_seasons = [s for s in series if s["monitorNewItems"] != "none"]
    for s in new_seasons:
        print(f"[NEW SEASONS OFF] {s['title']}")
    stray_s = stray_seasons(series, eps, seasons)
    for s, n in stray_s:
        print(f"[UNMONITOR] {s['title']} season {n}")
    stray = strays(series, episodes, eps, seasons)
    for s, e in stray:
        print(f"[UNMONITOR] {s['title']} S{e['seasonNumber']:02d}E{e['episodeNumber']:02d}")
    movies = [m for m in radarr if m["monitored"] and m["tmdbId"] not in movie_ids]
    for m in movies:
        print(f"[UNMONITOR] {m['title']} ({m['year']})")
    if not DRY:
        if new_seasons:
            api(SONARR, "/series/editor", {"seriesIds": [s["id"] for s in new_seasons], "monitorNewItems": "none"})
        if stray_s:  # no monitoringOptions: only the season flags change, not its episodes
            api(SONARR, "/seasonpass", seasonpass(stray_s), "POST")
        if stray:
            api(SONARR, "/episode/monitor", {"episodeIds": [e["id"] for _, e in stray], "monitored": False})
        if movies:
            api(RADARR, "/movie/editor", {"movieIds": [m["id"] for m in movies], "monitored": False})
    bad = problems("Sonarr", SONARR) + problems("Radarr", RADARR)
    auth = api(OMBI, "/Settings/authentication")
    if auth["allowNoPassword"] or auth["enableHeaderAuth"]:  # Ombi faces the internet: anyone would get in
        bad.append("[SETTING] Ombi: login without a password, or header auth, is on")
    for b in bad:
        print(b)
    return bool(bad)


def self_test():
    tv = [{"tvDbId": 1, "childRequests": [
        {"denied": None, "seasonRequests": [{"seasonNumber": 2, "episodes": [{"episodeNumber": 1}, {"episodeNumber": 2}]}]},
        {"denied": True, "seasonRequests": [{"seasonNumber": 3, "episodes": [{"episodeNumber": 1}]}]},
    ]}]
    eps, movie_ids = requested(tv, [{"theMovieDbId": 7, "denied": False}, {"theMovieDbId": 8, "denied": True}])
    assert eps == {1: {(2, 1), (2, 2)}} and movie_ids == {7}
    ep = lambda i, s, e, mon=True: {"id": i, "seasonNumber": s, "episodeNumber": e, "monitored": mon}  # noqa: E731
    season = lambda n, mon=True: {"seasonNumber": n, "monitored": mon}  # noqa: E731
    series = [{"id": 10, "tvdbId": 1, "seasons": [season(2), season(3), season(4, False)]}, {"id": 11, "tvdbId": 2, "seasons": [season(1)]}]
    episodes = {10: [ep(1, 2, 1), ep(2, 2, 3), ep(3, 3, 1), ep(4, 1, 1, False)], 11: [ep(5, 1, 1)]}
    # requested stays; unrequested, denied and never-requested shows go; unmonitored ones are left alone
    assert [e["id"] for _, e in strays(series, episodes, eps, {})] == [2, 3, 5]
    # a season holding a request stays monitored; unrequested ones go, unmonitored ones are left alone
    assert [(s["id"], n) for s, n in stray_seasons(series, eps, {})] == [(10, 3), (11, 1)]
    assert seasonpass(stray_seasons(series, {}, {})) == {"series": [{"id": 10, "seasons": [{"seasonNumber": 2, "monitored": False}, {"seasonNumber": 3, "monitored": False}]}, {"id": 11, "seasons": [{"seasonNumber": 1, "monitored": False}]}]}
    # Seerr: declined requests don't count; a show matches by TVDB id or by the Sonarr id Seerr recorded
    media = lambda tmdb, tvdb=None, sonarr=None: {"tmdbId": tmdb, "tvdbId": tvdb, "externalServiceId": sonarr}  # noqa: E731
    seasons, movies = seerr_requested([
        {"status": 2, "type": "tv", "media": media(50, tvdb=1), "seasons": [{"seasonNumber": 3}]},
        {"status": 5, "type": "tv", "media": media(51, sonarr=11), "seasons": [{"seasonNumber": 1}]},  # no TVDB id at request time
        {"status": 3, "type": "tv", "media": media(50, tvdb=1), "seasons": [{"seasonNumber": 4}]},
        {"status": 1, "type": "movie", "media": media(9), "seasons": []},
        {"status": 3, "type": "movie", "media": media(10), "seasons": []},
    ])
    assert seasons == {("tvdb", 1): {3}, ("sonarr", 11): {1}} and movies == {9}
    # with Ombi's S2E1-2 and Seerr's S3 and show 11's S1, only S2E3 is unrequested
    assert [e["id"] for _, e in strays(series, episodes, eps, seasons)] == [2]
    assert stray_seasons(series, eps, seasons) == []
    print("self-test passed")


if __name__ == "__main__":
    sys.exit(self_test() if "--self-test" in sys.argv else main())
