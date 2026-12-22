#!/bin/bash
# Install or update Perch from the latest GitHub Release without Gatekeeper prompts.
# Usage: curl -fsSL https://raw.githubusercontent.com/ShawnKung/Perch/main/scripts/install-online.sh | bash
# Optional: ... | bash -s -- --version v0.4.0

set -euo pipefail

REPO="ShawnKung/Perch"
APP_NAME="Perch.app"
ASSET="Perch-macOS-arm64.zip"
TARGET="/Applications/Perch.app"
VERSION=""
OPEN_APP=1
TMP=""
STAGE=""
INSTALLED=0
COMMITTED=0

log() { printf '[%s] [%s] %s\n' "$(date '+%H:%M:%S')" "$1" "$2"; }
fail() { log "失败" "$1" >&2; exit 1; }
signature_requirement() {
  /usr/bin/codesign -d -r- "$1" 2>&1 | awk '/designated =>/ { sub(/^.*designated => /, ""); print; exit }'
}
signature_cdhash() {
  /usr/bin/codesign -dvvv "$1" 2>&1 | awk -F= '/^CDHash=/ { print $2; exit }'
}

cleanup() {
  local status=$?
  set +e
  if [[ "$COMMITTED" == 0 && -n "$STAGE" && -d "$STAGE" ]]; then
    if [[ "$INSTALLED" == 1 && -e "$TARGET" ]]; then
      rm -rf "$TARGET"
    fi
    if [[ -d "$STAGE/previous.app" ]]; then
      if [[ -e "$TARGET" ]]; then
        mv "$TARGET" "$STAGE/failed.app"
      fi
      if mv "$STAGE/previous.app" "$TARGET"; then
        log "已回滚" "$TARGET"
        if [[ "$OPEN_APP" == 1 ]]; then open "$TARGET" >/dev/null 2>&1; fi
      else
        log "回滚失败" "旧应用保留于 $STAGE/previous.app；请手动恢复"
        STAGE=""
      fi
    fi
  fi
  if [[ -n "$STAGE" ]]; then rm -rf "$STAGE"; fi
  if [[ -n "$TMP" ]]; then rm -rf "$TMP"; fi
  return "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      [[ $# -ge 2 ]] || fail "--version 需要一个版本号，例如 --version v0.4.0"
      VERSION="$2"
      shift 2
      ;;
    --no-open)
      OPEN_APP=0
      shift
      ;;
    -h|--help)
      printf '用法: install-online.sh [--version vX.Y.Z] [--no-open]\n'
      exit 0
      ;;
    *)
      fail "未知参数：$1。用法: install-online.sh [--version vX.Y.Z] [--no-open]"
      ;;
  esac
done

[[ "$(uname -s)" == "Darwin" ]] || fail "仅支持 macOS。"
ARCH="$(uname -m)"
[[ "$ARCH" == "arm64" ]] || fail "当前发布包只支持 Apple Silicon（arm64），检测到架构：$ARCH"
OS_VERSION="$(sw_vers -productVersion 2>/dev/null || true)"
OS_MAJOR="${OS_VERSION%%.*}"
if [[ "$OS_MAJOR" =~ ^[0-9]+$ && "$OS_MAJOR" -lt 13 ]]; then
  fail "需要 macOS 13 或更高版本（当前 ${OS_VERSION:-未知}）。"
fi
[[ -d /Applications && -w /Applications ]] || fail "没有写入 /Applications 的权限。请确认当前用户是管理员后重试。"

if [[ -n "$VERSION" ]]; then
  [[ "$VERSION" == v* ]] || VERSION="v$VERSION"
  [[ "$VERSION" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || fail "版本号格式无效：$VERSION（示例：v0.4.0）"
  ZIP_URL="https://github.com/$REPO/releases/download/$VERSION/$ASSET"
else
  ZIP_URL="https://github.com/$REPO/releases/latest/download/$ASSET"
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/perch-install.XXXXXX")" || fail "无法创建临时目录。"
ZIP="$TMP/$ASSET"

fetch() {
  local url="$1" out="$2" label="$3" rc=0 hint detail=""
  curl -fL --retry 2 --retry-delay 1 --connect-timeout 15 --max-time 300 \
    -A "Perch Installer" -sS -o "$out" "$url" 2>"$TMP/curl.err" || rc=$?
  if [[ -s "$TMP/curl.err" ]]; then detail="$(tail -n 1 "$TMP/curl.err" | tr -d '\r')"; fi
  # Some macOS curl versions exit 0 after exhausted --retry failures; always
  # require a non-empty output as well as a zero exit status.
  if [[ "$rc" != 0 || ! -s "$out" ]]; then
    case "$detail" in
      *"404"*) hint="下载地址返回 404（该版本可能尚未发布）。" ;;
      *"Failed to connect"*|*"Could not resolve"*|*"Connection refused"*|*"timed out"*|*"Operation timed out"*|*"SSL"*)
        hint="请检查网络连接、DNS 或代理后重试。" ;;
      *) hint="请检查网络或代理后重试。" ;;
    esac
    log "失败" "无法下载${label}${detail:+：$detail}" >&2
    log "提示" "$hint 也可以打开 https://github.com/$REPO/releases 手动下载安装。" >&2
    exit 1
  fi
}

log "下载中" "$ZIP_URL"
fetch "$ZIP_URL" "$ZIP" " Perch 安装包"

SHA_URL="${ZIP_URL}.sha256"
if curl -fsSL --connect-timeout 10 --max-time 30 -A "Perch Installer" -o "$TMP/$ASSET.sha256" "$SHA_URL" 2>/dev/null; then
  EXPECTED="$(awk 'NR == 1 { print $1 }' "$TMP/$ASSET.sha256")"
  ACTUAL="$(shasum -a 256 "$ZIP" | awk '{ print $1 }')"
  [[ -n "$EXPECTED" && "$EXPECTED" == "$ACTUAL" ]] || fail "安装包 SHA-256 校验失败，已中止安装。"
  log "校验" "SHA-256 匹配"
else
  log "提示" "该版本未提供 SHA-256 校验文件，跳过摘要校验"
fi

UNPACK="$TMP/unpack"
mkdir -p "$UNPACK"
if ! /usr/bin/ditto -x -k "$ZIP" "$UNPACK" >/dev/null 2>"$TMP/ditto.err"; then
  fail "解压安装包失败：$(tail -n 1 "$TMP/ditto.err" 2>/dev/null || true)"
fi
NEW_APP="$UNPACK/$APP_NAME"
[[ -d "$NEW_APP" && ! -L "$NEW_APP" ]] || fail "安装包内缺少 $APP_NAME。"

if ! /usr/bin/codesign --verify --all-architectures --deep --strict "$NEW_APP" >/dev/null 2>"$TMP/codesign.err"; then
  fail "应用签名校验失败，已中止安装：$(tail -n 1 "$TMP/codesign.err" 2>/dev/null || true)"
fi
PLIST="$NEW_APP/Contents/Info.plist"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST" 2>/dev/null || true)"
[[ "$BUNDLE_ID" == "dev.perch.menubar" ]] || fail "应用标识不匹配：${BUNDLE_ID:-未知}"
NEW_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST" 2>/dev/null || true)"
[[ -n "$NEW_VERSION" ]] || fail "无法读取安装包版本号。"
if [[ -n "$VERSION" && "$NEW_VERSION" != "${VERSION#v}" ]]; then
  fail "版本校验失败：请求 $VERSION，安装包为 $NEW_VERSION"
fi
log "校验" "Perch $NEW_VERSION 签名通过"

if [[ -L "$TARGET" || ( -e "$TARGET" && ! -d "$TARGET" ) ]]; then
  fail "$TARGET 不是普通应用目录。"
fi
if [[ -d "$TARGET" ]]; then
  OLD_APP_REQUIREMENT="$(signature_requirement "$TARGET")"
  NEW_APP_REQUIREMENT="$(signature_requirement "$NEW_APP")"
  if [[ -z "$OLD_APP_REQUIREMENT" || "$OLD_APP_REQUIREMENT" != "$NEW_APP_REQUIREMENT" ]]; then
    fail "已安装应用的签名证书与发布包不同（可能是本机源码构建）。为避免破坏密码与 AI Key 的钥匙串访问，已中止安装；请备份后手动移除 $TARGET 再重试。"
  fi
  for helper in PerchVault PerchAIKeys; do
    OLD_HELPER="$TARGET/Contents/MacOS/$helper"
    NEW_HELPER="$NEW_APP/Contents/MacOS/$helper"
    if [[ -f "$OLD_HELPER" ]]; then
      if [[ ! -f "$NEW_HELPER" ]] \
        || [[ "$(signature_cdhash "$OLD_HELPER")" != "$(signature_cdhash "$NEW_HELPER")" ]] \
        || [[ "$(signature_requirement "$OLD_HELPER")" != "$(signature_requirement "$NEW_HELPER")" ]]; then
        fail "已安装版本的 $helper 与发布包不同（可能是新版本修改了钥匙串组件）。为避免破坏密码与 AI Key 的钥匙串访问，已中止安装；请备份后手动移除 $TARGET 再重试。"
      fi
    fi
  done
fi

PIDS="$(ps -axo pid=,comm= | awk -v target="$TARGET/Contents/MacOS/Perch" '$2 == target { print $1 }')"
for pid in $PIDS; do
  log "退出中" "Perch ($pid)"
  kill -TERM "$pid" 2>/dev/null || true
  for ((attempt = 0; attempt < 50; attempt++)); do
    if ! kill -0 "$pid" 2>/dev/null; then break; fi
    sleep 0.1
  done
  if kill -0 "$pid" 2>/dev/null; then
    fail "Perch 未在 5 秒内退出，旧应用未替换；请退出后重试。"
  fi
done

STAGE="$(mktemp -d /Applications/.perch-install.XXXXXX)" || fail "无法在 /Applications 创建暂存目录。"
if ! /usr/bin/ditto "$NEW_APP" "$STAGE/$APP_NAME"; then
  fail "复制应用到暂存目录失败。"
fi
if ! /usr/bin/codesign --verify --all-architectures --deep --strict "$STAGE/$APP_NAME" >/dev/null 2>&1; then
  fail "暂存应用签名校验失败。"
fi
if [[ -d "$TARGET" ]]; then
  mv "$TARGET" "$STAGE/previous.app" || fail "无法备份旧版本。"
fi
if ! mv "$STAGE/$APP_NAME" "$TARGET"; then
  fail "无法写入 $TARGET。"
fi
INSTALLED=1
if ! /usr/bin/codesign --verify --all-architectures --deep --strict "$TARGET" >/dev/null 2>&1; then
  fail "安装后签名校验失败，正在回滚。"
fi
COMMITTED=1
if [[ "$OPEN_APP" == 1 ]]; then
  if open "$TARGET"; then
    log "已安装并启动" "$TARGET ($NEW_VERSION)"
  else
    log "已安装" "$TARGET ($NEW_VERSION)；自动启动失败，请从「应用程序」打开 Perch。"
  fi
else
  log "已安装" "$TARGET ($NEW_VERSION)"
fi
