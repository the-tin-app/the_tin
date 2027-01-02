"""Turn a small-scanner bundle into the files the app downloads, and push them to the R2 backup.

The bundle is what training hands over (FORMAT.md describes it): three zipped Core ML models,
codes.bin, test vectors and its own manifest. The app reads plain files instead, each with its own
checksum, listed in `fingerprint/small/manifest.json`. Nothing here touches today's scanner pack or
either of its manifests.

Usage (stdlib only, no venv needed):
  python3 scripts/publish_small_scanner.py --bundle /path/to/small-scanner/v1 --version 1 --out OUT
  ... --no-r2   write the files only

Then copy OUT to the NAS in the order this prints: the version's folder first, the manifest last.
"""
import argparse
import hashlib
import json
import os
import re
import subprocess
import zipfile
from datetime import datetime, timezone

R2_BUCKET = "tin-artifacts"
# The recipe the iOS app implements (SmallScannerManifest.supportedFormat). A bundle made for another
# recipe needs app code first.
FORMAT = 1
MODELS = ("finder", "embedder", "strip")
SAFE_NAME = re.compile(r"^[A-Za-z0-9._\-/]+$")


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def _read(bundle, listed, name):
    """A bundle file, checked against the bundle's own manifest."""
    with open(os.path.join(bundle, name), "rb") as f:
        data = f.read()
    want = next((e for e in listed if e["name"] == name), None)
    if want is None:
        raise SystemExit(f"{name} is not in the bundle's manifest")
    if sha256(data) != want["sha256"]:
        raise SystemExit(f"{name} does not match the bundle's manifest. Copy the bundle again.")
    return data


def collect(bundle):
    """{name inside the app's folder: bytes} for everything a phone needs."""
    with open(os.path.join(bundle, "manifest.json")) as f:
        manifest = json.load(f)
    if manifest.get("scanner") != f"small-{FORMAT}":
        raise SystemExit(f"this script publishes small-{FORMAT}, the bundle is {manifest.get('scanner')}")
    listed = manifest["files"]
    out = {"codes.bin": _read(bundle, listed, "codes.bin")}
    for model in MODELS:
        zipped = f"models/{model}.mlpackage.zip"
        _read(bundle, listed, zipped)
        with zipfile.ZipFile(os.path.join(bundle, zipped)) as z:
            for info in z.infolist():
                if info.is_dir():
                    continue
                name = info.filename
                if not name.startswith(f"{model}.mlpackage/") or not SAFE_NAME.match(name) or ".." in name:
                    raise SystemExit(f"unexpected file in {zipped}: {name}")
                out[name] = z.read(info)
    out.update(check_files(bundle))
    return out


def check_files(bundle):
    """One made-up picture and the answer training gave for it, so a phone can confirm it agrees."""
    folder = os.path.join(bundle, "test_vectors")
    with open(os.path.join(folder, "vectors.json")) as f:
        case = json.load(f)["cases"][0]
    with open(os.path.join(folder, case["photo"]), "rb") as f:
        picture = f.read()
    check = {
        "picture": "picture.jpg",
        "corners": case["finder_expected"]["corners_photo_px"],
        "answers": [{"id": i, "score": s} for i, s in case["top4_from_finder_crop_single_pass"]],
    }
    return {"check/picture.jpg": picture, "check/check.json": json.dumps(check).encode()}


def write(files, version, out_dir, generated_at):
    """Writes every object and returns their keys in upload order: the manifest last."""
    root = f"fingerprint/small/v{version}"
    entries = []
    for name in sorted(files):
        key = f"{root}/{name}"
        path = os.path.join(out_dir, key)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as f:
            f.write(files[name])
        entries.append({"name": name, "path": key, "sha256": sha256(files[name]), "bytes": len(files[name])})
    manifest = {"version": version, "format": FORMAT, "generatedAt": generated_at, "files": entries}
    manifest_key = "fingerprint/small/manifest.json"
    with open(os.path.join(out_dir, manifest_key), "w") as f:
        json.dump(manifest, f)
    return [e["path"] for e in entries] + [manifest_key], sum(e["bytes"] for e in entries)


def _wrangler(*args):
    return subprocess.run(["npx", "wrangler", "r2", "object", *args, "--remote"], capture_output=True)


def push_to_r2(out_dir, keys, version):
    for i, key in enumerate(keys, 1):
        print(f"r2:  [{i}/{len(keys)}] {key}", flush=True)
        proc = _wrangler("put", f"{R2_BUCKET}/{key}", "--file", os.path.join(out_dir, key))
        if proc.returncode != 0:
            raise SystemExit(f"R2 upload failed for {key}:\n{proc.stderr.decode().strip()}\n"
                             "Fix it and run again. The manifest goes last, so no phone saw a half-uploaded scanner.")
    proc = _wrangler("get", f"{R2_BUCKET}/{keys[-1]}", "--pipe")
    if proc.returncode != 0 or json.loads(proc.stdout).get("version") != version:
        raise SystemExit("uploaded, but R2 does not serve the new manifest. Check the bucket.")
    print(f"r2:  verified, {R2_BUCKET} serves small scanner v{version}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bundle", required=True)
    ap.add_argument("--version", type=int, required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--no-r2", action="store_true", help="write the files, don't push them to R2")
    args = ap.parse_args()

    now = datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")
    keys, total = write(collect(args.bundle), args.version, args.out, now)
    print(f"wrote {len(keys)} files, {total / 1e6:.1f} MB to download, under {args.out}/fingerprint/small")
    if not args.no_r2:
        push_to_r2(args.out, keys, args.version)
    host, folder = "tomas@192.168.50.20", "/mnt/media/private/app-config/catalog-server/fingerprint/small"
    print("NAS, in this order:")
    print(f"  ssh {host} mkdir -p {folder}")
    print(f"  rsync -av {args.out}/fingerprint/small/v{args.version} {host}:{folder}/")
    print(f"  rsync -av {args.out}/fingerprint/small/manifest.json {host}:{folder}/")


if __name__ == "__main__":
    main()
