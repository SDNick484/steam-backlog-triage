#!/usr/bin/env python3
"""
steam_backlog_export.py - export your Steam library for the Backlog Triage dashboard.

What it collects for every game you own:
  * name, total playtime, Steam Deck playtime, last-played time   (Steam Web API)
  * playtime in the last two weeks, for the pace forecast         (Steam Web API)
  * Steam Deck compatibility: Verified / Playable / Unsupported     (Steam store)
  * HowLongToBeat main / main+extra / completionist hours           (optional, howlongtobeatpy)
  * genres, Metacritic score, release year, controller support     (optional, --details)
  * publishers and developers                                      (optional, --details)
  * Steam user-review summary (count, % positive, label)           (optional, --details)
  * store tags: the top 10 user tags (Soulslike, Metroidvania, ...) (optional, --details)
  * ProtonDB tier (native..borked, pending) and report count       (ProtonDB, no key)

Everything it looks up is cached in steam_backlog_cache.json, so the first run is the
slow one and later runs only fetch games that are new or whose cache entry has expired.
Ctrl-C is safe: progress is saved as it goes.

Requirements: Python 3.8+. Standard library only, plus `pip install howlongtobeatpy`
if you want HowLongToBeat times (the script skips them with a warning otherwise).

Usage:
  export STEAM_API_KEY=XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX   # https://steamcommunity.com/dev/apikey
  python3 steam_backlog_export.py --profile https://steamcommunity.com/id/yourname/
  python3 steam_backlog_export.py --steamid 7656119XXXXXXXXXX --details
  python3 steam_backlog_export.py --vanity yourname --skip-hltb

Your Steam profile's "Game details" privacy setting must be Public, or the Web API
returns an empty library.

Output: steam_backlog.json (load it into the dashboard with "Load export"). After every run it also writes
run_status.json beside it: when the run happened, when one last succeeded, how many failed in a row and which
stage failed. The dashboard's banner and its deep health check read that.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone

SCHEMA_VERSION = 2

# Overridable so the script can be tested against a local mock server.
API_BASE = os.environ.get("STEAM_API_BASE", "https://api.steampowered.com")
STORE_BASE = os.environ.get("STEAM_STORE_BASE", "https://store.steampowered.com")
PROTON_BASE = os.environ.get("PROTONDB_BASE", "https://www.protondb.com")

USER_AGENT = "steam-backlog-export/1.0 (+personal use)"

# Cache lifetimes, in days. Deck ratings change occasionally; HLTB times drift slowly.
TTL_DECK = 21
TTL_HLTB = 90
TTL_DETAILS = 90
TTL_PROTON = 7
TTL_REVIEWS = 30
TTL_TAGS = 30
TTL_TAGLIST = 30
REVIEWS_INTERVAL = 3.0  # seconds between review requests: keyless calls to the Web API share a low, undocumented limit
REVIEWS_MAX_FAILURES = 5  # failures in a row before the reviews step gives up for this run
HLTB_INTERVAL = 2.2  # seconds between HLTB searches: the site refuses more than about 30 a minute (429, then 403)
HLTB_REFUSED_WAIT = 65.0  # seconds to wait after a refused search: the limit resets within a minute
HLTB_MAX_FAILURES = 5  # games in a row that fail before the HLTB step gives up for this run
HLTB_NAMES_SINCE = 1798761600  # 2027-01-01: when hltb_queries() last changed; older empty answers are tried again
TAGS_MAX = 10  # user tags kept per game: Steam's own order, which is by vote weight
TAGS_BATCH = 50  # app ids per GetItems call (the store answers 200 and refuses 400)
TAGS_INTERVAL = 1.6  # seconds between tag requests, as for store details
TAGLIST_KEY = "all"  # the one entry of the "taglist" cache kind: tag id -> name for the whole catalog

# Every cache kind the exporter keeps. Loading ignores kinds not listed here.
CACHE_KINDS = ("deck", "hltb", "details", "proton", "reviews", "tags", "taglist")

PROTON_TIERS = {"native", "platinum", "gold", "silver", "bronze", "borked", "pending"}

DECK_LABELS = {0: "Unknown", 1: "Unsupported", 2: "Playable", 3: "Verified"}

# Steam store category ids that describe controller support.
CAT_FULL_CONTROLLER = 28
CAT_PARTIAL_CONTROLLER = 18


# --------------------------------------------------------------------------- HTTP

class RateLimiter:
    """Allow at most one request per `interval` seconds across all threads."""

    def __init__(self, interval: float):
        self.interval = interval
        self._lock = threading.Lock()
        self._next = 0.0

    def wait(self) -> None:
        with self._lock:
            now = time.monotonic()
            if now < self._next:
                time.sleep(self._next - now)
                now = time.monotonic()
            self._next = now + self.interval


def http_json(url: str, limiter: RateLimiter | None = None, retries: int = 4, keyless: bool = False):
    """GET a URL and parse JSON. Backs off on 429/5xx. Returns None on 4xx other than 429.

    `keyless` is for a call that sends no Steam key to api.steampowered.com. There a 401 or 403 is not a rejected
    key, so it must not end the export: it returns None like any other refused request. A 429 or 5xx that is
    still there after the last attempt also returns None instead of raising, so the caller counts it as one
    failed request."""
    delay = 5.0
    for attempt in range(retries + 1):
        if limiter:
            limiter.wait()
        req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, "Accept": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                body = resp.read()
                if not body:
                    return None
                return json.loads(body.decode("utf-8"))
        except urllib.error.HTTPError as e:
            if e.code == 429 or e.code >= 500:
                if attempt == retries:
                    if keyless:
                        log(f"  HTTP {e.code} from {urllib.parse.urlparse(url).netloc}")
                        return None
                    raise
                wait = float(e.headers.get("Retry-After") or delay)
                log(f"  HTTP {e.code} from {urllib.parse.urlparse(url).netloc}; waiting {wait:.0f}s")
                time.sleep(wait)
                delay = min(delay * 2, 120)
                continue
            if e.code in (401, 403) and "api.steampowered.com" in url and not keyless:
                raise SystemExit(
                    "Steam rejected the API key (HTTP %d). Check STEAM_API_KEY / --key." % e.code
                )
            return None
        except (urllib.error.URLError, TimeoutError, json.JSONDecodeError) as e:
            if attempt == retries:
                log(f"  giving up on {url.split('?')[0]}: {e}")
                return None
            time.sleep(delay)
            delay = min(delay * 2, 120)
    return None


class FailureStreak:
    """Counts failures in a row across threads. `record(ok)` returns True once, when `limit` failures in a row
    is reached; after that `stopped` is True. A success resets the count. Used to stop a step when a site has
    started refusing it (rate limiting), instead of waiting out the retries for every remaining game."""

    def __init__(self, limit: int):
        self.limit = limit
        self.count = 0
        self.stopped = False
        self._mu = threading.Lock()

    def record(self, ok: bool) -> bool:
        with self._mu:
            if ok:
                self.count = 0
                return False
            self.count += 1
            if self.count >= self.limit and not self.stopped:
                self.stopped = True
                return True
            return False


def log(msg: str) -> None:
    print(msg, file=sys.stderr, flush=True)


def debug(msg: str) -> None:
    """Chatty detail, shown only with STEAM_BACKLOG_DEBUG set."""
    if os.environ.get("STEAM_BACKLOG_DEBUG"):
        log(msg)


# --------------------------------------------------------------------------- Steam Web API

def resolve_steamid(key: str, profile: str | None, vanity: str | None, steamid: str | None) -> str:
    if steamid:
        if not re.fullmatch(r"\d{17}", steamid):
            raise SystemExit("--steamid should be the 17-digit SteamID64 (starts with 7656119).")
        return steamid
    if profile:
        m = re.search(r"/profiles/(\d{17})", profile)
        if m:
            return m.group(1)
        m = re.search(r"/id/([^/?#]+)", profile)
        if not m:
            raise SystemExit("Couldn't read a SteamID or vanity name from --profile URL.")
        vanity = m.group(1)
    if not vanity:
        raise SystemExit("Give one of --profile, --vanity or --steamid.")
    q = urllib.parse.urlencode({"key": key, "vanityurl": vanity})
    data = http_json(f"{API_BASE}/ISteamUser/ResolveVanityURL/v1/?{q}")
    resp = (data or {}).get("response", {})
    if resp.get("success") != 1:
        raise SystemExit(f"Steam couldn't resolve the vanity name '{vanity}'.")
    return resp["steamid"]


def get_persona(key: str, steamid: str) -> str | None:
    q = urllib.parse.urlencode({"key": key, "steamids": steamid})
    data = http_json(f"{API_BASE}/ISteamUser/GetPlayerSummaries/v2/?{q}")
    players = (data or {}).get("response", {}).get("players", [])
    return players[0].get("personaname") if players else None


def get_owned_games(key: str, steamid: str) -> list[dict]:
    q = urllib.parse.urlencode({
        "key": key,
        "steamid": steamid,
        "include_appinfo": 1,
        "include_played_free_games": 1,
        "format": "json",
    })
    data = http_json(f"{API_BASE}/IPlayerService/GetOwnedGames/v1/?{q}")
    resp = (data or {}).get("response", {})
    games = resp.get("games")
    if games is None:
        raise SystemExit(
            "Steam returned no games. Set your profile's 'Game details' privacy to Public "
            "and try again (it can take a few minutes to take effect)."
        )
    return games


# --------------------------------------------------------------------------- Store lookups

def fetch_deck_category(appid: int, limiter: RateLimiter) -> int | None:
    q = urllib.parse.urlencode({"nAppID": appid, "l": "english"})
    data = http_json(f"{STORE_BASE}/saleaction/ajaxgetdeckappcompatibilityreport?{q}", limiter)
    if data is None:
        return None  # network trouble: don't cache, try again next run
    results = data.get("results") or {}
    cat = results.get("resolved_category")
    return int(cat) if isinstance(cat, int) and cat in DECK_LABELS else 0


def fetch_proton(appid: int, limiter: RateLimiter) -> dict | None:
    """ProtonDB summary. Returns {'tier','total'}; None on network trouble.

    ProtonDB is unofficial. Missing or unexpected fields come back as tier None rather
    than failing the export.
    """
    data = http_json(f"{PROTON_BASE}/api/v1/reports/summaries/{appid}.json", limiter)
    if data is None:
        return None  # network trouble: don't cache, try again next run
    tier = data.get("tier") if isinstance(data, dict) else None
    total = data.get("total") if isinstance(data, dict) else None
    return {
        "tier": tier if tier in PROTON_TIERS else None,
        "total": total if isinstance(total, int) and total >= 0 else 0,
    }


def clean_names(values) -> list[str]:
    """A list of names from appdetails (publishers, developers): strings only, trimmed, empties dropped,
    order kept. Steam sometimes sends [""] for a game with no publisher."""
    if not isinstance(values, list):
        return []
    out = []
    for v in values:
        if isinstance(v, str) and v.strip():
            out.append(v.strip())
    return out


def details_current(entry) -> bool:
    """Does a cached details entry carry every key this version writes? Entries cached before publishers and
    developers were collected don't, and are fetched once more (see main)."""
    v = entry.get("v") if entry else None
    return isinstance(v, dict) and "publishers" in v and "developers" in v


def fetch_details(appid: int, limiter: RateLimiter) -> dict | None:
    q = urllib.parse.urlencode({"appids": appid, "l": "english", "cc": "us"})
    data = http_json(f"{STORE_BASE}/api/appdetails?{q}", limiter)
    if data is None:
        return None
    entry = data.get(str(appid)) or {}
    if not entry.get("success"):
        return {"genres": [], "metacritic": None, "year": None, "controller": None,
                "publishers": [], "developers": []}
    d = entry.get("data") or {}
    cats = {c.get("id") for c in d.get("categories") or []}
    controller = "full" if CAT_FULL_CONTROLLER in cats else "partial" if CAT_PARTIAL_CONTROLLER in cats else None
    year = None
    m = re.search(r"(19|20)\d{2}", (d.get("release_date") or {}).get("date") or "")
    if m:
        year = int(m.group(0))
    return {
        "genres": [g.get("description") for g in d.get("genres") or [] if g.get("description")],
        "metacritic": (d.get("metacritic") or {}).get("score"),
        "year": year,
        "controller": controller,
        "publishers": clean_names(d.get("publishers")),
        "developers": clean_names(d.get("developers")),
    }


def fetch_reviews(appid: int, limiter: RateLimiter, retries: int = 0) -> dict | None:
    """Steam user-review summary. Returns {'total','positive','desc'}; None on network trouble.

    Uses the Web API's IUserReviewsService/GetAppReviews with num_per_page=1 (0 is not honoured), so only one
    review comes back beside the summary. No key is sent: the method works without one, and a keyless call
    must never be able to look like a rejected key. purchase_type=1 is "all" (0 is Steam purchases only).
    An unknown app id answers 200 with an empty `response`, which is a real answer: total 0. A reply that has
    no `response` object at all is not Steam's shape, so it counts as trouble and is not cached.
    'desc' is Steam's own label ('Very Positive', ...) or null; a game with no reviews has total 0.
    """
    q = urllib.parse.urlencode({"appid": appid, "num_per_page": 1, "purchase_type": 1})
    data = http_json(f"{API_BASE}/IUserReviewsService/GetAppReviews/v1/?{q}", limiter, retries=retries, keyless=True)
    resp = data.get("response") if isinstance(data, dict) else None
    if not isinstance(resp, dict):
        return None  # network trouble or not Steam's shape: don't cache, try again next run
    summary = resp.get("query_summary")
    summary = summary if isinstance(summary, dict) else {}

    def count(v):
        return v if isinstance(v, int) and not isinstance(v, bool) and v >= 0 else 0

    total = count(summary.get("total_reviews"))
    positive = min(count(summary.get("total_positive")), total)
    desc = summary.get("review_score_desc")
    return {"total": total, "positive": positive, "desc": desc.strip() if isinstance(desc, str) and desc.strip() else None}


def review_record(entry) -> dict | None:
    """The game record's 'reviews' value from a cache entry: {'total','pct','desc'}, or None when not fetched."""
    v = entry.get("v") if entry else None
    if not isinstance(v, dict):
        return None
    total = v.get("total") or 0
    pct = round(100 * (v.get("positive") or 0) / total) if total else None
    return {"total": total, "pct": pct, "desc": v.get("desc")}


def fetch_taglist(limiter: RateLimiter) -> dict[str, str] | None:
    """Every store tag as {tag id (as a string, so it survives the JSON cache): display name}; None on trouble.

    One call for the whole catalog (about 450 tags). An empty or malformed answer counts as trouble, since
    caching it would leave every game without tag names for 30 days.
    """
    data = http_json(f"{API_BASE}/IStoreService/GetTagList/v1/?language=english", limiter)
    tags = ((data or {}).get("response") or {}).get("tags") if isinstance(data, dict) else None
    if not isinstance(tags, list):
        return None
    out = {}
    for t in tags:
        if isinstance(t, dict) and isinstance(t.get("tagid"), int) and isinstance(t.get("name"), str) and t["name"].strip():
            out[str(t["tagid"])] = t["name"].strip()
    return out or None


def fetch_tags(appids: list[int], limiter: RateLimiter) -> dict[int, list[int]] | None:
    """Tag ids for a batch of apps from the store's GetItems: {appid: [tag id, ...]}, None when the call failed.

    Ids come back in vote order and are cut to TAGS_MAX. (`include_tag_count` is the flag that returns them;
    `include_tag_ids` is silently ignored.) An app the store doesn't know (success != 1) is answered with [],
    which is a real answer. An app missing from the response altogether is left out, so it isn't cached.
    """
    req = {"ids": [{"appid": a} for a in appids],
           "context": {"language": "english", "country_code": "US", "steam_realm": 1},
           "data_request": {"include_tag_count": True}}
    q = urllib.parse.urlencode({"input_json": json.dumps(req, separators=(",", ":"))})
    data = http_json(f"{API_BASE}/IStoreBrowseService/GetItems/v1?{q}", limiter)
    items = ((data or {}).get("response") or {}).get("store_items") if isinstance(data, dict) else None
    if not isinstance(items, list):
        return None
    wanted = set(appids)
    out: dict[int, list[int]] = {}
    for it in items:
        if not isinstance(it, dict) or it.get("id") not in wanted:
            continue
        ids = it.get("tagids") if it.get("success") == 1 else None
        out[it["id"]] = [t for t in ids if isinstance(t, int) and not isinstance(t, bool)][:TAGS_MAX] if isinstance(ids, list) else []
    return out


def tag_names(entry, names: dict[str, str]) -> list[str]:
    """The game record's 'tags' from a cached tag-id list: display names in Steam's order. An id the tag list
    doesn't know is dropped, never written as a number."""
    ids = entry.get("v") if entry else None
    out = []
    for t in (ids if isinstance(ids, list) else [])[:TAGS_MAX]:
        if str(t) in names:
            out.append(names[str(t)])
        else:
            debug(f"  tag id {t} has no name in the tag list; dropped")
    return out


def update_tags(appids: list[int], cache: "Cache", limiter: RateLimiter) -> None:
    """Fill the "taglist" and "tags" cache kinds for the games that need it. A failed call is logged and
    leaves its games uncached for the next run; nothing here aborts the export."""
    if cache.get("taglist", TAGLIST_KEY, TTL_TAGLIST) is None:
        names = fetch_taglist(limiter)
        if names is not None:
            cache.put("taglist", TAGLIST_KEY, names)
            log(f"Store tags: tag list has {len(names)} tags.")
        else:
            log("Store tags: couldn't fetch the tag list" + (
                "; using the older copy." if cache.get("taglist", TAGLIST_KEY, 10**6) else "; tags stay empty this run."))
    todo = [a for a in appids if cache.get("tags", a, TTL_TAGS) is None]
    if not todo:
        log("Store tags: everything cached.")
        return
    batches = [todo[i:i + TAGS_BATCH] for i in range(0, len(todo), TAGS_BATCH)]
    log(f"Store tags: fetching {len(todo)} games in {len(batches)} batches...")
    failed = 0
    for n, batch in enumerate(batches, 1):
        got = fetch_tags(batch, limiter)
        if got is None:
            failed += 1
            log(f"  warning: tag batch {n}/{len(batches)} failed; those {len(batch)} games are tried again next run.")
            continue
        for a, ids in got.items():
            cache.put("tags", a, ids)
        if len(got) < len(batch):
            debug(f"  tag batch {n}: {len(batch) - len(got)} apps missing from the response")
        log(f"  batch {n}/{len(batches)}")
    if failed:
        log(f"Store tags: {failed} of {len(batches)} batches failed.")


# --------------------------------------------------------------------------- HowLongToBeat

_TRADEMARKS = re.compile(r"[™®©]")
_EDITION = re.compile(
    r"\s*[-\u2013\u2014:]?\s*\b(game of the year|goty|definitive|complete|enhanced|remastered|anniversary|"
    r"director'?s cut|deluxe|ultimate|gold|special|standard)\b.*$",
    re.IGNORECASE,
)
_YEAR = re.compile(r"\s*\(((?:19|20)\d\d)\)$")


def hltb_queries(name: str) -> list[tuple[str, int | None]]:
    """The names to search for, best first: Steam's own, then without an edition or a year at the end. A year that was
    taken off comes with the name, because a remake often has the same one: "Dead Space (2008)", "Dead Space"."""
    base = _TRADEMARKS.sub("", name).strip()
    trimmed, year = _EDITION.sub("", base).strip(), None
    m = _YEAR.search(trimmed)
    if m:
        trimmed, year = trimmed[:m.start()], int(m[1])
    return [(base, None)] + ([(trimmed, year)] if trimmed and trimmed != base else [])


def hltb_due(cache: Cache, appid: int, name: str) -> bool:
    """Look this game up now? Yes without a fresh answer, or when the answer is empty and predates its other name."""
    e = cache.get("hltb", appid, TTL_HLTB)
    return e is None or (not e["v"] and e["t"] < HLTB_NAMES_SINCE and len(hltb_queries(name)) > 1)


def search_hltb(hltb, query: str, limiter: RateLimiter) -> list | None:
    """One HLTB search: the matches (an empty list when there are none), or None when the site refused it twice.

    The library returns None, without raising, for any answer but 200. That is a failed request, not "no match"."""
    limiter.wait()
    results = hltb.search(query, similarity_case_sensitive=False)
    if results is None:
        log(f"  HLTB refused a lookup; waiting {HLTB_REFUSED_WAIT:.0f}s")
        time.sleep(HLTB_REFUSED_WAIT)
        limiter.wait()
        results = hltb.search(query, similarity_case_sensitive=False)
    return results


def fetch_hltb(hltb, name: str, limiter: RateLimiter) -> dict | None:
    """Return {'main','extra','complete','match'} in hours, {} when nothing matched well, or None when a request
    failed. The caller must not cache None: it would replace a time we already have."""
    best = None
    for query, year in hltb_queries(name):
        if not query:  # the library also returns None for an empty name
            continue
        try:
            results = search_hltb(hltb, query, limiter)
        except Exception as e:  # the library scrapes an unofficial API; be forgiving
            log(f"  HLTB error for {name!r}: {e}")
            return None
        if results is None:
            log(f"  HLTB refused {name!r} again; keeping what is cached")
            return None
        for r in results:
            if year and r.release_world != year:
                continue
            if best is None or r.similarity > best.similarity:
                best = r
        if best is not None and best.similarity >= 0.85:
            break
    if best is None or best.similarity < 0.6:
        return {}

    def hours(v):
        return round(float(v), 1) if v else None

    return {
        "main": hours(best.main_story),
        "extra": hours(best.main_extra),
        "complete": hours(best.completionist),
        "match": best.game_name,
    }


# --------------------------------------------------------------------------- Cache

class Cache:
    def __init__(self, path: str, refresh: bool):
        self.path = path
        self.data: dict = {k: {} for k in CACHE_KINDS}
        self._lock = threading.Lock()
        self._dirty = 0
        if os.path.exists(path) and not refresh:
            try:
                with open(path, encoding="utf-8") as f:
                    loaded = json.load(f)
                for k in self.data:
                    self.data[k] = loaded.get(k, {})
            except (OSError, json.JSONDecodeError):
                log(f"Cache {path} unreadable; starting fresh.")

    def get(self, kind: str, appid: int, ttl_days: int):
        e = self.data[kind].get(str(appid))
        if not e:
            return None
        if time.time() - e.get("t", 0) > ttl_days * 86400:
            return None
        return e

    def put(self, kind: str, appid: int, value) -> None:
        with self._lock:
            self.data[kind][str(appid)] = {"t": int(time.time()), "v": value}
            self._dirty += 1
            if self._dirty >= 25:
                self._save_locked()

    def save(self) -> None:
        with self._lock:
            self._save_locked()

    def _save_locked(self) -> None:
        tmp = self.path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(self.data, f, separators=(",", ":"))
        os.replace(tmp, self.path)
        self._dirty = 0


def read_hltb_cache(source: str) -> dict:
    """The parsed cache file at `source` ("-" for stdin). Exits when it is not a cache with an hltb section."""
    try:
        if source == "-":
            data = json.load(sys.stdin)
        else:
            with open(source, encoding="utf-8") as f:
                data = json.load(f)
    except (OSError, ValueError) as e:
        raise SystemExit(f"Can't read the cache {source}: {e}")
    if not isinstance(data, dict) or not isinstance(data.get("hltb"), dict):
        raise SystemExit(f"{source} is not an export cache with HowLongToBeat times.")
    return data


def restore_hltb(cache_path: str, source: str) -> None:
    """Put back HLTB times that an older version replaced with an empty answer when the site refused a lookup.

    A time in the current cache is kept. An empty answer gets the older cache's time, or is removed when that has
    none either, so the next export looks the game up again. Nothing but the hltb section changes."""
    import fcntl  # not on Windows, where nothing else here needs it
    lock_path = os.path.join(os.path.dirname(os.path.abspath(cache_path)), ".export.lock")  # run-export.sh's lock
    with open(lock_path, "a", encoding="utf-8") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            raise SystemExit("An export is running; try again when it has finished.")
        current, older = read_hltb_cache(cache_path), read_hltb_cache(source)
        now, old = current["hltb"], older["hltb"]

        def has_time(entry) -> bool:
            return isinstance(entry, dict) and bool(entry.get("v"))

        restored = cleared = 0
        for appid in set(now) | set(old):
            if has_time(now.get(appid)):
                continue
            if has_time(old.get(appid)):
                now[appid] = old[appid]
                restored += 1
            elif now.pop(appid, None) is not None:
                cleared += 1
        tmp = cache_path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(current, f, separators=(",", ":"))
        os.replace(tmp, cache_path)
    log(f"HowLongToBeat: restored {restored} times, cleared {cleared} empty answers. Run an export to update the library.")


# --------------------------------------------------------------------------- Run status

RUN_STATUS_FILE = "run_status.json"
ERROR_CLASSES = ("steam", "hltb", "details", "other")


def utc_stamp() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


class RunTracker:
    """Records how a run ended in run_status.json, beside the library, for the dashboard banner and the deep
    health check. Both cron and the dashboard's Refresh button run this script (through run-export.sh), so
    writing it here covers both.

        {"version": 1, "last_attempt": "<UTC>", "last_ok": "<UTC>" | null,
         "consecutive_failures": <int>, "error_class": null | "steam" | "hltb" | "details" | "other"}

    error_class is the stage that failed, never error text. last_ok is carried over from the previous file when a
    run fails. A run that wrote a library but had to give up on a step (HowLongToBeat or the store reviews kept
    failing) or was interrupted counts as failed. Runs skipped by run-export.sh (no keys, another export holding
    the lock) never reach this script and are not recorded."""

    def __init__(self, out_path: str):
        self.path = os.path.join(os.path.dirname(os.path.abspath(out_path)), RUN_STATUS_FILE)
        self.stage = "other"     # which part of the run is going; the class if it raises
        self.degraded: str | None = None
        self.interrupted = False

    def degrade(self, error_class: str) -> None:
        self.degraded = self.degraded or error_class

    def _previous(self) -> dict:
        try:
            with open(self.path, encoding="utf-8") as f:
                prev = json.load(f)
        except (OSError, ValueError):
            return {}
        return prev if isinstance(prev, dict) else {}

    def finish(self, failed: bool = False) -> None:
        """Write the file. Never raises: a read-only data directory must not turn a good export into a failure."""
        try:
            error_class = None
            if failed:
                error_class = self.stage if self.stage in ERROR_CLASSES else "other"
            elif self.degraded:
                error_class = self.degraded
            elif self.interrupted:
                error_class = "other"
            prev = self._previous()
            now = utc_stamp()
            last_ok = prev.get("last_ok") if isinstance(prev.get("last_ok"), str) else None
            n = prev.get("consecutive_failures")
            n = n if isinstance(n, int) and not isinstance(n, bool) and n >= 0 else 0
            if error_class is None:
                last_ok, n = now, 0
            else:
                n += 1
            status = {"version": 1, "last_attempt": now, "last_ok": last_ok, "consecutive_failures": n,
                      "error_class": error_class}
            tmp = self.path + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(status, f, separators=(",", ":"))
            os.replace(tmp, self.path)
        except (OSError, ValueError, TypeError) as e:
            log(f"Could not write {RUN_STATUS_FILE}: {e}")


# --------------------------------------------------------------------------- Main

def run_parallel(label: str, appids: list[int], fn, workers: int) -> None:
    if not appids:
        log(f"{label}: everything cached.")
        return
    log(f"{label}: fetching {len(appids)} games...")
    done = 0
    with ThreadPoolExecutor(max_workers=workers) as pool:
        futures = [pool.submit(fn, a) for a in appids]
        for _ in as_completed(futures):
            done += 1
            if done % 50 == 0 or done == len(appids):
                log(f"  {done}/{len(appids)}")


def main() -> None:
    ap = argparse.ArgumentParser(description="Export your Steam library for the Backlog Triage dashboard.")
    who = ap.add_argument_group("which account")
    who.add_argument("--profile", help="Profile URL, e.g. https://steamcommunity.com/id/yourname/")
    who.add_argument("--vanity", help="Custom URL name (the part after /id/)")
    who.add_argument("--steamid", help="17-digit SteamID64")
    ap.add_argument("--key", default=os.environ.get("STEAM_API_KEY"), help="Steam Web API key (default: $STEAM_API_KEY)")
    ap.add_argument("--out", default="steam_backlog.json", help="Output file (default: %(default)s)")
    ap.add_argument("--cache", default="steam_backlog_cache.json", help="Cache file (default: %(default)s)")
    ap.add_argument("--skip-hltb", action="store_true", help="Don't look up HowLongToBeat times")
    ap.add_argument("--restore-hltb", metavar="FILE",
                    help="Instead of exporting, put back HowLongToBeat times that are empty in --cache from an older "
                         "copy of that cache (- reads it from stdin)")
    ap.add_argument("--details", action="store_true",
                    help="Also fetch genres, Metacritic, release year, controller support "
                         "(store API allows ~200 lookups per 5 min, so the first run is slow)")
    ap.add_argument("--refresh", action="store_true", help="Ignore the cache and fetch everything again")
    ap.add_argument("--limit", type=int, default=0, help="Only process the first N games (for a quick test)")
    args = ap.parse_args()
    if args.restore_hltb:
        restore_hltb(args.cache, args.restore_hltb)
        return
    track = RunTracker(args.out)
    try:
        run(args, track)
    except SystemExit as e:
        if e.code not in (0, None):
            track.finish(failed=True)
        raise
    except BaseException:
        track.finish(failed=True)
        raise
    track.finish()


def run(args: argparse.Namespace, track: RunTracker) -> None:
    if not args.key:
        raise SystemExit("Set STEAM_API_KEY or pass --key (get one at https://steamcommunity.com/dev/apikey).")

    track.stage = "steam"
    steamid = resolve_steamid(args.key, args.profile, args.vanity, args.steamid)
    persona = get_persona(args.key, steamid)
    owned = get_owned_games(args.key, steamid)
    owned.sort(key=lambda g: (g.get("name") or "").lower())
    if args.limit:
        owned = owned[: args.limit]
    log(f"{persona or steamid}: {len(owned)} games")

    cache = Cache(args.cache, args.refresh)
    appids = [g["appid"] for g in owned]
    names = {g["appid"]: g.get("name") or f"App {g['appid']}" for g in owned}

    try:
        # Steam Deck compatibility: light endpoint, ~4 req/s is comfortable.
        track.stage = "steam"
        deck_limiter = RateLimiter(0.25)

        def do_deck(appid: int) -> None:
            cat = fetch_deck_category(appid, deck_limiter)
            if cat is not None:
                cache.put("deck", appid, cat)

        todo = [a for a in appids if cache.get("deck", a, TTL_DECK) is None]
        run_parallel("Steam Deck compatibility", todo, do_deck, workers=4)

        # Store details: appdetails is limited to roughly 200 requests / 5 minutes.
        if args.details:
            track.stage = "details"
            details_limiter = RateLimiter(1.6)

            def do_details(appid: int) -> None:
                d = fetch_details(appid, details_limiter)
                if d is not None:
                    cache.put("details", appid, d)

            todo, backfill = [], 0
            for a in appids:
                e = cache.get("details", a, TTL_DETAILS)
                if e is None:
                    todo.append(a)
                elif not details_current(e):  # cached before publishers/developers existed: fetch once more
                    todo.append(a)
                    backfill += 1
            if backfill:
                log(f"Store details: {backfill} cached games lack publishers and developers; fetching them again.")
            if todo:
                log(f"  (about {len(todo) * 1.6 / 60:.0f} minutes for store details)")
            run_parallel("Store details", todo, do_details, workers=2)

            # Store tags: batched, so one request covers TAGS_BATCH games. Cached for TTL_TAGS days.
            update_tags(appids, cache, RateLimiter(TAGS_INTERVAL))

            # Steam user reviews: IUserReviewsService on the Web API, called without a key. Cached for TTL_REVIEWS days.
            reviews_limiter = RateLimiter(REVIEWS_INTERVAL)

            # If Steam starts answering these requests with errors or pages that aren't JSON (keyless calls share
            # a low rate limit and answer 429 when it is hit), stop after a few failures in a row. Games already fetched are cached, failed ones are not,
            # so the next run carries on where this one stopped.
            streak = FailureStreak(REVIEWS_MAX_FAILURES)
            fetched = {"n": 0}

            def do_reviews(appid: int) -> None:
                if streak.stopped:
                    return
                r = fetch_reviews(appid, reviews_limiter)
                if r is not None:
                    cache.put("reviews", appid, r)
                    fetched["n"] += 1
                if streak.record(r is not None):
                    log(f"Store reviews: {REVIEWS_MAX_FAILURES} requests in a row failed, which usually means Steam is "
                        "rate limiting keyless review requests from this address. Stopping the reviews step; the rest are fetched on the next run.")

            todo = [a for a in appids if cache.get("reviews", a, TTL_REVIEWS) is None]
            if todo:
                log(f"  (about {len(todo) * REVIEWS_INTERVAL / 60:.0f} minutes for store reviews)")
            run_parallel("Store reviews", todo, do_reviews, workers=2)
            if streak.stopped:
                log(f"Store reviews: {fetched['n']} of {len(todo)} fetched this run.")
                track.degrade("details")

        # ProtonDB: roughly one request every 0.3 s, cached for TTL_PROTON days.
        track.stage = "other"
        proton_limiter = RateLimiter(0.3)

        def do_proton(appid: int) -> None:
            pr = fetch_proton(appid, proton_limiter)
            if pr is not None:
                cache.put("proton", appid, pr)

        todo = [a for a in appids if cache.get("proton", a, TTL_PROTON) is None]
        run_parallel("ProtonDB", todo, do_proton, workers=2)

        # HowLongToBeat: one at a time, under the site's limit (HLTB_INTERVAL), to be a polite guest.
        if not args.skip_hltb:
            try:
                from howlongtobeatpy import HowLongToBeat  # type: ignore
            except ImportError:
                log("HowLongToBeat: skipped (pip install howlongtobeatpy to enable).")
            else:
                track.stage = "hltb"
                hltb = HowLongToBeat()
                todo = [a for a in appids if hltb_due(cache, a, names[a])]
                if not todo:
                    log("HowLongToBeat: everything cached.")
                else:
                    log(f"HowLongToBeat: looking up {len(todo)} games...")
                    log(f"  (at least {len(todo) * HLTB_INTERVAL / 60:.0f} minutes for HowLongToBeat)")
                limiter = RateLimiter(HLTB_INTERVAL)
                streak = FailureStreak(HLTB_MAX_FAILURES)
                failed = 0
                for i, appid in enumerate(todo, 1):
                    res = fetch_hltb(hltb, names[appid], limiter)
                    if res is None:
                        failed += 1
                    else:
                        known = cache.get("hltb", appid, 10**6)
                        if not res and known and known["v"]:  # Steam renames games; their length stays
                            log(f"  HLTB no longer finds {names[appid]!r}; keeping its time")
                            res = known["v"]
                        cache.put("hltb", appid, res)
                    if streak.record(res is not None):
                        log(f"  HLTB keeps failing ({HLTB_MAX_FAILURES} games in a row; their site may have changed, or "
                            "is refusing us); skipping the rest until the next run.")
                        track.degrade("hltb")
                        break
                    if i % 25 == 0 or i == len(todo):
                        log(f"  {i}/{len(todo)}")
                if failed:
                    log(f"HowLongToBeat: {failed} lookups failed; they are tried again on the next run.")
    except KeyboardInterrupt:
        log("\nInterrupted; writing what's done so far.")
        track.interrupted = True
    finally:
        cache.save()

    track.stage = "other"
    taglist = cache.get("taglist", TAGLIST_KEY, 10**6)
    tag_by_id = taglist["v"] if taglist and isinstance(taglist.get("v"), dict) else {}
    games = []
    for g in owned:
        a = g["appid"]
        deck = cache.get("deck", a, 10**6)
        hl = cache.get("hltb", a, 10**6)
        det = cache.get("details", a, 10**6)
        pr = cache.get("proton", a, 10**6)
        rv = cache.get("reviews", a, 10**6)
        tg = cache.get("tags", a, 10**6)
        hv = hl["v"] if hl else None
        games.append({
            "appid": a,
            "name": names[a],
            "playtime": int(g.get("playtime_forever") or 0),
            "deckPlaytime": int(g.get("playtime_deck_forever") or 0),
            "playtime2w": int(g.get("playtime_2weeks") or 0),
            "lastPlayed": int(g.get("rtime_last_played") or 0),
            "deck": deck["v"] if deck else 0,
            "hltb": {k: hv.get(k) for k in ("main", "extra", "complete")} if hv else None,
            "genres": (det["v"].get("genres") if det else None) or [],
            "metacritic": det["v"].get("metacritic") if det else None,
            "year": det["v"].get("year") if det else None,
            "controller": det["v"].get("controller") if det else None,
            "publishers": (det["v"].get("publishers") if det else None) or [],
            "developers": (det["v"].get("developers") if det else None) or [],
            "reviews": review_record(rv),
            "tags": tag_names(tg, tag_by_id),
            "proton": pr["v"] if pr else None,
        })

    out = {
        "schema": SCHEMA_VERSION,
        "source": "steam_backlog_export.py",
        "exportedAt": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "steamid": steamid,
        "persona": persona,
        "games": games,
    }
    # Write beside the target and rename over it, so the dashboard server (which serves this file
    # and hashes it for its ETag) never sees a half-written library. Same pattern as Cache.save().
    tmp = args.out + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    os.replace(tmp, args.out)

    n = len(games)
    counts = {label: sum(1 for x in games if x["deck"] == k) for k, label in DECK_LABELS.items()}
    unplayed = sum(1 for x in games if x["playtime"] == 0)
    with_hltb = sum(1 for x in games if x["hltb"] and x["hltb"].get("main"))
    log(f"\nWrote {args.out}: {n} games, {unplayed} never launched, {with_hltb} with HLTB times.")
    log("Deck: " + ", ".join(f"{v} {k}" for k, v in counts.items() if v))
    log(f"Size: {os.path.getsize(args.out) / 1024:.0f} KB. Load it in the dashboard with 'Load export'.")


if __name__ == "__main__":
    main()
