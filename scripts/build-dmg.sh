#!/usr/bin/env bash
set -euo pipefail

APP_NAME="ScrollAxis"
VERSION="${VERSION:-1.0.0}"
BUILD_NUM="${BUILD_NUM:-100}"
SKIP_BUILD=0

for arg in "$@"; do
    case "$arg" in
        --skip-build) SKIP_BUILD=1 ;;
    esac
done

if [[ "${SKIP_BUILD}" -eq 0 ]]; then
    make build VERSION="${VERSION}" BUILD_NUM="${BUILD_NUM}"
    make verify
fi

SOURCE_APP="build/${APP_NAME}.app"
if [[ ! -d "${SOURCE_APP}" && -d "/Applications/${APP_NAME}.app" ]]; then
    SOURCE_APP="/Applications/${APP_NAME}.app"
fi

if [[ ! -d "${SOURCE_APP}" ]]; then
    echo "Error: ${APP_NAME}.app not found in build/ or /Applications/" >&2
    exit 1
fi

DIST_DIR="dist"
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "${STAGE_DIR}"' EXIT

mkdir -p "${DIST_DIR}"
ZIP_NAME="${APP_NAME}-v${VERSION}-macos-arm64.zip"
DMG_NAME="${APP_NAME}-v${VERSION}-macos-arm64.dmg"

rm -f "${DIST_DIR}/${ZIP_NAME}" "${DIST_DIR}/${DMG_NAME}" "${DIST_DIR}/SHA256SUMS.txt"

echo "==> Packaging locally signed OTA ZIP (${ZIP_NAME})..."
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "${SOURCE_APP}" "${DIST_DIR}/${ZIP_NAME}"

echo "==> Packaging & signing macOS DMG installer (${DMG_NAME})..."
/usr/bin/ditto "${SOURCE_APP}" "${STAGE_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGE_DIR}/Applications"
/usr/bin/hdiutil create -volname "${APP_NAME} ${VERSION}" \
    -srcfolder "${STAGE_DIR}" \
    -ov -format UDZO \
    "${DIST_DIR}/${DMG_NAME}" >/dev/null

chmod +x scripts/ensure_local_cert.sh
./scripts/ensure_local_cert.sh --sign-file "${DIST_DIR}/${DMG_NAME}"

(
    cd "${DIST_DIR}"
    shasum -a 256 "${ZIP_NAME}" "${DMG_NAME}" > SHA256SUMS.txt
)

echo "==> Locally compiled & signed release artifacts ready in ${DIST_DIR}/:"
cat "${DIST_DIR}/SHA256SUMS.txt"
