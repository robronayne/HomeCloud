#!/usr/bin/env python3
"""Puts new image versions on main once they are 3 days old. Run by ../workflows/image-updates.yml.

Flux looks for new versions, and writes them to the branches in BRANCHES instead of main. By the
time a version gets from there to main, others have found out if it is broken or was tampered with.

  image_updates.py [--now NAME,NAME]   NAME is one from cluster/flux/images, or "all"

Flux only ever adds to such a branch. So when main changes, this deletes it, and Flux makes a new
one from main.

When a version was first seen is kept in SEEN_BRANCH. If something newer comes out during the wait,
that one starts its own 3 days. A project with a release every day would then never be updated, so
after 14 days the newest version that has waited long enough is used.
"""

import argparse
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timedelta, timezone

WAIT = timedelta(days=3)
LONGEST_WAIT = timedelta(days=14)
# What Flux writes to, from cluster/flux/images/automation.yaml, and the files it changes there
BRANCHES = {
    "image-updates": ["cluster/flux/releases"],
    "image-updates-vm": ["vm"],
}
POLICIES = "cluster/flux/images"
SEEN_BRANCH = "image-updates-seen"
SEEN_FILE = "seen.json"

# tag: v1.2.3 # {"$imagepolicy": "flux-system:grafana:tag"}
LINE = re.compile(r'^(?P<before>[^#\n]*?:\s*)(?P<value>\S+)(?P<after>\s+#\s*\{"\$imagepolicy":\s*"flux-system:(?P<name>[^":]+)(?P<part>:\w+)?"\}.*)$', re.M)


def git(*command, **options):
    return subprocess.run(["git", *command], check=True, capture_output=True, text=True, **options).stdout


def exists(ref):
    return subprocess.run(["git", "rev-parse", "--verify", "--quiet", ref + "^{commit}"], capture_output=True).returncode == 0


def files_with_versions(ref, folders):
    """{path: text} of each file that has lines for Flux."""
    found = subprocess.run(["git", "grep", "-l", "-F", '"$imagepolicy"', ref, "--", *folders], capture_output=True, text=True).stdout
    paths = [line.split(":", 1)[1] for line in found.splitlines()]
    return {path: git("show", f"{ref}:{path}") for path in paths}


def versions(files):
    """{(name, part): value}. The part tells a whole image from only its tag."""
    return {(match["name"], match["part"] or ""): match["value"] for text in files.values() for match in LINE.finditer(text)}


def is_current(branch, files):
    """Whether this branch started from the main of now, as far as versions go. Flux only adds to a
    branch, so an older one lacks new services, and may hold a version that main took back."""
    newest = git("log", "-1", "--format=%H", "main", "--", POLICIES, *files).strip()
    return subprocess.run(["git", "merge-base", "--is-ancestor", newest, branch]).returncode == 0


def start_again(remote, branch):
    """Flux makes the branch again from main within half an hour, if there is anything to update."""
    commit = git("rev-parse", f"{remote}/{branch}").strip()
    # Not if Flux has just added something
    subprocess.run(["git", "push", "--quiet", f"--force-with-lease=refs/heads/{branch}:{commit}", remote, f":refs/heads/{branch}"], capture_output=True)


def choose(seen, latest, now, at_once):
    """The version to use now, or nothing. seen is {version: when it was first seen}."""
    if at_once or now - seen[latest] >= WAIT:
        return latest
    if now - min(seen.values()) >= LONGEST_WAIT:
        old_enough = [version for version, date in seen.items() if now - date >= WAIT]
        if old_enough:
            return max(old_enough, key=seen.get)
    return None


def read_seen(remote):
    if not exists(f"{remote}/{SEEN_BRANCH}"):
        return {}
    data = json.loads(git("show", f"{remote}/{SEEN_BRANCH}:{SEEN_FILE}"))
    return {name: {"main": entry["main"], "seen": {version: datetime.fromisoformat(date) for version, date in entry["seen"].items()}} for name, entry in data.items()}


def write_seen(remote, seen):
    """As the only commit of its branch, since its history is worth nothing."""
    data = {name: {"main": entry["main"], "seen": {version: date.isoformat() for version, date in sorted(entry["seen"].items())}} for name, entry in sorted(seen.items())}
    blob = git("hash-object", "-w", "--stdin", input=json.dumps(data, indent=2) + "\n").strip()
    tree = git("mktree", input=f"100644 blob {blob}\t{SEEN_FILE}\n").strip()
    if exists(f"{remote}/{SEEN_BRANCH}") and git("rev-parse", f"{remote}/{SEEN_BRANCH}^{{tree}}").strip() == tree:
        return
    commit = git("commit-tree", tree, "-m", "When each image version was first seen").strip()
    git("push", "--quiet", "--force", remote, f"{commit}:refs/heads/{SEEN_BRANCH}")


def update(remote, now, at_once):
    """seen is {name: {"main": the version there, "seen": {newer version: when it was first seen}}}."""
    before = read_seen(remote)
    seen, changes, outdated = {}, [], []
    for branch, folders in BRANCHES.items():
        ref = f"{remote}/{branch}"
        files = files_with_versions("main", folders)
        if not exists(ref):
            print(f"{branch} does not exist, so there is nothing new")
            continue
        if not is_current(ref, files):
            print(f"{branch} is older than the last change on main, so Flux has to make it again")
            seen.update({name: entry for name, entry in before.items() if name.startswith(branch + "/")})
            outdated.append(branch)
            continue
        current = versions(files)
        proposed = versions(files_with_versions(ref, folders))
        chosen = {}
        for key, value in current.items():
            latest = proposed.get(key, value)
            if latest == value:
                continue
            name = f"{branch}/{''.join(key)}"
            entry = before.get(name, {"main": value, "seen": {}})
            # Someone else changed main, so an older version from the list could be a step back
            dates = entry["seen"] if entry["main"] == value else {version: date for version, date in entry["seen"].items() if version == latest}
            dates.setdefault(latest, now)
            version = choose(dates, latest, now, "all" in at_once or key[0] in at_once)
            if version:
                chosen[key] = version
                changes.append(f"{key[0]}: {value} -> {version}")
                dates = {other: date for other, date in dates.items() if date > dates[version]}
            else:
                print(f"{key[0]}: {latest} waits until {dates[latest] + WAIT:%Y-%m-%d %H:%M} UTC")
            if dates:
                seen[name] = {"main": version or value, "seen": dates}
        for path, text in files.items():
            new = LINE.sub(lambda match: match["before"] + chosen.get((match["name"], match["part"] or ""), match["value"]) + match["after"], text)
            if new != text:
                with open(path, "w") as file:
                    file.write(new)
        if chosen:
            outdated.append(branch)
    return seen, changes, outdated


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--now", default="", help="names that do not wait, with commas, or all")
    parser.add_argument("--remote", default="origin")
    arguments = parser.parse_args()
    # Only for the tests
    now = datetime.fromisoformat(os.environ["IMAGE_UPDATES_TIME"]) if "IMAGE_UPDATES_TIME" in os.environ else datetime.now(timezone.utc)
    at_once = {name.strip() for name in arguments.now.split(",") if name.strip()}

    seen, changes, outdated = update(arguments.remote, now, at_once)
    if changes:
        print("\n".join(sorted(set(changes))))
        git("commit", "--quiet", "--all", "--file=-", input="chore(images): update container images\n\n" + "\n".join(f"- {change}" for change in sorted(set(changes))) + "\n")
        git("push", "--quiet", arguments.remote, "HEAD:main")
    else:
        print("Nothing to update today")
    # Last. If main could not be pushed, the next run finds the dates as they were
    write_seen(arguments.remote, seen)
    for branch in outdated:
        start_again(arguments.remote, branch)


if __name__ == "__main__":
    sys.exit(main())
