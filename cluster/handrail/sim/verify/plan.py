"""Prints the variants of the scenarios, one on each line: folder, variant, "writer" if it has a vault writer, and
"real" if it needs the real addresses of the Pis."""
import pathlib
import sys

import yaml


def main():
    wanted = sys.argv[1] if len(sys.argv) > 1 else "all"
    only = sys.argv[2] if len(sys.argv) > 2 else None
    found = False
    for path in sorted(pathlib.Path("/sim").glob("*/*/scenario.yaml")):
        name = path.parent.name
        if path.parts[2] not in ("alerts", "suites") or (wanted != "all" and wanted != name):
            continue
        scenario = yaml.safe_load(path.read_text())
        for variant, details in (scenario.get("variants") or {}).items():
            if only in (None, variant):
                found = True
                print(f"{path.parts[2]}/{name} {variant} {'writer' if (details or {}).get('vault_writer') else '-'} {'real' if scenario.get('real_addresses') else '-'}")
    if not found:
        sys.exit(f"There is no scenario {wanted} {only or ''}".rstrip())


main()
