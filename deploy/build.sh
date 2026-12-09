#!/bin/sh
# Build one release for ha-deploy's release mode (deploy/app.toml names this as `build`).
#
# ha-deploy runs it as the unprivileged deploy-build user, in a read-only export of the commit, with only PATH,
# HOME, HADEPLOY_OUT, and HADEPLOY_SHA set. Everything the app needs to run goes into $HADEPLOY_OUT, which
# ha-deploy then installs as /opt/steam-backlog-triage/releases/<sha> and stamps with COMMIT (what /healthz
# reports). This script must not write COMMIT itself.
#
# The release is the files install/alpine.sh installs (tests/test_release.py compares the two lists) plus a venv
# for the exporter's one dependency. It has to work from a different path than it was built in:
#   - `venv --copies`: a default venv links bin/python3 to /usr/bin/python3, a link that leaves the tree, which
#     ha-deploy refuses.
#   - the init script and run-export.sh start the code as `venv/bin/python <file>.py`, never through a console
#     script, whose first line is the interpreter's build-time path.
set -eu
: "${HADEPLOY_OUT:?run by ha-deploy, or set HADEPLOY_OUT to an empty directory}"

python3 -m venv --copies "$HADEPLOY_OUT/venv"
"$HADEPLOY_OUT/venv/bin/python" -m pip install --quiet --disable-pip-version-check --no-cache-dir \
  -r deploy/requirements-hltb.txt
install -m 0755 steam_backlog_export.py backlog_server.py run-export.sh "$HADEPLOY_OUT/"
install -m 0644 backlog.html backlog_query.py access_jwt.py ask.py "$HADEPLOY_OUT/"
