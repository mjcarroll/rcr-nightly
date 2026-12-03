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
