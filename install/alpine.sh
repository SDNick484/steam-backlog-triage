#!/bin/sh
# install/alpine.sh - install Steam Backlog Triage on Alpine Linux (OpenRC + BusyBox crond).
#
# Run as root from a checkout of this repository:
#   git clone https://github.com/SDNick484/steam-backlog-triage.git
#   cd steam-backlog-triage && sh install/alpine.sh
#
# Optional settings, passed as environment variables:
#   STEAM_PROFILE    SteamID64 or profile URL (written to /etc/steam-backlog-triage/steam.env on first install)
#   STEAM_API_KEY    Steam Web API key        (written to /etc/steam-backlog-triage/steam.env on first install)
#   PORT             dashboard port (default 8484)
#   EXPORT_SCHEDULE  cron schedule for the export (default "15 4 * * 1": Mondays 04:15)
#   NAV              header link to another page, LABEL=URL with no spaces,
#                    e.g. NAV=Deals=http://deals-host:8485/
#   TZ_NAME          set the system time zone, e.g. America/New_York (default: leave as is)
#
# Where things go:
#   /opt/steam-backlog-triage                 the code and its venv (root-owned)
#   /var/lib/steam-backlog-triage             the data: library, triage, notes, history (the service user's)
#   /etc/steam-backlog-triage/steam.env       the Steam key and profile   (root:backlog-triage, 640)
#   /etc/steam-backlog-triage/ask.env         Ask (AI search) settings    (root:backlog-triage, 640)
#   /etc/conf.d/backlog-triage                PORT, NAV, EXPORT_SCHEDULE
#   /etc/crontabs/backlog-triage              the export's schedule
#   /var/log/steam-backlog-triage/            dashboard.log and backlog.log, rotated weekly
# The service runs as the unprivileged system user `backlog-triage`.
#
# Ask stays off until you set ANTHROPIC_SEARCH_KEY in ask.env. See the README's "AI search (Ask)" section.
#
# Safe to re-run: code is updated, steam.env, ask.env, and your data are kept, and the options above are
# remembered in /etc/conf.d/backlog-triage (a re-run changes only the options given to it). Set NAV= (empty) to
# remove a link.
#
# Moving from an older install (user `steam`, everything under /home/steam): the first run copies this app's own
# files from /home/steam into the places above, takes over the options from /etc/steam-backlog-triage.conf, and
# moves the export's crontab line from /etc/crontabs/steam to /etc/crontabs/backlog-triage. /home/steam, the
# `steam` user, and the rest of its crontab are left as they are. See the README's "Moving from /home/steam".
#
# Under ha-deploy's release mode (deploy/app.toml) the code is /opt/steam-backlog-triage/releases/<sha>, with
# /opt/steam-backlog-triage/current pointing at the running one. This installer then leaves the code, the init
# script, and the running service alone, and keeps doing the rest.
set -eu

SRC=$(cd "$(dirname "$0")/.." && pwd)
PREFIX=/opt/steam-backlog-triage
APP_USER=backlog-triage
SERVICE=backlog-triage
DATA=/var/lib/steam-backlog-triage
ETC=/etc/steam-backlog-triage
ENVF=$ETC/steam.env
ASKF=$ETC/ask.env
CONF=/etc/conf.d/$SERVICE
LOGDIR=/var/log/steam-backlog-triage
TAB=/etc/crontabs/$APP_USER
# The older layout, read once to move from it and otherwise left alone.
OLD_HOME=/home/steam
OLD_TAB=/etc/crontabs/steam
OLD_SAVED=/etc/steam-backlog-triage.conf
MIGRATED=$DATA/.moved-from-home-steam

say() { printf '\n==> %s\n' "$*"; }
[ "$(id -u)" = 0 ] || { echo "Run as root."; exit 1; }
[ -f /etc/alpine-release ] || { echo "This installer is for Alpine Linux. See the README for other systems."; exit 1; }

# ---------------------------------------------------------------- options
# Given on the command line > /etc/conf.d/backlog-triage > the older installer's saved options > defaults.
GIVEN_PORT=${PORT:-}
GIVEN_SCHEDULE=${EXPORT_SCHEDULE:-}
GIVEN_NAV=${NAV-}
NAV_GIVEN=${NAV+x}
TZ_NAME="${TZ_NAME:-}"
conf_get() { # conf_get FILE KEY: KEY's value after sourcing FILE in a clean shell
  # shellcheck disable=SC2016  # expanded by the inner shell
  env -i sh -c '. "$1" >/dev/null 2>&1; eval "printf %s \"\${$2-}\""' _ "$1" "$2"
}
CUR_PORT="" CUR_SCHEDULE="" CUR_NAV=""
if [ -f "$CONF" ]; then
  CUR_PORT=$(conf_get "$CONF" PORT); CUR_SCHEDULE=$(conf_get "$CONF" EXPORT_SCHEDULE); CUR_NAV=$(conf_get "$CONF" NAV)
elif [ -f "$OLD_SAVED" ]; then
  CUR_PORT=$(conf_get "$OLD_SAVED" SAVED_PORT); CUR_SCHEDULE=$(conf_get "$OLD_SAVED" SAVED_EXPORT_SCHEDULE)
  CUR_NAV=$(conf_get "$OLD_SAVED" SAVED_NAV)
fi
PORT=${GIVEN_PORT:-${CUR_PORT:-8484}}
EXPORT_SCHEDULE=${GIVEN_SCHEDULE:-${CUR_SCHEDULE:-15 4 * * 1}}
if [ -n "$NAV_GIVEN" ]; then NAV=$GIVEN_NAV; else NAV=$CUR_NAV; fi

case "$PORT" in ""|*[!0-9]*) echo "PORT must be a number."; exit 1;; esac
case "$NAV" in *[[:space:]\'\"\\]*) echo "NAV must not contain spaces, quotes, or backslashes."; exit 1;; esac
BAD_SCHEDULE="EXPORT_SCHEDULE must be five cron fields, e.g. '15 4 * * 1'."
case "$EXPORT_SCHEDULE" in *[!0-9\ \*/,-]*) echo "$BAD_SCHEDULE"; exit 1;; esac
# shellcheck disable=SC2086  # split on purpose: counting the fields
[ "$(set -f; set -- $EXPORT_SCHEDULE; echo $#)" = 5 ] || { echo "$BAD_SCHEDULE"; exit 1; }

RELEASE=0
if [ -e "$PREFIX/current" ] || [ -L "$PREFIX/current" ]; then RELEASE=1; fi

say "Installing packages"
apk add --no-cache python3 py3-pip tzdata ca-certificates logrotate >/dev/null </dev/null

if [ -n "$TZ_NAME" ]; then
  say "Setting time zone to $TZ_NAME"
  cp "/usr/share/zoneinfo/$TZ_NAME" /etc/localtime
  echo "$TZ_NAME" > /etc/timezone
fi

say "Creating the unprivileged '$APP_USER' system user"
grep -q "^$APP_USER:" /etc/group || addgroup -S "$APP_USER"
id "$APP_USER" >/dev/null 2>&1 || adduser -S -D -H -h "$DATA" -s /sbin/nologin -G "$APP_USER" "$APP_USER"
install -d -m 0750 -o "$APP_USER" -g "$APP_USER" "$DATA" "$LOGDIR"
install -d -m 0750 -o root -g "$APP_USER" "$ETC"

# ---------------------------------------------------------------- moving from /home/steam (once)
if [ ! -f "$MIGRATED" ]; then
  if [ -d "$OLD_HOME" ]; then
    say "Copying this app's files from $OLD_HOME (it is left as it is)"
    # Stop the old service first, so nothing it writes after the copy is lost. The restart below starts the new
    # one. Under release mode it was already moved, and is not touched.
    if [ "$RELEASE" = 0 ] && [ -x "/etc/init.d/$SERVICE" ]; then rc-service "$SERVICE" stop >/dev/null 2>&1 || true; fi
    # This app's own files only. run_status.json and ask_log.jsonl are not copied: steam-wishlist-deals wrote files
    # of the same names into the same directory, so they may be the other app's. The next export writes a new
    # run_status.json; ask_log.jsonl only counts today's questions.
    for f in steam_backlog.json steam_backlog_cache.json triage.json notes.json order.json prefs.json \
             lane_log.jsonl history.jsonl export-last.log; do
      if [ -f "$OLD_HOME/exports/$f" ] && [ ! -e "$DATA/$f" ]; then
        cp -p "$OLD_HOME/exports/$f" "$DATA/$f"
        echo "  $DATA/$f"
      fi
    done
    if [ -f "$OLD_HOME/.steam-env" ] && [ ! -e "$ENVF" ]; then
      cp "$OLD_HOME/.steam-env" "$ENVF" && echo "  $ENVF"
    fi
    if [ -f "$OLD_HOME/.config/backlog-triage/ask.env" ] && [ ! -e "$ASKF" ]; then
      cp "$OLD_HOME/.config/backlog-triage/ask.env" "$ASKF" && echo "  $ASKF"
    fi
  fi
  echo "Moved from $OLD_HOME by install/alpine.sh on $(date '+%F %T'). $OLD_HOME was left as it was." > "$MIGRATED"
fi

# ---------------------------------------------------------------- secrets (root-owned, read by the service's group)
if [ ! -f "$ENVF" ]; then
  umask 077
  cat > "$ENVF" <<EOF
# The Steam Web API key and profile, read by run-export.sh (the weekly export and the page's Refresh button).
STEAM_API_KEY='${STEAM_API_KEY:-}'
STEAM_PROFILE='${STEAM_PROFILE:-}'
EOF
  umask 022
  echo "Wrote $ENVF"
fi

# Ask settings. Created once (empty, so Ask stays off) and never rewritten.
if [ ! -f "$ASKF" ]; then
  umask 077
  cat > "$ASKF" <<'EOF'
# Settings for Ask (AI search), read by backlog_server.py at start-up. KEY=VALUE, one per line.
# Ask is off until ANTHROPIC_SEARCH_KEY is set. Edit this file as root (it must stay root:backlog-triage, mode 640,
# or the server leaves Ask off), then run:
#   rc-service backlog-triage restart
# See the README section "AI search (Ask)" for where to find each value.

# Anthropic API key, ideally from its own Console workspace with a spend limit.
ANTHROPIC_SEARCH_KEY=
# Model id; empty means claude-haiku-5-5.
ANTHROPIC_SEARCH_MODEL=
# Questions per day across everyone; empty means 200.
ASK_DAILY_LIMIT=
# Cloudflare Access team domain, e.g. your-team.cloudflareaccess.com
ASK_ACCESS_TEAM=
# The dashboard's Access application Audience (AUD) tag.
ASK_ACCESS_AUD=
# Comma-separated emails allowed to ask; empty means any user Access lets in.
ASK_EMAILS=
# 1 = also allow direct requests from your LAN, opened by IP address (see the README); empty or 0 = off.
ASK_LAN=
EOF
  umask 022
  echo "Wrote $ASKF"
fi
# The service reads both and cannot change them.
chown root:"$APP_USER" "$ENVF" "$ASKF"
chmod 0640 "$ENVF" "$ASKF"

# ---------------------------------------------------------------- settings
CONF_CHANGED=0
set_conf() { # set_conf KEY VALUE: replace KEY's line, or add it
  awk -v k="$1" -v v="$2" '
    index($0, k "=") == 1 { print k "=\047" v "\047"; done = 1; next }
    { print }
    END { if (!done) print k "=\047" v "\047" }' "$CONF" > "$CONF.new"
  cat "$CONF.new" > "$CONF" && rm -f "$CONF.new"
}
mkdir -p /etc/conf.d
if [ ! -f "$CONF" ]; then
  cat > "$CONF" <<EOF
# Settings for the backlog-triage service. install/alpine.sh writes this once and afterwards changes only the
# options given to it. After an edit: rc-service backlog-triage restart (PORT, NAV), or re-run the installer
# (EXPORT_SCHEDULE, which is the crontab line in $TAB).
# Dashboard port.
PORT='$PORT'
# Header link to another page, LABEL=URL with no spaces; empty for none.
NAV='$NAV'
# When the export runs (cron's five fields, local time).
EXPORT_SCHEDULE='$EXPORT_SCHEDULE'
EOF
  echo "Wrote $CONF"
  CONF_CHANGED=1
else
  [ "$PORT" = "$CUR_PORT" ] || { set_conf PORT "$PORT"; CONF_CHANGED=1; }
  [ "$NAV" = "$CUR_NAV" ] || { set_conf NAV "$NAV"; CONF_CHANGED=1; }
  [ "$EXPORT_SCHEDULE" = "$CUR_SCHEDULE" ] || set_conf EXPORT_SCHEDULE "$EXPORT_SCHEDULE"
fi
chmod 0644 "$CONF"

# ---------------------------------------------------------------- code
if [ "$RELEASE" = 1 ]; then
  say "$PREFIX/current exists: the app is deployed by ha-deploy, so the code and the service are left as they are"
  CODE=$PREFIX/current
else
  CODE=$PREFIX
  say "Installing to $PREFIX"
  mkdir -p "$PREFIX"
  # The same files deploy/build.sh puts in a release (tests/test_release.py compares the two lists).
  install -m 0755 "$SRC/steam_backlog_export.py" "$SRC/backlog_server.py" "$SRC/run-export.sh" "$PREFIX/"
  install -m 0644 "$SRC/backlog.html" "$SRC/backlog_query.py" "$SRC/access_jwt.py" "$SRC/ask.py" "$PREFIX/"

  # COMMIT (what /healthz reports, in the format ha-deploy writes) and the build id shown by /healthz?deep=1, from
  # this checkout when git can tell. Only the installed copy is stamped, never the checkout. Without git, or from a
  # plain download, there is no COMMIT and the build reads "unknown". A copy that git archive already stamped has
  # no placeholder left to replace.
  FULL=$(git -C "$SRC" -c safe.directory="$SRC" rev-parse HEAD 2>/dev/null </dev/null || true)
  case "$FULL" in
    *[!0-9a-f]*) FULL="" ;;
  esac
  [ "${#FULL}" = 40 ] || FULL=""
  if [ -n "$FULL" ]; then
    BUILD=$(printf '%s' "$FULL" | cut -c1-7)
    printf '%s\nSDNick484/steam-backlog-triage\n' "$FULL" > "$PREFIX/COMMIT"
    # shellcheck disable=SC2016  # the $ in the pattern is literal: it is the placeholder's own
    sed -i "s/^BUILD_STAMP = \"\$Format:%h\$\"\$/BUILD_STAMP = \"$BUILD\"/" "$PREFIX/backlog_server.py"
    echo "Build $BUILD"
  else
    rm -f "$PREFIX/COMMIT"
    echo "Build unknown (no git checkout)"
  fi

  say "Setting up a Python venv for HowLongToBeat lookups"
  [ -x "$PREFIX/venv/bin/python" ] || python3 -m venv "$PREFIX/venv" </dev/null
  if "$PREFIX/venv/bin/pip" install --quiet --upgrade -r "$SRC/deploy/requirements-hltb.txt" </dev/null; then
    echo "howlongtobeatpy installed"
  else
    echo "WARNING: couldn't install howlongtobeatpy; exports will skip HowLongToBeat times."
  fi
  chown -R root:root "$PREFIX"

  # The tracked init script (deploy/backlog-triage.initd). Under release mode ha-deploy installs it from the release.
  install -m 0755 "$SRC/deploy/backlog-triage.initd" "/etc/init.d/$SERVICE"
fi
chown -R "$APP_USER:$APP_USER" "$DATA" "$LOGDIR"
chmod 0750 "$DATA"

say "Rotating this app's logs"
# Only this app's two files, in a file of its own: replaced on every run, no other logrotate config is touched.
# copytruncate because the cron job and the service keep their log open.
mkdir -p /etc/logrotate.d
cat > /etc/logrotate.d/steam-backlog-triage <<EOF
$LOGDIR/dashboard.log $LOGDIR/backlog.log {
    weekly
    rotate 8
    compress
    missingok
    notifempty
    copytruncate
}
EOF
chmod 0644 /etc/logrotate.d/steam-backlog-triage

say "Scheduling the export ($EXPORT_SCHEDULE)"
# Replace only this project's block, so other jobs in the same crontab survive. The line runs run-export.sh from
# the release that current points at under ha-deploy, else from $PREFIX.
mkdir -p /etc/crontabs
if [ -f "$OLD_TAB" ] && grep -q '^# BEGIN steam-backlog-triage$' "$OLD_TAB"; then
  sed -i '/^# BEGIN steam-backlog-triage$/,/^# END steam-backlog-triage$/d' "$OLD_TAB"
  echo "Removed the export's old line from $OLD_TAB"
fi
touch "$TAB"
sed -i '/^# BEGIN steam-backlog-triage$/,/^# END steam-backlog-triage$/d' "$TAB"
cat >> "$TAB" <<EOF
# BEGIN steam-backlog-triage
$EXPORT_SCHEDULE  d=$PREFIX; [ -e \$d/current ] && d=\$d/current; STEAM_ENV_FILE=$ENVF EXPORT_DIR=$DATA \$d/run-export.sh >> $LOGDIR/backlog.log 2>&1
# END steam-backlog-triage
EOF
chmod 0600 "$TAB"
rc-update add crond default >/dev/null 2>&1 || true
rc-service crond restart >/dev/null 2>&1 || rc-service crond start

if [ "$RELEASE" = 0 ]; then
  say "Starting the dashboard service (port $PORT)"
  rc-update add "$SERVICE" default >/dev/null 2>&1 || true
  rc-service "$SERVICE" restart >/dev/null 2>&1 || rc-service "$SERVICE" start
elif [ "$CONF_CHANGED" = 1 ]; then
  echo "PORT or NAV changed: run 'rc-service $SERVICE restart' to apply it."
fi

IP=$(ip -4 -o addr show 2>/dev/null | awk '$2 != "lo" {print $4; exit}' | cut -d/ -f1)
sleep 1
if wget -q -O /dev/null "http://127.0.0.1:$PORT/healthz" 2>/dev/null; then
  echo "Dashboard running: http://${IP:-<this-host>}:$PORT/"
else
  echo "WARNING: the dashboard didn't answer; check $LOGDIR/dashboard.log"
fi

say "Done"
echo "Steam settings: $ENVF"
echo "Ask settings: $ASKF"
echo "Options: $CONF"
echo "Run an export now: su -s /bin/sh $APP_USER -c 'STEAM_ENV_FILE=$ENVF EXPORT_DIR=$DATA $CODE/run-export.sh'"
echo "Logs: $LOGDIR/"
