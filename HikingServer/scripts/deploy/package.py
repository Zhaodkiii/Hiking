"""Build an application-only release. Never archive the workspace or local env."""

from pathlib import Path
import sys
import tarfile

ROOT = Path(__file__).resolve().parents[2]


def package(destination, frontend):
    if not (frontend / "index.html").is_file():
        raise ValueError("Missing built admin frontend")
    with tarfile.open(destination, "x:gz") as archive:

        def add(path, name):
            if path.is_symlink():
                raise ValueError(f"Unexpected symlink: {name}")
            archive.add(path, arcname=str(name), recursive=False)

        for name in ["manage.py", ".dockerignore"]:
            add(ROOT / name, name)
        for directory in [
            "apps",
            "common",
            "hiking_server",
            "requirements",
            "deployment/server",
        ]:
            for item in sorted((ROOT / directory).rglob("*")):
                relative = item.relative_to(ROOT)
                if any(
                    part.startswith(".")
                    or part in {"__pycache__", "shared", "uploads", "releases"}
                    for part in relative.parts
                ):
                    continue
                if item.is_file() and item.suffix in {
                    ".py",
                    ".json",
                    ".geojson",
                    ".txt",
                    ".html",
                    ".sh",
                    ".yml",
                    ".Dockerfile",
                    ".conf",
                    ".inc",
                }:
                    add(item, relative)
        for item in frontend.rglob("*"):
            if item.is_file() and not any(
                part.startswith(".") for part in item.relative_to(frontend).parts
            ):
                add(item, Path("frontend-dist") / item.relative_to(frontend))


if __name__ == "__main__":
    package(Path(sys.argv[1]), Path(sys.argv[2]))
