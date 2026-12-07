"""Build and stage only the files Vercel needs to host KodiGo."""

import shutil
import subprocess
import tempfile
from pathlib import Path


def main():
    root = Path(__file__).resolve().parents[1]
    build = root / "build"
    web = build / "vercel-web"
    flutter = shutil.which("flutter")
    if flutter is None:
        raise SystemExit("Flutter must be on PATH.")
    subprocess.run(
        [
            flutter,
            "build",
            "web",
            "--no-web-resources-cdn",
            "--dart-define=KODIGO_PDF_MAX_MIB=4",
            "--output",
            str(web),
        ],
        cwd=root,
        check=True,
    )

    staging = Path(tempfile.mkdtemp(prefix="vercel-deploy-", dir=build))
    shutil.copytree(
        root / "deploy" / "vercel",
        staging,
        dirs_exist_ok=True,
        ignore=shutil.ignore_patterns("__pycache__"),
    )
    shutil.copytree(web, staging / "public", ignore=shutil.ignore_patterns(".last_build_id"))
    backend = root / "backend"
    (staging / "backend").mkdir()
    for filename in ("server.py", "pdf_extractor.py"):
        shutil.copy2(backend / filename, staging / "backend")
    shutil.copy2(backend / "requirements.txt", staging / "requirements.txt")

    print(f"Vercel deployment directory: {staging}")


if __name__ == "__main__":
    main()
