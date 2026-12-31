#!/bin/bash
set -euo pipefail

tag="${1:?missing release tag}"
dist="${2:?missing artifact directory}"
repo="${GITHUB_REPOSITORY:?missing repository}"
output="${GITHUB_OUTPUT:?missing workflow output}"
if [[ ! "$tag" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
  echo 'Invalid release tag.' >&2
  exit 1
fi

zip=Perch-macOS-arm64.zip
artifact="Perch-macOS-arm64-$tag-$(git rev-parse 'HEAD^{tree}')"

# A candidate that predates the latest release could carry an older CI build number.
if previous=$(gh api "repos/$repo/releases/latest" --jq '.published_at') && [[ -n "$previous" ]]; then
  if runs=$(gh api --method GET "repos/$repo/actions/workflows/ci.yml/runs" \
    -f event=pull_request -f status=success -f branch="release/${tag#v}" -f created=">=$previous"); then
    while read -r id number; do
      if ! gh run download "$id" --repo "$repo" --name "$artifact" --dir "$dist"; then
        continue
      fi
      python3 - "$dist/$zip" "$tag" "$number" <<'PY'
import hashlib
import pathlib
import plistlib
import sys
import zipfile

archive, tag, run = sys.argv[1:]
path = pathlib.Path(archive)
expected = f"{hashlib.sha256(path.read_bytes()).hexdigest()}  {path.name}"
if path.with_suffix(".zip.sha256").read_text().strip() != expected:
    sys.exit("Candidate ZIP checksum mismatch")
with zipfile.ZipFile(path) as bundle, open("resources/Info.plist", "rb") as source:
    plist = plistlib.loads(bundle.read("Perch.app/Contents/Info.plist"))
    expected_build = int(plistlib.load(source)["CFBundleVersion"]) + int(run)
if plist["CFBundleShortVersionString"] != tag[1:] or plist["CFBundleVersion"] != str(expected_build):
    sys.exit("Candidate bundle version or build number mismatch")
PY
      printf 'Reusing signed package from successful PR run %s.\n' "$id"
      printf 'found=true\n' >> "$output"
      exit 0
    done < <(jq -r --arg repo "$repo" --arg previous "$previous" '
      .workflow_runs[] | select(.event == "pull_request" and .conclusion == "success"
        and .repository.full_name == $repo and .head_repository.full_name == $repo
        and .created_at > $previous) | [.id, .run_number] | @tsv' <<< "$runs")
  fi
fi

echo 'No matching tested package; the tag will build and test its own package.'
printf 'found=false\n' >> "$output"
