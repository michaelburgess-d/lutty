# Source from a Bash script. Lock once per script before building, testing, or
# consuming build products. Descriptor 9 keeps the lock until the script exits.
lutty_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
lutty_clt=/Library/Developer/CommandLineTools
lutty_testing_plugins="$lutty_clt/usr/lib/swift/host/plugins/testing"
lutty_swift_flags=(--jobs 4 -Xswiftc -plugin-path -Xswiftc "$lutty_testing_plugins")
lutty_release_compiler='swiftlang-6.4.0.34.1 clang-2100.3.34.1'
lutty_release_sdk_build=26A425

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
    command /usr/bin/xcrun swift "$1" "${lutty_swift_flags[@]}" "${@:2}"
)

lutty_pin_release_toolchain() {
    # Pin the CLT compiler and SDK that produce the validated universal build.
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
        printf '%s\n' 'Lutty release builds require CLT 27.0 (Swift 6.4.0.34.1, macOS SDK build 26A425).' \
            "$compiler_version" "Selected SDK build: $sdk_build" >&2
        return 1
    fi
}
