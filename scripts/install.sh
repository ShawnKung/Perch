#!/bin/bash
set -euo pipefail
umask 077
ROOT="$(dirname "$(dirname "$(realpath "$0")")")"
SOURCE="$ROOT/build/Perch.app"
TARGET="/Applications/Perch.app"
log() { printf '[%s] [%s] %s\n' "$(date '+%H:%M:%S')" "$1" "$2"; }

signature_requirement() {
  /usr/bin/codesign -d -r- "$1" 2>&1 | awk '/designated =>/ { sub(/^.*designated => /, ""); print; exit }'
}
signature_cdhash() {
  /usr/bin/codesign -dvvv "$1" 2>&1 | awk -F= '/^CDHash=/ { print $2; exit }'
}

codesign --verify --deep --strict "$SOURCE"
if [[ -L "$TARGET" || ( -e "$TARGET" && ! -d "$TARGET" ) ]]; then
  log "停止" "$TARGET 不是普通应用目录"
  exit 1
fi
if [[ -d "$TARGET" ]]; then
  if [[ "$(signature_requirement "$SOURCE")" != "$(signature_requirement "$TARGET")" ]]; then
    log "停止" "应用签名证书与已安装版本不同；请先确认签名与钥匙串迁移方案，再手动安装"
    exit 1
  fi
  for helper in PerchVault PerchAIKeys; do
    if [[ -f "$TARGET/Contents/MacOS/$helper" ]]; then
      if [[ "$(signature_cdhash "$SOURCE/Contents/MacOS/$helper")" != "$(signature_cdhash "$TARGET/Contents/MacOS/$helper")" ]] \
        || [[ "$(signature_requirement "$SOURCE/Contents/MacOS/$helper")" != "$(signature_requirement "$TARGET/Contents/MacOS/$helper")" ]]; then
        log "停止" "$helper 内容发生变化；请先确认签名与钥匙串迁移方案，再手动安装"
        exit 1
      fi
    fi
  done
fi

# Stage on the destination volume so replacing the bundle uses rename.
STAGE="$(mktemp -d /Applications/.perch-install.XXXXXX)"
COMMITTED=0
INSTALLED=0
cleanup() {
  local status=$?
  if [[ "$COMMITTED" == 0 && -d "$STAGE/previous.app" ]]; then
    if [[ -e "$TARGET" ]]; then mv "$TARGET" "$STAGE/failed.app"; fi
    if mv "$STAGE/previous.app" "$TARGET"; then
      log "已回滚" "$TARGET"
      open "$TARGET" || true
    else
      log "回滚失败" "旧应用保留于 $STAGE/previous.app；请手动恢复"
      return "$status"
    fi
  elif [[ "$COMMITTED" == 0 && "$INSTALLED" == 1 ]]; then
    mv "$TARGET" "$STAGE/failed.app"
  fi
  rm -rf "$STAGE"
  return "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
ditto "$SOURCE" "$STAGE/Perch.app"
codesign --verify --deep --strict "$STAGE/Perch.app"

PIDS="$(ps -axo pid=,comm= | awk '$2 == "/Applications/Perch.app/Contents/MacOS/Perch" { print $1 }')"
for pid in $PIDS; do
  log "退出中" "Perch ($pid)"
  kill -TERM "$pid" 2>/dev/null || true
  for ((attempt = 0; attempt < 50; attempt++)); do
    if ! kill -0 "$pid" 2>/dev/null; then break; fi
    sleep 0.1
  done
  if kill -0 "$pid" 2>/dev/null; then
    log "停止" "Perch 未在 5 秒内退出，旧应用未替换；请退出后重试"
    exit 1
  fi
done
if [[ -d "$TARGET" ]]; then mv "$TARGET" "$STAGE/previous.app"; fi
mv "$STAGE/Perch.app" "$TARGET"
INSTALLED=1
codesign --verify --deep --strict "$TARGET"
COMMITTED=1
open "$TARGET"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$TARGET/Contents/Info.plist")"
log "已安装并启动" "$TARGET ($VERSION)"
