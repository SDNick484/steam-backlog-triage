# Steam Backlog Triage

A self-hosted dashboard for working through a Steam backlog, with an eye on what plays well on a Steam Deck.

An exporter pulls your Steam library and enriches every game with:
- **Steam Deck compatibility**: Valve's Verified / Playable / Unsupported rating
- **HowLongToBeat times**: main story and main + extras
- **Store details** (optional): genres, Metacritic score, release year, controller support, publishers and developers (a release year outside 1950–2100 is treated as unknown: it can only come from a damaged or hand-edited export)
- **Steam user reviews** (optional, with the store details): review count, percent positive and Steam's label ("Very Positive")
- **Store tags** (optional, with the store details): the labels players put on a game, such as Souls-like, Metroidvania or Roguelike. Each game keeps Steam's top 10 user tags by vote weight, in Steam's order, in a `tags` list of names (an empty list when unknown or when `--details` wasn't used). This sits beside `genres`, which is Valve's fixed list (Action, RPG, Indie, ...); neither replaces the other.
- **ProtonDB**: the community compatibility tier (Native to Borked, or Pending) and how many reports it's based on

The dashboard then shows:
- **Library overview:** how much of your library you've played, and a grid of unplayed games by Deck rating and length. Click a cell to filter.
- **Couch picks:** the six best backlog candidates for the Deck, ranked by how little you've played them, Deck rating, length and Metacritic score.
  - **Tuning the couch picks** (self-hosted only): *Tune picks* opens seven sliders, one per part of the score (play history, Deck rating, length, Metacritic, played on the Deck, controller support and the Up next bonus). Each multiplies that part's points: 0 switches it off, 1 is the default (the Up next bonus runs from 0.5 to 2, the rest from 0 to 3). The picks re-rank as you drag and nothing is sent until you press *Save*; *Cancel* (or Escape) drops the changes and *Reset to defaults* sets every slider to 1 (still needs Save). The weights are saved on the server in `prefs.json`, so every device and Ask use them; a *Custom weights* badge shows when they aren't the defaults, and each pick lists the points behind its score. If the weights were changed in another window, Save reloads them instead of overwriting. Without `api/prefs` (an older server, or claude.ai) the button is hidden and the default ranking is used.
- **Continue:** above the picks, up to six games you are in the middle of, most recently played first, each with about how much is left and how far you are ("≈ 14 h left · 6 h of ~20 h", or "Past the usual length · 47 h of ~45 h"; the second figure is the length the time left was worked out from, or the main story length when the time left is unknown; see **Time left** below) and a small bar for the share of that time spent on the Deck. A game is *in progress* when you have launched it, it isn't in Skip or Done, HowLongToBeat gives it a length, and you last played it within the past year. Hours played don't end it: a game past its HowLongToBeat length stays in progress until you give it Done or Skip. A game with no HowLongToBeat time is never in progress: its length is unknown, not zero. The shelf follows the filter panel, shows nothing (and hides) when no game qualifies, and uses the same lane buttons as the picks. A card with time left can also forecast how long that will take ("about 8 weeks at 4 h a week"): it uses the server's play log once that covers 28 days, and Steam's two-week figure (`playtime2w` in the export) until then. After upgrading, no forecast appears until the first export made by the new exporter. The line is hidden for a game not played in the 28 days before the last export or played under 30 minutes a week, and it is only an estimate. The rule's one number, the recent window, is `PROG_RULE` in `backlog.html` and `PROG_RECENT_DAYS` in `backlog_query.py`.
- **Triage lanes:** mark games *Next*, *Someday*, *Skip* or *Done*. The marks are saved on the server, so every device sees the same lists.
- **Notes and order** (self-hosted only): add a note to any game, and reorder the *Up next* lane by dragging rows or with the *Move up* and *Move down* buttons. Both are saved on the server in `notes.json` and `order.json`.
- **The full list:** search, plus a filter panel for genre (any or all), HowLongToBeat length (main, extras or completionist), ProtonDB tier, Metacritic minimum, release year, Deck status, controller support, play state, triage lane and notes. A **Progress** group filters on *In progress* (as above), *Started on Deck* (any Deck time) and *Not started* (never launched), and a **Where played** group on *Deck only*, *Mostly Deck* (half or more of the playtime), *Mostly elsewhere* and *Never on Deck*; picking several matches any of them (the URL key is `prog`). **Sort** also offers *Deck playtime* and *Least time left* (games past the usual length or with no known time left go last, by name), and a **Time left** group keeps games with *2*, *5*, *10* or *20 h or less* to go (the URL key is `lmax`). Rows of launched games with a known time left read "≈ N h left". Each filter has an *include unknown* option for games with no data. Filters combine with AND, and the state is kept in the URL, so a filtered view can be bookmarked. Couch picks respect the filters. There are also filters for publisher and developer (spellings such as "Devolver Digital" and "DEVOLVER DIGITAL, Inc." are grouped), a Metacritic maximum, Steam user review levels, a **Tags** filter (a searchable multi-select; a game with several tags matches any of the ones you pick) and *Only unknown* checkboxes that list the games with no data for a field.
- **Statistics:** the *Stats* link in the header (or `/stats`) shows the same library as charts: games, time played and never-launched share by genre, publisher, developer, Deck rating, ProtonDB tier, controller support, length, triage lane, Metacritic, Steam reviews, release year and **Tags**. A *Played on Deck* tile shows how many games have Deck time, those hours and their share of all playtime, and a *Where played* card splits every game into Deck only, Mostly Deck, Mostly elsewhere, Never on Deck and Not played. An *In progress* tile counts the in-progress games in the current view and filters, the estimated hours left across them ("≈ 33 h left") and how many are past the usual length, which add no hours. Once the server's history spans at least 14 days, the tile also says roughly how long those hours will take at your overall pace ("At about 5 h a week, that is about 7 weeks"); it is left out under 30 minutes a week, and it is only an estimate. It uses the same view, search and filters as the list, and the filters stay in the URL when you move between the two. Switch between games, hours played and % never launched; each row's strip splits its games into never launched, tried (under 2 h) and played (2 h or more). Click any row, "Unknown" rows included, to open the list with exactly those games. A game with several genres, publishers, developers or tags counts under each of them. *Copy as CSV* copies a card's table. An export made before publishers, developers, reviews or tags were collected still works: those cards say how many games they know ("Tags known for N of M"), and fill in after the next `--details` run.
- **Trend:** when the server has recorded history, the top of the statistics page shows whether the pile is shrinking: backlog games and backlog hours remaining as lines (90 days, 1 year or all), games added to the library versus games closed (Done or Skip) by month, and a *Finished* list by year with each game's playtime. See [History](#history).

**Time left is an estimate**, marked "≈": the HowLongToBeat length minus your Steam playtime. It uses the filter panel's choice of length (main story, extras or completionist); main story falls back to main + extras when there is no main time. A game you never launched has its whole length left. HowLongToBeat times are averages and Steam playtime includes idling, so read it as rough. Once your playtime reaches the length the game is *past the usual length*, and how much is left is unknown, not zero: like a game with no length, it never matches the **Time left** filter and sorts last. Games in Skip or Done have no time left.

**In progress is not the backlog.** The *Backlog* view, the picks and the backlog counts still mean "not played (under 2 h) and not in Skip or Done"; a game you have put 10 hours into can be in progress and is not in the backlog. Neither idea changes the couch score (`SCORING.md` is unchanged). Games with Deck time already earned a small couch-score bonus; that is separate. A game's Deck time comes from the export's `deckPlaytime` (always written by the exporter); one with none counts as *Never on Deck*.

**Tag matching is forgiving about spelling.** Tags are grouped and matched by a key: lower case, letters and digits only, so "Souls-like", "Soulslike" and "souls like" are one tag, shown as Steam spells it (the most common spelling wins the label). A short alias table also maps "Soulsborne" to Souls-like. The tag pickers on the list and Stats pages search the same way, and the URL accepts any spelling (`#tag=soulslike`). Real tags that differ by more than spelling stay separate: Roguelike and Roguelite are two tags. A game with no tag data is "unknown" for the filter: it never matches a tag, and *Include unknown* or *Only unknown* brings it in.

Everything is standard-library Python, plus the optional [`howlongtobeatpy`](https://pypi.org/project/howlongtobeatpy/) package for HowLongToBeat times. The page is a single HTML file with no build step.

## Files

| File | What it does |
|---|---|
| `steam_backlog_export.py` | Exports your library to `steam_backlog.json`, caching lookups so later runs are fast, and records how the run ended in `run_status.json` |
| `backlog_server.py` | Serves the dashboard and its small JSON API |
| `backlog.html` | The dashboard page |
| `backlog_query.py`, `access_jwt.py`, `ask.py` | Ask (AI search): the read-only backlog queries, Cloudflare Access token checks, and the question loop. Imported by the server at start-up, so keep them next to `backlog_server.py` |
| `lane_log.jsonl`, `history.jsonl`, `play_log.jsonl` | Not in the repo: the server writes them into the data directory (see [History](#history)) |
| `SCORING.md` | How the couch score is computed (the spec other tools implement) |
| `.gitattributes` | Marks `backlog_server.py` `export-subst`, so `git archive` fills in its build id |
| `run-export.sh` | Wrapper for cron/systemd and the dashboard's **Refresh library** button; reads your keys from `STEAM_ENV_FILE` (default `~/.steam-env`) and takes the export lock |
| `install/alpine.sh` | Installer for Alpine Linux (OpenRC); works well in a small Proxmox LXC |
| `contrib/systemd/` | Service and timer units for systemd hosts |
| `tests/`, `.github/` | Tests and CI (see [Tests and CI](#tests-and-ci)) |

## What you need

- **A Steam Web API key**, from <https://steamcommunity.com/dev/apikey>. Any domain name works for the form.
- **Your SteamID64**, the 17-digit number starting with `7656119`. Find it in the Steam client under your name → **Account details**. A custom profile URL works too.
- **A public profile**, with **Game details** set to Public (Steam → Edit Profile → Privacy Settings). Otherwise the API returns an empty library.

## Quick start (any Linux)

```sh
pip install --user howlongtobeatpy          # optional, for HowLongToBeat times
export STEAM_API_KEY=your_key
python3 steam_backlog_export.py --steamid 7656119XXXXXXXXXX --details --out ~/exports/steam_backlog.json
python3 backlog_server.py --data ~/exports   # then open http://localhost:8484/
```

The first export takes a while for a big library:
- **Store details** (`--details`): Steam allows about 200 lookups per 5 minutes, so roughly 50 minutes per 1,800 games.
- **Steam user reviews** (`--details`): one extra request per game to the Steam Web API's `IUserReviewsService/GetAppReviews` method, which gives the review summary (count, positive share and Steam's label). It is sent without your key, so a `401`, `403` or `429` from it counts as one failed request and never stops the export. Keyless calls share a low rate limit that Steam does not document, so requests are spaced 3 seconds apart: roughly 95 minutes per 1,900 games on the first run. Results are cached for 30 days, so later runs only fetch games that are new or whose entry has expired. A failed request is not cached, is not retried within the run (retrying while Steam is refusing requests only prolongs the block) and is tried again on the next run. If five requests in a row fail, the exporter stops the reviews step, says so in its log and carries on. Steam's block can last hours; before running again, check that `https://api.steampowered.com/IUserReviewsService/GetAppReviews/v1/?appid=620&num_per_page=1&purchase_type=1` shows JSON in a browser on the same network. Each run fetches only the games it is missing.
- **Store tags** (`--details`): fetched in batches of 50 games per request from the store's `IStoreBrowseService/GetItems` (no key needed), plus one `IStoreService/GetTagList` request that turns tag ids into names. Requests are spaced 1.6 seconds apart, so 1,900 games is about 39 requests, roughly a minute. Tags are cached for 30 days (the tag-name list too, as one entry), so later runs only fetch games that are new or whose entry has expired. A failed batch logs a warning, is not cached and is tried again on the next run; it never stops the export. **After upgrading**, the first `--details` run fetches tags for every game once (about the number of games divided by 50, plus one, extra requests); watch for the `Store tags:` lines in the log. The page keeps the top 10 tags per game (`TAGS_MAX` in the exporter).
- **ProtonDB**: about 0.3 s per game, cached for 7 days, so a first run for 1,800 games takes about 9 minutes.
- **HowLongToBeat:** the site refuses more than about 30 searches a minute, so searches are spaced 2.2 seconds apart: roughly 70 minutes or more per 1,900 games on the first run. Results are cached for 90 days. A refused search is retried once after 65 seconds. If it is refused again, nothing is cached, the time you already have is kept, and the game is tried again on the next run. If five games in a row fail, the exporter stops the step, says so in its log, and carries on.
  - A game with no match under its Steam name is searched again without an edition ("Remastered", "GOTY") or a year in parentheses at the end. When a year was taken off, only a game released that year counts, because a remake often has the same name. A game that had a time and no longer matches, for example because Steam renamed it, keeps that time.
  - Versions before this one saved a refused search as "no match", which could replace times you had. To put them back from an older copy of the cache, run `steam_backlog_export.py --cache steam_backlog_cache.json --restore-hltb OLDER_CACHE.json` (`-` reads the older copy from stdin), then an export. Times found since are kept, and nothing else in the cache changes.

Results are cached in `steam_backlog_cache.json`. Later runs only fetch games that are new or whose cached entries have expired. `--limit 20` is handy for a quick test.

## Install on Alpine (OpenRC)

```sh
git clone https://github.com/SDNick484/steam-backlog-triage.git
cd steam-backlog-triage
STEAM_PROFILE=7656119XXXXXXXXXX STEAM_API_KEY=your_key sh install/alpine.sh
```

The installer sets up:
- an unprivileged system user, `backlog-triage`, with no login shell
- the code in `/opt/steam-backlog-triage`, with a venv for HowLongToBeat lookups (`deploy/requirements-hltb.txt`)
- the data (library, triage, notes, history) in `/var/lib/steam-backlog-triage`, owned by that user
- your keys in `/etc/steam-backlog-triage/steam.env`, `root:backlog-triage`, mode 640: the service reads it and cannot change it
- an empty settings file for [Ask](#ai-search-ask) at `/etc/steam-backlog-triage/ask.env` (the same owner and mode), created once and never overwritten
- the options below in `/etc/conf.d/backlog-triage`
- a weekly export (Mondays 04:15), added as its own marked block in `/etc/crontabs/backlog-triage`
- [log rotation](#log-rotation) for the app's own two log files in `/var/log/steam-backlog-triage`, in `/etc/logrotate.d/steam-backlog-triage`
- the dashboard as an OpenRC service, `backlog-triage`, on port 8484 (`deploy/backlog-triage.initd`)

Re-running the installer updates the code and keeps your settings and data. It also remembers the options below in `/etc/conf.d/backlog-triage`, so pass one again only to change it; a re-run changes only the options given to it. Other options:
- `PORT`: the dashboard's port.
- `EXPORT_SCHEDULE`: a cron expression for the export.
- `TZ_NAME`: sets the system time zone.
- `NAV=Label=URL`: adds a header link, for example to [Steam Wishlist Deals](https://github.com/SDNick484/steam-wishlist-deals).

Start the first export without waiting for the schedule:

```sh
su -s /bin/sh backlog-triage -c 'STEAM_ENV_FILE=/etc/steam-backlog-triage/steam.env EXPORT_DIR=/var/lib/steam-backlog-triage /opt/steam-backlog-triage/run-export.sh'
```

Under [release mode](#release-mode-ha-deploy) the code is in `/opt/steam-backlog-triage/current`, so use that path instead.

### Moving from /home/steam

Older versions of the installer ran the app as a `steam` user, shared with [Steam Wishlist Deals](https://github.com/SDNick484/steam-wishlist-deals), and kept everything under `/home/steam`. The first run of this installer moves it, once:

- It stops the service, then copies this app's own files from `/home/steam/exports` into `/var/lib/steam-backlog-triage`: `steam_backlog.json`, its cache, `triage.json`, `notes.json`, `order.json`, `prefs.json`, `lane_log.jsonl`, `history.jsonl`, and `export-last.log`. A file that is already there is never overwritten.
- It does not copy `run_status.json` or `ask_log.jsonl`: both apps wrote files of those names into the same directory, so they may be the other app's. The next export writes a fresh `run_status.json`.
- It copies `/home/steam/.steam-env` to `/etc/steam-backlog-triage/steam.env` and `/home/steam/.config/backlog-triage/ask.env` to `/etc/steam-backlog-triage/ask.env`, unless those exist.
- It takes `PORT`, `NAV`, and `EXPORT_SCHEDULE` from `/etc/steam-backlog-triage.conf` into `/etc/conf.d/backlog-triage`.
- It removes the export's marked block from `/etc/crontabs/steam` (the other lines, including Steam Wishlist Deals' block, stay) and writes it, with the same schedule, into `/etc/crontabs/backlog-triage`.
- It marks the move done in `/var/lib/steam-backlog-triage/.moved-from-home-steam`, so a later run never copies again.

`/home/steam`, the `steam` user, and `/etc/steam-backlog-triage.conf` are left exactly as they were, so the older install can be put back. Once the new install has run an export and you are happy with it, you can remove this app's files from `/home/steam` by hand. The `steam` user stays while Steam Wishlist Deals uses it.

## Release mode (ha-deploy)

[ha-deploy](https://github.com/SDNick484/ha-deploy)'s release mode can deploy every green merge to `main` on its own, with a snapshot of the data and an automatic rollback. What it reads from this repo:

- `deploy/app.toml`: the manifest. Service `backlog-triage`, user `backlog-triage`, data `/var/lib/steam-backlog-triage`, the packages the installer installs, and no cron jobs: the export's schedule stays the installer's crontab line, which runs `run-export.sh` from `/opt/steam-backlog-triage/current` once that exists.
- `deploy/build.sh`: builds one release without root: a `venv --copies` with howlongtobeatpy, and the files the installer installs. Releases go to `/opt/steam-backlog-triage/releases/<sha>`.
- `deploy/backlog-triage.initd`: the init script. It runs the server from `/opt/steam-backlog-triage/current` when that exists, else from `/opt/steam-backlog-triage`.
- `/healthz`: `{"status": "ok", "commit": "<sha>"}`, the first line of `COMMIT` beside the code, read on every request. The registry's health URL is the plain `/healthz` on loopback (`http://127.0.0.1:<PORT>/healthz`), not `?deep=1`, whose 503 means the library is stale, which a rollback cannot fix.

The CI `release` job (`deploy/rehearse.sh`) runs the real deployer in Alpine: it lays out an older `/home/steam` install, runs the installer over it, adopts the result, deploys a second commit, and rolls back a third that cannot start.

To move an install to release mode, run this installer first (it does the [move from /home/steam](#moving-from-homesteam) and starts the service from `/opt/steam-backlog-triage`), then adopt it with ha-deploy. Once `/opt/steam-backlog-triage/current` exists, the installer leaves the code, the init script, and the running service alone: it still installs packages, keeps the user, the config, the crontab line, and log rotation, and says the app is deployed by ha-deploy. A change to `PORT` or `NAV` then needs `rc-service backlog-triage restart`. After adoption, everything in `/opt/steam-backlog-triage` other than `releases` and `current` is unused and can be removed.

## systemd hosts

Copy the files in `contrib/systemd/` to `/etc/systemd/system/` and adjust the paths and user to match your install. Put `STEAM_API_KEY` and `STEAM_PROFILE` in the service user's `~/.steam-env`, then run:

```sh
systemctl daemon-reload
systemctl enable --now backlog-triage backlog-export.timer
```

## Refresh library

When the server can run exports, the dashboard header shows a **Refresh library** button. It starts the exporter on the server, shows its phase and progress while it runs, and loads the new library when it finishes. Your filters and triage marks stay as they are. If an export is already running (for example the weekly cron one), the button shows that and waits for it. It is hidden when the page isn't served by `backlog_server.py` or the server has no export command. Exports take as long as they take: a first run for a large library can be an hour or more, and later runs only fetch what's new or expired.

## Header links

When the page is served by `backlog_server.py` its header always shows **Backlog** and **Stats** links, followed by any extra links given with `--nav LABEL=URL` (for example `--nav "Deals=https://deals.example.com/"`). The Backlog and Stats links carry your current filters.

## Security

The server has no login.
- **Keep it private:** bind it to your LAN or a VPN (Tailscale, WireGuard), or put it behind an authenticating reverse proxy such as Cloudflare Tunnel + Access.
- **Don't expose it directly.** Anyone who can reach it can change triage marks or replace the library.
- **Keys stay on the server.** They live only in `steam.env` (Steam) and `ask.env` (Ask), root-owned in `/etc/steam-backlog-triage` on Alpine, and are never sent to the page. The export never sees the Anthropic key.
- **Cross-site requests are refused.** Every `PUT`, `POST` and `DELETE` answers `403 {"error": "cross-site request refused"}` when the browser says another site sent it: an `Origin` header whose host is not the request's `Host`, or `Sec-Fetch-Site: cross-site`. A request with neither header (curl, cron, the MCP server's client) is not affected, and neither is the page itself. Ask makes the same check, with its own message. This stops a web page you visit from changing your triage marks or starting an export through your browser; it is not a login.
- **Response headers.** Every response, errors and `304`s included, carries `X-Content-Type-Options: nosniff`, `Referrer-Policy: same-origin` and `Content-Security-Policy: frame-ancestors 'none'` (the page can't be framed). There is no `script-src` policy: the page is one file with inline script.

## Log rotation

On Alpine the installer adds `logrotate` and writes `/etc/logrotate.d/steam-backlog-triage`, covering only this app's two files, `/var/log/steam-backlog-triage/dashboard.log` and `/var/log/steam-backlog-triage/backlog.log` (the cron export's output): weekly, 8 kept, compressed, `copytruncate` since both stay open. Re-running the installer rewrites that one file and touches no other logrotate config. Alpine runs logrotate from its daily periodic job. On other systems, rotate those files however you rotate logs.

## Stale or failed exports

After every export run, from cron or the **Refresh library** button (both go through `run-export.sh`), the exporter writes `run_status.json` in the data directory:

```json
{"version": 1, "last_attempt": "2026-11-10T19:40:03Z", "last_ok": "2026-11-03T04:15:41Z", "consecutive_failures": 1, "error_class": "hltb"}
```

`error_class` is `null` after a good run, else the stage that failed: `steam` (the Steam API or Deck ratings), `details` (store details, tags or reviews), `hltb` (HowLongToBeat) or `other`. It is never error text; the detail is in the export log on the server. A run that wrote a library but had to give up on a step, or was interrupted, counts as failed. `last_ok` is kept from the previous file when a run fails, and `consecutive_failures` goes back to 0 on success. A run that never reaches the exporter (no keys set, or another export holding the lock) writes nothing. `GET /api/run-status` returns the file, or `null` before the first run.

The page shows one dismissible banner when the last run failed (*Library data last refreshed …. The last refresh failed (hltb); see the export log on the server.*) or the library is more than 10 days old (*Library data was last refreshed 12 days ago; see the export log on the server.*). Dismissing it lasts for the browser tab's session; a new failure shows it again. With no `run_status.json` yet, only the age check applies.

### Deep health check

`GET /healthz` answers `200` and `{"status": "ok", "commit": "<sha>"}` whenever the server is up: `commit` is the first line of `COMMIT` beside the code (written by ha-deploy's release mode, or by the installer from its git checkout), read on every request, or `null` without one. `GET /healthz?deep=1` answers `200` or `503` with JSON:

```json
{"ok": true, "build": "a1b2c3d", "commit": "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678", "last_ok": "2026-11-10T04:15:41Z", "age_seconds": 52000, "consecutive_failures": 0}
```

`ok` is true when the last run succeeded (`consecutive_failures` is 0) and `last_ok` is at most 10 days old. Without `run_status.json`, `last_ok` falls back to the library file's modification time; with no library either, `last_ok` and `age_seconds` are `null` and `ok` is false. `build` is the short commit the server was installed from: the first 7 characters of `COMMIT` when there is one; otherwise the installer stamps it into the installed copy of `backlog_server.py` when it runs from a git checkout, and a copy from `git archive` carries it too (`.gitattributes` marks the file `export-subst`). Anywhere else it is `unknown`.

A Home Assistant REST sensor (host is a placeholder; the endpoint needs no login, so keep it on your LAN):

```yaml
binary_sensor:
  - platform: rest
    name: Backlog library fresh
    resource: http://steam.example.com:8484/healthz?deep=1
    method: GET
    device_class: problem
    value_template: "{{ 'OFF' if value_json.ok else 'ON' }}"
    json_attributes: [build, last_ok, age_seconds, consecutive_failures]
    scan_interval: 3600
```

The `503` carries the same JSON body, so the sensor can read `ok: false`; if your Home Assistant version marks a REST sensor unavailable on a non-200 answer instead, that is a signal too.

## API

Every response carries `X-Backlog-Server: 1` and `X-Backlog-Api: 2` (and the headers listed under [Security](#security)). `PUT`, `POST` and `DELETE` from another site get 403.

| Method | Path | |
|---|---|---|
| GET | `/` | Dashboard |
| GET | `/stats` (also `/stats/`) | The same page, showing its Statistics view |
| GET / PUT | `/api/library` | The current export (PUT replaces it; used by the page's **Load export** button) |
| GET / PUT | `/api/triage` | Triage marks; PUT `{"appid": 620, "lane": "next"}` (`""` clears) |
| GET / PUT | `/api/notes` | Notes; PUT `{"appid": 620, "note": "..."}` (`""` clears; up to 2,000 characters) |
| GET / PUT | `/api/order` | Up next order; PUT `{"order": [620, 1145360]}` (distinct app ids) |
| GET | `/api/prefs` | The couch-score weights: `{"weights": {...}, "default": bool}` |
| PUT | `/api/prefs` | Body required: `{"weights": {"deck": 1.5}}` (nothing else); absent keys reset to 1, `{"weights": {}}` resets all; If-Match honored |
| GET | `/api/history` | `{"days": [...], "lanes": [...]}`: the day rows and the lane changes the server has recorded (see [History](#history)). Read-only |
| GET | `/api/play-history` | `{"since": ..., "days": [...]}`: the playtime changes of the last 63 days, with everything older folded into one entry (see [History](#history)); `since` is `null` when there is no log. Read-only |
| POST | `/api/export` | Start an export in the background: 202, or 409 if one is already running. The request needs `Content-Type: application/json` (415 otherwise) |
| GET | `/api/export/status` | The running or last export: `state`, `phase`, `progress`, recent redacted log lines, and whether the library changed |
| GET | `/api/run-status` | `run_status.json`: how the last export run ended (see [Stale or failed exports](#stale-or-failed-exports)), or `null` |
| GET | `/healthz` | `{"status": "ok", "commit": ...}`; with `?deep=1`, 200 or 503 and JSON: `ok`, `build`, `commit`, `last_ok`, `age_seconds`, `consecutive_failures` |

**ETags.** The library, triage, notes, order, history, and play history responses carry an `ETag`, and send `304 Not Modified` when you send a matching `If-None-Match`. A PUT to triage, notes or order may send `If-Match` with an ETag from an earlier GET; if the resource has changed since, the server answers `412` with the current ETag and writes nothing. Without `If-Match` a PUT works as it always did, which is how the page uses them. Each successful PUT also returns the value it replaced as `previous`.

**Exports.** `POST /api/export` runs `run-export.sh` (or `--export-cmd PATH`) as a child process, one run at a time. The server never sees your keys; `run-export.sh` reads the env file itself: `STEAM_ENV_FILE` when set (the init script sets it to `/etc/steam-backlog-triage/steam.env`), else `~/.steam-env`, so the server's user needs one of the two. A run takes a lock on `<data>/.export.lock`, so a cron export counts as a running export too: the status shows it with `origin: "external"`, and a POST gets 409. Cron and the server must therefore use the same data directory. Log lines in the status are redacted (SteamID, key parameters, paths, IP addresses); the full output stays in `export-last.log` in the data directory (mode 600). A run over `--export-timeout` seconds (default 10800) is stopped with SIGINT, then SIGTERM, then SIGKILL, so the exporter can save its cache. A server with no export command answers 501.

The couch-score weights are saved in `prefs.json` in the data directory; the server is its only writer. A missing file means every weight is 1, and a file that can't be read, or a weight in it that isn't valid, is replaced by 1 (with one line in the server log naming what was wrong). Ask ranks with the saved weights.

## History

The server keeps three small files in the data directory, next to `triage.json`: two so the Statistics page can show whether the backlog is shrinking and what you finished, and `play_log.jsonl`, which lets the page estimate how long a game will take at your pace. Nothing in them leaves the machine: they are only read by `GET /api/history`, `GET /api/play-history`, and the page. Ask and the MCP server do not see them.

| File | One line is | Written |
|---|---|---|
| `lane_log.jsonl` | a lane change: `{"ts": 1767225600, "appid": 620, "from": "next", "to": "done"}` (`ts` is UTC seconds, `""` means no lane) | when a triage write changes a game's lane, whoever sent it (the page or the MCP server). A write that changes nothing logs nothing |
| `history.jsonl` | a day: `date` (the server's local date), `games`, `never`, `tried`, `played`, `backlog`, `laneCounts`, `backlogHours`, `backlogWithTime`, `playHours` | after a lane change and after a library appears or changes: an export started from the page, one cron ran (the server looks every 30 seconds, `--library-poll SECONDS`, `0` turns it off) or a file loaded on the page. A second write the same day replaces that day's row |
| `play_log.jsonl` | a day a game's total playtime changed: `{"date": "2026-12-28", "play": {"620": 754}}`, minutes of total playtime per appid, holding only the games that changed. The first line is the baseline: every game with playtime | after a library appears or changes. A second write the same day merges into that day's line |

The counts are computed with the same rules as the page: *backlog* is not played (under 2 h) and not in Skip or Done, and `backlogHours` adds up the main-story times of those games, with `backlogWithTime` saying how many had a time. Starting the server writes nothing, with one exception: the first start with a library and no `play_log.jsonl` writes a baseline of every game with playtime. A day on which you neither triage nor export has no row in `history.jsonl`.

**Retention.** `history.jsonl` keeps a row per day for 2 years, then the last row of each month. `lane_log.jsonl` keeps the newest 50,000 lines. Both are rewritten whole (written to a temporary file, then renamed) when they are pruned. `play_log.jsonl` keeps 400 days, with older lines folded into one baseline line; it is rewritten whole through a temporary file and a rename on every write. A file that cannot be written is reported on stderr and never fails the triage write you just made.

**Starts when you deploy.** There is no backfill: history begins the day this version first records something. Until 7 days are recorded the Trend section says "Collecting since <date>" and shows today's numbers instead of lines. The *Finished* list works from the first lane change; it lists games whose latest change was to Done and that are still Done. Day rows use the server's local midnight; the page shows lane changes in your browser's time zone. The library has no "date added" field, so *Added* is how much the library grew between recorded days.

**Back up** (they are plain text, and not recoverable once lost): copy `lane_log.jsonl`, `history.jsonl`, and `play_log.jsonl` along with `triage.json`, `notes.json` and `order.json`, for example `cp -a /var/lib/steam-backlog-triage/*.json /var/lib/steam-backlog-triage/*.jsonl /path/to/backup/` (the Alpine installer's data directory; `~/exports` without it). To read the newest line of each: `tail -n 1 lane_log.jsonl history.jsonl play_log.jsonl`.

## AI search (Ask)

**Ask** lets you question your backlog in plain language ("short Deck Verified games I've never launched", "what in Up next runs well on Linux?") at `https://steam.example.com/ask`. It answers with the matching games as the same rows the list shows, so you can move them between lanes and edit notes from there. A small **Ask** pill appears next to the page title when it is on. Ask is off until an API key is set, and it only exists on the self-hosted server (not in the Claude artifact copy).

Ask also knows what you've been playing: "what was I playing on the Deck?" uses the `progress` filter (`inprog`, `deck`, `unstarted`, `deckonly`, `mostdeck`, `mostelse`, `nodeck`), "most Deck time first" the `deckplay` sort, and "how much of my playtime is on the Deck?" the `where_played` statistics dimension.

It can also answer "what can I finish in 5 hours?" or "what is nearly done?": it filters by hours of time left (any number, not only the page's presets) and sorts by the `left` sort, least first, with the same estimate the page shows.

Ask can filter and count by Steam tags ("Metroidvanias under 10 hours", "how many Souls-likes do I own?"). It matches tags as loosely as the page does, and it is told that a game may have no tag data (unknown, not "no tags").

**Setup**

1. In the Anthropic Console, create an API key, ideally in its own workspace with a monthly spend limit.
2. Edit the settings file the installer created and fill in the lines below: `vim /etc/steam-backlog-triage/ask.env` (as root). Type the key into the file yourself; don't paste it into a chat, a ticket or a shell command line.
3. Run `rc-service backlog-triage restart`.

The file is `KEY=VALUE` lines; quotes are optional and `#` starts a comment. The server refuses to read it if others can read or write it, or if the group can write it; the group may read it only when the file is owned by root (the installer's `root:backlog-triage`, mode 640). Without the installer, `chmod 600` it. The installer creates it empty and never touches an existing one, so re-running the installer keeps your settings. If you don't use the installer, pass `--ask-env PATH` to `backlog_server.py` (default `~/.config/backlog-triage/ask.env`).

| Setting | Default | Meaning |
|---|---|---|
| `ANTHROPIC_SEARCH_KEY` | empty (Ask is off) | API key |
| `ANTHROPIC_SEARCH_MODEL` | `claude-haiku-5-5` | Model used to answer |
| `ASK_DAILY_LIMIT` | `200` | Questions per day across everyone |
| `ASK_ACCESS_TEAM` | empty | Your Cloudflare Access team domain, e.g. `your-team.cloudflareaccess.com` |
| `ASK_ACCESS_AUD` | empty | The dashboard's Access application Audience (AUD) tag |
| `ASK_EMAILS` | empty (any user Access lets in) | Comma-separated emails allowed to ask, e.g. `you@example.com` |
| `ASK_LAN` | `0` | `1` lets direct requests from your LAN ask (see below) |

**Who can ask.** Ask needs to know who is asking, because it spends money. There are two ways in:

- **Through Cloudflare Access** (Tunnel + Access in front of the dashboard). The server checks the signed Access token on each request (RS256 signature, audience, issuer, expiry), so the `Cf-Access-Authenticated-User-Email` header alone is never trusted. Set `ASK_ACCESS_TEAM` and `ASK_ACCESS_AUD`, and optionally `ASK_EMAILS` to limit it to certain people. Find the team domain in Cloudflare Zero Trust under Settings, Custom pages (it is your `your-team.cloudflareaccess.com` name). Find the AUD under Access, Applications, your dashboard application, Overview, Application Audience (AUD) Tag. The application must cover the dashboard's own hostname, e.g. `steam.example.com`.
- **From your LAN**, with `ASK_LAN=1`. A request is accepted only if all of these hold: it comes straight from a private or loopback address, it carries no Cloudflare headers (`Cf-Ray`, `Cf-Connecting-Ip`), and you opened the page by IP address (`http://<server-ip>:8484/ask`), not by a hostname. The hostname rule stops a DNS-rebinding page from reaching Ask. If you put a reverse proxy on the same machine, leave `ASK_LAN` off: its requests arrive from a private address.

With neither set up, Ask answers 401. Leave `ASK_ACCESS_*` empty and `ASK_LAN` at `0` if you want it off even with a key.

**Limits.** A thread holds at most 5 questions (start a new question to clear it). Each question runs at most 5 rounds of lookups and 60 seconds, and at most 2 questions run at once (others get a "busy" answer you can retry). The daily cap counts questions since local midnight in the server's time zone; when it is reached Ask answers "daily limit reached" until the next day. `ASK_DAILY_LIMIT=0` turns every question away.

**Cost** (Claude Haiku 5.5, model id `claude-haiku-5-5`, at $0.10 / $0.50 per MTok input / output for prompts up to 100k tokens, checked 2026-11-07 at platform.claude.com/docs/en/about-claude/pricing and platform.claude.com/docs/en/models/overview):

- **Typical question** (2 to 3 rounds, about 10k input and 600 output tokens in total): about $0.0013.
- **Worst case:** one question can reach roughly 100 to 150k input tokens (up to 5 rounds, each resending about 4k tokens of instructions and tools, with several tool calls per round and each result up to 12,000 characters) and about 10k output tokens: about $0.015 to $0.02. The 40k-token forced-finish rule is checked only between rounds, so it does not cap this. Each round's prompt stays well under 100k tokens, so the base price applies.
- **At the default cap of 200 a day:** about $0.26 a day typically, and at most about $4 a day if every question hit the worst case ($0.02 x 200).

Prices change; check the pricing page, and the daily cap and a spend limit on the Console workspace are what bound spend.

**Data sent to Anthropic** (api.anthropic.com only): each question and the results of the lookups the model makes, which can include game names, lanes, your Up next order, your notes, playtimes and library facts. Never your SteamID, profile name, file paths or keys. Your API key stays on the server: it is read into memory, never logged and never sent to the browser.

**Log.** `ask_log.jsonl` in the data directory gets one JSON line per question: `ts`, `who`, `rounds`, `input_tokens`, `output_tokens`, `dropped_ids` and `status`. The question text is never stored. Entries older than 90 days are removed.

## Claude artifact mode

Notes and the Up next order are only saved by the self-hosted server. The artifact copy shows the lanes and the library but has no note or reorder controls. The Continue shelf appears there too when the library data has play times and last-played dates, and stays hidden when it doesn't.

`backlog.html` can also be published as a [Claude](https://claude.ai) artifact. When it isn't served by `backlog_server.py`, it stores the library and triage marks in the artifact's database. It also offers an "Ask Claude for a pick" box. Self-hosted, these features simply stay off.

## Data sources

- Steam Web API: library and playtime.
- Steam store: Steam Deck compatibility and store details, and user tags through the store's `GetItems` and `GetTagList` services. These are the store front end's own calls, not a documented API, and `GetItems` only returns tags when asked with `include_tag_count` (`include_tag_ids` is silently ignored), so a change on Steam's side would show as games with no tags, not as a failed export.
- ProtonDB: community Proton compatibility summaries. This is an unofficial endpoint, so missing or unexpected data is shown as unknown.
- HowLongToBeat, through `howlongtobeatpy`, which uses an unofficial API that can change. If it breaks, exports still complete without length times.

This project isn't affiliated with Valve, HowLongToBeat or any store.

## Tests and CI

The product needs only the Python standard library. The tests use `unittest`, and CI adds test-only tools (node, Playwright, shellcheck) that are never installed on a server.

```sh
# Server routes, export endpoints, exporter (against a mock Steam), run-export.sh, privacy scanner, score parity
python3 -m unittest -v tests.test_server tests.test_export_endpoints tests.test_exporter \
  tests.test_run_export tests.test_privacy_scan tests.test_score_vectors tests.test_stats \
  tests.test_backlog_query tests.test_access_jwt tests.test_ask tests.test_hardening tests.test_history tests.test_pace

# The page in a real browser (pip install -r tests/browser/requirements.txt && playwright install chromium)
python3 -m unittest -v tests.browser.test_page tests.browser.test_filters tests.browser.test_stats_page \
  tests.browser.test_ask_page tests.browser.test_health_banner

# The Alpine installer, stubbed (changes /etc and /opt: run it in a container)
docker run --rm -v "$PWD":/src:ro python:3.12-alpine sh /src/tests/installer/check.sh

# shellcheck, py_compile, systemd-analyze verify
sh .github/scripts/lint.sh
```

What each part checks:

- **Server tests** cover every route in the API table above, using [`docs/backlog-api-contract.md`](https://github.com/SDNick484/mcp-server-steam-backlog/blob/main/docs/backlog-api-contract.md) in the MCP server's repository as the expected behavior (the contract text is quoted in each test's docstring).
- **Export endpoint tests** use stub scripts for `--export-cmd`: 202, 409 while running (including a lock held by another process), exit codes, timeouts, and redaction of a fake key, an IPv4 address and a SteamID in the status lines.
- **Exporter tests** run the real exporter against a local mock of the Steam API, the store and ProtonDB (`STEAM_API_BASE`, `STEAM_STORE_BASE`, `PROTONDB_BASE`), with `--limit`, without `howlongtobeatpy`, cache reuse, ProtonDB garbage, and a 429 followed by success. Sleeps are replaced by a recorder, so the suite never waits.
- **Score parity** runs the page's `score()` under node against `tests/score_vectors.json`. In CI a missing node is a failure, not a skip.
- **Hardening tests** (`tests.test_hardening`): the same-origin guard on every mutating route, the response headers on 200, 304, 403, 404 and error pages, the exporter's `run_status.json` (shape, classification, `last_ok` kept on failure), the deep health matrix and the build id (including a `git archive` of a temp repo). The browser test for the banner covers failed, stale, both, healthy and dismissed.
- **Page test** loads `backlog.html` in Chromium with no console errors, checks that lanes, the Up next order and notes persist across a second load, and that **Refresh library** runs a stub export and reloads.
- **Installer test** runs `install/alpine.sh` in `python:3.12-alpine` four times over an older `/home/steam` install: the move (this app's files copied, the shared `run_status.json` not, `/home/steam` untouched, the crontab block moved and Steam Wishlist Deals' kept), then re-runs that keep `steam.env`, `ask.env`, and `/etc/conf.d/backlog-triage`, never repeat the move, and change only the options given, and a run under release mode that leaves the code, the init script, and the service alone. It also checks the owners and modes, the crontab line (run against a stand-in), the logrotate file, `COMMIT`, and the build stamp.
- **Release tests** (`tests.test_release`) keep `deploy/app.toml`, `deploy/build.sh`, and `deploy/backlog-triage.initd` in step with the installer. The **release** job (`deploy/rehearse.sh`) runs the real ha-deploy adopt, deploy, and rollback in `alpine:3.24`.
- **MCP contract tests**: CI checks out [`mcp-server-steam-backlog`](https://github.com/SDNick484/mcp-server-steam-backlog) at a pinned commit and runs its `tests/test_contract.py` against this checkout's server (`BACKLOG_CHECKOUT`, `BACKLOG_REQUIRE_REAL=1`). A weekly run does the same against that repo's `main`. Bump `MCP_PINNED_REF` in `.github/workflows/ci.yml` when the contract changes.

CI runs on pushes to `main`, pull requests, weekly, and on demand. The unit tests run on Python 3.11 to 3.14; the other jobs use one version. Every third-party action is pinned to a full commit SHA with its version in a comment, and Dependabot updates them weekly, along with the test-only Playwright pin in `tests/browser/requirements.txt`.

### Privacy scan

This repository is public, so a CI job (`.github/scripts/privacy_scan.py`) fails if a tracked file or a commit contains a SteamID, an IPv4 address that isn't loopback, documentation (RFC 5737) or private (RFC 1918), an email that isn't a `noreply` or `example` address, or any term from a private denylist. CI logs are public too, so the scanner prints only the file, line and rule, never the matched text. Files under `tests/fixtures/` may contain IP addresses, but never SteamIDs.

The denylist holds things no pattern can know (your hostnames, domain, name, time zone, device names). It lives in a repository secret, so it is never committed. To add it:

1. On GitHub, open this repository and choose **Settings**.
2. In the left sidebar, choose **Secrets and variables**, then **Actions**.
3. Under **Repository secrets**, choose **New repository secret**.
4. Name it exactly `PRIVACY_DENYLIST`.
5. In **Secret**, enter one term per line. Matching ignores case and looks at file contents, file names and commit messages. Lines starting with `#` are ignored.
6. Choose **Add secret**.

Until it exists, the job runs the pattern checks only and shows a warning. Pull requests from forks, and Dependabot's, can't read the secret and get the same warning. To check locally: `PRIVACY_DENYLIST="$(cat my-terms.txt)" python3 .github/scripts/privacy_scan.py`. A line can opt out with the text `privacy-scan: allow` (say why beside it).

## License

MIT
