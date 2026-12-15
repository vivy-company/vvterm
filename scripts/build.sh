#!/bin/bash
# VVTerm vendor build (GhosttyKit + OpenSSH keys + libssh2/OpenSSL)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"

VENDOR_GHOSTTY="$PROJECT_ROOT/Vendor/libghostty"
VENDOR_SSH="$PROJECT_ROOT/Vendor/libssh2"
BUILD_DIR_SSH="$PROJECT_ROOT/.build/ssh"

OPENSSH_VERSION="10.6p2"
OPENSSH_SHA256="9ae44872090cf2f06b3cf9ff147e7f16f309671340763ed2f99248398ae29d5b"
OPENSSL_VERSION="3.5.10"
OPENSSL_SHA256="809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03"
LIBSSH2_VERSION="3bfcaac57ec2d9f57f8bb2b4c39092c5caae54ae"
LIBSSH2_SHA256="bcc024fe20cd03c64b4ca16ba45c29d2a35c80a961d7c1e51b3da385b2e1761c"
MACOS_DEPLOYMENT_TARGET="13.3"
IOS_DEPLOYMENT_TARGET="16.0"

GHOSTTY_REPO="https://github.com/ghostty-org/ghostty.git"
GHOSTTY_COMMIT="${GHOSTTY_COMMIT:-83fb95624b0439ee660c2679b43b38c8b63769cd}"
NATIVE_ARTIFACT_MANIFEST="$PROJECT_ROOT/Vendor/native-artifacts.sha256"

KEEP_WORKDIR="${KEEP_WORKDIR:-0}"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }
log_section() { echo -e "\n${BLUE}==== $1 ====${NC}\n"; }

print_usage() {
    cat << EOF
VVTerm Build Script

Usage: $0 [command]

Commands:
  all       Build GhosttyKit + OpenSSH keys + libssh2/OpenSSL (default)
  ghostty   Build GhosttyKit.xcframework
  ssh       Build OpenSSH keys + libssh2 + OpenSSL (macOS + iOS + simulator)
  verify    Verify pinned sources and committed native artifact hashes
  clean     Remove .build + Vendor libraries
  help      Show this help message

Env:
  GHOSTTY_COMMIT=<sha>    Build a specific full ghostty commit SHA
  KEEP_WORKDIR=1          Keep ghostty build temp dir for debugging
EOF
}

require_cmd() {
    if ! command -v "$1" >/dev/null 2>&1; then
        log_error "Missing dependency: $1"
        exit 1
    fi
}

check_deps_ghostty() {
    require_cmd git
    require_cmd zig
    require_cmd xcodebuild
    require_cmd perl
    require_cmd rsync
}

check_deps_ssh() {
    require_cmd patch
    require_cmd curl
    require_cmd tar
    require_cmd cmake
    require_cmd make
    require_cmd rsync
    require_cmd xcrun
    require_cmd shasum
}

validate_sha256() {
    local value="$1"
    [[ "${value}" =~ ^[0-9a-f]{64}$ ]]
}

validate_git_commit() {
    local value="$1"
    [[ "${value}" =~ ^[0-9a-f]{40}$ ]]
}

verify_sha256() {
    local path="$1"
    local expected="$2"
    local actual

    validate_sha256 "${expected}" || {
        log_error "Invalid pinned SHA-256 value for ${path}"
        return 1
    }
    actual="$(shasum -a 256 "${path}" | awk '{print $1}')"
    if [ "${actual}" != "${expected}" ]; then
        log_error "SHA-256 verification failed for ${path}"
        return 1
    fi
}

download_verified_archive() {
    local url="$1"
    local destination="$2"
    local expected_sha256="$3"
    local partial="${destination}.download"

    if [ -f "${destination}" ] && verify_sha256 "${destination}" "${expected_sha256}"; then
        return
    fi

    curl --fail --location --proto '=https' --tlsv1.2 \
        --output "${partial}" \
        "${url}"
    verify_sha256 "${partial}" "${expected_sha256}"
    mv -f "${partial}" "${destination}"
}

write_native_artifact_manifest() {
    (
        cd "${PROJECT_ROOT}"
        find Vendor -type f -name '*.a' -print0 \
            | sort -z \
            | xargs -0 shasum -a 256 \
            > "${NATIVE_ARTIFACT_MANIFEST}"
    )
}

verify_ssh_symbols() {
    local libs="$VENDOR_SSH/$1/lib"
    local collisions
    # Darwin can silently bind a call to an incompatible function in another archive.
    collisions="$(xcrun nm -gjU "$libs"/{libvvsshkeys,libssh2,libcrypto,libssl}.a \
        | LC_ALL=C sort | uniq -d | sed '/^$/d')"
    if [ -n "$collisions" ]; then
        log_error "Duplicate SSH symbols for $1: $collisions"
        return 1
    fi
}

verify_native_sources() {
    validate_git_commit "${GHOSTTY_COMMIT}" || {
        log_error "GHOSTTY_COMMIT must be a full 40-character lowercase commit SHA"
        return 1
    }
    validate_sha256 "${OPENSSH_SHA256}" || return 1
    validate_sha256 "${OPENSSL_SHA256}" || return 1
    validate_git_commit "${LIBSSH2_VERSION}" || return 1
    validate_sha256 "${LIBSSH2_SHA256}" || return 1

    local platform
    for platform in macos ios ios-simulator; do
        verify_ssh_symbols "$platform"
    done

    local vendored_ghostty_commit
    vendored_ghostty_commit="$(tr -d '[:space:]' < "${VENDOR_GHOSTTY}/VERSION")"
    if [ "${vendored_ghostty_commit}" != "${GHOSTTY_COMMIT}" ]; then
        log_error "Vendored Ghostty does not match GHOSTTY_COMMIT"
        return 1
    fi

    (
        cd "${PROJECT_ROOT}"
        shasum -a 256 --check "${NATIVE_ARTIFACT_MANIFEST}"
    )
}

strip_lib() {
    local lib="$1"

    if command -v xcrun >/dev/null 2>&1 && xcrun strip -S -x "$lib"; then
        return
    fi
    if command -v strip >/dev/null 2>&1 && strip -S -x "$lib"; then
        return
    fi

    local llvm_strip=""
    llvm_strip="$(command -v llvm-strip || true)"

    if [ -z "${llvm_strip}" ] && command -v brew >/dev/null 2>&1; then
        llvm_strip="$(find "$(brew --cellar)" -maxdepth 4 -path '*/bin/llvm-strip' -type f -print -quit)"
    fi

    if [ -z "${llvm_strip}" ] && command -v rustc >/dev/null 2>&1; then
        local rust_target_libdir
        rust_target_libdir="$(rustc --print target-libdir)"
        local rust_strip="${rust_target_libdir%/lib}/bin/llvm-strip"
        if [ -x "${rust_strip}" ]; then
            llvm_strip="${rust_strip}"
        fi
    fi

    if [ -z "${llvm_strip}" ]; then
        log_error "No working strip or llvm-strip tool found"
        return 1
    fi

    # LLVM's Mach-O discard-all mode can remove local symbols still used by
    # relocations. Keep those symbols and remove debug data only.
    "${llvm_strip}" --strip-debug "$lib"
}

build_ghosttykit() (
    log_section "GhosttyKit"

    local workdir
    workdir="$(mktemp -d)"
    if [ "${KEEP_WORKDIR}" = "1" ]; then
        log_warn "Keeping workdir: ${workdir}"
    else
        trap 'rm -rf "${workdir}"' EXIT
    fi

    validate_git_commit "${GHOSTTY_COMMIT}" || {
        log_error "GHOSTTY_COMMIT must be a full 40-character lowercase commit SHA"
        return 1
    }
    log_info "Fetching ghostty @ ${GHOSTTY_COMMIT}..."
    git init -q "${workdir}/ghostty"
    git -C "${workdir}/ghostty" remote add origin "${GHOSTTY_REPO}"
    GIT_TERMINAL_PROMPT=0 git -C "${workdir}/ghostty" fetch --depth 1 origin "${GHOSTTY_COMMIT}"
    git -C "${workdir}/ghostty" checkout -q --detach FETCH_HEAD
    local resolved_ghostty_commit
    resolved_ghostty_commit="$(git -C "${workdir}/ghostty" rev-parse HEAD)"
    if [ "${resolved_ghostty_commit}" != "${GHOSTTY_COMMIT}" ]; then
        log_error "Fetched Ghostty commit does not match the requested commit"
        return 1
    fi

    local patch
    for patch in apple external-io padding selection; do
        log_info "Applying Ghostty patch: ${patch}"
        git -C "${workdir}/ghostty" apply --index --whitespace=error-all \
            "${SCRIPT_DIR}/patches/ghostty/${patch}.patch"
    done

    log_info "Building GhosttyKit.xcframework..."

    local zig_flags=(
        -Demit-lib-vt=false
        # VVTerm ships its own localizations and no Ghostty gettext catalogs.
        -Di18n=false
        -Dapp-runtime=none
        -Demit-xcframework=true
        -Demit-macos-app=false
        -Demit-exe=false
        -Demit-docs=false
        -Demit-webdata=false
        -Demit-helpgen=false
        -Demit-terminfo=true
        -Demit-termcap=false
        -Demit-themes=false
        -Doptimize=ReleaseFast
        -Dstrip
        -Dxcframework-target=universal
    )

    (cd "${workdir}/ghostty" && zig build "${zig_flags[@]}" -p "${workdir}/zig-out")

    local generated_terminfo="${workdir}/zig-out/share/terminfo"
    local bundled_terminfo="${PROJECT_ROOT}/VVTerm/Resources/terminfo"
    if [ ! -f "${generated_terminfo}/ghostty.terminfo" ] || \
       [ ! -f "${generated_terminfo}/67/ghostty" ] || \
       [ ! -f "${generated_terminfo}/78/xterm-ghostty" ]; then
        log_error "Generated Ghostty terminfo resources not found"
        exit 1
    fi

    mkdir -p "${bundled_terminfo}/67" "${bundled_terminfo}/78"
    cp "${generated_terminfo}/ghostty.terminfo" "${bundled_terminfo}/xterm-ghostty.src"
    cp "${generated_terminfo}/67/ghostty" "${bundled_terminfo}/67/ghostty"
    cp "${generated_terminfo}/78/xterm-ghostty" "${bundled_terminfo}/78/xterm-ghostty"
    /bin/bash "${SCRIPT_DIR}/validate_terminfo.sh"

    local xcframework="${workdir}/ghostty/macos/GhosttyKit.xcframework"
    if [ ! -d "${xcframework}" ]; then
        log_error "${xcframework} not found"
        exit 1
    fi

    local macos_lib
    local ios_lib
    local sim_lib
    macos_lib=$(find "${xcframework}" -path "*/macos-*/*ghostty*.a" -type f -print -quit)
    ios_lib=$(find "${xcframework}" -path "*/ios-arm64/*ghostty*.a" -type f -print -quit)
    sim_lib=$(find "${xcframework}" -path "*/ios-arm64-simulator/*ghostty*.a" -type f -print -quit)

    if [ -z "${macos_lib}" ] || [ -z "${ios_lib}" ] || [ -z "${sim_lib}" ]; then
        log_error "Failed to locate Ghostty static libraries inside xcframework"
        exit 1
    fi

    find "${xcframework}" -type f -name '*.h' -exec perl -pi -e 's/[ \t]+$//' {} +

    strip_lib "${macos_lib}"
    strip_lib "${ios_lib}"
    strip_lib "${sim_lib}"

    mkdir -p "${VENDOR_GHOSTTY}"
    rsync -a --delete "${xcframework}/" "${VENDOR_GHOSTTY}/GhosttyKit.xcframework/"
    printf "%s\n" "${resolved_ghostty_commit}" > "${VENDOR_GHOSTTY}/VERSION"
    write_native_artifact_manifest

    log_info "GhosttyKit done"
    log_info "  macOS: $(ls -lh "${macos_lib}" | awk '{print $5}')"
    log_info "  iOS: $(ls -lh "${ios_lib}" | awk '{print $5}')"
    log_info "  iOS Simulator: $(ls -lh "${sim_lib}" | awk '{print $5}')"
)

# ---------- OpenSSH keys / libssh2 / OpenSSL ----------

download_sources() {
    mkdir -p "${BUILD_DIR_SSH}"
    cd "${BUILD_DIR_SSH}"

    log_info "Downloading and verifying OpenSSH ${OPENSSH_VERSION}..."
    download_verified_archive \
        "https://cdn.openbsd.org/pub/OpenBSD/OpenSSH/portable/openssh-${OPENSSH_VERSION}.tar.gz" \
        "openssh-${OPENSSH_VERSION}.tar.gz" \
        "${OPENSSH_SHA256}"
    rm -rf "openssh-${OPENSSH_VERSION}"
    tar xzf "openssh-${OPENSSH_VERSION}.tar.gz"
    patch -d "openssh-${OPENSSH_VERSION}" -p1 -F0 < "${SCRIPT_DIR}/ssh/openssh-keys.patch"

    log_info "Downloading and verifying OpenSSL ${OPENSSL_VERSION}..."
    download_verified_archive \
        "https://github.com/openssl/openssl/releases/download/openssl-${OPENSSL_VERSION}/openssl-${OPENSSL_VERSION}.tar.gz" \
        "openssl-${OPENSSL_VERSION}.tar.gz" \
        "${OPENSSL_SHA256}"
    rm -rf "openssl-${OPENSSL_VERSION}"
    tar xzf "openssl-${OPENSSL_VERSION}.tar.gz"

    log_info "Downloading and verifying libssh2 ${LIBSSH2_VERSION}..."
    download_verified_archive \
        "https://codeload.github.com/libssh2/libssh2/tar.gz/${LIBSSH2_VERSION}" \
        "libssh2-${LIBSSH2_VERSION}.tar.gz" \
        "${LIBSSH2_SHA256}"
    rm -rf "libssh2-${LIBSSH2_VERSION}"
    tar xzf "libssh2-${LIBSSH2_VERSION}.tar.gz"
}

build_openssl_macos() {
    log_info "Building OpenSSL for macOS arm64..."
    cd "${BUILD_DIR_SSH}/openssl-${OPENSSL_VERSION}"

    make clean 2>/dev/null || true

    local mac_sdk
    mac_sdk=$(xcrun --sdk macosx --show-sdk-path)
    export MACOSX_DEPLOYMENT_TARGET="${MACOS_DEPLOYMENT_TARGET}"
    export CC="$(xcrun --sdk macosx -f clang) -isysroot ${mac_sdk} -mmacosx-version-min=${MACOS_DEPLOYMENT_TARGET}"

    ./Configure darwin64-arm64-cc \
        --prefix="${BUILD_DIR_SSH}/openssl-macos" \
        no-shared \
        no-tests no-apps

    make -j"$(sysctl -n hw.ncpu)"
    make install_sw

    unset MACOSX_DEPLOYMENT_TARGET CC
}

build_openssl_ios() {
    log_info "Building OpenSSL for iOS arm64..."
    cd "${BUILD_DIR_SSH}/openssl-${OPENSSL_VERSION}"

    make clean 2>/dev/null || true

    local ios_sdk
    ios_sdk=$(xcrun --sdk iphoneos --show-sdk-path)
    export CROSS_TOP="$(xcrun --sdk iphoneos --show-sdk-platform-path)/Developer"
    export CROSS_SDK="iPhoneOS.sdk"
    export CC="$(xcrun --sdk iphoneos -f clang) -isysroot ${ios_sdk} -miphoneos-version-min=${IOS_DEPLOYMENT_TARGET}"

    ./Configure ios64-xcrun \
        --prefix="${BUILD_DIR_SSH}/openssl-ios" \
        -miphoneos-version-min=${IOS_DEPLOYMENT_TARGET} \
        no-shared \
        no-tests \
        no-apps

    make -j"$(sysctl -n hw.ncpu)" build_libs
    make install_sw

    unset CROSS_TOP CROSS_SDK CC
}

build_openssl_simulator() {
    log_info "Building OpenSSL for iOS Simulator arm64..."
    cd "${BUILD_DIR_SSH}/openssl-${OPENSSL_VERSION}"

    make clean 2>/dev/null || true

    local sim_sdk
    sim_sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
    export CROSS_TOP="$(xcrun --sdk iphonesimulator --show-sdk-platform-path)/Developer"
    export CROSS_SDK="iPhoneSimulator.sdk"
    export CC="$(xcrun --sdk iphonesimulator -f clang) -isysroot ${sim_sdk} -arch arm64 -mios-simulator-version-min=${IOS_DEPLOYMENT_TARGET}"

    ./Configure iossimulator-xcrun \
        --prefix="${BUILD_DIR_SSH}/openssl-simulator" \
        -mios-simulator-version-min=${IOS_DEPLOYMENT_TARGET} \
        no-shared \
        no-tests \
        no-apps

    make -j"$(sysctl -n hw.ncpu)" build_libs
    make install_sw

    unset CROSS_TOP CROSS_SDK CC
}

build_libssh2_macos() {
    log_info "Building libssh2 for macOS arm64..."
    cd "${BUILD_DIR_SSH}/libssh2-${LIBSSH2_VERSION}"

    rm -rf build-macos
    mkdir -p build-macos && cd build-macos

    cmake .. \
        -Wno-dev \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
        -DCMAKE_OSX_ARCHITECTURES=arm64 \
        -DCMAKE_OSX_DEPLOYMENT_TARGET=${MACOS_DEPLOYMENT_TARGET} \
        -DCMAKE_INSTALL_PREFIX="${VENDOR_SSH}/macos" \
        -DOPENSSL_ROOT_DIR="${BUILD_DIR_SSH}/openssl-macos" \
        -DCMAKE_C_FLAGS="-DLIBSSH2_KEX_SHA1_ENABLE" \
        -DCMAKE_BUILD_TYPE=Release \
        -DLIBSSH2_USE_PKGCONFIG=OFF \
        -DLIBSSH2_BUILD_DOCS=OFF \
        -DBUILD_SHARED_LIBS=OFF \
        -DBUILD_EXAMPLES=OFF \
        -DBUILD_TESTING=OFF

    make -j"$(sysctl -n hw.ncpu)"
    make install

    cp "${BUILD_DIR_SSH}/openssl-macos/lib/libssl.a" "${VENDOR_SSH}/macos/lib/"
    cp "${BUILD_DIR_SSH}/openssl-macos/lib/libcrypto.a" "${VENDOR_SSH}/macos/lib/"
}

build_libssh2_ios() {
    log_info "Building libssh2 for iOS arm64..."
    cd "${BUILD_DIR_SSH}/libssh2-${LIBSSH2_VERSION}"

    rm -rf build-ios
    mkdir -p build-ios && cd build-ios

    local ios_sdk
    ios_sdk=$(xcrun --sdk iphoneos --show-sdk-path)

    cmake .. \
        -Wno-dev \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
        -DCMAKE_SYSTEM_NAME=iOS \
        -DCMAKE_OSX_SYSROOT="${ios_sdk}" \
        -DCMAKE_OSX_ARCHITECTURES=arm64 \
        -DCMAKE_OSX_DEPLOYMENT_TARGET=${IOS_DEPLOYMENT_TARGET} \
        -DCMAKE_INSTALL_PREFIX="${VENDOR_SSH}/ios" \
        -DOPENSSL_ROOT_DIR="${BUILD_DIR_SSH}/openssl-ios" \
        -DOPENSSL_INCLUDE_DIR="${BUILD_DIR_SSH}/openssl-ios/include" \
        -DOPENSSL_CRYPTO_LIBRARY="${BUILD_DIR_SSH}/openssl-ios/lib/libcrypto.a" \
        -DOPENSSL_SSL_LIBRARY="${BUILD_DIR_SSH}/openssl-ios/lib/libssl.a" \
        -DCMAKE_C_FLAGS="-DLIBSSH2_KEX_SHA1_ENABLE" \
        -DCMAKE_BUILD_TYPE=Release \
        -DLIBSSH2_USE_PKGCONFIG=OFF \
        -DLIBSSH2_BUILD_DOCS=OFF \
        -DBUILD_SHARED_LIBS=OFF \
        -DBUILD_EXAMPLES=OFF \
        -DBUILD_TESTING=OFF

    make -j"$(sysctl -n hw.ncpu)"
    make install

    cp "${BUILD_DIR_SSH}/openssl-ios/lib/libssl.a" "${VENDOR_SSH}/ios/lib/"
    cp "${BUILD_DIR_SSH}/openssl-ios/lib/libcrypto.a" "${VENDOR_SSH}/ios/lib/"
}

build_libssh2_simulator() {
    log_info "Building libssh2 for iOS Simulator arm64..."
    cd "${BUILD_DIR_SSH}/libssh2-${LIBSSH2_VERSION}"

    rm -rf build-simulator
    mkdir -p build-simulator && cd build-simulator

    local sim_sdk
    sim_sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)

    cmake .. \
        -Wno-dev \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
        -DCMAKE_SYSTEM_NAME=iOS \
        -DCMAKE_OSX_SYSROOT="${sim_sdk}" \
        -DCMAKE_OSX_ARCHITECTURES=arm64 \
        -DCMAKE_OSX_DEPLOYMENT_TARGET=${IOS_DEPLOYMENT_TARGET} \
        -DCMAKE_INSTALL_PREFIX="${VENDOR_SSH}/ios-simulator" \
        -DOPENSSL_ROOT_DIR="${BUILD_DIR_SSH}/openssl-simulator" \
        -DOPENSSL_INCLUDE_DIR="${BUILD_DIR_SSH}/openssl-simulator/include" \
        -DOPENSSL_CRYPTO_LIBRARY="${BUILD_DIR_SSH}/openssl-simulator/lib/libcrypto.a" \
        -DOPENSSL_SSL_LIBRARY="${BUILD_DIR_SSH}/openssl-simulator/lib/libssl.a" \
        -DCMAKE_C_FLAGS="-DLIBSSH2_KEX_SHA1_ENABLE" \
        -DCMAKE_BUILD_TYPE=Release \
        -DLIBSSH2_USE_PKGCONFIG=OFF \
        -DLIBSSH2_BUILD_DOCS=OFF \
        -DBUILD_SHARED_LIBS=OFF \
        -DBUILD_EXAMPLES=OFF \
        -DBUILD_TESTING=OFF

    make -j"$(sysctl -n hw.ncpu)"
    make install

    cp "${BUILD_DIR_SSH}/openssl-simulator/lib/libssl.a" "${VENDOR_SSH}/ios-simulator/lib/"
    cp "${BUILD_DIR_SSH}/openssl-simulator/lib/libcrypto.a" "${VENDOR_SSH}/ios-simulator/lib/"
}

build_ssh_keys() {
    local platform="$1" sdk="$2" target="$3" build="$4"
    local source="${BUILD_DIR_SSH}/openssh-${OPENSSH_VERSION}"
    local output="${VENDOR_SSH}/$platform/lib/libvvsshkeys.a"
    local units=(
        sshkey sshbuf sshbuf-getput-basic sshbuf-getput-crypto sshbuf-misc
        ssherr ssherr-libcrypto ssh-rsa ssh-ecdsa ssh-ed25519 ssh-mldsa-eddsa
        libcrux-mlkem-mldsa ed25519-openssl digest-openssl cipher
        cipher-chachapoly-libcrypto poly1305 match xmalloc
        openbsd-compat/bcrypt_pbkdf openbsd-compat/blowfish openbsd-compat/explicit_bzero
        openbsd-compat/freezero openbsd-compat/recallocarray
        openbsd-compat/reallocarray openbsd-compat/base64 openbsd-compat/sha2
    )
    local flags=(
        -target "$target" -Os -fvisibility=hidden -fno-strict-aliasing
        -fstack-protector-strong -ftrivial-auto-var-init=zero -fno-builtin-memset
        # libssh2 has different implementations with the same symbol names.
        -Dchachapoly_crypt=vvopenssh_chachapoly_crypt
        -Dchachapoly_get_length=vvopenssh_chachapoly_get_length
        -Dpoly1305_auth=vvopenssh_poly1305_auth
        -DOPENSSL_API_COMPAT=0x10100000L -I"$source"
        -I"${BUILD_DIR_SSH}/openssl-$build/include" -I"${VENDOR_SSH}/$platform/include"
    )
    log_info "Building OpenSSH keys for $platform..."
    mkdir -p "$source/$build-keys"
    cd "$source/$build-keys"
    local unit objects=()
    for unit in "${units[@]}"; do
        objects+=("${unit##*/}.o")
        xcrun --sdk "$sdk" clang "${flags[@]}" -Wno-pointer-sign -Dssh_signal=signal -c "$source/$unit.c"
    done
    xcrun --sdk "$sdk" clang "${flags[@]}" -Wall -Werror -c "${SCRIPT_DIR}/ssh/VVSSHKeys.c"
    xcrun libtool -static -o "$output" VVSSHKeys.o "${objects[@]}"
    verify_ssh_symbols "$platform"
}

build_ssh_key_bridges() {
    cd "${BUILD_DIR_SSH}/openssh-${OPENSSH_VERSION}"
    # The key code uses the same arm64 Darwin ABI on all three targets.
    # Disable login accounting headers absent from the iOS SDK.
    CC=clang CFLAGS="-target arm64-apple-macos${MACOS_DEPLOYMENT_TARGET} -Os" \
        CPPFLAGS="-I${BUILD_DIR_SSH}/openssl-macos/include" \
        LDFLAGS="-L${VENDOR_SSH}/macos/lib" \
        ./configure --disable-security-key --disable-pkcs11 --without-zlib
    echo '#undef HAVE_UTMP_H' >> config.h
    build_ssh_keys macos macosx "arm64-apple-macos${MACOS_DEPLOYMENT_TARGET}" macos
    build_ssh_keys ios iphoneos "arm64-apple-ios${IOS_DEPLOYMENT_TARGET}" ios
    build_ssh_keys ios-simulator iphonesimulator "arm64-apple-ios${IOS_DEPLOYMENT_TARGET}-simulator" simulator
}

create_modulemap() {
    log_info "Writing libssh2 module map..."

    rsync -a --delete "${VENDOR_SSH}/macos/include/" "${VENDOR_SSH}/include/"

    cat > "${VENDOR_SSH}/module.modulemap" << 'EOF_MODULE'
module libssh2 {
    header "include/libssh2.h"
    header "include/libssh2_sftp.h"
    header "include/libssh2_publickey.h"
    link "ssh2"
    link "ssl"
    link "crypto"
    export *
}
EOF_MODULE
}

build_ssh() {
    log_section "OpenSSH keys + libssh2 + OpenSSL"
    download_sources
    build_openssl_macos
    build_libssh2_macos
    build_openssl_ios
    build_libssh2_ios
    build_openssl_simulator
    build_libssh2_simulator
    build_ssh_key_bridges
    create_modulemap
    write_native_artifact_manifest

    log_info "libssh2 done"
    log_info "  macOS: $(ls -lh "${VENDOR_SSH}/macos/lib/libssh2.a" | awk '{print $5}')"
    log_info "  iOS: $(ls -lh "${VENDOR_SSH}/ios/lib/libssh2.a" | awk '{print $5}')"
    log_info "  iOS Simulator: $(ls -lh "${VENDOR_SSH}/ios-simulator/lib/libssh2.a" | awk '{print $5}')"
}

clean() {
    log_section "Clean"
    rm -rf "${PROJECT_ROOT}/.build"
    rm -rf "${VENDOR_GHOSTTY}"
    rm -rf "${VENDOR_SSH}"
    log_info "Clean complete"
}

main() {
    local command="${1:-all}"

    case "${command}" in
        all)
            check_deps_ghostty
            check_deps_ssh
            build_ghosttykit
            build_ssh
            ;;
        ghostty)
            check_deps_ghostty
            build_ghosttykit
            ;;
        ssh)
            check_deps_ssh
            build_ssh
            ;;
        verify)
            require_cmd shasum
            verify_native_sources
            ;;
        clean)
            clean
            ;;
        help|--help|-h)
            print_usage
            ;;
        *)
            log_error "Unknown command: ${command}"
            print_usage
            return 1
            ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
