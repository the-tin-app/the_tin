#!/usr/bin/env python3
"""Pre-upload checks for a TestFlight build, and the next build number.

Usage:  ios/scripts/testflight-preflight.py [BUILD_NUMBER]

  1. Reads MARKETING_VERSION from ios/project.yml.
  2. Fails if that App Store version has no appStoreVersions record, or if its train is already
     closed (approved / on sale). Export fails against a closed train — build 30 did.
  3. Prints the build number to use: BUILD_NUMBER if given (must be above every uploaded build),
     else the highest uploaded build + 1. $BUILD_FLOOR (e.g. the highest vX.Y.Z-buildN tag) raises
     that minimum, for builds App Store Connect hasn't registered yet.

Writes `version=` and `build=` to $GITHUB_OUTPUT when it is set. Credentials as for asc.py.
"""
import os, re, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import asc  # noqa: E402

APP_ID = "6788516920"
# States in which a version no longer accepts new builds.
CLOSED = {
    "PENDING_APPLE_RELEASE", "PENDING_DEVELOPER_RELEASE", "PROCESSING_FOR_DISTRIBUTION",
    "READY_FOR_DISTRIBUTION", "READY_FOR_SALE", "REPLACED_WITH_NEW_VERSION",
    "REMOVED_FROM_SALE", "DEVELOPER_REMOVED_FROM_SALE",
}


def marketing_version(project_yml):
    with open(project_yml) as f:
        m = re.search(r"^\s*MARKETING_VERSION:\s*\"?([0-9][0-9.]*)\"?\s*$", f.read(), re.M)
    if not m:
        sys.exit("MARKETING_VERSION not found in project.yml")
    return m.group(1)


def get(path):
    status, payload = asc.request("GET", path)
    if not 200 <= status < 300:
        sys.exit(f"ASC GET {path} -> HTTP {status}: {payload}")
    return payload


def version_state(version):
    data = get(f"/v1/apps/{APP_ID}/appStoreVersions"
               f"?filter[platform]=IOS&filter[versionString]={version}&limit=1")["data"]
    if not data:
        return None
    attrs = data[0]["attributes"]
    return attrs.get("appVersionState") or attrs.get("appStoreState")


def highest_build():
    data = get(f"/v1/builds?filter[app]={APP_ID}&sort=-uploadedDate&limit=200"
               f"&fields[builds]=version")["data"]
    nums = [int(b["attributes"]["version"]) for b in data
            if b["attributes"].get("version", "").isdigit()]
    return max(nums, default=0)


def main():
    ios_dir = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    version = marketing_version(os.path.join(ios_dir, "project.yml"))

    state = version_state(version)
    if state is None:
        sys.exit(f"✗ No App Store version record for {version}. Create it in App Store Connect "
                 f"before the first upload, or export fails.")
    if state in CLOSED:
        sys.exit(f"✗ Version {version} is {state}: its train is closed. Bump MARKETING_VERSION "
                 f"in ios/project.yml (and create that version in App Store Connect).")
    print(f"✓ {version} is {state}: open for builds")

    top = highest_build()
    floor = os.environ.get("BUILD_FLOOR", "").strip()
    if floor.isdigit() and int(floor) > top:
        print(f"  (tags go up to build {floor}; App Store Connect shows {top})")
        top = int(floor)
    want = sys.argv[1] if len(sys.argv) > 1 and sys.argv[1] else None
    if want:
        if not want.isdigit() or int(want) <= top:
            sys.exit(f"✗ Build {want} must be a number above the highest uploaded build ({top}).")
        build = int(want)
    else:
        build = top + 1
    print(f"✓ build {build} (highest uploaded: {top})")

    out = os.environ.get("GITHUB_OUTPUT")
    if out:
        with open(out, "a") as f:
            f.write(f"version={version}\nbuild={build}\n")


if __name__ == "__main__":
    main()
