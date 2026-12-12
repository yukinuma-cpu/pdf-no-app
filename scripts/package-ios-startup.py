"""Package the device build products referenced by RunnerStartup's xctestrun."""

import plistlib
import subprocess
import sys
from pathlib import Path


def resolve_product(reference, test_host=None):
    if test_host is not None and reference.startswith("__TESTHOST__/"):
        product = test_host / reference.removeprefix("__TESTHOST__/")
    elif reference.startswith("__TESTROOT__/"):
        product = Path(reference.removeprefix("__TESTROOT__/"))
    else:
        raise SystemExit(f"Unsupported XCTest product path: {reference}")

    if product.is_absolute() or ".." in product.parts or not product.is_dir():
        raise SystemExit(f"Missing or invalid XCTest product: {reference}")
    return product


def main(output):
    runs = list(Path.cwd().glob("*.xctestrun"))
    if len(runs) != 1 or not runs[0].match("RunnerStartup_iphoneos*-arm64.xctestrun"):
        raise SystemExit(f"Expected one device RunnerStartup xctestrun, found: {runs}")

    run = runs[0]
    with run.open("rb") as source:
        plan = plistlib.load(source)
    version = plan["__xctestrun_metadata__"]["FormatVersion"]
    if version != 1:
        raise SystemExit(f"Unexpected RunnerStartup xctestrun format: {version}")

    target = plan["RunnerUITests"]
    if not target["IsUITestBundle"] or target.get("UseDestinationArtifacts"):
        raise SystemExit("RunnerStartup must specify a packaged UI test")

    host = resolve_product(target["TestHostPath"])
    app = resolve_product(target["UITargetAppPath"])
    bundle = resolve_product(target["TestBundlePath"], host)
    if host == app or not bundle.is_relative_to(host):
        raise SystemExit("Expected a separate target app and a test bundle inside the runner")

    products = {app, host, bundle}
    products.update(resolve_product(path, host) for path in target["DependentProductPaths"])
    print(f"{run.name}, FormatVersion={version}", flush=True)
    for product in sorted(products):
        print(product, flush=True)
    for application in (app, host):
        subprocess.run(["codesign", "--verify", "--deep", "--verbose", application], check=True)

    # A parent bundle already contains any referenced products nested inside it.
    roots = sorted(product for product in products if products.isdisjoint(product.parents))
    subprocess.run(["zip", "-qr", output, run.name, *roots], check=True)


if __name__ == "__main__":
    main(sys.argv[1])
