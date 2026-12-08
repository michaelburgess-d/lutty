# Source from a Bash script. Lock once per script before building, testing, or
# consuming build products. Descriptor 9 keeps the lock until the script exits.
lutty_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
lutty_clt=/Library/Developer/CommandLineTools
lutty_testing_plugins="$lutty_clt/usr/lib/swift/host/plugins/testing"
# Plan 132 (Tier 1): scale build parallelism to Apple Silicon core count (10 on >=12-core Macs, 4 on <=8-core Macs)
# while staying deterministic across build.sh / test.sh / build-app.sh so SwiftPM flags never churn.
if [[ -z ${LUTTY_BUILD_JOBS:-} ]]; then
    _lutty_ncpu=$(/usr/sbin/sysctl -n hw.ncpu 2>/dev/null || echo 8)
    if [[ "$_lutty_ncpu" -ge 12 ]]; then
        LUTTY_BUILD_JOBS=10
    else
        LUTTY_BUILD_JOBS=4
    fi
    unset _lutty_ncpu
fi
lutty_swift_flags=(--jobs "$LUTTY_BUILD_JOBS" -Xswiftc -plugin-path -Xswiftc "$lutty_testing_plugins")
lutty_release_compiler='swiftlang-6.4.2.1.9 clang-2100.4.1.1'
lutty_release_sdk_build=26B118
# Native SwiftPM supports per-target `-no-whole-module-optimization -incremental` in release (eliminating
# Swift Build's single-core WMO stalls and enabling 2-5s incremental release builds) plus `-debug-info-format none`.
lutty_release_build_args=(--build-system native -c release --arch arm64 -debug-info-format none)

# Preserve an existing native debug build tree when the caller did not set
# LUTTY_NATIVE_DEBUG explicitly, so helper scripts (test_cli.py, cli_unify.py,
# media_versions.py, etc.) stay on the same backend instead of triggering a
# full Swift Build rebuild. Explicit LUTTY_NATIVE_DEBUG=0 or 1 always wins.
if [[ -z ${LUTTY_NATIVE_DEBUG+x} ]]; then
    _lutty_debug_backend_marker="$lutty_root/.build/.buildSystem_debug"
    if [[ -f $_lutty_debug_backend_marker && -r $_lutty_debug_backend_marker ]]; then
        _lutty_debug_backend=''
        read -r _lutty_debug_backend < "$_lutty_debug_backend_marker" || true
        if [[ $_lutty_debug_backend == native ]]; then
            LUTTY_NATIVE_DEBUG=1
        fi
    fi
    unset _lutty_debug_backend_marker _lutty_debug_backend
fi

lutty_lock_build() {
    # Keep the lock outside .build so SwiftPM clean cannot unlink a held lock.
    mkdir -p "$lutty_root/.swiftpm"
    exec 9>>"$lutty_root/.swiftpm/lutty-build.lock"
    /usr/bin/python3 -I - <<'PY'
import fcntl
import sys

try:
    fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    print("Waiting for Lutty's worktree build lock…", file=sys.stderr, flush=True)
    fcntl.flock(9, fcntl.LOCK_EX)
PY
}

# Arguments after the Swift subcommand select the target, configuration or
# test filter. Keep compiler, job and build directory options in this file.
lutty_swift() (
    cd "$lutty_root"
    unset SWIFTPM_BUILD_DIR
    local args=("$@")
    local configuration=debug
    local index
    for ((index = 1; index < ${#args[@]}; index++)); do
        case "${args[index]}" in
            -c|--configuration) configuration=${args[index+1]-} ;;
            -c=*|--configuration=*) configuration=${args[index]#*=} ;;
            -crelease) configuration=release ;;
        esac
    done

    if [[ ${LUTTY_NATIVE_DEBUG:-0} == 1 && $configuration == debug &&
          ( $1 == build || $1 == test ) ]]; then
        # CLT 27 Swift Build can change toolchain aliases between identical
        # requests. The deprecated native backend is an opt-in until CLT
        # ships the upstream fix (swift-build da7d609).
        local frameworks="$lutty_clt/Library/Developer/Frameworks"
        if [[ $(/usr/bin/xcrun --find swift) != "$lutty_clt/usr/bin/swift" ||
              ! -d "$frameworks/Testing.framework" ]]; then
            printf '%s\n' 'LUTTY_NATIVE_DEBUG=1 requires the Command Line Tools with Testing.framework.' >&2
            return 1
        fi
        lutty_swift_flags+=(--build-system native -Xswiftc -F -Xswiftc "$frameworks"
                            -Xlinker -rpath -Xlinker "$frameworks")
        # Native SwiftPM links all test targets into LuttyPackageTests.
        for ((index = 1; index + 1 < ${#args[@]}; index++)); do
            case "$1:${args[index]}:${args[index+1]}" in
                build:--target:Lutty*Tests)
                    args[index]=--product
                    args[index+1]=LuttyPackageTests
                    ;;
                test:--test-product:Lutty*Tests)
                    args[index+1]=LuttyPackageTests
                    ;;
            esac
        done
    fi
    # Swift Build adds $(PLATFORM_DIR)/Developer/Library/Frameworks and $(PLATFORM_DIR)/Developer/usr/lib to
    # every link. The Command Line Tools have no platform directory (`xcrun --show-sdk-platform-path` fails), so
    # ld warns on every product that the two paths are missing. They are not Lutty's flags and the package cannot
    # remove them, so only those two lines are dropped from stderr. Other output and the exit status pass through.
    exec 3>&1
    command /usr/bin/xcrun swift "$1" "${lutty_swift_flags[@]}" "${args[@]:1}" 2>&1 1>&3 3>&- |
        lutty_drop_missing_platform_paths >&2 3>&-
    return "${PIPESTATUS[0]}"
)

lutty_drop_missing_platform_paths() {
    /usr/bin/sed -l -E "\#ld: warning: search path '$lutty_clt/Developer/(Library/Frameworks|usr/lib)' not found\$#d"
}

lutty_pin_release_toolchain() {
    # Pin the CLT compiler and SDK that produce the release builds.
    export DEVELOPER_DIR="$lutty_clt"
    unset TOOLCHAINS SDKROOT MACOSX_DEPLOYMENT_TARGET SWIFT_EXEC SWIFT_EXEC_MANIFEST CC CXX
    unset SWIFT_DRIVER_SWIFT_FRONTEND_EXEC SWIFTPM_CUSTOM_BIN_DIR SWIFTPM_SDKROOT_MACOSX
    local compiler_version sdk_build
    compiler_version=$(/usr/bin/xcrun swift --version 2>&1) || {
        printf '%s\n' "$compiler_version" >&2
        return 1
    }
    sdk_build=$(/usr/bin/xcrun --sdk macosx --show-sdk-build-version) || return
    if [[ "$compiler_version" != *"($lutty_release_compiler)"* ||
          "$sdk_build" != "$lutty_release_sdk_build" ]]; then
        printf '%s\n' 'Lutty release builds require CLT 27.2 (Swift 6.4.2.1.9, macOS SDK build 26B118).' \
            "$compiler_version" "Selected SDK build: $sdk_build" >&2
        return 1
    fi
}
