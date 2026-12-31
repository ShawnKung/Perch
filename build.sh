#!/bin/bash
set -euo pipefail
ROOT="$(dirname "$(realpath "$0")")"
APP="$ROOT/build/Perch.app"
SELF_TEST=0
RUN=0
for argument in "$@"; do
  case "$argument" in
    --self-test) SELF_TEST=1; APP="$ROOT/build/self-test/Perch.app" ;;
    --run) RUN=1 ;;
    *) printf '未知构建参数：%s\n' "$argument" >&2; exit 1 ;;
  esac
done
ENTRY_SOURCES=("$ROOT/src/App/main.swift")
APP_COMPILER=(swiftc)
APP_FLAGS=(-Osize -whole-module-optimization)
if [[ "$SELF_TEST" == 1 ]]; then
  ENTRY_SOURCES+=(-D PERCH_SELF_TEST "$ROOT"/tests/*.swift)
fi
if [[ "$SELF_TEST" == 1 && "${PERCH_RELEASE_CHECK:-0}" == 1 ]]; then
  APP_COMPILER=(/usr/bin/time -l swiftc)
  ENTRY_SOURCES+=(-D PERCH_RELEASE_CHECK)
else
  APP_FLAGS+=(-lto=llvm-full -Xlinker -mllvm -Xlinker -machine-outliner-reruns=1)
fi
printf '[%s] [编译中] %s\n' "$(date '+%H:%M:%S')" "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Cache the vault executable so browser updates do not change its Keychain identity.
VAULT_HASH="$(shasum -a 256 "$ROOT/src/Helpers/VaultHelper.swift" | cut -d' ' -f1)"
VAULT_CACHE="$HOME/Library/Application Support/Perch Signing"
mkdir -p "$VAULT_CACHE"
if [[ ! -f "$VAULT_CACHE/PerchVault" || "$(cat "$VAULT_CACHE/vault-source-hash" 2>/dev/null || true)" != "$VAULT_HASH" ]]; then
  swiftc -swift-version 5 -O -target "$(uname -m)-apple-macosx13.0" \
    "$ROOT/src/Helpers/VaultHelper.swift" -framework Security -framework CryptoKit -o "$VAULT_CACHE/PerchVault"
  bash "$ROOT/scripts/sign-app.sh" "$VAULT_CACHE/PerchVault"
  printf '%s' "$VAULT_HASH" > "$VAULT_CACHE/vault-source-hash"
fi
cp "$VAULT_CACHE/PerchVault" "$APP/Contents/MacOS/PerchVault"
AI_HASH="$(shasum -a 256 "$ROOT/src/Helpers/AIKeyHelper.swift" | cut -d' ' -f1)"
if [[ ! -f "$VAULT_CACHE/PerchAIKeys" || "$(cat "$VAULT_CACHE/ai-key-source-hash" 2>/dev/null || true)" != "$AI_HASH" ]]; then
  swiftc -swift-version 5 -O -target "$(uname -m)-apple-macosx13.0" \
    "$ROOT/src/Helpers/AIKeyHelper.swift" -framework Security -framework CryptoKit -framework LocalAuthentication -o "$VAULT_CACHE/PerchAIKeys"
  bash "$ROOT/scripts/sign-app.sh" "$VAULT_CACHE/PerchAIKeys"
  printf '%s' "$AI_HASH" > "$VAULT_CACHE/ai-key-source-hash"
fi
cp "$VAULT_CACHE/PerchAIKeys" "$APP/Contents/MacOS/PerchAIKeys"
"${APP_COMPILER[@]}" -swift-version 5 -parse-as-library "${APP_FLAGS[@]}" -target "$(uname -m)-apple-macosx13.0" \
  "$ROOT/src/Browser/URLInput.swift" "$ROOT/src/Browser/InternalPage.swift" "$ROOT/src/Browser/Downloads.swift" "$ROOT/src/Browser/HistoryPage.swift" "$ROOT/src/App/Settings.swift" "$ROOT/src/App/SettingsActions.swift" "$ROOT/src/App/Backup.swift" "$ROOT/src/Browser/BrowserImport.swift" \
  "$ROOT/src/AI/AIChat.swift" "$ROOT/src/AI/AIConfiguration.swift" "$ROOT/src/AI/AIConversation.swift" "$ROOT/src/AI/AILocalFileLink.swift" \
  "$ROOT/src/AI/AIModelProtocol.swift" "$ROOT/src/AI/AIModelLimits.swift" "$ROOT/src/AI/AIModelRuntime.swift" "$ROOT/src/AI/AIBrowserContext.swift" \
  "$ROOT/src/Browser/PageSnapshot.swift" "$ROOT/src/Browser/PageExport.swift" \
  "$ROOT/src/AI/ACPTypes.swift" "$ROOT/src/AI/ACPDiscovery.swift" "$ROOT/src/AI/ACPConnection.swift" "$ROOT/src/AI/ACPRuntime.swift" "$ROOT/src/AI/ACPBrowserServer.swift" \
  "$ROOT/src/AI/AISearch.swift" "$ROOT/src/AI/AICapability.swift" "$ROOT/src/AI/AIGeneratedFile.swift" \
  "$ROOT/src/AI/AIFilePreview.swift" "$ROOT/src/AI/AIInteraction.swift" "$ROOT/src/AI/AITable.swift" \
  "$ROOT/src/AI/AIAttachment.swift" "$ROOT/src/AI/AIMarkdown.swift" "$ROOT/src/AI/AIDiagram.swift" \
  "$ROOT/src/AI/AIHistory.swift" "$ROOT/src/AI/AIChatPage.swift" "$ROOT/src/AI/AIViews.swift" \
  "$ROOT/src/App/Library.swift" "$ROOT/src/App/UpdateCheck.swift" "$ROOT/src/App/UpdateInstall.swift" "$ROOT/src/Browser/Bookmarks.swift" "$ROOT/src/Browser/LinkPreview.swift" \
  "$ROOT/src/Browser/Passwords.swift" "$ROOT/src/Browser/ScrollRouting.swift" "$ROOT/src/Browser/AddressSuggestions.swift" \
  "$ROOT/src/Browser/NativeTabs.swift" "$ROOT/src/Browser/DragPreview.swift" "$ROOT/src/Browser/HomePage.swift" "$ROOT/src/Browser/TabContents.swift" "$ROOT/src/Browser/Favicon.swift" "$ROOT/src/Browser/SiteSilhouette.swift" "$ROOT/src/App/BarIcon.swift" "$ROOT/src/App/DetachedGroupWindow.swift" "$ROOT/src/App/WindowScope.swift" "$ROOT/src/Browser/ImportView.swift" \
  "${ENTRY_SOURCES[@]}" \
  -framework AppKit -framework SwiftUI -framework WebKit -framework PDFKit -framework Carbon -framework ServiceManagement -framework Security -lsqlite3 \
  -o "$APP/Contents/MacOS/Perch"
xcrun strip -S -x "$APP/Contents/MacOS/Perch"
cp "$ROOT/resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/LICENSE-Perch.txt"
cp "$ROOT/scripts/update-helper.sh" "$APP/Contents/Resources/update-helper.sh"
chmod 700 "$APP/Contents/Resources/update-helper.sh"
swift "$ROOT/scripts/make-icon.swift" "$ROOT/build/Perch.iconset" "$ROOT/assets/noto-bird.png"
iconutil --convert icns "$ROOT/build/Perch.iconset" --output "$APP/Contents/Resources/Perch.icns"
python3 "$ROOT/scripts/optimize-icon.py" "$APP/Contents/Resources/Perch.icns"
cp "$ROOT/assets/LICENSE-noto.txt" "$ROOT/assets/ATTRIBUTION.md" "$ROOT/assets/noto-bird.png" "$APP/Contents/Resources/"
cp "$ROOT/assets/model-limits.json" "$ROOT/assets/LICENSE-models-dev.txt" "$APP/Contents/Resources/"
# Rebuild this derived directory so removed or renamed assets cannot survive incremental builds.
rm -rf "$APP/Contents/Resources/markdown"
cp -R "$ROOT/assets/markdown" "$APP/Contents/Resources/"
rm -rf "$APP/Contents/Resources/internal"
cp -R "$ROOT/assets/internal" "$APP/Contents/Resources/"
swift -e '
import Foundation
for directory in CommandLine.arguments.dropFirst() {
    let root = URL(fileURLWithPath: directory)
    for source in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        where ["html", "js", "css", "json"].contains(source.pathExtension) {
        let data = try Data(contentsOf: source)
        let packed = try (data as NSData).compressed(using: .lzma)
        let restored = try packed.decompressed(using: .lzma) as Data
        precondition(restored == data)
        let output = source.lastPathComponent == "mermaid.js" ?
            root.appendingPathComponent("mermaid.lzma") : source.appendingPathExtension("lzma")
        try (packed as Data).write(to: output)
        try FileManager.default.removeItem(at: source)
    }
}
' "$APP/Contents/Resources/markdown" "$APP/Contents/Resources/internal"
bash "$ROOT/scripts/sign-app.sh" "$APP"
printf '[%s] [完成] %s\n' "$(date '+%H:%M:%S')" "$APP"
if [[ "$RUN" == 1 ]]; then open "$APP"; fi
