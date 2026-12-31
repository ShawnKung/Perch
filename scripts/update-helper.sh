#!/bin/sh
# Replace a running Perch.app after its process exits.
# Usage: update-helper.sh <pid> <staged-app> <target-app> <backup-app> <staging-dir>
set -eu

if [ "$#" -ne 5 ]; then
  echo "usage: update-helper.sh <pid> <staged-app> <target-app> <backup-app> <staging-dir>" >&2
  exit 2
fi

rm -f -- "$0" 2>/dev/null || true

pid="$1"
staged="$2"
target="$3"
backup="$4"
staging="$5"

open_app() {
  if [ "${PERCH_UPDATE_NO_OPEN:-0}" != "1" ]; then
    /usr/bin/open "$1"
  fi
}

i=0
while kill -0 "$pid" 2>/dev/null; do
  if [ "$i" -ge 150 ]; then
    exit 3
  fi
  sleep 0.1
  i=$((i + 1))
done

if [ -e "$target" ]; then
  mv "$target" "$backup"
fi

if mv "$staged" "$target" &&
   /usr/bin/codesign --verify --all-architectures --deep --strict "$target" >/dev/null 2>&1 &&
   open_app "$target"; then
  rm -rf "$staging"
  exit 0
fi

if [ -e "$target" ]; then
  rm -rf "$target"
fi
if [ -e "$backup" ]; then
  mv "$backup" "$target"
fi
if [ -d "$target" ]; then
  open_app "$target" || true
fi
rm -rf "$staging"
exit 1
