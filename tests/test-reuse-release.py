#!/usr/bin/env python3
import hashlib
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import zipfile

root = Path(__file__).resolve().parent.parent
tree = subprocess.check_output(["git", "rev-parse", "HEAD^{tree}"], cwd=root, text=True).strip()
source = plistlib.loads((root / "resources/Info.plist").read_bytes())
version = source["CFBundleShortVersionString"]
zip_name = "Perch-macOS-arm64.zip"
repo = "demo/browser"
trusted = {"id": 42, "run_number": 7, "event": "pull_request", "conclusion": "success",
           "repository": {"full_name": repo}, "head_repository": {"full_name": repo},
           "created_at": "2026-01-02T00:00:00Z"}

with tempfile.TemporaryDirectory() as directory:
    tmp = Path(directory)
    output = tmp / "output"
    candidate = tmp / "candidate"
    candidate.mkdir()
    gh = tmp / "gh"
    gh.write_text("""#!/bin/bash
set -eu
if [[ "$*" == api*releases/latest* ]]; then
  printf '%s\n' '2026-01-01T00:00:00Z'
elif [[ "$*" == api*actions/workflows/ci.yml/runs* ]]; then
  printf '%s\n' "$FIXTURE_RUNS"
else
  printf '%s\n' "$3" >> "$FIXTURE_DOWNLOADS"
  [[ "$*" == "run download 42 --repo $GITHUB_REPOSITORY --name $FIXTURE_ARTIFACT --dir dist" ]] || exit 1
  mkdir -p dist
  cp "$FIXTURE_DIR"/Perch-macOS-arm64.zip* dist/
fi
""")
    gh.chmod(0o755)
    (tmp / "resources").symlink_to(root / "resources")
    # Use the real source tree hash without creating a fixture commit.
    git = tmp / "git"
    git.write_text(f"#!/bin/bash\nprintf '%s\\n' '{tree}'\n")
    git.chmod(0o755)

    def check(run, artifact, build, expected, *, bad_checksum=False):
        archive = candidate / zip_name
        with zipfile.ZipFile(archive, "w") as bundle:
            bundle.writestr("Perch.app/Contents/Info.plist", plistlib.dumps({
                "CFBundleShortVersionString": version, "CFBundleVersion": str(build)
            }))
        digest = "0" * 64 if bad_checksum else hashlib.sha256(archive.read_bytes()).hexdigest()
        (candidate / f"{zip_name}.sha256").write_text(f"{digest}  {zip_name}\n")
        output.write_text("")
        downloads = tmp / "downloads"
        downloads.write_text("")
        subprocess_result = subprocess.run(
            ["bash", str(root / "scripts/reuse-release.sh"), f"v{version}", "dist"],
            cwd=tmp, capture_output=True, text=True,
            env=dict(os.environ, BASH_ENV="", PATH=f"{tmp}:{os.environ['PATH']}", GITHUB_REPOSITORY=repo,
                     GITHUB_OUTPUT=str(output), FIXTURE_RUNS=json.dumps({"workflow_runs": [run]}),
                     FIXTURE_DIR=str(candidate), FIXTURE_ARTIFACT=artifact, FIXTURE_DOWNLOADS=str(downloads)),
        )
        if expected is None:
            assert subprocess_result.returncode != 0 and not output.read_text(), subprocess_result
        else:
            assert subprocess_result.returncode == 0 and output.read_text() == f"found={expected}\n", subprocess_result
        return downloads.read_text()

    matching = f"Perch-macOS-arm64-v{version}-{tree}"
    build = int(source["CFBundleVersion"]) + 7
    check(trusted, matching, build, "true")
    check(trusted, matching + "-different-tree", build, "false")
    assert not check(dict(trusted, head_repository={"full_name": "fork/browser"}), matching, build, "false")
    assert not check(dict(trusted, created_at="2025-12-31T00:00:00Z"), matching, build, "false")
    assert not check(dict(trusted, conclusion="failure"), matching, build, "false")
    check(trusted, matching, build + 1, None)
    check(trusted, matching, build, None, bad_checksum=True)
print("Release artifact reuse checks passed")
