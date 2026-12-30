"""Tests image_updates.py on real Git repositories. Run: python3 .github/scripts/test_image_updates.py"""

import os
import re
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "image_updates.py")
START = datetime(2027, 1, 1, 18, tzinfo=timezone.utc)
RELEASES = "cluster/flux/releases/releases.yaml"
COMPOSE = "vm/actual/docker-compose.yml"


class Repository(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.remote = self.folder.name + "/remote.git"
        self.work = self.folder.name + "/work"
        self.env = dict(os.environ, GIT_CONFIG_GLOBAL="/dev/null", GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
        subprocess.run(["git", "init", "-q", "--bare", "-b", "main", self.remote], check=True)
        subprocess.run(["git", "clone", "-q", self.remote, self.work], check=True, capture_output=True)
        self.git("checkout", "-q", "-B", "main")
        self.write(RELEASES, 'grafana:\n  tag: 1.0.0 # {"$imagepolicy": "flux-system:grafana:tag"}\nloki:\n  tag: v2.0.0 # {"$imagepolicy": "flux-system:loki:tag"}\nother: 1.0.0\n')
        self.write(COMPOSE, 'services:\n  actual:\n    image: actualbudget/actual-server:26.1.0 # {"$imagepolicy": "flux-system:actual"}\n')
        self.write("cluster/flux/images/images.yaml", "range: '>=1.0.0'\n")
        self.commit("start")

    def git(self, *command):
        return subprocess.run(["git", *command], cwd=self.work, env=self.env, check=True, capture_output=True, text=True).stdout

    def write(self, path, text):
        os.makedirs(os.path.dirname(f"{self.work}/{path}"), exist_ok=True)
        with open(f"{self.work}/{path}", "w") as file:
            file.write(text)

    def commit(self, message):
        self.git("add", "-A")
        self.git("commit", "-q", "-m", message)
        self.git("push", "-q", "origin", "main")

    def replace(self, path, name, value):
        with open(f"{self.work}/{path}") as file:
            text = file.read()
        self.write(path, re.sub(r"\S+( # .*flux-system:" + name + r"[:\"])", value + r"\1", text))

    def flux(self, branch="image-updates", path=RELEASES, **values):
        """What Flux 2 does, as seen in a real one: it adds to its branch, or makes it from main if
        there is none and there is something new. Anything not in values has its newest version."""
        self.git("fetch", "-q", "--prune", "origin")
        there = subprocess.run(["git", "rev-parse", "-q", "--verify", f"origin/{branch}"], cwd=self.work, capture_output=True).returncode == 0
        self.git("checkout", "-q", "-B", "flux", f"origin/{branch}" if there else "origin/main")
        for name, value in values.items():
            self.replace(path, name, value)
        if self.git("status", "--porcelain"):
            self.git("commit", "-q", "-a", "-m", "flux")
            self.git("push", "-q", "origin", f"HEAD:{branch}")
        self.git("checkout", "-q", "main")

    def run_script(self, days, *arguments):
        self.git("fetch", "-q", "--prune", "origin")
        env = dict(self.env, IMAGE_UPDATES_TIME=(START + timedelta(days=days)).isoformat())
        result = subprocess.run([sys.executable, SCRIPT, *arguments], cwd=self.work, env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def on_main(self, path=RELEASES):
        return self.git("show", f"origin/main:{path}")

    def test_waits_three_days(self):
        self.flux(grafana="1.1.0")
        for day in (0, 1, 2):
            self.run_script(day)
            self.assertIn("tag: 1.0.0", self.on_main())
        self.assertIn("grafana: 1.0.0 -> 1.1.0", self.run_script(3))
        self.assertIn('tag: 1.1.0 # {"$imagepolicy": "flux-system:grafana:tag"}', self.on_main())
        self.assertIn("tag: v2.0.0", self.on_main())
        self.assertIn("other: 1.0.0", self.on_main())
        self.assertIn("grafana: 1.0.0 -> 1.1.0", self.git("log", "-1", "--format=%B"))

    def test_each_version_has_its_own_wait(self):
        self.flux(grafana="1.1.0")
        self.run_script(0)
        self.flux(grafana="1.1.1", loki="v2.1.0")
        self.run_script(2)
        self.run_script(4)
        self.assertIn("tag: 1.0.0", self.on_main())
        self.run_script(5)
        self.assertIn("tag: 1.1.1", self.on_main())
        self.assertIn("tag: v2.1.0", self.on_main())

    def test_a_release_every_day_does_not_block_forever(self):
        for day in range(0, 14):
            self.flux(grafana=f"1.{day + 1}.0")
            self.run_script(day)
            self.assertIn("tag: 1.0.0", self.on_main())
        self.flux(grafana="1.15.0")
        self.run_script(14)
        self.assertIn("tag: 1.12.0", self.on_main())  # From day 11

    def test_a_version_taken_back_does_not_return(self):
        self.flux(grafana="1.1.0")
        self.run_script(0)
        self.run_script(3)
        self.git("pull", "-q", "origin", "main")
        self.replace(RELEASES, "grafana", "1.0.0")
        self.write("cluster/flux/images/images.yaml", "range: '>=1.0.0 <1.1.0'\n")
        self.commit("take back grafana 1.1.0")
        for day in range(4, 20):
            self.flux(grafana="1.0.0")
            self.run_script(day)
        self.assertIn("tag: 1.0.0", self.on_main())

    def test_a_branch_older_than_main_is_made_again(self):
        self.flux(grafana="1.1.0")
        self.run_script(0)
        self.write(RELEASES, self.on_main() + 'ntfy:\n  tag: v3.0.0 # {"$imagepolicy": "flux-system:ntfy:tag"}\n')
        self.commit("a new service")
        self.assertIn("has to make it again", self.run_script(1))
        self.git("fetch", "-q", "--prune", "origin")
        self.assertNotIn("origin/image-updates\n", self.git("branch", "-r", "--format=%(refname:short)"))
        self.flux(grafana="1.1.0", ntfy="v3.1.0")
        self.run_script(1.1)
        self.run_script(3)  # The wait of Grafana did not start again
        self.assertIn("tag: 1.1.0", self.on_main())
        self.assertIn("tag: v3.0.0", self.on_main())
        self.flux(grafana="1.1.0", ntfy="v3.1.0")
        self.run_script(5)
        self.assertIn("tag: v3.1.0", self.on_main())

    def test_never_goes_back_after_a_change_by_hand(self):
        self.flux(grafana="1.1.0")
        self.run_script(0)
        self.replace(RELEASES, "grafana", "1.2.0")
        self.commit("grafana 1.2.0 by hand")
        self.run_script(1)
        self.flux(grafana="1.3.0")
        self.run_script(15)
        self.assertIn("tag: 1.2.0", self.on_main())
        self.run_script(18)
        self.assertIn("tag: 1.3.0", self.on_main())

    def test_a_version_that_was_withdrawn_starts_again(self):
        self.flux(grafana="1.1.0")
        self.run_script(0)
        self.flux(grafana="1.0.0", loki="v2.1.0")
        self.run_script(1)
        self.flux(grafana="1.1.0", loki="v2.1.0")
        self.run_script(4)
        self.assertIn("tag: 1.0.0", self.on_main())
        self.assertIn("tag: v2.1.0", self.on_main())

    def test_a_change_elsewhere_does_not_matter(self):
        self.flux(grafana="1.1.0")
        self.run_script(0)
        self.write("README.md", "hello\n")
        self.commit("docs")
        self.run_script(3)
        self.assertIn("tag: 1.1.0", self.on_main())
        self.assertEqual(self.git("show", "origin/main:README.md"), "hello\n")

    def test_the_vm_has_its_own_branch(self):
        self.flux(branch="image-updates-vm", path=COMPOSE, actual="actualbudget/actual-server:26.2.0")
        self.run_script(0)
        self.run_script(3)
        self.assertIn('image: actualbudget/actual-server:26.2.0 # {"$imagepolicy"', self.on_main(COMPOSE))

    def test_now(self):
        self.flux(grafana="1.1.0", loki="v2.1.0")
        self.run_script(0, "--now", "loki")
        self.assertIn("tag: v2.1.0", self.on_main())
        self.assertIn("tag: 1.0.0", self.on_main())
        self.flux(grafana="1.1.0")
        self.run_script(1, "--now", "all")
        self.assertIn("tag: 1.1.0", self.on_main())

    def test_nothing_to_do(self):
        self.assertIn("Nothing to update", self.run_script(0))
        before = self.git("rev-parse", "origin/main")
        self.flux(grafana="1.1.0")
        self.run_script(0)
        self.run_script(1)
        self.assertEqual(self.git("rev-parse", "origin/main"), before)
        self.assertEqual(self.git("rev-list", "--count", "origin/image-updates-seen").strip(), "1")


if __name__ == "__main__":
    unittest.main()
