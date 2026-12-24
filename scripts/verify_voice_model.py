"""Verify the bundled local speech model manifest against the actual asset files.

Every file in assets/models/voice-chunk-32-left-128/manifest.json must exist,
match the recorded byte size and SHA-256, and no extra model files may exist
in the directory. Exit 0 = OK, exit 1 = mismatch. Used as a build-time gate
(see 开发规划 3.0 内置模型交付门槛).
"""

import hashlib
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MODEL_DIR = ROOT / "assets" / "models" / "voice-chunk-32-left-128"
MANIFEST = MODEL_DIR / "manifest.json"
# manifest.json itself is not a model artifact.
NON_ARTIFACT = {"manifest.json"}


def _sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def main() -> int:
    if not MANIFEST.is_file():
        print(f"missing manifest: {MANIFEST}")
        return 1

    data = json.loads(MANIFEST.read_text(encoding="utf-8"))
    files = data.get("files", [])
    errors = []

    expected = {f["name"] for f in files}
    actual = {p.name for p in MODEL_DIR.iterdir() if p.is_file()} - NON_ARTIFACT
    missing = expected - actual
    extra = actual - expected
    if missing:
        errors.append(f"missing model files: {sorted(missing)}")
    if extra:
        errors.append(f"unexpected model files: {sorted(extra)}")

    for f in files:
        p = MODEL_DIR / f["name"]
        if not p.is_file():
            continue
        size = p.stat().st_size
        if size != f["bytes"]:
            errors.append(
                f"{f['name']}: size {size} != manifest {f['bytes']}"
            )
            continue
        digest = _sha256(p)
        if digest != f["sha256"].lower():
            errors.append(f"{f['name']}: sha256 {digest} != manifest {f['sha256']}")

    if errors:
        for e in errors:
            print("MODEL-VERIFY FAIL:", e)
        return 1

    print(f"MODEL-VERIFY OK: {len(files)} files, "
          f"{sum(f['bytes'] for f in files):,} bytes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
