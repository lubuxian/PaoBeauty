#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_NAME="PaoBeauty"
APP_INSTALL_PATH="/Applications/${APP_NAME}.app"
PLUGIN_BUNDLE_NAME="${APP_NAME}.pluginkit"
PLUGIN_BUNDLE_ID="com.cosmosfilm.paobeauty.fxplug"
EFFECT_GROUP_NAME="虚空光脸"
EFFECT_NAME="PaoBeauty"
TEMPLATE_SRC="${ROOT}/Templates/${EFFECT_NAME}"
TEMPLATE_DST="${HOME}/Movies/Motion Templates.localized/Effects.localized/${EFFECT_GROUP_NAME}/${EFFECT_NAME}"
BUILD_DIR="${ROOT}/build/paobeauty"
ENTITLEMENTS="${ROOT}/PaoBeauty/WrapperApp/SandboxEntitlements.entitlements"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

echo "=== [0/6] Cleaning legacy OpenBeauty Phase 1 installation (if present) ==="
if [[ -d "/Applications/OpenBeauty.app" ]]; then
  pluginkit -r "/Applications/OpenBeauty.app/Contents/PlugIns/OpenBeauty.pluginkit" >/dev/null 2>&1 || true
  rm -rf "/Applications/OpenBeauty.app"
  echo "Removed legacy /Applications/OpenBeauty.app"
fi
if [[ -d "${HOME}/Movies/Motion Templates.localized/Effects.localized/OpenBeauty" ]]; then
  for img in "${HOME}/Movies/Motion Templates.localized/Effects.localized/OpenBeauty"/*/*.png; do
    [[ -f "$img" ]] && chflags nouchg "$img" || true
  done
  rm -rf "${HOME}/Movies/Motion Templates.localized/Effects.localized/OpenBeauty"
  echo "Removed legacy OpenBeauty Motion Template"
fi
if [[ -d "${HOME}/Movies/Motion Templates.localized/Effects.localized/虚空光影" ]]; then
  for img in "${HOME}/Movies/Motion Templates.localized/Effects.localized/虚空光影"/*/*.png; do
    [[ -f "$img" ]] && chflags nouchg "$img" || true
  done
  rm -rf "${HOME}/Movies/Motion Templates.localized/Effects.localized/虚空光影"
  echo "Removed legacy 虚空光影 Motion Template"
fi

echo "=== [1/6] Checking Apple runtime frameworks & toolchain ==="
if [[ -d "/Library/Developer/Frameworks/FxPlug.framework" && -d "/Library/Developer/Frameworks/PluginManager.framework" ]]; then
  RUNTIME_FW_DIR="/Library/Developer/Frameworks"
elif [[ -d "/Applications/Final Cut Pro.app/Contents/Frameworks/FxPlug.framework" && -d "/Applications/Final Cut Pro.app/Contents/Frameworks/PluginManager.framework" ]]; then
  RUNTIME_FW_DIR="/Applications/Final Cut Pro.app/Contents/Frameworks"
else
  echo "FAIL: Cannot locate FxPlug.framework and PluginManager.framework." >&2
  exit 1
fi
echo "Runtime frameworks: ${RUNTIME_FW_DIR}"

SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -n 1 || true)"
if [[ -z "${SIGN_ID}" ]]; then
  SIGN_ID="-"
  echo "No Apple Development identity found; using ad-hoc signing (-)."
else
  echo "Signing identity: ${SIGN_ID}"
fi

rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}"

APP_STAGE="${BUILD_DIR}/${APP_NAME}.app"
PLUGIN_STAGE="${APP_STAGE}/Contents/PlugIns/${PLUGIN_BUNDLE_NAME}"

USE_XCODE=0
if xcodebuild -version >/dev/null 2>&1 && [[ -d "/Library/Developer/SDKs/FxPlug.sdk" ]]; then
  USE_XCODE=1
fi

echo "=== [2/6] Building ${APP_NAME}.app & ${PLUGIN_BUNDLE_NAME} ==="
if [[ "${USE_XCODE}" -eq 1 ]]; then
  echo "Using official Xcode + FxPlug SDK track (xcodebuild)..."
  xcodebuild \
    -project "${ROOT}/PaoBeauty/PaoBeauty.xcodeproj" \
    -target "${APP_NAME}" \
    -configuration Release \
    SYMROOT="${BUILD_DIR}/xcode" \
    build
  ditto "${BUILD_DIR}/xcode/Release/${APP_NAME}.app" "${APP_STAGE}"
else
  echo "Using Command Line Tools native track (clang arm64)..."
  mkdir -p "${APP_STAGE}/Contents/MacOS"
  mkdir -p "${APP_STAGE}/Contents/PlugIns"
  mkdir -p "${PLUGIN_STAGE}/Contents/MacOS"
  mkdir -p "${PLUGIN_STAGE}/Contents/Resources"
  mkdir -p "${PLUGIN_STAGE}/Contents/Frameworks"

  clang -arch arm64 -mmacosx-version-min=13.0 -O2 \
    -fobjc-arc -Wall -Wextra -Werror \
    -I "${ROOT}/PaoBeauty/Core" \
    -framework Cocoa \
    "${ROOT}/PaoBeauty/WrapperApp/main.m" \
    "${ROOT}/PaoBeauty/Core/PBUpdateChecker.m" \
    -o "${APP_STAGE}/Contents/MacOS/${APP_NAME}"
  cp "${ROOT}/PaoBeauty/WrapperApp/Info.plist" "${APP_STAGE}/Contents/Info.plist"

  ditto "${RUNTIME_FW_DIR}/FxPlug.framework" "${PLUGIN_STAGE}/Contents/Frameworks/FxPlug.framework"
  ditto "${RUNTIME_FW_DIR}/PluginManager.framework" "${PLUGIN_STAGE}/Contents/Frameworks/PluginManager.framework"

  clang -arch arm64 -mmacosx-version-min=13.0 -O2 \
    -fobjc-arc -Wall -Wextra -Werror \
    -I "${ROOT}/PaoBeauty/Vendor/FxPlugSDK" \
    -I "${ROOT}/PaoBeauty/Core" \
    -I "${ROOT}/PaoBeauty/Vision" \
    -I "${ROOT}/PaoBeauty/Render" \
    -I "${ROOT}/PaoBeauty/Plugin" \
    -F "${PLUGIN_STAGE}/Contents/Frameworks" \
    -Wl,-rpath,@loader_path/../Frameworks \
    "${ROOT}/PaoBeauty/Plugin/main.m" \
    "${ROOT}/PaoBeauty/Plugin/PaoBeautyPlugIn.m" \
    "${ROOT}/PaoBeauty/Core/PBUpdateChecker.m" \
    "${ROOT}/PaoBeauty/Vision/PBOneEuroFilter.m" \
    "${ROOT}/PaoBeauty/Vision/PBFaceGeometry.m" \
    "${ROOT}/PaoBeauty/Vision/PBVisionFaceAnalyzer.m" \
    "${ROOT}/PaoBeauty/Render/PBMetalRenderer.m" \
    -framework AppKit \
    -framework Foundation \
    -framework Metal \
    -framework Vision \
    -framework CoreImage \
    -framework CoreMedia \
    -framework CoreVideo \
    -framework CoreGraphics \
    -framework IOSurface \
    -framework FxPlug \
    -framework PluginManager \
    -o "${PLUGIN_STAGE}/Contents/MacOS/${APP_NAME}"

  cp "${ROOT}/PaoBeauty/Plugin/Info.plist" "${PLUGIN_STAGE}/Contents/Info.plist"
  cp "${ROOT}/PaoBeauty/Shaders/PaoBeauty.metal" "${PLUGIN_STAGE}/Contents/Resources/PaoBeauty.metal"
fi

echo "=== [3/6] Signing bundle strictly inside-out ==="
codesign --force --sign "${SIGN_ID}" "${PLUGIN_STAGE}/Contents/Frameworks/PluginManager.framework"
codesign --force --sign "${SIGN_ID}" "${PLUGIN_STAGE}/Contents/Frameworks/FxPlug.framework"
codesign --force --sign "${SIGN_ID}" "${PLUGIN_STAGE}"
codesign --force --sign "${SIGN_ID}" "${APP_STAGE}"
codesign --verify --deep --strict "${APP_STAGE}"
echo "Signature verified on staged app."

echo "=== [4/6] Installing to ${APP_INSTALL_PATH} & registering with pluginkit ==="
if pgrep -x "Final Cut Pro" >/dev/null 2>&1; then
  echo "NOTE: Final Cut Pro is currently running. Restart FCP (Command+Q -> reopen) to load PaoBeauty cleanly."
fi

pluginkit -r "${PLUGIN_STAGE}" >/dev/null 2>&1 || true

if [[ -d "${APP_INSTALL_PATH}" ]]; then
  pluginkit -r "${APP_INSTALL_PATH}/Contents/PlugIns/${PLUGIN_BUNDLE_NAME}" >/dev/null 2>&1 || true
  rm -rf "${APP_INSTALL_PATH}"
fi
ditto "${APP_STAGE}" "${APP_INSTALL_PATH}"
codesign --verify --deep --strict "${APP_INSTALL_PATH}"

if [[ -x "${LSREGISTER}" ]]; then
  "${LSREGISTER}" -f "${APP_INSTALL_PATH}" || true
fi

INSTALLED_PLUGIN="${APP_INSTALL_PATH}/Contents/PlugIns/${PLUGIN_BUNDLE_NAME}"
pluginkit -a "${INSTALLED_PLUGIN}"
sleep 1

DISCOVERY="$(pluginkit -m -v -i "${PLUGIN_BUNDLE_ID}" 2>&1 || true)"
echo "${DISCOVERY}"
if ! echo "${DISCOVERY}" | grep -q "${INSTALLED_PLUGIN}"; then
  echo "FAIL: pluginkit did not report ${INSTALLED_PLUGIN}" >&2
  exit 1
fi
echo "OK: pluginkit registered ${INSTALLED_PLUGIN}"

echo "=== [5/6] Generating, validating & installing .moef template ==="
python3 "${ROOT}/scripts/generate_moef.py" --validate

mkdir -p "${TEMPLATE_DST}"
for img in large.png small.png; do
  if [[ -f "${TEMPLATE_DST}/${img}" ]]; then
    chflags nouchg "${TEMPLATE_DST}/${img}" || true
  fi
done
rm -rf "${TEMPLATE_DST:?}/"*
ditto "${TEMPLATE_SRC}" "${TEMPLATE_DST}"
for img in large.png small.png; do
  if [[ -f "${TEMPLATE_DST}/${img}" ]]; then
    chflags uchg "${TEMPLATE_DST}/${img}"
  fi
done
echo "OK: installed template to ${TEMPLATE_DST}"

echo "=== [6/6] Compiling & running PaoBeauty algorithm tests ==="
TEST_BIN="${BUILD_DIR}/paobeauty_tests"
clang -arch arm64 -mmacosx-version-min=13.0 -O2 \
  -fobjc-arc -Wall -Wextra -Werror \
  -I "${ROOT}/PaoBeauty/Vendor/FxPlugSDK" \
  -I "${ROOT}/PaoBeauty/Core" \
  -I "${ROOT}/PaoBeauty/Vision" \
  -I "${ROOT}/PaoBeauty/Render" \
  -I "${ROOT}/PaoBeauty/Plugin" \
  -F "${INSTALLED_PLUGIN}/Contents/Frameworks" \
  -Wl,-rpath,"${INSTALLED_PLUGIN}/Contents/Frameworks" \
  "${ROOT}/tests/paobeauty_tests.m" \
  "${ROOT}/PaoBeauty/Plugin/PaoBeautyPlugIn.m" \
  "${ROOT}/PaoBeauty/Core/PBUpdateChecker.m" \
  "${ROOT}/PaoBeauty/Vision/PBOneEuroFilter.m" \
  "${ROOT}/PaoBeauty/Vision/PBFaceGeometry.m" \
  "${ROOT}/PaoBeauty/Vision/PBVisionFaceAnalyzer.m" \
  "${ROOT}/PaoBeauty/Render/PBMetalRenderer.m" \
  -framework AppKit \
  -framework Foundation \
  -framework Metal \
  -framework Vision \
  -framework CoreImage \
  -framework CoreMedia \
  -framework CoreVideo \
  -framework CoreGraphics \
  -framework IOSurface \
  -framework FxPlug \
  -framework PluginManager \
  -o "${TEST_BIN}"

"${TEST_BIN}" "${ROOT}/PaoBeauty/Shaders/PaoBeauty.metal"

echo ""
echo "ALL PAOBEAUTY BUILD, SIGN, INSTALL, TEMPLATE & ALGORITHM TESTS PASSED!"
