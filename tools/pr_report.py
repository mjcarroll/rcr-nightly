#!/usr/bin/env python3
"""Write the pull request comment for a PR run, comparing its results with the latest nightly.

usage: pr_report.py --results <dir> --prepared <dir> [--baseline <dir>] [--rmws "r1 r2"]
                    [--run-url U] [--baseline-url U]
Prints markdown; exit status 1 on failures the nightly does not have, or if the run is incomplete.
The results come from jobs that ran pull request code: only well-formed target labels are echoed.
"""
import argparse
import collections
import glob
import json
import os
import re
import sys
from pathlib import Path

from report_nightly import BAD, load_known

LABEL = re.compile(r"@[\w.+-]+//[\w./+-]*:?[\w./+=-]*")
SUMMARY = re.compile(r"summary-(rmw_\w+)-\d+\.json")
LIMIT = 30


def apparent(label):
    """@@name+//x:y (canonical, from bazel query) -> @name//x:y (as bazel test prints it)."""
    return re.sub(r"^@@([\w.-]+)\+//", r"@\1//", label)


def load(directory):
    res = collections.defaultdict(dict)
    for f in sorted(glob.glob(os.path.join(directory, "**", "summary-*.json"), recursive=True)):
        m = SUMMARY.fullmatch(os.path.basename(f))
        if not m:
            continue
        for t, s in json.load(open(f))["tests"].items():
            if LABEL.fullmatch(t) and (s != "SKIPPED" or t not in res[m.group(1)]):
                res[m.group(1)][t] = s
    return res


def section(title, rows):
    if not rows:
        return []
    out = [f"\n**{title} ({len(rows)})**\n"] + [f"- {r}" for r in rows[:LIMIT]]
    if len(rows) > LIMIT:
        out.append(f"- and {len(rows) - LIMIT} more (see the run)")
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--results", required=True)
    ap.add_argument("--prepared", required=True)
    ap.add_argument("--baseline")
    ap.add_argument("--rmws", default="rmw_fastrtps_cpp")
    ap.add_argument("--run-url", default="")
    ap.add_argument("--baseline-url", default="")
    a = ap.parse_args()
    prepared = Path(a.prepared)
    pulls = json.loads((prepared / "pulls.json").read_text())
    changed = (prepared / "changed.txt").read_text().split()
    targets = [apparent(t) for t in (prepared / "nightly-targets.txt").read_text().split()]
    explicit = [t for t in targets if not t.endswith("...")]   # patterns (changed-only scope) cannot be checked off
    known = load_known(Path(__file__).resolve().parent / "known_failures.txt")
    results = load(a.results)
    baseline = load(a.baseline) if a.baseline else {}

    new, old, missing, flaky, lines, skipped_targets = [], [], [], [], [], set()
    for rmw in a.rmws.split():
        res = results.get(rmw, {})
        counts = collections.Counter(res.values())
        lines.append(f"- {rmw}: " + (", ".join(f"{v} {k.lower()}" for k, v in sorted(counts.items())) or "**no results**"))
        skipped_targets |= {t for t, s in res.items() if s == "SKIPPED"}
        for t, s in sorted(res.items()):
            row = f"`{t}` {s} ({rmw})"
            if s == "FLAKY":
                flaky.append(row)
            elif s in BAD:
                expected = t in known and (known[t] is None or rmw in known[t])
                (old if expected or baseline.get(rmw, {}).get(t) in BAD else new).append(row)
        missing += [f"`{t}` ({rmw})" for t in explicit if t not in res and LABEL.fullmatch(t)]

    incomplete = any(not results.get(r) for r in a.rmws.split())
    if incomplete:
        verdict = "Incomplete: some jobs produced no results"
    elif new or missing:
        verdict = f"{len(new)} new failure(s), {len(missing)} target(s) without a result"
    else:
        verdict = "No new failures"
    out = [f"**Bazel (rcr-nightly) PR run: {verdict}**\n"]
    out.append("Tested " + ", ".join(f"{p['repo']}#{p['number']} at {p['sha'][:10]}" for p in pulls))
    out.append(f"Changed packages: {', '.join(changed)}; {len(targets)} target(s) selected")
    skipped = sorted(n for p in pulls for n in p["not_covered"])
    if skipped:
        out.append(f"Changed but not covered by this build: {', '.join(skipped)}")
    if (prepared / "partial").exists():
        out.append("Some build files did not load during target selection, so downstream targets may be missing.")
    out += [""] + lines
    if skipped_targets:
        tracing = sum("trace" in t.split("//")[0] for t in skipped_targets)
        why = [f"{tracing} are tracing tests, which only run with rmw_fastrtps_cpp"] if tracing else []
        if len(skipped_targets) > tracing:
            why.append(f"{len(skipped_targets) - tracing} are incompatible with this configuration")
        out.append(f"\nSkipped targets: {'; '.join(why)}.")
    out += section("New failures", new)
    out += section("No result (usually a build or analysis error)", missing)
    out += section("Failing, but also failing in the nightly", old)
    out += section("Flaky", flaky)
    out.append("")
    if a.baseline_url and baseline:
        out.append(f"Compared with [this nightly]({a.baseline_url}), which may be older than the branch tips used here.")
    else:
        out.append("No nightly results to compare with: only the known-failure list was used.")
    if a.run_url:
        out.append(f"[Run and logs]({a.run_url})")
    print("\n".join(out))
    return 1 if incomplete or new or missing else 0


if __name__ == "__main__":
    sys.exit(main())
