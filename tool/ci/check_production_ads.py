"""Fail if a release candidate still carries Google's sample AdMob IDs.

Only the app's own files are scanned (the manifest or Info.plist and the
compiled Dart code), not the ads SDK, which may mention the sample
publisher on its own. The configured production application ID must be
present in the manifest or Info.plist.

usage: check_production_ads.py <app-release.aab | Runner.ipa> <production app ID>
"""
import re
import sys
import zipfile

SAMPLE_PUBLISHER = b"ca-app-pub-3940256099942544"
APP_FILES = [
    re.compile(r"^base/manifest/AndroidManifest\.xml$"),
    re.compile(r"^base/lib/[^/]+/libapp\.so$"),
    re.compile(r"^Payload/[^/]+\.app/Info\.plist$"),
    re.compile(r"^Payload/[^/]+\.app/Frameworks/App\.framework/App$"),
]
CONFIG_FILES = re.compile(r"(AndroidManifest\.xml|Info\.plist)$")


def main() -> int:
    archive, app_id = sys.argv[1], sys.argv[2].encode()
    scanned, sample, configured = [], [], False
    with zipfile.ZipFile(archive) as bundle:
        for name in bundle.namelist():
            if not any(p.match(name) for p in APP_FILES):
                continue
            data = bundle.read(name)
            scanned.append(name)
            if SAMPLE_PUBLISHER in data:
                sample.append(name)
            if CONFIG_FILES.search(name) and app_id in data:
                configured = True
    if not scanned:
        print(f"::error::no app files found to scan in {archive}")
        return 1
    if sample:
        print("::error::sample AdMob IDs found in: " + ", ".join(sample))
        return 1
    if not configured:
        print("::error::the production AdMob application ID is not in the manifest or Info.plist")
        return 1
    print(f"production ads configuration verified ({len(scanned)} files scanned)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
