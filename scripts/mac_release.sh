#!/usr/bin/env bash
# macOS release pipeline for PiApp (Sparkle 2 auto-update + notarized DMG).
#
# Usage:
#   scripts/mac_release.sh [--version X.Y.Z] [--release] [--upload]
#
#   (no flags)        Debug validation only: preflight credentials/tools, xcodegen,
#                     unsigned Debug build, Info.plist + embedded Sparkle.framework
#                     assertions. Never signs, notarizes or uploads.
#   --release         Archive -> Developer ID export -> DMG -> codesign verify/resign
#                     -> notarytool submit --wait -> stapler staple -> spctl verify ->
#                     generate_appcast (Sparkle 2.11.1 tool cached outside the repo).
#   --upload          With --release only: scp DMG + appcast.xml to the static VPS host.
#   --version X.Y.Z   Marketing version (default: MARKETING_VERSION from client/project.yml).
#
# Credentials / hosting (paths only; no secret contents live in this file):
#   - Developer ID Application identity in the login keychain:
#       "Developer ID Application: Yiwen Yao (MT6W7TB9G7)" (team MT6W7TB9G7)
#   - Notarization: keychain profile pi-eink-notary, OR PI_NOTARY_KEY_PATH +
#     PI_NOTARY_KEY_ID + PI_NOTARY_ISSUER to use the ASC API key directly (headless).
#     The profile was created with:
#       xcrun notarytool store-credentials pi-eink-notary \
#         --key ~/.appstoreconnect/private_keys/AuthKey_3DWJDWULSK.p8 \
#         --key-id 3DWJDWULSK --issuer <ASC-API-issuer-uuid>
#     The key file path is ~/.appstoreconnect/private_keys/AuthKey_3DWJDWULSK.p8; the
#     issuer UUID is kept inside the keychain profile (never duplicated here).
#   - Sparkle EdDSA private key: login keychain item service
#       "https://sparkle-project.org", account "ed25519" (public key in Info.plist).
#   - Appcast / downloads: https://eink.blueberry.cafe/appcast.xml and
#     https://eink.blueberry.cafe/downloads/<file>.dmg, hosted at
#     43.155.140.105:/var/www/pi-work (ssh port 2222, user ubuntu).
#     Override with PI_VPS_HOST / PI_VPS_PORT / PI_VPS_USER / PI_VPS_DIR /
#     PI_DOWNLOAD_URL_PREFIX.
#
# Build number: CFBundleVersion (Sparkle's sparkle:version) must increase for every
# release. Defaults to a monotonic encoding of X.Y.Z (X*10000 + Y*100 + Z); override
# with PI_BUILD_NUMBER.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CLIENT_DIR="$ROOT/client"
PROJECT="$CLIENT_DIR/PiApp.xcodeproj"
SCHEME="PiApp-macOS"
PLIST_SRC="$CLIENT_DIR/Apps/macOS/Info.plist"

TEAM_ID="${PI_DEVELOPMENT_TEAM:-MT6W7TB9G7}"
IDENTITY="${PI_DEVELOPER_ID_APP:-Developer ID Application: Yiwen Yao (MT6W7TB9G7)}"
NOTARY_PROFILE="${PI_NOTARY_PROFILE:-pi-eink-notary}"
SPARKLE_KEY_SERVICE="https://sparkle-project.org"
SPARKLE_KEY_ACCOUNT="ed25519"
SPARKLE_VERSION="${PI_SPARKLE_VERSION:-2.11.1}"
SPARKLE_TOOLS_CACHE="${PI_SPARKLE_TOOLS_DIR:-$HOME/Library/Caches/pi-work/sparkle-tools}"
SPARKLE_FEED_URL="https://eink.blueberry.cafe/appcast.xml"
SPARKLE_PUBLIC_KEY="yKDDz8ETQoP8Fk705HOi0mgkmbW42aiM3yol0u3zVng="
DOWNLOAD_URL_PREFIX="${PI_DOWNLOAD_URL_PREFIX:-https://eink.blueberry.cafe/downloads/}"

VPS_HOST="${PI_VPS_HOST:-43.155.140.105}"
VPS_PORT="${PI_VPS_PORT:-2222}"
VPS_USER="${PI_VPS_USER:-ubuntu}"
VPS_DIR="${PI_VPS_DIR:-/var/www/pi-work}"

WORK_DIR="${PI_RELEASE_DIR:-$ROOT/build/mac-release}"
ARCHIVE="$WORK_DIR/PiApp-macOS.xcarchive"
EXPORT_DIR="$WORK_DIR/export"
DMG_STAGING="$WORK_DIR/dmg"
UPDATES_DIR="$WORK_DIR/updates"
APPCAST="$UPDATES_DIR/appcast.xml"

DO_RELEASE=0
DO_UPLOAD=0
VERSION=""

log() { printf '[mac_release] %s\n' "$*"; }
die() { printf '[mac_release] ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
  sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
  case "$1" in
    --release) DO_RELEASE=1 ;;
    --upload) DO_UPLOAD=1 ;;
    --version)
      [ $# -ge 2 ] || die "--version requires X.Y.Z"
      VERSION="$2"
      shift
      ;;
    --version=*) VERSION="${1#--version=}" ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1 (see --help)" ;;
  esac
  shift
done

[ "$DO_UPLOAD" -eq 0 ] || [ "$DO_RELEASE" -eq 1 ] || die "--upload requires --release"

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "required tool not found in PATH: $1"
}

extract_marketing_version() {
  awk '/^[[:space:]]*MARKETING_VERSION:/ { gsub(/"/, "", $2); print $2; exit }' "$CLIENT_DIR/project.yml"
}

if [ -z "$VERSION" ]; then
  VERSION="$(extract_marketing_version)"
fi

# Notarization auth: keychain profile by default; PI_NOTARY_KEY_PATH (+ KEY_ID/ISSUER)
# uses the App Store Connect API key directly so a locked/missing keychain profile
# does not block headless releases.
NOTARY_AUTH=(--keychain-profile "$NOTARY_PROFILE")
if [ -n "${PI_NOTARY_KEY_PATH:-}" ]; then
  [ -n "${PI_NOTARY_KEY_ID:-}" ] || die "PI_NOTARY_KEY_PATH requires PI_NOTARY_KEY_ID"
  [ -n "${PI_NOTARY_ISSUER:-}" ] || die "PI_NOTARY_KEY_PATH requires PI_NOTARY_ISSUER"
  [ -f "$PI_NOTARY_KEY_PATH" ] || die "PI_NOTARY_KEY_PATH not found: $PI_NOTARY_KEY_PATH"
  NOTARY_AUTH=(--key "$PI_NOTARY_KEY_PATH" --key-id "$PI_NOTARY_KEY_ID" --issuer "$PI_NOTARY_ISSUER")
fi
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "invalid --version '$VERSION' (expected X.Y.Z)"
if [ -n "${PI_BUILD_NUMBER:-}" ]; then
  BUILD_NUMBER="$PI_BUILD_NUMBER"
else
  BUILD_NUMBER="$(awk -F. '{printf "%d", $1*10000 + $2*100 + $3}' <<<"$VERSION")"
fi
[[ "$BUILD_NUMBER" =~ ^[0-9]+$ ]] || die "invalid build number '$BUILD_NUMBER' (must be numeric and increasing)"

plist_value() {
  plutil -extract "$1" raw "$2" 2>/dev/null || true
}

require_tools() {
  require_cmd xcodegen
  require_cmd xcodebuild
  require_cmd xcrun
  require_cmd plutil
  require_cmd hdiutil
  require_cmd codesign
  require_cmd security
  if [ "$DO_RELEASE" -eq 1 ]; then
    require_cmd curl
    require_cmd tar
  fi
  if [ "$DO_UPLOAD" -eq 1 ]; then
    require_cmd scp
    require_cmd ssh
  fi
}

preflight_credentials() {
  if ! security find-identity -v -p codesigning 2>/dev/null | grep -Fq "$IDENTITY"; then
    die "Developer ID Application identity not found in keychain: $IDENTITY (check 'security find-identity -v -p codesigning')"
  fi
  if ! security find-generic-password -s "$SPARKLE_KEY_SERVICE" -a "$SPARKLE_KEY_ACCOUNT" >/dev/null 2>&1; then
    die "Sparkle EdDSA private key not found in login keychain (service $SPARKLE_KEY_SERVICE, account $SPARKLE_KEY_ACCOUNT); create it once with Sparkle's generate_keys"
  fi
  local notary_out
  if ! notary_out="$(xcrun notarytool history "${NOTARY_AUTH[@]}" 2>&1)"; then
    printf '%s\n' "$notary_out" >&2
    die "notary credentials unavailable (profile '$NOTARY_PROFILE' or PI_NOTARY_KEY_PATH/PI_NOTARY_KEY_ID/PI_NOTARY_ISSUER; create a profile with: xcrun notarytool store-credentials $NOTARY_PROFILE --key ~/.appstoreconnect/private_keys/AuthKey_3DWJDWULSK.p8 --key-id 3DWJDWULSK --issuer <ASC-API-issuer-uuid>)"
  fi
  if [ -n "${PI_NOTARY_KEY_PATH:-}" ]; then
    log "credentials ok: $IDENTITY / notary API key $PI_NOTARY_KEY_ID / Sparkle key $SPARKLE_KEY_ACCOUNT"
  else
    log "credentials ok: $IDENTITY / notary profile $NOTARY_PROFILE / Sparkle key $SPARKLE_KEY_ACCOUNT"
  fi
}

generate_project() {
  (cd "$CLIENT_DIR" && xcodegen generate) || die "xcodegen generate failed"
}

assert_source_plist() {
  local feed key auto interval allows
  feed="$(plist_value SUFeedURL "$PLIST_SRC")"
  key="$(plist_value SUPublicEDKey "$PLIST_SRC")"
  auto="$(plist_value SUEnableAutomaticChecks "$PLIST_SRC")"
  interval="$(plist_value SUScheduledCheckInterval "$PLIST_SRC")"
  allows="$(plist_value SUAllowsAutomaticUpdates "$PLIST_SRC")"
  [ "$feed" = "$SPARKLE_FEED_URL" ] || die "client/Apps/macOS/Info.plist SUFeedURL='$feed' (expected $SPARKLE_FEED_URL)"
  [ "$key" = "$SPARKLE_PUBLIC_KEY" ] || die "client/Apps/macOS/Info.plist SUPublicEDKey does not match the Sparkle EdDSA public key"
  [ "$auto" = "true" ] || die "client/Apps/macOS/Info.plist SUEnableAutomaticChecks='$auto' (expected true)"
  [ "$interval" = "86400" ] || die "client/Apps/macOS/Info.plist SUScheduledCheckInterval='$interval' (expected 86400)"
  [ "$allows" = "false" ] || die "client/Apps/macOS/Info.plist SUAllowsAutomaticUpdates='$allows' (expected false)"
}

xcodebuild_logged() {
  local label="$1"; shift
  local log_file="$WORK_DIR/$label.log"
  mkdir -p "$WORK_DIR"
  if ! "$@" >"$log_file" 2>&1; then
    tail -60 "$log_file" >&2
    die "xcodebuild $label failed (full log: $log_file)"
  fi
  log "xcodebuild $label ok (log: $log_file)"
}

run_debug_validation() {
  generate_project
  assert_source_plist
  local derived="$WORK_DIR/debug-dd"
  xcodebuild_logged debug-build \
    xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Debug \
    -destination 'platform=macOS' -derivedDataPath "$derived" \
    CODE_SIGNING_ALLOWED=NO \
    MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    build
  local app="$derived/Build/Products/Debug/PiApp.app"
  [ -d "$app" ] || die "Debug build did not produce $app"
  [ -d "$app/Contents/Frameworks/Sparkle.framework" ] || die "Sparkle.framework is not embedded in the macOS app bundle"
  local app_version app_build app_feed app_key
  app_version="$(plist_value CFBundleShortVersionString "$app/Contents/Info.plist")"
  app_build="$(plist_value CFBundleVersion "$app/Contents/Info.plist")"
  app_feed="$(plist_value SUFeedURL "$app/Contents/Info.plist")"
  app_key="$(plist_value SUPublicEDKey "$app/Contents/Info.plist")"
  [ "$app_version" = "$VERSION" ] || die "built app CFBundleShortVersionString='$app_version' (expected $VERSION)"
  [ "$app_build" = "$BUILD_NUMBER" ] || die "built app CFBundleVersion='$app_build' (expected $BUILD_NUMBER)"
  [ "$app_feed" = "$SPARKLE_FEED_URL" ] || die "built app SUFeedURL='$app_feed' (expected $SPARKLE_FEED_URL)"
  [ "$app_key" = "$SPARKLE_PUBLIC_KEY" ] || die "built app SUPublicEDKey mismatch"
  log "DEBUG VALIDATION OK: version $VERSION ($BUILD_NUMBER), Sparkle.framework embedded, Info.plist keys verified"
}

verify_or_resign_app() {
  local app="$1"
  if codesign --verify --deep --strict --verbose=2 "$app" 2>/dev/null; then
    log "exported app signature verified: $app"
    return 0
  fi
  log "exported app signature invalid; re-signing with '$IDENTITY' (--timestamp --options runtime)"
  codesign --force --deep --timestamp --options runtime --sign "$IDENTITY" "$app" \
    || die "codesign re-sign failed for $app"
  codesign --verify --deep --strict --verbose=2 "$app" \
    || die "codesign verification failed after re-signing $app"
}

ensure_generate_appcast() {
  mkdir -p "$SPARKLE_TOOLS_CACHE"
  local found
  found="$(find "$SPARKLE_TOOLS_CACHE" -type f -name generate_appcast -perm -u+x 2>/dev/null | head -1 || true)"
  if [ -n "$found" ]; then
    printf '%s\n' "$found"
    return 0
  fi
  local tarball="$SPARKLE_TOOLS_CACHE/Sparkle-$SPARKLE_VERSION.tar.xz"
  local extract_dir="$SPARKLE_TOOLS_CACHE/Sparkle-$SPARKLE_VERSION"
  if [ ! -f "$tarball" ]; then
    log "downloading Sparkle $SPARKLE_VERSION tools into $SPARKLE_TOOLS_CACHE" >&2
    curl -fsSL --retry 3 -o "$tarball" \
      "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz" >&2 \
      || die "failed to download Sparkle $SPARKLE_VERSION release archive"
  fi
  if [ ! -d "$extract_dir" ]; then
    mkdir -p "$extract_dir"
    tar -xJf "$tarball" -C "$extract_dir" >&2 \
      || die "failed to extract $tarball"
  fi
  found="$(find "$extract_dir" -type f -name generate_appcast -perm -u+x 2>/dev/null | head -1 || true)"
  [ -n "$found" ] || die "generate_appcast not found under $extract_dir"
  printf '%s\n' "$found"
}

run_release() {
  generate_project
  assert_source_plist
  rm -rf "$ARCHIVE" "$EXPORT_DIR" "$DMG_STAGING" "$UPDATES_DIR"
  mkdir -p "$WORK_DIR" "$EXPORT_DIR" "$DMG_STAGING" "$UPDATES_DIR"

  log "archiving $SCHEME $VERSION ($BUILD_NUMBER) with Developer ID Application"
  xcodebuild_logged archive \
    xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
    -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$IDENTITY" \
    DEVELOPMENT_TEAM="$TEAM_ID" PROVISIONING_PROFILE_SPECIFIER="" \
    ENABLE_HARDENED_RUNTIME=YES \
    MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    archive

  local export_plist="$WORK_DIR/ExportOptions.plist"
  cat > "$export_plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>manual</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>signingCertificate</key><string>Developer ID Application</string>
</dict>
</plist>
PLIST

  log "exporting Developer ID app"
  xcodebuild_logged export \
    xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$EXPORT_DIR" \
    -exportOptionsPlist "$export_plist"
  local app="$EXPORT_DIR/PiApp.app"
  [ -d "$app" ] || die "export did not produce $app"
  verify_or_resign_app "$app"

  log "building DMG with Applications symlink"
  cp -R "$app" "$DMG_STAGING/PiApp.app"
  ln -s /Applications "$DMG_STAGING/Applications"
  local dmg_name="PiApp-$VERSION.dmg"
  local dmg="$WORK_DIR/$dmg_name"
  rm -f "$dmg"
  hdiutil create -volname "pi work $VERSION" -srcfolder "$DMG_STAGING" -ov -format UDZO "$dmg" >/dev/null \
    || die "hdiutil create failed"
  codesign --force --timestamp --sign "$IDENTITY" "$dmg" || die "codesign failed for $dmg"
  codesign --verify --verbose=2 "$dmg" || die "codesign verification failed for $dmg"

  log "submitting $dmg_name for notarization"
  local notary_out
  if ! notary_out="$(xcrun notarytool submit "$dmg" "${NOTARY_AUTH[@]}" --wait 2>&1)"; then
    printf '%s\n' "$notary_out" >&2
    die "notarytool submit failed for $dmg_name"
  fi
  printf '%s\n' "$notary_out"
  grep -q "status: Accepted" <<<"$notary_out" \
    || die "notarization was not accepted for $dmg_name (inspect with: xcrun notarytool log ${NOTARY_AUTH[*]} <submission-id>)"
  log "notarization accepted"

  xcrun stapler staple "$dmg" || die "stapler staple failed for $dmg_name"
  xcrun stapler validate "$dmg" || die "stapler validate failed for $dmg_name"
  local spctl_out
  if ! spctl_out="$(spctl -a -vv -t open --context context:primary-signature "$dmg" 2>&1)"; then
    printf '%s\n' "$spctl_out" >&2
    die "spctl rejected $dmg_name"
  fi
  printf '%s\n' "$spctl_out"
  log "DMG stapled and Gatekeeper-accepted: $dmg"

  cp -f "$dmg" "$UPDATES_DIR/$dmg_name"
  local gen
  gen="$(ensure_generate_appcast)"
  log "generating Sparkle appcast with $gen"
  "$gen" --account "$SPARKLE_KEY_ACCOUNT" \
    --download-url-prefix "$DOWNLOAD_URL_PREFIX" \
    -o "$APPCAST" "$UPDATES_DIR" \
    || die "generate_appcast failed (check the Sparkle EdDSA key in the login keychain)"
  [ -f "$APPCAST" ] || die "appcast not generated at $APPCAST"
  grep -q "edSignature" "$APPCAST" || die "generated appcast is not EdDSA-signed: $APPCAST"
  log "appcast ready: $APPCAST (lists all archives in $UPDATES_DIR)"

  if [ "$DO_UPLOAD" -eq 1 ]; then
    log "uploading $dmg_name + appcast.xml to $VPS_USER@$VPS_HOST:$VPS_DIR"
    ssh -p "$VPS_PORT" "$VPS_USER@$VPS_HOST" "mkdir -p '$VPS_DIR/downloads'" \
      || die "ssh mkdir failed on $VPS_HOST"
    scp -P "$VPS_PORT" "$dmg" "$VPS_USER@$VPS_HOST:$VPS_DIR/downloads/$dmg_name" \
      || die "scp upload failed for $dmg_name"
    scp -P "$VPS_PORT" "$APPCAST" "$VPS_USER@$VPS_HOST:$VPS_DIR/appcast.xml" \
      || die "scp upload failed for appcast.xml"
    log "upload complete: ${DOWNLOAD_URL_PREFIX}${dmg_name} / $SPARKLE_FEED_URL"
  else
    log "upload skipped (pass --upload with --release to publish to $VPS_HOST)"
  fi
  log "RELEASE OK: $VERSION ($BUILD_NUMBER) -> $dmg"
}

require_tools
preflight_credentials
if [ "$DO_RELEASE" -eq 1 ]; then
  run_release
else
  run_debug_validation
fi
