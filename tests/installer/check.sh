#!/bin/sh
# tests/installer/check.sh - run install/alpine.sh four times with the system commands stubbed, and check what a
# re-run must keep and must not duplicate, the move from the older /home/steam layout, and what the installer leaves
# alone once ha-deploy's release mode has the code.
#
# It changes /etc, /opt, /var and /home, so it only runs where that is safe: inside the python:3.12-alpine CI
# container, or anywhere else when INSTALLER_TEST_OK=1 (a throwaway VM or container). On a machine that isn't
# Alpine, set FAKE_USERS=1 as well: addgroup, adduser, and chown are stubbed, since there is no BusyBox adduser.
#
#   docker run --rm -v "$PWD":/src:ro python:3.12-alpine sh /src/tests/installer/check.sh
set -eu

SRC=$(cd "$(dirname "$0")/../.." && pwd)
if [ "${INSTALLER_TEST_OK:-}" != 1 ] && [ ! -f /.dockerenv ] && [ ! -f /etc/alpine-release ]; then
  echo "Refusing to run: this changes /etc, /opt, /var and /home. Use a container, or set INSTALLER_TEST_OK=1." >&2
  exit 2
fi

STUBS=$(mktemp -d)
CALLS=$STUBS/calls.log
: > "$CALLS"
made_alpine_release=0
fail=0

# shellcheck disable=SC2329  # runs from the EXIT trap
cleanup() {
  [ "$made_alpine_release" = 1 ] && rm -f /etc/alpine-release
  rm -f "$LROTHER"
  rm -rf "$STUBS"
}
trap cleanup EXIT

ok()  { printf 'ok    %s\n' "$1"; }
bad() { printf 'FAIL  %s\n' "$1" >&2; fail=1; }
check() { # check "description" command...
  desc=$1; shift
  if "$@" >/dev/null 2>&1; then ok "$desc"; else bad "$desc"; fi
}
count() { grep -c "$1" "$2" || true; }
owner_mode() { stat -c '%U:%G %a' "$@" | sort -u; }

# ---- stubs: record the call, do nothing
for cmd in apk rc-service rc-update wget ip; do
  cat > "$STUBS/$cmd" <<EOF
#!/bin/sh
echo "$cmd \$*" >> "$CALLS"
exit 0
EOF
  chmod +x "$STUBS/$cmd"
done
# git: answers `rev-parse HEAD` with $FAKE_GIT_HASH, or fails like a directory that is not a checkout.
cat > "$STUBS/git" <<'EOF'
#!/bin/sh
[ -n "${FAKE_GIT_HASH:-}" ] && { echo "$FAKE_GIT_HASH"; exit 0; }
exit 128
EOF
chmod +x "$STUBS/git"
if [ "${FAKE_USERS:-}" = 1 ]; then
  for cmd in addgroup adduser chown; do
    printf '#!/bin/sh\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUBS/$cmd"
    chmod +x "$STUBS/$cmd"
  done
  # shellcheck disable=SC2016  # the stub's own $1 and $@ must stay literal
  printf '#!/bin/sh\n[ "${1:-}" = backlog-triage ] && exit 1\nexec /usr/bin/id "$@"\n' > "$STUBS/id"
  chmod +x "$STUBS/id"
fi
PATH="$STUBS:$PATH"
export PATH

[ -f /etc/alpine-release ] || { echo "3.20.0" > /etc/alpine-release; made_alpine_release=1; }

# ---- a venv that is already there, so the installer doesn't try to reach PyPI
PREFIX=/opt/steam-backlog-triage
mkdir -p "$PREFIX/venv/bin"
PYBIN=$(command -v python3)
ln -sf "$PYBIN" "$PREFIX/venv/bin/python"
printf '#!/bin/sh\necho "pip $*" >> "%s"\nexit 0\n' "$CALLS" > "$PREFIX/venv/bin/pip"
chmod +x "$PREFIX/venv/bin/pip"

SVC=backlog-triage
DATA=/var/lib/steam-backlog-triage
ETC=/etc/steam-backlog-triage
ENVF=$ETC/steam.env
ASKF=$ETC/ask.env
CONF=/etc/conf.d/backlog-triage
TAB=/etc/crontabs/backlog-triage
INIT=/etc/init.d/backlog-triage
LR=/etc/logrotate.d/steam-backlog-triage
LOGDIR=/var/log/steam-backlog-triage
LROTHER=/etc/logrotate.d/other-app-for-installer-check
OLD_HOME=/home/steam
OLD_TAB=/etc/crontabs/steam
OLD_SAVED=/etc/steam-backlog-triage.conf
SHA1=0123456789abcdef0123456789abcdef01234567
SHA2=fedcba9876543210fedcba9876543210fedcba98
# Start from a machine that has the older install only (matters when this is re-run in the same VM).
rm -rf "$DATA" "$ETC" "$LOGDIR" "$OLD_HOME" "$PREFIX/current" "$PREFIX/releases"
rm -f "$CONF" "$TAB" "$INIT" "$LR" "$OLD_SAVED" "$PREFIX/COMMIT"
mkdir -p /etc/crontabs /etc/init.d /etc/logrotate.d

# Another application's logrotate file: the installer must leave it alone.
printf '/var/log/other-app.log {\n    daily\n    rotate 3\n}\n' > "$LROTHER"
cksum < "$LROTHER" > "$STUBS/lrother.sum"
others() { (cd /etc/logrotate.d && for f in *; do [ "$f" = steam-backlog-triage ] || cksum < "$f"; done); }  # every file but ours
others > "$STUBS/lrothers.sum"

# ---- the older layout: user steam, everything under /home/steam, shared with steam-wishlist-deals
mkdir -p "$OLD_HOME/exports" "$OLD_HOME/.config/backlog-triage" "$OLD_HOME/.config/wishlist-deals" "$OLD_HOME/logs"
for f in steam_backlog.json steam_backlog_cache.json triage.json notes.json order.json prefs.json lane_log.jsonl \
         history.jsonl; do
  echo "{\"old\": \"$f\"}" > "$OLD_HOME/exports/$f"
done
echo '{"from": "steam-wishlist-deals"}' > "$OLD_HOME/exports/run_status.json"   # the other app's, maybe
echo '{"deals": []}' > "$OLD_HOME/exports/deals.json"
echo '{"ask": "shared"}' > "$OLD_HOME/exports/ask_log.jsonl"
printf "STEAM_API_KEY='OLDKEY0123456789'\nSTEAM_PROFILE='7656119XXXXXXXXXX'\n" > "$OLD_HOME/.steam-env"
printf 'ANTHROPIC_SEARCH_KEY=old-not-a-key\n' > "$OLD_HOME/.config/backlog-triage/ask.env"
chmod 600 "$OLD_HOME/.steam-env" "$OLD_HOME/.config/backlog-triage/ask.env"
cat > "$OLD_SAVED" <<'EOF'
SAVED_PORT='8585'
SAVED_EXPORT_SCHEDULE='30 5 * * 2'
SAVED_NAV='Deals=/deals/'
EOF
cat > "$OLD_TAB" <<'EOF'
0 3 * * * /usr/local/bin/other-job.sh
# BEGIN steam-backlog-triage
30 5 * * 2  /opt/steam-backlog-triage/run-export.sh >> /home/steam/logs/backlog.log 2>&1
# END steam-backlog-triage
# BEGIN steam-wishlist-deals
40 10 * * *  /usr/bin/python3 /opt/steam-wishlist-deals/wishlist_deals.py >> /home/steam/logs/wishlist.log 2>&1
# END steam-wishlist-deals
30 6 * * * /usr/local/bin/another-job.sh
EOF
# The older installer's generated init script (replaced by the tracked one)
printf '#!/sbin/openrc-run\ncommand_args="/opt/steam-backlog-triage/backlog_server.py --data /home/steam/exports"\n' > "$INIT"
chmod 0755 "$INIT"
old_home_sum() { (cd "$OLD_HOME" && find . -type f -exec cksum {} + | sort); }
old_home_sum > "$STUBS/oldhome.sum"
# shellcheck disable=SC2329  # called through check()
old_home_same() { old_home_sum | cmp -s - "$STUBS/oldhome.sum"; }
cp "$OLD_SAVED" "$STUBS/oldsaved"

run() { # run label [VAR=value ...]
  label=$1; shift
  printf '\n--- %s\n' "$label"
  : > "$CALLS"
  env "$@" sh "$SRC/install/alpine.sh" > "$STUBS/out.$label" 2>&1 || { cat "$STUBS/out.$label" >&2; bad "$label: installer exited non-zero"; return 1; }
  ok "$label: installer exited 0"
}
the_line() { grep -v '^#' "$TAB"; }
# shellcheck disable=SC2329  # called through check()
line_starts() { the_line | grep -q "^$1  "; }
# shellcheck disable=SC2329  # called through check()
called() { grep -q "$1" "$CALLS"; }
# shellcheck disable=SC2329  # called through check()
not_called() { ! grep -q "$1" "$CALLS"; }
# shellcheck disable=SC2329  # called through check()
absent() { ! grep -q "$1" "$2"; }

# ================================================================== first run: moving from /home/steam
run first FAKE_GIT_HASH=$SHA1

# ---- the user and the directories
if [ "${FAKE_USERS:-}" != 1 ]; then
  check "creates the system user, home in the data directory, no login shell" \
    grep -q "^backlog-triage:[^:]*:[0-9]*:[0-9]*:[^:]*:$DATA:/sbin/nologin\$" /etc/passwd
  check "the data directory is the service user's, 750" test "$(owner_mode "$DATA")" = "backlog-triage:backlog-triage 750"
  check "the log directory is the service user's, 750" test "$(owner_mode "$LOGDIR")" = "backlog-triage:backlog-triage 750"
  check "the config directory is root's, read by the group, 750" test "$(owner_mode "$ETC")" = "root:backlog-triage 750"
  check "steam.env and ask.env are root:backlog-triage 640" test "$(owner_mode "$ENVF" "$ASKF")" = "root:backlog-triage 640"
  check "the copied data belongs to the service user" test "$(stat -c %U "$DATA/triage.json")" = backlog-triage
fi

# ---- the move
for f in steam_backlog.json steam_backlog_cache.json triage.json notes.json order.json prefs.json lane_log.jsonl \
         history.jsonl; do
  check "copies $f" cmp -s "$OLD_HOME/exports/$f" "$DATA/$f"
done
check "does not copy run_status.json (both apps wrote one)" test ! -e "$DATA/run_status.json"
check "does not copy ask_log.jsonl (both apps wrote one)" test ! -e "$DATA/ask_log.jsonl"
check "does not copy the other app's deals.json" test ! -e "$DATA/deals.json"
check "steam.env is the old .steam-env" cmp -s "$OLD_HOME/.steam-env" "$ENVF"
check "ask.env is the old ask.env" cmp -s "$OLD_HOME/.config/backlog-triage/ask.env" "$ASKF"
check "marks the move done" test -f "$DATA/.moved-from-home-steam"
check "/home/steam is left exactly as it was" old_home_same
check "the older saved options file is left as it was" cmp -s "$OLD_SAVED" "$STUBS/oldsaved"
check "stops the old service before copying" called "^rc-service $SVC stop"

# ---- options taken over from the older installer
check "conf.d has the old PORT" grep -qx "PORT='8585'" "$CONF"
check "conf.d has the old NAV (a relative link)" grep -qx "NAV='Deals=/deals/'" "$CONF"
check "conf.d has the old EXPORT_SCHEDULE" grep -qx "EXPORT_SCHEDULE='30 5 \* \* 2'" "$CONF"

# ---- the crontabs
check "the export's block is gone from steam's crontab" absent 'steam-backlog-triage' "$OLD_TAB"
check "steam's crontab keeps steam-wishlist-deals' block" \
  sh -c "grep -qx '# BEGIN steam-wishlist-deals' '$OLD_TAB' && grep -q 'wishlist_deals.py' '$OLD_TAB' && grep -qx '# END steam-wishlist-deals' '$OLD_TAB'"
check "steam's crontab keeps the unrelated lines" \
  sh -c "grep -qx '0 3 \* \* \* /usr/local/bin/other-job.sh' '$OLD_TAB' && grep -qx '30 6 \* \* \* /usr/local/bin/another-job.sh' '$OLD_TAB'"
check "backlog-triage's crontab has the block, once" test "$(count '^# BEGIN steam-backlog-triage$' "$TAB")" = 1
check "the line runs at the old schedule" line_starts '30 5 \* \* 2'
check "the line runs run-export.sh from current, else the prefix" \
  grep -qF "d=$PREFIX; [ -e \$d/current ] && d=\$d/current; STEAM_ENV_FILE=$ENVF EXPORT_DIR=$DATA \$d/run-export.sh >> $LOGDIR/backlog.log 2>&1" "$TAB"
check "the crontab is mode 600" test "$(stat -c %a "$TAB")" = 600

# ---- the line itself works: run it with a stand-in run-export.sh that reports its settings
mkdir -p "$STUBS/fake/current"
# shellcheck disable=SC2016  # the stand-in's own variables
printf '#!/bin/sh\necho "ran $0 env=$STEAM_ENV_FILE out=$EXPORT_DIR"\n' > "$STUBS/fake/run-export.sh"
cp "$STUBS/fake/run-export.sh" "$STUBS/fake/current/run-export.sh"
chmod +x "$STUBS/fake/run-export.sh" "$STUBS/fake/current/run-export.sh"
cmdline=$(the_line | sed "s#^[^d]*d=$PREFIX;#d=$STUBS/fake;#; s# >> $LOGDIR/backlog.log 2>&1\$##")
out=$(sh -c "$cmdline" 2>&1 || true)
check "the line runs current/run-export.sh when there is a current" \
  test "$out" = "ran $STUBS/fake/current/run-export.sh env=$ENVF out=$DATA"
rm -rf "$STUBS/fake/current"
out=$(sh -c "$cmdline" 2>&1 || true)
check "the line runs the prefix's run-export.sh without one" test "$out" = "ran $STUBS/fake/run-export.sh env=$ENVF out=$DATA"

# ---- the code and the service
check "installs the tracked init script" cmp -s "$SRC/deploy/backlog-triage.initd" "$INIT"
check "the init script, with conf.d, passes the port and the relative NAV link" \
  sh -c ". '$CONF'; . '$INIT'; test \"\$command_args\" = '$PREFIX/backlog_server.py --port 8585 --data $DATA --ask-env $ASKF --nav Deals=/deals/'"
check "installed the files" test -x "$PREFIX/backlog_server.py" -a -x "$PREFIX/run-export.sh" -a -f "$PREFIX/backlog.html"
check "installed the Ask modules, mode 644" \
  sh -c "for m in backlog_query access_jwt ask; do [ \"\$(stat -c %a '$PREFIX'/\$m.py)\" = 644 ] || exit 1; done"
check "the installed server and its modules import (rc-service is stubbed, so nothing started it)" \
  sh -c "cd '$PREFIX' && python3 -c 'import backlog_server, ask, backlog_query, access_jwt'"
check "installs howlongtobeatpy from the pinned requirements" called "^pip install --quiet --upgrade -r $SRC/deploy/requirements-hltb.txt"
check "enabled and restarted the service" called "^rc-service $SVC restart"
check "writes COMMIT in ha-deploy's format" \
  sh -c "printf '%s\nSDNick484/steam-backlog-triage\n' $SHA1 | cmp -s - '$PREFIX/COMMIT'"
check "the installed server reports that commit" \
  test "$(cd "$PREFIX" && python3 -c 'import backlog_server as b; print(b.read_commit(), b.build_id())')" = "$SHA1 0123456"
check "the installed server is stamped with the short commit" grep -qx 'BUILD_STAMP = "0123456"' "$PREFIX/backlog_server.py"
# shellcheck disable=SC2016  # the $ is literal: it is the placeholder's own
check "the checkout's server still has the placeholder" grep -q '^BUILD_STAMP = "\$Format:%h\$"$' "$SRC/backlog_server.py"

# ---- log rotation: this app's two files, in a file of its own
check "installs logrotate" called '^apk add .*logrotate'
check "writes the app's logrotate file, mode 644" test "$(stat -c %a "$LR")" = 644
check "it covers the dashboard log and the export log" grep -qx "$LOGDIR/dashboard.log $LOGDIR/backlog.log {" "$LR"
check "it has no wildcard and names no other path" sh -c "! grep -q '[*]' '$LR' && test \"\$(grep -c '/' '$LR')\" = 1"
for d in weekly "rotate 8" compress missingok notifempty copytruncate; do
  check "logrotate: $d" grep -qx "    $d" "$LR"
done
check "logrotate: the block is closed" grep -qx '}' "$LR"
check "another application's logrotate file is untouched" sh -c "cksum < '$LROTHER' | cmp -s - '$STUBS/lrother.sum'"
cp "$LR" "$STUBS/lr.first"
cp "$TAB" "$STUBS/tab.first"
cp "$OLD_TAB" "$STUBS/oldtab.first"

# ================================================================== re-run: nothing given
# The user edits steam.env, ask.env and conf.d between runs; they must survive untouched. A file removed from the
# data directory must not come back from /home/steam: the move happens once.
printf "STEAM_API_KEY='EDITED-BY-USER'\n" > "$ENVF"
echo "ANTHROPIC_SEARCH_KEY=test-not-a-key" >> "$ASKF"
echo "# a note of the user's own" >> "$CONF"
cp "$ENVF" "$STUBS/env.before"; cp "$ASKF" "$STUBS/ask.before"; cp "$CONF" "$STUBS/conf.before"
rm "$DATA/notes.json"
run second

check "keeps steam.env byte for byte" cmp -s "$ENVF" "$STUBS/env.before"
check "keeps ask.env byte for byte" cmp -s "$ASKF" "$STUBS/ask.before"
check "keeps conf.d byte for byte" cmp -s "$CONF" "$STUBS/conf.before"
[ "${FAKE_USERS:-}" = 1 ] || check "keeps steam.env and ask.env root:backlog-triage 640" \
  test "$(owner_mode "$ENVF" "$ASKF")" = "root:backlog-triage 640"
check "the move is not repeated" test ! -e "$DATA/notes.json"
check "does not stop the service to move again" not_called "^rc-service $SVC stop"
check "crontab is identical to after the first run" cmp -s "$TAB" "$STUBS/tab.first"
check "steam's crontab is identical to after the first run" cmp -s "$OLD_TAB" "$STUBS/oldtab.first"
check "logrotate file rewritten identically" cmp -s "$LR" "$STUBS/lr.first"
check "other logrotate file still untouched after the second run" sh -c "cksum < '$LROTHER' | cmp -s - '$STUBS/lrother.sum'"
check "/home/steam is still as it was" old_home_same
[ "${FAKE_USERS:-}" = 1 ] || check "one backlog-triage user" test "$(count '^backlog-triage:' /etc/passwd)" = 1

# ================================================================== re-run: change one option, clear another
# The app's logrotate file is edited by hand; a re-run puts it back. No git: no COMMIT, and the build is unknown.
echo "# local edit" >> "$LR"
chmod 600 "$LR"
run third PORT=8686 NAV=

check "a re-run restores the logrotate file" cmp -s "$LR" "$STUBS/lr.first"
check "a re-run restores its mode" test "$(stat -c %a "$LR")" = 644
others > "$STUBS/lrothers.after"
check "no other logrotate file was created, removed or changed" cmp -s "$STUBS/lrothers.sum" "$STUBS/lrothers.after"
check "a given option replaces the saved one" grep -qx "PORT='8686'" "$CONF"
check "an empty NAV removes the link" grep -qx "NAV=''" "$CONF"
check "the other saved option is kept" grep -qx "EXPORT_SCHEDULE='30 5 \* \* 2'" "$CONF"
check "the user's own line in conf.d is kept" grep -qx "# a note of the user's own" "$CONF"
check "each setting is in conf.d once" test "$(count '^PORT=' "$CONF")$(count '^NAV=' "$CONF")" = 11
check "without git, no COMMIT" test ! -e "$PREFIX/COMMIT"
check "without git, the build is unknown" \
  test "$(cd "$PREFIX" && python3 -c 'import backlog_server as b; print(b.read_commit(), b.build_id())')" = "None unknown"
check "steam.env still untouched" cmp -s "$ENVF" "$STUBS/env.before"
check "ask.env still untouched" cmp -s "$ASKF" "$STUBS/ask.before"

# ================================================================== under ha-deploy's release mode
# A release that current points at: the installer must leave the code, the init script, and the service alone,
# and still update the schedule.
mkdir -p "$PREFIX/releases/$SHA2"
echo "release" > "$PREFIX/releases/$SHA2/backlog_server.py"
ln -s "releases/$SHA2" "$PREFIX/current"
echo "# the release's init script" >> "$INIT"
snap() { find "$PREFIX" "$INIT" -exec stat -c '%n %s %Y %a %U' {} + | sort; }
snap > "$STUBS/prefix.before"
# shellcheck disable=SC2329  # called through check()
prefix_same() { snap | cmp -s - "$STUBS/prefix.before"; }
run fourth FAKE_GIT_HASH=$SHA2 'EXPORT_SCHEDULE=0 6 * * 3'

check "says the app is deployed by ha-deploy" grep -q 'deployed by ha-deploy' "$STUBS/out.fourth"
check "leaves $PREFIX and the init script alone" prefix_same
check "does not restart, stop or start the service" not_called "^rc-service $SVC"
check "does not touch the venv" not_called '^pip '
check "updates the schedule" line_starts '0 6 \* \* 3'
check "and its setting" grep -qx "EXPORT_SCHEDULE='0 6 \* \* 3'" "$CONF"
check "still one block" test "$(count '^# BEGIN steam-backlog-triage$' "$TAB")" = 1
check "steam's crontab is still as after the first run" cmp -s "$OLD_TAB" "$STUBS/oldtab.first"
check "steam.env still untouched under release mode" cmp -s "$ENVF" "$STUBS/env.before"

# ================================================================== refusals
printf '\n--- refusals\n'
refused() { # refused "description" VAR=value
  if env "$2" sh "$SRC/install/alpine.sh" >/dev/null 2>&1; then bad "$1"; else ok "$1"; fi
}
refused "NAV with a space is refused" 'NAV=bad nav'
refused "a schedule of three fields is refused" 'EXPORT_SCHEDULE=* * *'
refused "a schedule with a command in it is refused" 'EXPORT_SCHEDULE=0 4 * * 1; reboot'
refused "a PORT that is not a number is refused" 'PORT=80x'

echo
if [ "$fail" = 0 ]; then echo "installer checks passed"; else echo "installer checks FAILED" >&2; fi
exit "$fail"
