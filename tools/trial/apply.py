"""Add tools/trial/<module>.patch to that module in an already generated master-registry/."""
import base64, hashlib, json, shutil
from pathlib import Path

for patch in Path("tools/trial").glob("*.patch"):
    mod, = Path("master-registry/modules", patch.stem).glob("*/")
    name = "trial_" + patch.name
    shutil.copy(patch, mod / "patches" / name)
    sj = json.loads((mod / "source.json").read_text())
    sj["patches"][name] = "sha256-" + base64.b64encode(hashlib.sha256(patch.read_bytes()).digest()).decode()
    (mod / "source.json").write_text(json.dumps(sj, indent=4))
    print("applied", patch, "to", mod)

# the PR's new gtest: add it to the Bazel test list, as the reconciler would
mod, = Path("master-registry/modules/rcl").glob("*/")
build = mod / "overlay/test/BUILD.bazel"
text = build.read_text()
old = '    "test_logging_rosout",\n'
assert text.count(old) == 1
build.write_text(text.replace(old, old + '    "test_logging_rosout_duplicates",\n'))
sj = json.loads((mod / "source.json").read_text())
sj["overlay"]["test/BUILD.bazel"] = "sha256-" + base64.b64encode(hashlib.sha256(build.read_bytes()).digest()).decode()
(mod / "source.json").write_text(json.dumps(sj, indent=4))
