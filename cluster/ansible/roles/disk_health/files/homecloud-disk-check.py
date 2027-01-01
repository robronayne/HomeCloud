#!/usr/bin/python3
"""Checks the microSD card and the SSD of a Pi. Installed by the disk_health Ansible role.

  homecloud-disk-check write   every 15 minutes: writes a small file, reads it back past the
                               memory cache, and compares. Also what Linux counted as errors
  homecloud-disk-check read    every month: reads each disk from start to end, and asks an SSD
                               how it feels. Finds spots that have gone bad unnoticed
  homecloud-disk-check files   every week: looks for files that are damaged

The results go to Prometheus through Node Exporter, and it sends the alerts. What was found is in
the log: journalctl -u 'homecloud-disk-check@*'. See cluster/ansible/roles/disk_health/README.md.
"""

import glob
import hashlib
import json
import mmap
import os
import re
import sqlite3
import subprocess
import sys
import time

ROOT = os.environ.get("DISK_CHECK_ROOT", "")  # Only for the tests
METRICS_DIR = os.environ.get("METRICS_DIR", "/var/lib/homecloud/metrics")
METRICS_MEMORY_DIR = os.environ.get("METRICS_MEMORY_DIR", "/run/homecloud-metrics")
STATE_DIR = os.environ.get("STATE_DIR", "/var/lib/homecloud/disk-check")

WRITE_TEST_BYTES = 256 * 1024
READ_BLOCK = 4 * 1024 * 1024
# Leaves most of a card for the services. A 256 GB card then takes about 4 hours
READ_BYTES_PER_SECOND = float(os.environ.get("READ_MB_PER_SECOND", "20")) * 1e6
# A disk with this many bad spots has made its point
MOST_READ_ERRORS = 100

K3S = ROOT + "/var/lib/rancher/k3s"
CONTAINER_IMAGES = K3S + "/agent/containerd/io.containerd.content.v1.content/blobs/sha256"
# Where services keep SQLite databases
DATABASE_FOLDERS = [K3S + "/storage", ROOT + "/mnt/ssd"]
# Files that no package and no container image can vouch for. Their checksums are remembered
WATCHED_FOLDERS = [ROOT + "/usr/local", ROOT + "/boot/firmware", ROOT + "/mnt/ssd/filebrowser/files", ROOT + "/mnt/ssd/syncthing"]

# Raspberry Pi OS writes the ID or the serial number of the Pi into these when it is installed
CHANGED_BY_THE_SYSTEM = {"/usr/lib/modprobe.d/g_ether.conf", "/usr/share/firefox/distribution/distribution.ini"}


def log(message):
    print(message, flush=True)


def write_metrics(folder, name, lines):
    """Replaces the file in one step, so that Node Exporter never sees half of it."""
    path = os.path.join(folder, f"disk-{name}.prom")
    with open(path + ".new", "w") as file:
        file.write("\n".join(lines) + "\n")
    os.chmod(path + ".new", 0o644)
    os.replace(path + ".new", path)


def last_date(folder, name):
    """When this check last worked, or 0. Without any date, the alert about a late check has nothing to go by."""
    try:
        with open(os.path.join(folder, f"disk-{name}.prom")) as file:
            return int(re.search(r"_last_run_timestamp_seconds (\d+)", file.read()).group(1))
    except (OSError, AttributeError):
        return 0


def real_mounts():
    """Each file system on a disk once, as {device: mount point}. The shortest path wins."""
    mounts = {}
    with open("/proc/self/mounts") as file:
        for line in file:
            device, mount, kind = line.split()[:3]
            if kind not in ("ext4", "vfat") or not device.startswith("/dev/") or re.match(r"/dev/(loop|zram)", device):
                continue
            device = os.path.realpath(device)
            if device not in mounts or len(mount) < len(mounts[device]):
                mounts[device] = mount
    return mounts


# ------------------------------------------------------------------------------
# write
# ------------------------------------------------------------------------------
def write_test(folder):
    """Returns nothing if the disk gives back what was written, or what went wrong."""
    path = os.path.join(folder, ".homecloud-disk-check")
    wanted = os.urandom(WRITE_TEST_BYTES)
    try:
        descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            os.write(descriptor, wanted)
            os.fsync(descriptor)
        finally:
            os.close(descriptor)
        # O_DIRECT asks the disk itself, and needs memory that starts at a page
        try:
            descriptor = os.open(path, os.O_RDONLY | os.O_DIRECT)
        except OSError:
            descriptor = os.open(path, os.O_RDONLY)
            os.posix_fadvise(descriptor, 0, 0, os.POSIX_FADV_DONTNEED)
        try:
            with mmap.mmap(-1, WRITE_TEST_BYTES) as buffer:
                size = os.readv(descriptor, [buffer])
                found = buffer[:size]
        finally:
            os.close(descriptor)
        os.unlink(path)
    except OSError as error:
        return str(error)
    return None if found == wanted else "it gave back something other than what was written"


def missing_mounts():
    """Whether each disk that fstab names is there, as {mount point: True or False}."""
    # Not os.path.ismount, which misses a disk that is mounted a second time inside itself
    with open("/proc/self/mounts") as file:
        mounted = {line.split()[1] for line in file}
    result = {}
    with open(ROOT + "/etc/fstab") as file:
        for line in file:
            parts = line.split()
            if len(parts) >= 4 and not line.startswith("#") and (parts[2] in ("ext4", "vfat") or "bind" in parts[3].split(",")):
                result[parts[1]] = parts[1] in mounted
    return result


def command_write():
    lines = []
    for device, mount in sorted(real_mounts().items(), key=lambda item: item[1]):
        name = os.path.basename(device)
        counter = f"/sys/fs/ext4/{name}/errors_count"
        if not os.path.exists(counter):
            continue  # Such as /boot/firmware, which is never written to
        with open(counter) as file:
            errors = int(file.read())
        lines.append(f'homecloud_disk_filesystem_errors{{mount="{mount}"}} {errors}')
        started = time.monotonic()
        problem = write_test(mount)
        took = time.monotonic() - started
        if problem:
            log(f"ERROR The write test on {mount} failed: {problem}")
        if errors:
            log(f"ERROR Linux counted {errors} errors in the file system on {mount}")
        lines.append(f'homecloud_disk_write_test_success{{mount="{mount}"}} {int(not problem)}')
        lines.append(f'homecloud_disk_write_test_seconds{{mount="{mount}"}} {took:.3f}')
    for mount, there in missing_mounts().items():
        if not there:
            log(f"ERROR {mount} is in fstab, but not mounted")
        lines.append(f'homecloud_disk_mounted{{mount="{mount}"}} {int(there)}')
    lines.append(f"homecloud_disk_write_test_last_run_timestamp_seconds {int(time.time())}")
    write_metrics(METRICS_MEMORY_DIR, "write", lines)


# ------------------------------------------------------------------------------
# read
# ------------------------------------------------------------------------------
def disks():
    output = subprocess.run(["lsblk", "--nodeps", "--noheadings", "--output", "NAME,TYPE"], capture_output=True, text=True, check=True).stdout
    found = [line.split()[0] for line in output.splitlines() if line.split()[1:] == ["disk"]]
    return [name for name in found if not re.match(r"(zram|loop|ram)|mmcblk\d+boot", name)]


def read_disk(path):
    """Reads all of a disk. Returns how many bytes it has and how many spots cannot be read."""
    descriptor = os.open(path, os.O_RDONLY)
    errors = position = 0
    try:
        size = os.lseek(descriptor, 0, os.SEEK_END)
        started = time.monotonic()
        while position < size:
            try:
                os.lseek(descriptor, position, os.SEEK_SET)
                count = len(os.read(descriptor, READ_BLOCK)) or READ_BLOCK
                # Forget it again, so that this does not push everything else out of memory
                os.posix_fadvise(descriptor, position, count, os.POSIX_FADV_DONTNEED)
            except OSError as error:
                errors += 1
                count = READ_BLOCK
                log(f"ERROR {path} cannot be read at {position}: {error}")
                if errors >= MOST_READ_ERRORS:
                    log(f"ERROR Too many errors, so the rest of {path} was not read")
                    break
            position += count
            early = position / READ_BYTES_PER_SECOND - (time.monotonic() - started)
            if early > 0:
                time.sleep(early)
    finally:
        os.close(descriptor)
    return size, errors


def smart_metrics(name, report):
    """What an SSD says about itself, from the JSON of smartctl. A card says nothing."""
    label = f'{{disk="{name}"}}'
    lines = []
    if "passed" in report.get("smart_status", {}):
        lines.append(f"homecloud_disk_smart_healthy{label} {int(report['smart_status']['passed'])}")
    if "current" in report.get("temperature", {}):
        lines.append(f"homecloud_disk_smart_temperature_celsius{label} {report['temperature']['current']}")
    bad = 0
    for attribute in report.get("ata_smart_attributes", {}).get("table", []):
        # Sectors that were replaced, wait to be replaced, or could not be corrected
        if attribute.get("id") in (5, 197, 198):
            bad += attribute["raw"]["value"]
    if "ata_smart_attributes" in report:
        lines.append(f"homecloud_disk_smart_bad_sectors{label} {bad}")
    return lines


def command_read():
    lines = []
    for name in disks():
        log(f"INFO Reading all of {name}")
        size, errors = read_disk("/dev/" + name)
        log(f"INFO Read {size} bytes of {name}, with {errors} errors")
        lines.append(f'homecloud_disk_read_errors{{disk="{name}"}} {errors}')
        if name.startswith("mmcblk"):
            continue
        try:
            # Its exit code has a bit for each kind of problem, which the JSON has too
            answer = subprocess.run(["smartctl", "--json", "--health", "--attributes", f"/dev/{name}"], capture_output=True, text=True, timeout=60)
            lines += smart_metrics(name, json.loads(answer.stdout))
        except (OSError, ValueError, subprocess.TimeoutExpired) as error:
            log(f"WARN {name} does not say how healthy it is: {error}")
    lines.append(f"homecloud_disk_read_last_run_timestamp_seconds {int(time.time())}")
    write_metrics(METRICS_DIR, "read", lines)


# ------------------------------------------------------------------------------
# files
# ------------------------------------------------------------------------------
def checksum(path):
    digest = hashlib.sha256()
    with open(path, "rb") as file:
        while block := file.read(1024 * 1024):
            digest.update(block)
        # So that the next check reads the disk, and not what is still in memory
        os.posix_fadvise(file.fileno(), 0, 0, os.POSIX_FADV_DONTNEED)
    return digest.hexdigest()


def damaged_packages():
    """Files of Debian packages that differ from what the package contained."""
    result = subprocess.run(["debsums", "--changed"], capture_output=True, text=True, env={**os.environ, "LC_ALL": "C"})
    # 2 means that it found some. With anything else it did not look, which is not "all fine"
    if result.returncode not in (0, 2):
        raise RuntimeError(f"debsums failed: {result.stderr.strip()[-300:]}")
    changed = {line.strip() for line in result.stdout.splitlines() if line.strip()}
    return sorted(changed - CHANGED_BY_THE_SYSTEM)


def damaged_images():
    """Container images. The name of each file is what its checksum should be."""
    damaged = []
    for path in glob.glob(CONTAINER_IMAGES + "/*"):
        try:
            if checksum(path) != os.path.basename(path):
                damaged.append(path)
        except FileNotFoundError:
            pass  # k3s has just deleted it
        except OSError as error:
            damaged.append(f"{path}: {error}")
    return damaged


def damaged_databases():
    damaged = []
    for folder in DATABASE_FOLDERS:
        for parent, folders, names in os.walk(folder):
            # On the master this is all of Kubernetes. Its volumes are the first of DATABASE_FOLDERS
            if parent == ROOT + "/mnt/ssd" and "k3s" in folders:
                folders.remove("k3s")
            for name in names:
                path = os.path.join(parent, name)
                if not os.path.isfile(path):
                    continue  # Opening a pipe would wait forever
                try:
                    with open(path, "rb") as file:
                        if file.read(16) != b"SQLite format 3\0":
                            continue
                except FileNotFoundError:
                    continue
                except OSError as error:
                    damaged.append(f"{path}: {error}")
                    continue
                connection = None
                try:
                    # Read only, so it leaves nothing behind that the service cannot open
                    connection = sqlite3.connect(f"file:{path.replace('?', '%3f').replace('#', '%23')}?mode=ro", uri=True, timeout=15)
                    answer = connection.execute("PRAGMA quick_check(1)").fetchone()[0]
                    if answer != "ok":
                        damaged.append(f"{path}: {answer}")
                except sqlite3.OperationalError as error:
                    # In use, or it cannot be opened without writing. Not damage
                    log(f"INFO Skipped {path}: {error}")
                except sqlite3.DatabaseError as error:
                    damaged.append(f"{path}: {error}")
                finally:
                    if connection:
                        connection.close()
    return damaged


def damaged_watched():
    """Files whose contents changed while their date and size did not. Nobody edits like that."""
    state = os.path.join(STATE_DIR, "checksums.json")
    try:
        with open(state) as file:
            before = json.load(file)
    except (OSError, ValueError):
        before = {}
    now, damaged = {}, []
    for folder in WATCHED_FOLDERS:
        for parent, _, names in os.walk(folder):
            for name in names:
                path = os.path.join(parent, name)
                try:
                    info = os.lstat(path)
                    if not os.path.isfile(path) or os.path.islink(path):
                        continue
                    facts = [info.st_mtime_ns, info.st_ctime_ns, info.st_size]
                    digest = checksum(path)
                    after = os.lstat(path)
                    if [after.st_mtime_ns, after.st_ctime_ns, after.st_size] != facts:
                        continue  # Someone is writing to it
                except FileNotFoundError:
                    continue
                except OSError as error:
                    damaged.append(f"{path}: {error}")
                    continue
                known = before.get(path)
                if known and known[0] == facts and known[1] != digest:
                    damaged.append(f"{path}: its contents changed, but its date did not")
                    now[path] = known  # Keep reporting it until it is replaced
                else:
                    now[path] = [facts, digest]
    os.makedirs(STATE_DIR, exist_ok=True)
    with open(state + ".new", "w") as file:
        json.dump(now, file)
    os.replace(state + ".new", state)
    return damaged


def command_files():
    lines = []
    checks = {
        "system": damaged_packages,
        "images": damaged_images,
        "databases": damaged_databases,
        "files": damaged_watched,
    }
    failed = False
    for kind, check in checks.items():
        try:
            damaged = check()
        except Exception as error:  # One check that cannot run does not stop the others
            log(f"ERROR Could not check {kind}: {error}")
            failed = True
            continue
        for item in damaged:
            log(f"ERROR Damaged ({kind}): {item}")
        log(f"INFO Checked {kind}: {len(damaged)} damaged")
        lines.append(f'homecloud_disk_damaged_files{{kind="{kind}"}} {len(damaged)}')
    # With the old date, an alert comes after 9 days
    date = last_date(METRICS_DIR, "files") if failed else int(time.time())
    lines.append(f"homecloud_disk_files_last_run_timestamp_seconds {date}")
    write_metrics(METRICS_DIR, "files", lines)
    if failed:
        sys.exit(1)


if __name__ == "__main__":
    commands = {"write": command_write, "read": command_read, "files": command_files}
    if len(sys.argv) != 2 or sys.argv[1] not in commands:
        sys.exit(__doc__)
    commands[sys.argv[1]]()
