#!/usr/bin/env bash
# Lane 2: regenerate master modules for the ros2.repos subset, wire them into the
# generated RCR workspace, and run `bazel test`. Usage: run_nightly_master.sh [extra bazel args]
# Env: NIGHTLY_SHARD=i/N  run only shard i (0-based) of N, split by target pattern (CI matrix)
#      NIGHTLY_TARGETS=f  run the targets listed in file f instead of the whole nightly
#      GENERATE_ONLY=1    stop after generating the workspace
#      SKIP_GENERATE=1    reuse an existing master-registry/ (e.g. downloaded from the prepare job)
#      SINCE_HOURS=N      only test what changed on the tracked branches in the last N hours (+ everything
#                         downstream of it): writes the affected test targets to nightly-targets.txt
#      PR_DIR=d           PR run (d written by pr_select.py): build the PR heads and test what they change plus
#                         everything downstream; PR_SCOPE=changed tests the changed packages only
#      NIGHTLY_RMW=r      the RMW the tests run against; rmw_zenoh_cpp also starts the router it needs
#                         rmw_connextdds accepts the RTI License Agreement (https://www.rti.com/terms) and
#                         disables cache uploads, since RTI's binaries may not be redistributed
#      NO_PINS=1          do not force the module versions in tools/version_pins.bazel (zenoh-c / zenoh-cpp 1.10.1)
#      NO_LINT=1          do not add the ament_lint_auto lint tests (copyright/cpplint/lint_cmake/uncrustify/xmllint)
#      SLIM_ROSDISTRO=1   patch @rosdistro//:ament_package to not bundle every third-party lib / pip wheel
#                         (cuts the target graph ~40%, actions ~57%; for flake hunts, not the faithful nightly)
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"
HERE="$(cd "$(dirname "$0")/.." && pwd)"; cd "$HERE"
W=ros-central-registry/workspace
trap 'rc=$?; [ $rc -eq 0 ] || { echo "== failed (exit $rc); tail of gen_all.log:"; tail -40 gen_all.log; }' EXIT
if [ -n "${PR_DIR:-}" ]; then PR_DIR="$(realpath "$PR_DIR")"; export REF_OVERRIDES="$PR_DIR/overrides.json"; fi
if [ -z "${SKIP_GENERATE:-}" ]; then
  rm -rf master-registry
  python3 -u tools/make_master_module.py --rcr ros-central-registry --out master-registry \
    --workspace-module $W/MODULE.bazel.orig --map ros2_repos_packages.json $(cat pkgs_ros2_repos.txt) > gen_all.log 2>&1
  python3 -u tools/make_extra_module.py --rcr ros-central-registry --out master-registry --workspace-module $W/MODULE.bazel.orig $(ls tools/extra_modules) >> gen_all.log 2>&1
  python3 -u tools/make_bcr_bump.py --out master-registry >> gen_all.log 2>&1
  # a package that fails to generate falls back to its release, which in a PR run would pass without testing the PR
  [ -z "${PR_DIR:-}" ] || python3 - "$PR_DIR/changed.txt" <<'PY'
import json, sys
report = json.load(open("master-registry/patch_report.json"))
bad = {p: report[p]["error"] for p in open(sys.argv[1]).read().split() if "error" in report.get(p, {})}
if bad:
    sys.exit(f"could not generate modules for changed packages: {bad}")
PY
fi
(cat $W/MODULE.bazel.orig; echo; echo "# --- extra (unreleased) modules ---"; cat master-registry/extra_deps.bazel; echo; echo "# --- master overrides ---"; cat master-registry/overrides.bazel) > $W/MODULE.bazel
[ -n "${NO_PINS:-}" ] || cat tools/version_pins.bazel >> $W/MODULE.bazel
if [ -z "${NO_LINT:-}" ]; then
  echo "local_path_override(module_name = \"rcr_lint\", path = \"$HERE/master-registry/rcr_lint\")" >> $W/MODULE.bazel
fi
# patches to @rosdistro (the RCR's shared Bazel rules): per-case pytest results, and optionally the slim ament_package
RD=$(grep -o 'bazel_dep(name = "rosdistro", version = "[^"]*"' $W/MODULE.bazel | sed 's/.*version = "//; s/"$//')
cp tools/rosdistro_patches/pytest_junitxml.patch $W/rosdistro_pytest_junitxml.patch
RDP='"//:rosdistro_pytest_junitxml.patch"'
if [ -n "${SLIM_ROSDISTRO:-}" ]; then
  cp tools/rosdistro_slim/slim_ament_package.patch $W/rosdistro_slim.patch
  RDP="$RDP, \"//:rosdistro_slim.patch\""
fi
echo "single_version_override(module_name = \"rosdistro\", version = \"$RD\", patches = [$RDP], patch_strip = 1)" >> $W/MODULE.bazel
# foonathan_memory runs a freshly built tool in a genrule but lists it in srcs, not tools: its shared libraries
# (libc++) are then not inputs of the action, which fails under remote execution or when the remote cache
# left them undownloaded
cp tools/bcr_patches/foonathan_memory_genrule_tools.patch $W/foonathan_memory_genrule_tools.patch
echo 'single_version_override(module_name = "foonathan_memory", version = "0.7.3.bcr.2", patches = ["//:foonathan_memory_genrule_tools.patch"], patch_strip = 1)' >> $W/MODULE.bazel
# the released-package patterns, plus the extra (unreleased) test modules
tr ' ' '\n' < pkgs_ros2_repos.txt | sed '/^$/d; s|^|@|; s|$|//...|' | LC_ALL=C sort > $W/nightly-targets.txt
for m in $(ls tools/extra_modules); do echo "@$m//..." >> $W/nightly-targets.txt; done
if [ -n "${NIGHTLY_TARGETS:-}" ]; then cp "$NIGHTLY_TARGETS" $W/nightly-targets.txt; fi
# narrow the targets to what changed: from the branch history (SINCE_HOURS) or from pull requests (PR_DIR)
if [ -n "${SINCE_HOURS:-}${PR_DIR:-}" ]; then
  if [ -n "${PR_DIR:-}" ]; then cp "$PR_DIR/changed.txt" $W/changed.txt
  else python3 tools/changed_since.py --hours "$SINCE_HOURS" > $W/changed.txt; fi
  if [ ! -s $W/changed.txt ]; then
    : > $W/nightly-targets.txt
  elif [ "${PR_SCOPE:-}" = "changed" ]; then
    sed 's|^|@|; s|$|//...|' $W/changed.txt > $W/nightly-targets.txt
  else
    U=$(paste -sd+ $W/nightly-targets.txt | sed 's/+/ + /g'); C=$(sed 's|^|@|; s|$|//...|' $W/changed.txt | paste -sd+ | sed 's/+/ + /g')
    rc=0
    (cd $W && bazel query "let t = tests(rdeps($U, $C)) in \$t except attr(tags, \"\\bmanual\\b\", \$t)" --config=ci --keep_going --noimplicit_deps 2>query.log | LC_ALL=C sort > nightly-targets.affected) || rc=$?
    # 3 = partial result (--keep_going): something in the universe does not load
    [ $rc -eq 0 ] || [ $rc -eq 3 ] || { tail -40 $W/query.log; exit $rc; }
    mv $W/nightly-targets.affected $W/nightly-targets.txt
    if [ -n "${PR_DIR:-}" ] && [ ! -s $W/nightly-targets.txt ]; then tail -40 $W/query.log; echo "no test targets found for the changed packages"; exit 1; fi
  fi
  echo "$(wc -l < $W/changed.txt) changed -> $(wc -l < $W/nightly-targets.txt) affected targets" | tee -a gen_all.log
fi
if [ -n "${NIGHTLY_SHARD:-}" ]; then
  i=${NIGHTLY_SHARD%/*}; n=${NIGHTLY_SHARD#*/}
  awk -v i="$i" -v n="$n" '(NR-1) % n == i' $W/nightly-targets.txt > $W/nightly-targets.shard && mv $W/nightly-targets.shard $W/nightly-targets.txt
fi
[ -z "${GENERATE_ONLY:-}" ] || exit 0
if [ ! -s $W/nightly-targets.txt ]; then echo "nothing to test"; exit 0; fi
cd $W
if [ "${NIGHTLY_RMW:-}" = "rmw_zenoh_cpp" ]; then
  # rmw_zenoh_cpp needs a router for discovery between processes (graph queries, endpoint counts, ...)
  # the ci config downloads no outputs (minimal): fetch the router binary and its runfiles
  bazel build --config=ci --remote_download_toplevel @rmw_zenoh_cpp//:rmw_zenohd
  # the default config listens on tcp/[::]:7447 and exits if that fails (no IPv6 on some CI hosts)
  RCFG="$(bazel info --config=ci output_base 2>/dev/null)/external/rmw_zenoh_cpp+/config/DEFAULT_RMW_ZENOH_ROUTER_CONFIG.json5"
  sed 's|"tcp/\[::\]:7447"|"tcp/127.0.0.1:7447"|' "$RCFG" > "$HERE/zenoh_router.json5"
  ZENOH_ROUTER_CONFIG_URI="$HERE/zenoh_router.json5" RMW_IMPLEMENTATION=rmw_zenoh_cpp setsid bazel-bin/external/rmw_zenoh_cpp+/rmw_zenohd > ../../zenohd.log 2>&1 &
  ZENOHD=$!
  trap 'rc=$?; kill $ZENOHD 2>/dev/null; exit $rc' EXIT
  sleep 3
  kill -0 $ZENOHD 2>/dev/null || { echo "== rmw_zenohd did not start:"; cat ../../zenohd.log; exit 1; }
fi
RMW_FLAGS=()
if [ "${NIGHTLY_RMW:-}" = "rmw_connextdds" ]; then
  RMW_FLAGS=(--repo_env=RTI_CONNEXT_DDS_ACCEPT_LICENSE=1 --remote_upload_local_results=false --disk_cache=)
fi
bazel test --config=ci --target_pattern_file=nightly-targets.txt --keep_going "$@" ${RMW_FLAGS[@]+"${RMW_FLAGS[@]}"}
