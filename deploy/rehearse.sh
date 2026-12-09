#!/bin/sh
# CI: rehearse ha-deploy's release mode against this repo, with the real deployer, in a throwaway Alpine container
# of the deploy host's release.
#
#   docker run --rm -v "$PWD":/src:ro alpine:3.24 sh /src/deploy/rehearse.sh
#
# It installs ha-deploy (pinned below), then:
#   0. lays out an older install (user steam, everything under /home/steam, a crontab shared with
#      steam-wishlist-deals), runs install/alpine.sh over it, and checks the move: this app's files copied, the
#      shared run_status.json not, /home/steam untouched, the export's crontab line moved; the service runs as
#      backlog-triage from /opt/steam-backlog-triage and /healthz reports the commit under test (A)
#   1. adopts the running install into release mode at A: the build runs unprivileged, the service restarts from
#      /opt/steam-backlog-triage/current, and the markers in the settings, the secrets, and the data survive; the
#      crontab line runs the release's run-export.sh; the installer, run again, leaves it all alone
#   2. deploys a second commit (B) and sees /healthz report B
#   3. deploys a commit that cannot start (C) and sees the deployer put B back by itself
#   4. removes what the plain install left in /opt/steam-backlog-triage and checks that a restart still serves B
#      and that the crontab line still runs the export from the release
# Prints "ALL OK" last. It tests the commit that is checked out (HEAD), not uncommitted changes.
# What it cannot show: OpenRC as PID 1, the real network, Steam, and the real settings and data.
set -eu

# The ha-deploy commit this was written against. Bump it with the contract.
HA_DEPLOY_REPO=https://github.com/SDNick484/ha-deploy
HA_DEPLOY_SHA=0a2ec364055f06ce3a30894a8fb5c4d8a86bd080

ID=backlog-triage
SERVICE=backlog-triage
SVC_USER=backlog-triage
DEST=/opt/steam-backlog-triage
DATA=/var/lib/steam-backlog-triage
ETC=/etc/steam-backlog-triage
CONF=/etc/conf.d/backlog-triage
TAB=/etc/crontabs/backlog-triage
LOG=/var/log/steam-backlog-triage
HEALTH=http://127.0.0.1:8484/healthz
CHECKOUT=/srv/apps/steam-backlog-triage
ORIGIN=/srv/origin/steam-backlog-triage.git
WORK=/srv/origin/work
STATE=/var/lib/ha-deploy-status/$ID.json
OLD_HOME=/home/steam
OLD_TAB=/etc/crontabs/steam

step() { printf '\n==== %s\n' "$*"; }
dump() {
	# shellcheck disable=SC2012  # newest two by mtime; the deployer names these logs
	for f in $(ls -t /var/log/ha-deploy/$ID/*.log 2>/dev/null | head -n 2); do
		printf '\n---- %s\n' "$f"; tail -n 60 "$f"
	done
	for f in $LOG/dashboard.log $LOG/backlog.log /tmp/setup-*.log; do
		[ -f "$f" ] && { printf '\n---- %s\n' "$f"; tail -n 30 "$f"; }
	done
	[ -f "$STATE" ] && { printf '\n---- %s\n' "$STATE"; cat "$STATE"; }
	return 0
}
fail() {
	printf '\nFAIL: %s\n' "$*" >&2
	echo "::error title=Release rehearsal failed::$*"
	dump
	exit 1
}
ok() { printf 'ok: %s\n' "$*"; }
as_deploy() { su -s /bin/sh deploy -c "cd / && $*"; }
git_deploy() { as_deploy "git -c user.name=Rehearsal -c user.email=rehearsal@example.com $*"; }
health_commit() {
	curl -s -m 5 "$HEALTH" 2>/dev/null |
		python3 -c 'import json, sys; print(json.load(sys.stdin).get("commit") or "")' 2>/dev/null || true
}
wait_commit() {
	for _ in $(seq 100); do [ "$(health_commit)" = "$1" ] && return 0; sleep 0.2; done
	return 1
}
state() { python3 -c 'import json, sys; print(eval(sys.argv[2], {"s": json.load(open(sys.argv[1]))}))' "$STATE" "$1"; }
# The pid of the server, from /proc (busybox ps cuts long command lines short). The supervisor's own command line
# holds the same arguments, so match the interpreter as the first word.
server_pid() {
	for d in /proc/[0-9]*; do
		if tr '\0' ' ' <"$d/cmdline" 2>/dev/null | grep -q '^[^ ]*/venv/bin/python [^ ]*/backlog_server.py '; then
			echo "${d#/proc/}"
			return 0
		fi
	done
	return 0
}
# The interpreter the server really runs (current resolved to a release when it started), and who it runs as.
# Read as the service user: without CAP_SYS_PTRACE, root may not read another user's /proc/<pid>/exe.
server_exe() {
	pid=$(server_pid)
	[ -n "$pid" ] || return 0
	su-exec $SVC_USER readlink "/proc/$pid/exe" 2>/dev/null || true
}
server_user() {
	pid=$(server_pid)
	[ -n "$pid" ] || return 0
	stat -c %U "/proc/$pid"
}
# The interpreter as it was started (argv[0]): a release's venv is copies, but the plain install's links to the
# system python, so for that one the started path is what tells.
server_argv0() {
	pid=$(server_pid)
	[ -n "$pid" ] || return 0
	tr '\0' '\n' <"/proc/$pid/cmdline" | sed -n 1p
}
runs_from() { # runs_from DIR: the server is DIR/venv/bin/python, as the service user
	[ "$(server_exe)" = "$1/venv/bin/python" ] && [ "$(server_user)" = $SVC_USER ]
}
where() { echo "'$(server_argv0)' ('$(server_exe)') as '$(server_user)'"; }
markers() {
	grep -q '^# rehearsal marker$' $CONF || fail "$1 lost the marker in $CONF"
	grep -q '^# rehearsal marker$' $ETC/steam.env || fail "$1 lost the marker in $ETC/steam.env"
	[ "$(cat $DATA/marker)" = marker ] || fail "$1 lost the marker in $DATA"
	[ "$(sed -n 1p $DATA/triage.json)" = '{"rehearsal": "moved from /home/steam"}' ] || fail "$1 lost the moved triage.json"
}
# Run the export's crontab line once as cron would (as the service user, from its crontab) and check that it ran
# run-export.sh from WHERE with the root-owned steam.env. The key is empty, so run-export.sh stops before Steam.
run_cron() { # run_cron WHAT
	su-exec $SVC_USER sh -c ": >$LOG/backlog.log"
	line=$(grep -v '^#' $TAB | sed 's/^\([^ ]* \)\{5\} *//')
	su-exec $SVC_USER sh -c "$line" || true
	grep -q "skipped: set STEAM_API_KEY and STEAM_PROFILE in $ETC/steam.env" $LOG/backlog.log ||
		fail "the export's crontab line $1 did not run run-export.sh with $ETC/steam.env: $(cat $LOG/backlog.log)"
}
old_home_sum() { (cd $OLD_HOME && find . -type f -exec cksum {} + | sort); }
# Everything about the releases that the installer must not change.
releases_print() {
	readlink $DEST/current
	find $DEST/releases -exec stat -c '%n %F %s %Y %a %U:%G' {} + | sort
}
dest_holds() { find $DEST -mindepth 1 -maxdepth 1 | sed "s#^$DEST/##" | sort | tr '\n' ' '; }

step "What the host already has: OpenRC (with crond), git, curl"
apk add --no-cache openrc busybox-openrc git curl su-exec python3 >/dev/null
# OpenRC in a container: it needs to believe it has booted, and that the network is provided by the host
printf 'rc_sys="docker"\nrc_provide="loopback net"\n' >>/etc/rc.conf
mkdir -p /run/openrc /etc/logrotate.d && touch /run/openrc/softlevel

step "ha-deploy at ${HA_DEPLOY_SHA%"${HA_DEPLOY_SHA#???????}"}"
git clone -q "$HA_DEPLOY_REPO" /tmp/ha-deploy
git -C /tmp/ha-deploy -c advice.detachedHead=false checkout -q "$HA_DEPLOY_SHA"
sh /tmp/ha-deploy/install.sh >/tmp/ha-deploy-install.log 2>&1 || { cat /tmp/ha-deploy-install.log; fail "ha-deploy's install.sh failed"; }

step "The repo: A is the commit under test, B is a good change, C cannot start"
A=$(git -c safe.directory=/src -C /src rev-parse HEAD)
install -d -o deploy -g deploy /srv/origin /srv/apps
git -c safe.directory='*' clone -q --bare file:///src "$ORIGIN"
chown -R deploy:deploy "$ORIGIN"
git_deploy "clone -q $ORIGIN $WORK"
git_deploy "-C $WORK checkout -q -B main $A"
as_deploy "echo '# rehearsal: release B' >>$WORK/backlog_server.py"
git_deploy "-C $WORK commit -q -am B"
B=$(as_deploy "git -C $WORK rev-parse HEAD")
as_deploy "echo 'raise SystemExit(\"rehearsal: release C cannot start\")' >$WORK/backlog_server.py"
git_deploy "-C $WORK commit -q -am C"
C=$(as_deploy "git -C $WORK rev-parse HEAD")
git_deploy "-C $WORK push -q -f $ORIGIN $A:refs/heads/main"
git_deploy "clone -q -b main $ORIGIN $CHECKOUT"
echo "A=$A B=$B C=$C"

step "0. an older install under /home/steam, then install/alpine.sh over it"
# What the older installer left: user steam, this app's and steam-wishlist-deals' files in one exports directory,
# both apps' lines in steam's crontab, and its saved options. The Steam key is empty, so no export reaches Steam.
adduser -D -h $OLD_HOME -s /bin/sh steam
mkdir -p $OLD_HOME/exports $OLD_HOME/.config/backlog-triage $OLD_HOME/logs
echo '{"rehearsal": "moved from /home/steam"}' >$OLD_HOME/exports/triage.json
echo '{"rehearsal": "notes"}' >$OLD_HOME/exports/notes.json
echo '{"from": "steam-wishlist-deals"}' >$OLD_HOME/exports/run_status.json
echo '{"deals": []}' >$OLD_HOME/exports/deals.json
printf "STEAM_API_KEY=''\nSTEAM_PROFILE=''\n" >$OLD_HOME/.steam-env
printf 'ANTHROPIC_SEARCH_KEY=\n' >$OLD_HOME/.config/backlog-triage/ask.env
chmod 600 $OLD_HOME/.steam-env $OLD_HOME/.config/backlog-triage/ask.env
chown -R steam:steam $OLD_HOME
printf "SAVED_PORT='8484'\nSAVED_EXPORT_SCHEDULE='15 4 * * 1'\nSAVED_NAV=''\n" >/etc/steam-backlog-triage.conf
mkdir -p /etc/crontabs
cat >$OLD_TAB <<'EOF'
# BEGIN steam-backlog-triage
15 4 * * 1  /opt/steam-backlog-triage/run-export.sh >> /home/steam/logs/backlog.log 2>&1
# END steam-backlog-triage
# BEGIN steam-wishlist-deals
40 10 * * *  /usr/bin/python3 /opt/steam-wishlist-deals/wishlist_deals.py >> /home/steam/logs/wishlist.log 2>&1
# END steam-wishlist-deals
EOF
old_home_sum >/tmp/oldhome.sum

cp -R /src /tmp/app   # the installer stamps its copy from git; /src is read-only
git config --global --add safe.directory /tmp/app
sh /tmp/app/install/alpine.sh >/tmp/setup-0.log 2>&1 || { cat /tmp/setup-0.log; fail "the installer failed"; }
wait_commit "$A" || fail "the plain install does not report A on $HEALTH ('$(health_commit)')"
[ "$(server_argv0)" = $DEST/venv/bin/python ] && [ "$(server_user)" = $SVC_USER ] || fail "the plain install runs $(where)"
[ "$(cat $DATA/notes.json)" = '{"rehearsal": "notes"}' ] || fail "the installer did not move notes.json"
[ ! -e $DATA/run_status.json ] || fail "the installer copied the shared run_status.json"
[ ! -e $DATA/deals.json ] || fail "the installer copied steam-wishlist-deals' deals.json"
old_home_sum | cmp -s - /tmp/oldhome.sum || fail "the installer changed /home/steam"
grep -q steam-backlog-triage $OLD_TAB && fail "the export's line is still in steam's crontab"
grep -q '^40 10 \* \* \*  /usr/bin/python3 /opt/steam-wishlist-deals/wishlist_deals.py' $OLD_TAB ||
	fail "the installer removed steam-wishlist-deals' line from steam's crontab"
grep -q '^15 4 \* \* 1  ' $TAB || fail "the export's line is not in $TAB at its old schedule"
cmp -s /etc/init.d/$SERVICE /src/deploy/backlog-triage.initd || fail "/etc/init.d/$SERVICE is not deploy/backlog-triage.initd"
[ "$(stat -c '%U:%G %a' $ETC/steam.env)" = "root:$SVC_USER 640" ] || fail "steam.env is $(stat -c '%U:%G %a' $ETC/steam.env)"
grep -q "Ask: off (no ANTHROPIC_SEARCH_KEY in $ETC/ask.env)" $LOG/dashboard.log || fail "the server could not read ask.env: $(grep 'Ask:' $LOG/dashboard.log)"
run_cron "after the plain install"
echo '# rehearsal marker' >>$CONF
echo '# rehearsal marker' >>$ETC/steam.env
su-exec $SVC_USER sh -c "echo marker >$DATA/marker"
ok "moved from /home/steam; the service runs as $SVC_USER from $DEST and reports A; the crontab line runs"

step "1. adopt at A, over the running plain install"
cat >/etc/ha-deploy/projects.conf <<REG
$ID name="Backlog Triage" mode=release repo=SDNick484/steam-backlog-triage src=$CHECKOUT dest=$DEST service=$SERVICE user=$SVC_USER health=$HEALTH
REG
/opt/ha-deploy/bin/ha-deploy-root sync-doas
as_deploy "ha-deploy manifest-check $CHECKOUT/deploy/app.toml" || fail "deploy/app.toml is not a valid manifest"
as_deploy "ha-deploy manifest-check $CHECKOUT/deploy/app.toml --project $ID" || fail "deploy/app.toml is outside the registry pins"
as_deploy "ha-deploy adopt $ID --sha $A" || fail "adopt failed"
wait_commit "$A" || fail "health reports '$(health_commit)' after adopt, expected A"
[ "$(readlink -f $DEST/current)" = "$DEST/releases/$A" ] || fail "current points at $(readlink -f $DEST/current)"
runs_from "$DEST/releases/$A" || fail "after adopt the server runs $(where)"
[ "$(state 's["result"]')" = adopted ] || fail "state file result is $(state 's["result"]')"
markers adopt
[ "$(sed -n 1p $DEST/current/COMMIT)" = "$A" ] || fail "COMMIT in the release is not A"
for f in backlog_server.py steam_backlog_export.py run-export.sh backlog.html backlog_query.py access_jwt.py ask.py; do
	[ -f "$DEST/current/$f" ] || fail "the release has no $f"
done
[ -x $DEST/current/run-export.sh ] || fail "run-export.sh is not executable in the release"
"$DEST/current/venv/bin/python" -c 'import howlongtobeatpy' || fail "the release's venv has no howlongtobeatpy"
cmp -s /etc/init.d/$SERVICE $DEST/current/deploy/backlog-triage.initd || fail "adopt did not install the release's init script"
run_cron "after adopt"
before=$(releases_print)
pid=$(server_pid)
sh /tmp/app/install/alpine.sh >/tmp/setup-1.log 2>&1 || { cat /tmp/setup-1.log; fail "the installer failed right after adoption"; }
grep -q 'deployed by ha-deploy' /tmp/setup-1.log || fail "the installer did not say the app is deployed by ha-deploy"
[ "$(releases_print)" = "$before" ] && [ "$(server_pid)" = "$pid" ] || fail "the installer, right after adoption, changed the releases or restarted the service"
markers "the installer, right after adoption,"
ok "adopted: the server runs releases/A, health reports A, the markers survive, and the installer leaves it alone"

step "2. deploy B"
git_deploy "-C $WORK push -q $ORIGIN $B:refs/heads/main"
as_deploy "ha-deploy run $ID deploy" >/dev/null || fail "deploy of B failed"
wait_commit "$B" || fail "health reports '$(health_commit)', expected B"
runs_from "$DEST/releases/$B" || fail "after B the server runs $(where)"
[ "$(state '(s["result"], s["running"], s["previous"])')" = "('deployed', '$B', '$A')" ] || fail "state file after B: $(state 's')"
loose=$(find $DEST/releases $DEST/current ! -type l \( ! -user root -o -perm -0020 -o -perm -0002 \) | head -n 5)
[ -z "$loose" ] || fail "not root-owned, or writable by others, in a release: $loose"
markers "the deploy of B"
ok "deployed B: health reports B from releases/B"

step "3. deploy C, which cannot start: the deployer must put B back"
git_deploy "-C $WORK push -q $ORIGIN $C:refs/heads/main"
if as_deploy "ha-deploy run $ID deploy" >/dev/null; then fail "deploy of C reported success"; fi
wait_commit "$B" || fail "health reports '$(health_commit)' after the rollback, expected B"
runs_from "$DEST/releases/$B" || fail "after the rollback the server runs $(where)"
[ "$(state 's["result"]')" = rolled_back ] || fail "state file result is $(state 's["result"]')"
[ "$(state '"'"$C"'" in s["bad"]')" = True ] || fail "C is not on the state file's bad list"
markers "the rollback"
ok "C was rolled back: health reports B, C is marked bad, and the markers survive"

step "4. without what the plain install left in $DEST: a restart, and the export's crontab line"
find $DEST -mindepth 1 -maxdepth 1 ! -name releases ! -name current -exec rm -rf {} +
[ "$(dest_holds)" = "current releases " ] || fail "$DEST holds: $(dest_holds)"
rc-service $SERVICE restart >/dev/null
wait_commit "$B" || fail "after a restart health reports '$(health_commit)', expected B"
runs_from "$DEST/releases/$B" || fail "after a restart the server runs $(where)"
run_cron "without the leftovers"
ok "the service and the export need only $DEST/current"

rc-service $SERVICE stop >/dev/null
printf '\nALL OK\n'
