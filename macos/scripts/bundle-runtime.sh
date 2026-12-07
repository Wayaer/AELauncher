#!/bin/bash
# Bundle the Android emulator runtime into a AELauncher.app.
#
# Two ways to run it:
#   1. As the "Bundle Runtime" build phase of the Runner target, so that
#      `flutter build macos` already produces a complete, signed app.
#   2. Standalone: ./macos/scripts/bundle-runtime.sh [path/to/aelauncher.app]
#
# It copies the emulator (build/payload/emulator, produced by fetch-emulator.sh),
# compiles the NoDockIcon helper, copies bridge.apk, then signs everything inside
# out. The bundled emulator is re-signed ad-hoc: Google ships it with the hardened
# runtime, which blocks DYLD_INSERT_LIBRARIES and therefore the window helper.
# Inside Xcode the app bundle itself is left for Xcode to sign; standalone runs
# sign it here. Without an identity everything is ad hoc.
# A missing payload fails Release builds (and standalone runs); only Debug builds
# are allowed to fall back to the emulator installed on the machine.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PAYLOAD="${ROOT}/build/payload/emulator"
NATIVE="${ROOT}/macos/Runner"
CONFIGURATION="${CONFIGURATION:-Release}"
IN_XCODE=0

if [ -n "${TARGET_BUILD_DIR:-}" ] && [ -n "${WRAPPER_NAME:-}" ]; then
    IN_XCODE=1
    APP="${TARGET_BUILD_DIR}/${WRAPPER_NAME}"
elif [ $# -gt 0 ]; then
    APP="$1"
else
    APP="${ROOT}/build/macos/Build/Products/Release/aelauncher.app"
fi

FRAMEWORKS="${APP}/Contents/Frameworks"
RESOURCES="${APP}/Contents/Resources"

[ -d "${APP}" ] || { echo "App not found: ${APP}"; exit 1; }

mkdir -p "${FRAMEWORKS}" "${RESOURCES}"

# 旧版本把运行时放进 Contents/Helpers，那里会被 codesign 当成嵌套代码目录，
# 残留下来会让整个 app 签名失败；Resources/emulator 是旧布局，一并清掉。
rm -rf "${APP}/Contents/Helpers" "${RESOURCES}/emulator"

# 1. The emulator bundle (its own qemu/ target binaries and libs travel with it).
# 放在 Resources 下，并且目录名不能和可执行文件同名（emulator-runtime/emulator），
# 否则 codesign 会把它当"扁平 bundle"，要求目录内每个文件都有签名。
if [ -x "${PAYLOAD}/emulator" ]; then
    rsync -a --delete "${PAYLOAD}/" "${RESOURCES}/emulator-runtime/"
else
    # A build without the bundled emulator silently runs the SDK copy instead, so
    # only Debug builds may proceed; anything shippable must fail loudly.
    if [ "${CONFIGURATION}" = "Debug" ]; then
        echo "warning: ${PAYLOAD} not found; this Debug build will fall back to the Android SDK emulator."
    else
        echo "error: ${PAYLOAD} not found; run ./macos/scripts/fetch-emulator.sh first." >&2
        exit 1
    fi
fi

# 2. Window chrome for the emulator's native window (no Dock icon, AELauncher title).
if [ -f "${NATIVE}/NoDockIcon.m" ]; then
    xcrun clang -dynamiclib -fobjc-arc -framework Cocoa \
        -o "${RESOURCES}/NoDockIcon.dylib" "${NATIVE}/NoDockIcon.m"
fi

# 3. The bridge app (the Dart side also ships it as a Flutter asset).
if [ -f "${ROOT}/assets/bridge.apk" ]; then
    cp "${ROOT}/assets/bridge.apk" "${RESOURCES}/bridge.apk"
fi

# 4. Sign inside out.
IDENTITY="${MAC_SIGN_IDENTITY:-${EXPANDED_CODE_SIGN_IDENTITY:--}}"
[ -n "${IDENTITY}" ] || IDENTITY="-"
if [ "${IDENTITY}" = "-" ]; then
    SIGN=(codesign --force --sign -)
else
    SIGN=(codesign --force --sign "${IDENTITY}" --options runtime --timestamp)
fi

EMULATOR="${RESOURCES}/emulator-runtime/emulator"

# 重签时必须保留原二进制的 entitlements：QEMU 靠 com.apple.security.hypervisor
# 才能用 HVF，丢了它就会报 "HVF error: HV_DENIED" 直接退出。
sign_keeping_entitlements() {
    local file="$1"
    local ent
    ent="$(mktemp -t ae-ent)"
    codesign -d --entitlements :- "${file}" > "${ent}" 2>/dev/null || true
    if [ -s "${ent}" ]; then
        codesign --force --sign - --entitlements "${ent}" "${file}"
    else
        codesign --force --sign - "${file}"
    fi
    rm -f "${ent}"
}

if [ -x "${EMULATOR}" ]; then
    rm -rf "${RESOURCES}/emulator-runtime/_CodeSignature"
    sign_keeping_entitlements "${EMULATOR}"
    # emulator 会 dlopen 这些库，qemu-system-aarch64 更是要靠自己的 entitlement 起 HVF。
    find "${RESOURCES}/emulator-runtime" -type f ! -path "${EMULATOR}" \( -perm -111 -o -name '*.dylib' \) -print0 2>/dev/null |
        while IFS= read -r -d '' file; do sign_keeping_entitlements "${file}" || true; done
fi

find "${FRAMEWORKS}" -type f \( -name '*.dylib' -o -perm -111 \) -print0 2>/dev/null |
    while IFS= read -r -d '' file; do "${SIGN[@]}" "${file}" || true; done
find "${FRAMEWORKS}" -maxdepth 1 -name '*.framework' -print0 2>/dev/null |
    while IFS= read -r -d '' framework; do "${SIGN[@]}" "${framework}" || true; done

[ -f "${RESOURCES}/NoDockIcon.dylib" ] && "${SIGN[@]}" "${RESOURCES}/NoDockIcon.dylib"

# Inside Xcode the bundle is signed by Xcode right after this phase, so only
# verify the embedded code; standalone runs sign and verify the whole app.
if [ "${IN_XCODE}" -eq 0 ]; then
    "${SIGN[@]}" --entitlements "${NATIVE}/AELauncher.entitlements" "${APP}"
    codesign --verify --deep --strict "${APP}"
    echo "Packaged ${APP}"
else
    echo "Bundled runtime into ${APP}"
fi
