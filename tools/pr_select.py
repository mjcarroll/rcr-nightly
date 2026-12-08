#!/usr/bin/env python3
"""Resolve pull requests into source overrides and the list of packages they change.

usage: pr_select.py --out <dir> <PR URL or owner/repo#N> [...]

Writes <dir>/overrides.json ({repo: head sha}, read by make_*_module.py through REF_OVERRIDES),
<dir>/changed.txt (changed packages the nightly covers) and <dir>/pulls.json. Needs `gh`.
"""
import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PULL = re.compile(r"(?:https://github\.com/)?([\w.-]+/[\w.-]+?)(?:/pull/|#)(\d+)/?")


def gh(path, *args):
    out = subprocess.run(["gh", "api", path, *args], capture_output=True, text=True, check=True).stdout
    return json.loads(out)


def covered_packages():
    """{repo: {"ref": branch, "packages": {name: subdir}, "covered": set of names the nightly tests}}"""
    nightly = set((ROOT / "pkgs_ros2_repos.txt").read_text().split())
    repos = {}
    for repo, v in json.loads((ROOT / "ros2_repos_packages.json").read_text()).items():
        r = repos.setdefault(repo, {"ref": v["ref"], "packages": {}, "covered": set()})
        for p in v.get("packages") or []:
            r["packages"][p["name"]] = p["path"]
            if p["name"] in nightly:
                r["covered"].add(p["name"])
    for spec_file in (ROOT / "tools/extra_modules").glob("*/spec.json"):
        s = json.loads(spec_file.read_text())
        r = repos.setdefault(s["repo"], {"ref": s["ref"], "packages": {}, "covered": set()})
        r["packages"][spec_file.parent.name] = s.get("subdir", "")
        r["covered"].add(spec_file.parent.name)
    return repos


def owning_package(path, packages):
    """The package whose directory contains path (the deepest one), or None."""
    best = None
    for name, sub in packages.items():
        sub = "" if sub == "." else sub.strip("/")
        if not sub or path.startswith(sub + "/"):
            if best is None or len(sub) > best[0]:
                best = (len(sub), name)
    return best and best[1]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("pulls", nargs="+")
    a = ap.parse_args()
    repos = covered_packages()
    by_lower = {r.lower(): r for r in repos}
    overrides, changed, pulls = {}, set(), []
    for arg in a.pulls:
        m = PULL.fullmatch(arg)
        if not m:
            sys.exit(f"not a pull request: {arg!r}")
        repo = by_lower.get(m.group(1).lower())
        if repo is None:
            sys.exit(f"{m.group(1)} is not part of the nightly")
        number = int(m.group(2))
        if repo in overrides:
            sys.exit(f"two pull requests for {repo}: only one per repository can be tested at a time")
        info = gh(f"repos/{repo}/pulls/{number}")
        r = repos[repo]
        if info["base"]["ref"] != r["ref"]:
            sys.exit(f"{repo}#{number} targets {info['base']['ref']}, but the nightly builds {r['ref']}")
        pages = gh(f"repos/{repo}/pulls/{number}/files?per_page=100", "--paginate", "--slurp")
        files = [f[k] for page in pages for f in page for k in ("filename", "previous_filename") if k in f]
        owners = {owning_package(f, r["packages"]) for f in files} - {None}
        overrides[repo] = info["head"]["sha"]
        changed |= owners & r["covered"]
        pulls.append({"repo": repo, "number": number, "sha": info["head"]["sha"],
                      "url": f"https://github.com/{repo}/pull/{number}",
                      "not_covered": sorted(owners - r["covered"])})
    if not changed:
        sys.exit("these pull requests change no package that the nightly covers")
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    (out / "overrides.json").write_text(json.dumps(overrides, indent=1) + "\n")
    (out / "changed.txt").write_text("".join(p + "\n" for p in sorted(changed)))
    (out / "pulls.json").write_text(json.dumps(pulls, indent=1) + "\n")
    for p in pulls:
        print(f"{p['repo']}#{p['number']} @ {p['sha']}")
    print("changed packages:", " ".join(sorted(changed)))


if __name__ == "__main__":
    main()
