import hashlib
import importlib.util
import json
import os
import zipfile

import pytest

_path = os.path.join(os.path.dirname(__file__), "..", "scripts", "publish_small_scanner.py")
_spec = importlib.util.spec_from_file_location("publish_small_scanner", _path)
small = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(small)


@pytest.fixture
def bundle(tmp_path):
    root = tmp_path / "v1"
    (root / "models").mkdir(parents=True)
    (root / "test_vectors").mkdir()
    (root / "codes.bin").write_bytes(b"TINC codes")
    for model in small.MODELS:
        with zipfile.ZipFile(root / "models" / f"{model}.mlpackage.zip", "w") as z:
            z.writestr(f"{model}.mlpackage/Manifest.json", "{}")
            z.writestr(f"{model}.mlpackage/Data/com.apple.CoreML/weights/weight.bin", model)
    (root / "test_vectors" / "photo_1.jpg").write_bytes(b"jpeg")
    (root / "test_vectors" / "vectors.json").write_text(json.dumps({"cases": [{
        "photo": "photo_1.jpg",
        "finder_expected": {"corners_photo_px": [[1, 2], [3, 4], [5, 6], [7, 8]]},
        "top4_from_finder_crop_single_pass": [["a-1", 1.7], ["b-2", 0.9]]}]}))
    names = ["codes.bin"] + [f"models/{m}.mlpackage.zip" for m in small.MODELS]
    (root / "manifest.json").write_text(json.dumps({"scanner": "small-1", "files": [
        {"name": n, "sha256": hashlib.sha256((root / n).read_bytes()).hexdigest()} for n in names]}))
    return root


def test_lists_every_file_with_its_checksum_and_puts_the_manifest_last(bundle, tmp_path):
    out = tmp_path / "out"
    keys, total = small.write(small.collect(bundle), 3, out, "2027-01-02T00:00:00Z")
    assert keys[-1] == "fingerprint/small/manifest.json"
    manifest = json.loads((out / keys[-1]).read_text())
    assert (manifest["version"], manifest["format"]) == (3, 1)
    assert [f["path"] for f in manifest["files"]] == keys[:-1]
    assert sum(f["bytes"] for f in manifest["files"]) == total
    for f in manifest["files"]:
        assert f["path"] == f"fingerprint/small/v3/{f['name']}"
        assert hashlib.sha256((out / f["path"]).read_bytes()).hexdigest() == f["sha256"]
    names = {f["name"] for f in manifest["files"]}
    assert {"codes.bin", "finder.mlpackage/Manifest.json", "check/check.json", "check/picture.jpg"} <= names


def test_every_name_is_one_both_servers_hand_out(bundle, tmp_path):
    # The backup Worker's ALLOWED pattern (workers/tin-backup/src/index.ts).
    keys, _ = small.write(small.collect(bundle), 1, tmp_path / "out", "now")
    for key in keys:
        assert small.re.match(r"^(catalog|fingerprint)/[A-Za-z0-9._\-/]+$", key)
        assert ".." not in key


def test_refuses_a_file_that_does_not_match_the_bundle(bundle):
    (bundle / "codes.bin").write_bytes(b"cut short")
    with pytest.raises(SystemExit, match="codes.bin"):
        small.collect(bundle)


def test_refuses_a_bundle_for_another_recipe(bundle):
    manifest = json.loads((bundle / "manifest.json").read_text())
    (bundle / "manifest.json").write_text(json.dumps({**manifest, "scanner": "small-2"}))
    with pytest.raises(SystemExit, match="small-2"):
        small.collect(bundle)
