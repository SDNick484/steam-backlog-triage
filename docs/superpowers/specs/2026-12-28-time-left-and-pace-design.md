# Time left and pace: design

Status: draft 2026-12-28, revised 2026-12-29 with the owner's decision on §5.2. Nothing in this document is implemented yet.

Read against: steam-backlog-triage `dda3f0b` (main). Names below are functions and constants at that commit.

## 1. Intent

The owner has little time to play, and some games are long, so one game stays in progress for weeks or
months. The dashboard ranks what to start, but says little about what is under way. For a game in
progress the owner wants to know **about how much time is left**, and how long that is **at the pace
they actually play**.

Both numbers are rough by nature. HowLongToBeat times are averages, and Steam playtime includes idling.
The page must present them as estimates ("≈", "about"), never as exact figures.

## 2. Goals, non-goals, anti-goals

Goals:

- Every game with a known length shows an estimate of the time left.
- The owner can sort by time left and filter to "can be finished in N hours or less".
- Ask and the MCP server can answer the same question, with the same numbers as the page.
- A game being played shows a forecast at the owner's pace ("about 3 weeks at 4 h a week").
- The Statistics page says how many hours the in-progress games hold and what that is at the overall pace.
- Per-game playtime starts being recorded now, because it cannot be backfilled later.

Non-goals (this round):

- Achievements, or any other new call to Steam per game.
- Any change to the couch score, its terms or its weights. `tests/score_vectors.json` scores do not move.
- Pace in Ask or in the MCP server. Pace is a page feature for now (see §6.5).
- A "tonight" picker, or anything that changes lanes automatically.

Anti-goals:

- A negative or zero "time left" on a game the owner is still playing.
- A forecast shown from too little data, such as one busy evening turned into a weekly pace.
- The page, `backlog_query.py` and Ask disagreeing about time left for any game.

## 3. What the code does today

- `mainH(g)` is the main-story time, or main + extras when there is no main time. `mainLen(g, src)` is
  the time for the "Length from" choice (`main`, `extra`, `complete`), which the length filter uses.
- `inProgress(g)` (`PROG_RULE = { doneFrac: 0.8, recentDays: 365 }`): launched, not in Skip or Done, a known
  `mainH`, under 80% of it played, played within a year. `backlog_query.in_progress` mirrors it.
- The Continue shelf (`renderContinue`, `contCard`) shows up to 6 in-progress games, newest first, as
  "12 h of ~45 h" and a share-on-Deck bar. It does not say what is left, and a game leaves the shelf at 80%.
- Sorts are `score, short, name, recent, most, mc, deckplay` (`filtered()` and `backlog_query.SORTS`).
- History is library-wide: `history.jsonl` holds one row per day with `playHours` among its totals, and
  `lane_log.jsonl` holds lane changes (written by `History.log_lane`). Nothing is recorded per game.
  `record_history()` writes the day row to `history.jsonl`. It runs from `check_library()` when the library
  file changes and from `note_lane_change()` on every lane change. It does not run when the server starts:
  `_hist_etag` is seeded with the library already on disk.
- The page fetches `/api/history` only in stats mode, and that response carries the whole lane log.
- `normalizeGame` in the page and `normalize` in `backlog_query.py` both build a game from a fixed list of
  fields, so a new export field reaches neither until it is added there.
- `mcp-server-steam-backlog` vendors `backlog_query.py` verbatim, locked to a commit (`scripts/sync_query.py`,
  `query.lock`), so a rule changed here reaches it only on a re-sync.
- The exporter reads `playtime_forever`, `playtime_deck_forever` and `rtime_last_played` from
  `GetOwnedGames`. It does not read `playtime_2weeks`.

## 4. Approaches

Three were laid out, smallest first:

- **A. Show it.** "≈ 12 h left" on Continue cards and rows. Page only. Cheap, but the number cannot be
  sorted or filtered, and Ask cannot use it.
- **B. Show it and make it usable.** A, plus a sort, a "finishable in N hours" filter, the mirror in
  `backlog_query.py`, and a total on the Statistics page.
- **C. B plus pace.** B, plus a forecast in weeks at the owner's pace, which needs per-game playtime
  over time.

**The owner picked C.** The reason given for B over A was that the number matters most when it can be
sorted and filtered. Pace was first proposed as a follow-up because the recorded history takes weeks to
become useful. §6 closes that gap with Steam's own two-week figure, so pace works on the first export.

## 5. Time left

### 5.1 The rule

For a game `g` and a length source `src`:

- `len` = `mainLen(g, src)` in hours. For `src = main` only, fall back to main + extras when there is no
  main time, exactly as `mainH` does today, so the default view agrees with the Continue shelf.
- The game is in Skip or Done: time left is **unknown**. A closed game has nothing left, whatever its
  playtime, so it never shows a time left, never matches the filter and sorts with the unknowns.
- No `len`: time left is **unknown**.
- `g.playtime < len * 60`: time left is `len * 60 - g.playtime` minutes.
- Otherwise the game is **past the usual length**. Time left is unknown, not zero.

One pure function in the page (`timeLeft(g, src)` or similar, reading the game's lane the way `inProgress`
does) returns minutes, or a marker for "past", or null. `backlog_query.py` mirrors it. Everything below uses it; nothing recomputes the subtraction.

`src` is the page's "Length from" choice (`S.f.dsrc`) everywhere time left is shown, sorted or filtered.

### 5.2 In progress, changed

**Decided by the owner: a game stays in progress until it is marked Finished (or Skipped).** The 80% cap
goes away: `PROG_RULE.doneFrac` is removed, and `inProgress` no longer compares playtime with the length.
The other conditions are unchanged: launched, not in Skip or Done, a known `mainH`, played within a year.
The rule keeps using `mainH`, not the "Length from" choice.

The known cost, accepted: an endless game (a roguelike, a multiplayer game) played this year and given
no lane counts as in progress, and shows "Past the usual length". The Continue shelf still shows only the
6 most recently played, and the way to clear one is to give it a lane.

This changes which games the "In progress" filter matches, in the page and in the mirror, in the same PR:
the pinned 80% edge in `tests/test_backlog_query.py`, Ask's tool text in `ask.py` that describes the rule,
and the README.

### 5.3 Where it shows

- **Continue card:** the "12 h of ~45 h" line becomes "≈ 33 h left · 12 of ~45 h". Past the length:
  "Past the usual length · 47 of ~45 h". The pace line of §6.4 goes under it.
- **List row:** next to the existing length, "≈ 33 h left" for a game that has been launched and has
  time left. A game never launched shows only its length, as now (its time left is its length).
- **Sort:** a new sort `left`, "Least time left". Known times ascending; past and unknown go last, in
  name order.
- **Filter:** a new "Time left" control in the filter panel, "N hours or less", with presets that fit
  short sessions (2, 5, 10, 20 h) and Any. It matches games whose time left is known and at most N hours.
  Past and unknown never match. A game never launched matches when its whole length fits. It is stored
  in the URL hash like every other filter and combines with them (with "In progress" it answers "what
  can I wrap up this week").
- **Statistics:** one tile, "In progress: G games, ≈ H h left", over the in-progress games in the
  current filter, with how many of them are past the usual length left out of H.

### 5.4 The mirror, Ask and the MCP server

- `backlog_query.py` gains the same function, the `left` sort in `SORTS`, the filter field, and
  the in-progress change. `stats_for` returns the new total. The parity tests (`test_backlog_query`,
  `test_stats`, and the vectors where in-progress appears) cover each.
- Ask's tools accept the new sort and filter, and results carry time left in hours, so "what can I
  finish in 5 hours" works. Ask stays read-only.
- The server's JSON API adds nothing and removes nothing; `API_VERSION` and `SCHEMA_VERSION` do not
  change. The MCP contract tests must stay green at the current pin.
- Because the MCP server vendors `backlog_query.py`, its "in progress" stays at 80% and it has no time
  left until it re-syncs. That gap is accepted between PR 1 merging here and step 3 of §8, which re-syncs
  the copy, exposes the new sort and filter in its tools, and then bumps `MCP_PINNED_REF` here.

## 6. Pace

### 6.1 Two sources

- **Steam's two-week figure.** The exporter adds one additive field per game, `playtime2w`: minutes
  played in the last two weeks, from `playtime_2weeks` in the `GetOwnedGames` response it already
  fetches (absent means 0). The builder must confirm the field's presence and unit against a real
  response or Steam's documentation before relying on it, and add it to the mock Steam fixture. The page's
  `normalizeGame` gains the field. `backlog_query.py` does not: Ask never sees it (§6.5).
- **A per-game play log.** The server records playtime per game over time (§6.2), which gives a
  steadier eight-week window once enough has been recorded.

### 6.2 The play log

A new file in the data directory, `play_log.jsonl`, next to `history.jsonl`. One line is one day on which
playtime was seen to change: `{"date": "2026-12-28", "play": {"620": 754, "400": 1310}}`. `date` is the
server's local date, as in `history.jsonl`. `play` maps appid to total minutes, and holds only the games
whose playtime differs from the last value logged for them.

- Written by `backlog_server.py` only, from `record_history()`. That hook also fires on every lane change
  and on a library loaded through the page, so the write compares first: when no game's playtime differs
  from the last logged value, nothing is written. A second write the same day merges into that day's line.
- The first line is a baseline holding every game with playtime above 0. A game absent from the baseline
  and from every later line had 0 minutes. That is what lets a later window say how much was gained.
- **The baseline is also written when the server starts**, if `play_log.jsonl` does not exist and a
  library does. Without this, nothing is logged until the next export, which is weekly by default. This
  is the one exception to the README's "Starting the server writes nothing", and the README says so.
- Best effort, like the other history files: a write failure is reported on stderr and never fails the
  request or the history row.
- Retention: 400 days. When older lines are pruned, they are folded into one new baseline line dated the
  oldest kept day, so every game's starting value survives. Rewritten whole (temporary file, then rename).
- It is not a new top-level shipped file: nothing changes in `install/alpine.sh` or `deploy/build.sh`.
  The README's backup section adds it to what to copy.
- Read through a new read-only route, `GET /api/play-history`: the lines of the last 63 days, plus one
  merged baseline line for everything older, and `since`, the date of the oldest line in the file. It
  carries the `SECURITY_HEADERS` like every route. `/api/history` is unchanged. `API_VERSION` does not
  change (the route is additive). The page fetches it in list mode, only when the Continue shelf has a
  game and a server is present. Ask and the MCP server do not read it.

### 6.3 The pace rule

The library is exported weekly by default, so the log usually has one line a week, and pace is always
measured **between two logged days**, never up to today.

Weekly pace for a game, in minutes per week, computed in the page:

1. Take the newest logged day `B` and the oldest logged day `A` that is no more than 56 days before `B`.
   If `A` and `B` are at least 28 days apart: pace is the game's playtime on `B` minus its playtime on `A`,
   divided by the weeks between them. A game's playtime on a day is its newest value logged on or before
   that day, or 0 if it has none.
2. Otherwise, or with no server (the artifact copy): pace is `playtime2w / 2`. That figure is as old as
   the last export, which is accepted for an estimate.
3. No pace when the game was not played in the 28 days before the last export, or when the result is
   under 30 minutes a week. The page then shows time left alone.

Overall pace, for the Statistics page, comes from `history.jsonl`'s existing `playHours`: the gain
between the first and last recorded day in the last 56 days, per week between those two days. It needs at
least 14 days between them; until then the line is left out.

The export schedule does not change in this work.

### 6.4 Where it shows

- **Continue card**, under the time-left line: "about 8 weeks at 4 h a week". Units: weeks up to twelve
  ("under a week", "about 1 week"), months beyond. No days: the data is weekly. Always "about".
- **Statistics**, under the new in-progress tile: "At about 5 h a week, that is about 7 weeks", from
  the overall pace.
- Not on list rows, and not as a sort or filter. Pace exists for only a handful of games at a time.

### 6.5 Why pace stays out of Ask and the MCP server

History is deliberately not visible to either today (README, "History"). Keeping pace in the page
keeps that boundary and avoids a second parity surface for a rule that will likely be tuned once real
data exists. `playtime2w` is in the library file, so a raw reader of `/api/library` such as the MCP client
can see it, which is harmless. Ask cannot, because `backlog_query.normalize` does not carry it.

## 7. Constraints

All of CLAUDE.md's rules for changes apply. The ones this work touches:

- The page is the reference: change the page, then `backlog_query.py`, the vectors and tests, in one PR.
  `SCORING.md` changes only if it describes the in-progress rule.
- Python standard library only; `backlog.html` stays one file with no chart library.
- Export fields are additive; versions do not change.
- Only `backlog_server.py` writes data files, under its lock, with `atomic_write` where files are replaced.
- Game names are untrusted text and go through `esc()`.
- README updated in the same PR: History (the new file, retention, backup), the filter and sort, and
  the exporter's new field.

## 8. Suggested order

Three steps, each shippable alone:

1. **Time left** (§5): page, mirror, Ask, tests. No server or exporter change.
2. **Pace** (§6): exporter field, play log, `GET /api/play-history`, page.
3. **MCP re-sync**, in `mcp-server-steam-backlog`: sync the vendored `backlog_query.py`, expose the new
   sort and filter, then a small PR here bumping `MCP_PINNED_REF`.

Recording the play log is the part that cannot be backfilled. If PR 1 is slow, the log (§6.2 without
any page change) can go first as its own small PR.

## 9. Calls made by the designer, not by the owner

The owner chose approach C, said the need is "about how much time is left", roughly, from HLTB data, and
decided that a game stays in progress until marked Finished (§5.2).
Everything else here is a proposal to confirm or correct:

- Past the usual length reads as unknown, never zero or negative (stated to the owner, not objected to).
- Time left follows the "Length from" choice; the in-progress rule stays on main story.
- Never-launched games match the "N hours or less" filter by their whole length.
- Filter presets 2, 5, 10 and 20 hours.
- Pace windows: up to 56 days, 28 days of log before it replaces Steam's figure, 30 minutes a week floor.
- Pace is page-only; achievements are out of this round.
- Games in Skip or Done have no time left.
- The play log is one line per day, read through its own route, and its baseline is written at startup.
- Pace is measured between logged days, in weeks, and the weekly export schedule stays.
- The MCP server lags the page until step 3; that step is part of this work.
- Three steps, in the order above.

## 10. Left to the builder

Names of functions, hash keys and CSS classes; the exact wording and layout within §5.3 and §6.4,
following the page's existing style; test structure; how the server holds the last logged playtime in
memory between writes; passing a clock into `statsFor` and `stats_for` for the in-progress tile; where the
new filter sits in Ask's `find` relaxation order; whether the filter is a segmented control or a select.
