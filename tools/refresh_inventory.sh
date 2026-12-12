#!/usr/bin/env bash
# Regenerate ros2.repos, ros2_repos_packages.json and pkgs_ros2_repos.txt from ros2/ros2 (rolling) and the RCR
# modules, so the nightly follows the packages ci.ros2.org builds. Keeps the committed files if anything fails.
# Prints what changed and which ros2.repos packages the nightly does not cover (also written to uncovered.txt).
# Env: RCR_MODULES  the RCR modules directory (default ros-central-registry/modules)
set -uo pipefail
cd "$(dirname "$0")/.."
MODS="${RCR_MODULES:-ros-central-registry/modules}"
tmp=$(mktemp -d)
if ! { gh api 'repos/ros2/ros2/contents/ros2.repos?ref=rolling' -H 'Accept: application/vnd.github.raw' > "$tmp/ros2.repos" &&
       python3 tools/ros2_repos_packages.py "$tmp/ros2.repos" "$MODS" > "$tmp/pkgs.json"; }; then
  echo "inventory refresh failed: using the committed ros2.repos and package lists"; exit 0
fi
python3 - "$tmp" <<'PY' || { echo "inventory refresh rejected: using the committed ros2.repos and package lists"; exit 0; }
import json, os, sys
tmp = sys.argv[1]
new = json.load(open(f"{tmp}/pkgs.json"))
bad = [r for r, v in new.items() if v.get("status") != "ok"]
if bad:
    sys.exit(f"could not read {bad}")
def names(d):
    return {p["name"]: p["in_rcr"] for v in d.values() for p in (v.get("packages") or [])}
old, cur = names(json.load(open("ros2_repos_packages.json"))), names(new)
if len(cur) < 0.9 * len(old):
    sys.exit(f"only {len(cur)} packages, was {len(old)}")
extra = set(os.listdir("tools/extra_modules"))
uncovered = sorted(n for n, in_rcr in cur.items() if not in_rcr and n not in extra)
open("uncovered.txt", "w").write("\n".join(uncovered) + "\n")
open(f"{tmp}/pkgs.txt", "w").write(" ".join(sorted(n for n, in_rcr in cur.items() if in_rcr)) + "\n")
print("### ros2.repos inventory")
print(f"{len(cur)} packages, {sum(cur.values())} from RCR modules, {len(extra)} extra modules")
print("added:", " ".join(sorted(set(cur) - set(old))) or "-")
print("removed:", " ".join(sorted(set(old) - set(cur))) or "-")
print("not covered:", " ".join(uncovered) or "-")
PY
cp "$tmp/ros2.repos" ros2.repos && cp "$tmp/pkgs.json" ros2_repos_packages.json && cp "$tmp/pkgs.txt" pkgs_ros2_repos.txt
