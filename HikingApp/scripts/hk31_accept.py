"""Run staged HK-31 checks against a prebuilt simulator bundle and loopback fixtures."""
import argparse
import json
import plistlib
import subprocess
import tempfile
from pathlib import Path
from urllib.parse import urlsplit

GROUPS = {
    "S1": ["HikingCacheTests"],
    "S2": ["HikingImagePipelineTests", "UnifiedFilePreviewTests"],
    "S3": ["HikingDiscoveryReaderTests", "SupportNetworkCoreETagRetryGateTests"],
    "S4": ["HikingOfflineRouteStoreTests", "HikingMapIntegrationTests"],
    "S5": ["HikingCacheManagementTests"],
    "S6": ["HikingCacheOptimizationTests"],
}


UPLOAD_GROUPS = {
    "C1": ["ChatTimelineImageTests", "ChatUploadOverlayTests", "ChatStoreTests", "HikingImagePipelineTests/testDjangoSenderReceiptProjectsWithoutSigning"],
    "C2": ["ChatAlbumTests", "ChatCameraTests", "ChatPresentationTests", "UnifiedFilePreviewTests"],
    "C3": ["ChatContractTests", "SupportNetworkCoreETagRetryGateTests", "ChatLocalIntegrationTests"],
    "U1": ["AvatarTests", "HikingImagePipelineTests", "SupportNetworkCoreETagRetryGateTests"],
    "U2": ["ChatStoreTests", "HikingImagePipelineTests/testDjangoSenderReceiptProjectsWithoutSigning"],
    "U3": ["HikingPhotoTransferTests", "HikingOfflineRouteStoreTests"],
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--products", type=Path, required=True)
    parser.add_argument("--device", required=True)
    parser.add_argument("--port", type=int, default=28331)
    parser.add_argument("--offline-env", type=Path)
    parser.add_argument("--teams-directory", type=Path)
    parser.add_argument("--publication", action="store_true", help="Run publish and withdrawal against a fresh local fixture")
    parser.add_argument("--stage", choices=[*GROUPS, *UPLOAD_GROUPS, "all", "suite", "offline"], default="all")
    args = parser.parse_args()
    (source,) = args.products.glob("HikingApp*.xctestrun")
    config = plistlib.loads(source.read_bytes())
    env = {"HK31_LOCAL_PORT": str(args.port)}
    if args.stage in ("all", "suite", "S2", "U1", "U2", "C1"):
        server = Path(__file__).resolve().parents[2] / "HikingServer"
        receipt = subprocess.check_output([server / ".venv/bin/python", "scripts/hk311_receipt.py"], cwd=server)
        env["HK311_RECEIPT"] = json.dumps(json.loads(receipt), separators=(",", ":"))
    if args.teams_directory:
        team = args.teams_directory
        env.update(HIKING_PLANS_E2E_URL="http://127.0.0.1:18947",
                   HIKING_PLANS_E2E_ORGANIZER=(team / "token").read_text(),
                   HIKING_PLANS_E2E_MEMBER=(team / "peer-token").read_text(),
                   HIKING_PLANS_E2E_VERSION=json.loads((team / "info").read_text())["plan_route"])
    if args.offline_env:
        data = json.loads(args.offline_env.read_text())
        values = {k: data[k] for k in ("HIKING_ROUTES_E2E_URL", "HIKING_ROUTES_E2E_V1",
                  "HIKING_ROUTES_E2E_V2", "HK23_OFFLINE_OBJECTS")}
        if urlsplit(values["HIKING_ROUTES_E2E_URL"]).hostname != "127.0.0.1" or not values["HK23_OFFLINE_OBJECTS"]:
            parser.error("An isolated loopback fixture with in-memory objects is required")
        if args.publication:
            for name in ("AUTHOR_TOKEN", "ACTIVITY", "DESTINATION", "SNAPSHOT", "PREVIEW"):
                key = "HIKING_ROUTES_E2E_" + name
                values[key] = data[key]
        env.update(values)
    elif args.stage == "offline" or args.publication:
        parser.error("--offline-env is required")
    if "TestConfigurations" in config:
        targets = [t for c in config["TestConfigurations"] for t in c["TestTargets"]]
    else:
        targets = [v for k, v in config.items() if not k.startswith("__")]
    for target in targets:
        target.setdefault("EnvironmentVariables", {}).update(env)
    groups = GROUPS.get(args.stage, [name for names in GROUPS.values() for name in names] if args.stage == "all" else [])
    if args.stage in UPLOAD_GROUPS:
        groups = UPLOAD_GROUPS[args.stage]
    if args.offline_env and args.stage in ("all", "offline", "S4", "U3"):
        groups = groups + ["HikingOfflineRouteEndToEndTests"]
    if args.publication and args.stage != "suite":
        groups = groups + ["HikingRoutePublicationEndToEndTests"]
    # Place the temporary copy alongside the original to preserve __TESTROOT__.
    with tempfile.NamedTemporaryFile(dir=args.products, suffix=".xctestrun") as test:
        plistlib.dump(config, test)
        test.flush()
        command = ["xcodebuild", "test-without-building", "-xctestrun", test.name,
                   "-destination", f"platform=iOS Simulator,id={args.device}", "-parallel-testing-enabled", "NO"]
        command += ["-only-testing:HikingAppTests/" + group for group in groups]
        raise SystemExit(subprocess.run(command, check=False).returncode)


if __name__ == "__main__":
    main()
