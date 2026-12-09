"""Static checks on what ha-deploy's release mode reads from this repo (no Alpine and no deployer needed).

deploy/app.toml is the manifest, deploy/build.sh builds one release, and deploy/backlog-triage.initd is the init script.
The real adopt, deploy, and rollback run in deploy/rehearse.sh (the CI `release` job); these tests keep the three
files in step with install/alpine.sh, which stays the way to install the app by hand.
"""
from __future__ import annotations

import re
import subprocess
import tomllib
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MANIFEST = tomllib.loads((ROOT / "deploy" / "app.toml").read_text(encoding="utf-8"))
INSTALLER = (ROOT / "install" / "alpine.sh").read_text(encoding="utf-8")
BUILD = (ROOT / "deploy" / "build.sh").read_text(encoding="utf-8")
INITD = (ROOT / "deploy" / "backlog-triage.initd").read_text(encoding="utf-8")
CI = (ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")
REHEARSE = (ROOT / "deploy" / "rehearse.sh").read_text(encoding="utf-8")


def shipped(script: str) -> list[list[str]]:
    """The `install -m MODE file... DEST/` lines of a script: [mode, file, ...] each, sources without their $SRC/."""
    out = []
    for m in re.finditer(r'^\s*install -m (\d+) (.+?) "\$(?:PREFIX|HADEPLOY_OUT)/"$', script, re.M):
        out.append([m.group(1)] + [f.replace('"$SRC/', "").strip('"') for f in m.group(2).split()])
    return out


def tracked() -> list[str]:
    return subprocess.run(["git", "-C", str(ROOT), "ls-files"], check=True, capture_output=True,
                          text=True).stdout.split()


class Manifest(unittest.TestCase):
    def test_the_service_user_and_its_paths(self):
        self.assertEqual(MANIFEST["schema"], 1)
        self.assertEqual((MANIFEST["service_user"], MANIFEST["services"]), ("backlog-triage", ["backlog-triage"]))
        self.assertEqual(MANIFEST["init_scripts"], {"backlog-triage": "deploy/backlog-triage.initd"})
        self.assertEqual(MANIFEST["data_dirs"], ["/var/lib/steam-backlog-triage"])
        self.assertEqual(MANIFEST["build"], ["sh", "deploy/build.sh"])
        # the export's schedule is exact, so it is the installer's crontab line, not a periodic job
        self.assertNotIn("cron", MANIFEST)
        self.assertNotIn("migrate", MANIFEST)
        # the installer's paths are the manifest's
        self.assertIn('APP_USER=backlog-triage\n', INSTALLER)
        self.assertIn('DATA=/var/lib/steam-backlog-triage\n', INSTALLER)
        self.assertIn('PREFIX=/opt/steam-backlog-triage\n', INSTALLER)

    def test_packages_are_the_ones_the_installer_installs(self):
        apk = re.search(r"^apk add --no-cache (.*?) >/dev/null", INSTALLER, re.M).group(1).split()
        self.assertEqual(MANIFEST["apk_packages"], apk)

    def test_ignored_paths_exist_and_none_is_shipped(self):
        files = tracked()
        ships = {f for line in shipped(BUILD) for f in line[1:]} | {"deploy"}
        for path in MANIFEST["ignore_paths"]:
            self.assertTrue(any(f == path or f.startswith(path + "/") for f in files), path)
            self.assertNotIn(path.split("/")[0], ships, path)


class Build(unittest.TestCase):
    def test_the_release_ships_what_the_installer_installs(self):
        self.assertEqual(shipped(BUILD), shipped(INSTALLER))
        files = {f for line in shipped(BUILD) for f in line[1:]}
        top_py = {f for f in tracked() if "/" not in f and f.endswith(".py")}
        self.assertLessEqual(top_py, files, "every top-level module runs on the server")
        self.assertIn("run-export.sh", files)
        self.assertIn("backlog.html", files)

    def test_one_pinned_requirements_file_for_both(self):
        req = "deploy/requirements-hltb.txt"
        self.assertIn(f"-r {req}", BUILD.replace("\\\n", " ").replace("  ", " "))
        self.assertIn(f'-r "$SRC/{req}"', INSTALLER)
        pins = [l for l in (ROOT / req).read_text().splitlines() if l and not l.startswith("#")]
        self.assertEqual(len(pins), 1)
        self.assertRegex(pins[0], r"^howlongtobeatpy==\d+\.\d+\.\d+$")

    def test_relocatable_venv_and_no_commit(self):
        self.assertIn('python3 -m venv --copies "$HADEPLOY_OUT/venv"', BUILD)
        self.assertNotIn("COMMIT", BUILD.split("set -eu", 1)[1])
        self.assertNotIn(".ha-deploy", BUILD.split("set -eu", 1)[1])

    def test_refuses_to_run_without_an_output_directory(self):
        r = subprocess.run(["sh", "deploy/build.sh"], cwd=ROOT, capture_output=True, text=True,
                           env={"PATH": "/usr/bin:/bin", "HOME": "/nonexistent"})
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("HADEPLOY_OUT", r.stderr)


class InitScript(unittest.TestCase):
    def test_runs_from_current_else_the_prefix(self):
        self.assertIn("if [ -e /opt/steam-backlog-triage/current ]; then\n\tapp_dir=/opt/steam-backlog-triage/current\n"
                      "else\n\tapp_dir=/opt/steam-backlog-triage\nfi", INITD)
        self.assertIn('command="${app_dir}/venv/bin/python"', INITD)
        self.assertIn('command_args="${app_dir}/backlog_server.py ', INITD)
        self.assertIn('directory="${app_dir}"', INITD)
        self.assertIn('command_user="backlog-triage:backlog-triage"', INITD)

    def test_uses_the_installers_paths(self):
        for path in ("--data /var/lib/steam-backlog-triage", "--ask-env /etc/steam-backlog-triage/ask.env",
                     "STEAM_ENV_FILE=/etc/steam-backlog-triage/steam.env", "/var/log/steam-backlog-triage/dashboard.log"):
            self.assertIn(path, INITD)
        self.assertIn('install -m 0755 "$SRC/deploy/backlog-triage.initd" "/etc/init.d/$SERVICE"', INSTALLER)

    def test_the_installer_leaves_a_release_alone(self):
        self.assertIn('if [ -e "$PREFIX/current" ] || [ -L "$PREFIX/current" ]; then RELEASE=1; fi', INSTALLER)
        code = INSTALLER.split('if [ "$RELEASE" = 1 ]; then', 1)[1].split("\nfi\n", 1)[0]
        self.assertIn("install -m 0755", code.split("else", 1)[1], "code is installed only without a release")


class CIJob(unittest.TestCase):
    def test_has_the_release_job(self):
        job = CI.split("\n  release:\n", 1)[1]
        self.assertIn('docker run --rm -v "$PWD:/src:ro" alpine:3.24 sh /src/deploy/rehearse.sh', job)
        self.assertRegex(REHEARSE, r"(?m)^HA_DEPLOY_SHA=[0-9a-f]{40}$")
        self.assertIn("ha-deploy manifest-check $CHECKOUT/deploy/app.toml\"", REHEARSE)
        self.assertTrue(REHEARSE.rstrip().endswith("printf '\\nALL OK\\n'"))
        self.assertIn("tests.test_release", CI)


if __name__ == "__main__":
    unittest.main()
