#!/usr/bin/env python3
"""Split the selected targets for remote execution.

usage: pr_split.py <targets> <local-tagged tests> <remote out> <local out>

Bazel runs tests with some tags on the client even with a remote executor. Those go to <local out> (a job that
has no key able to execute or write); <remote out> is everything else.
"""
import re
import sys


def apparent(label):
    return re.sub(r"^@@([\w.-]+)\+//", r"@\1//", label)


targets_file, local_file, remote_out, local_out = sys.argv[1:]
targets = [apparent(t) for t in open(targets_file).read().split()]
local = [apparent(t) for t in open(local_file).read().split()]
if any(t.endswith("...") for t in targets):   # patterns: exclude with negative patterns
    remote = targets + ["-" + t for t in local]
else:
    remote = [t for t in targets if t not in set(local)]
    local = [t for t in local if t in set(targets)]
open(remote_out, "w").write("".join(t + "\n" for t in remote))
open(local_out, "w").write("".join(t + "\n" for t in local))
print(f"{len(local)} target(s) have to run on the client")
