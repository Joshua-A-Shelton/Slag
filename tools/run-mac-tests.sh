#!/bin/bash
# Runs Slag's tests on a Mac and packs the results into one zip on the
# Desktop, to send back. Hosted CI can't run the Metal backend (ADR 0073,
# "Hosted runners"), so this is how the GPU tests and samples run on real
# Apple silicon.
#
# First time, in Terminal:
#   git clone -b metal https://github.com/Joshua-A-Shelton/Slag.git
#   cd Slag
#   tools/run-mac-tests.sh
#
# After that, run tools/run-mac-tests.sh from the Slag folder each time. It
# pulls the latest commits itself. Sample windows open and close on their
# own during the run: leave the Mac logged in and don't close them.
#
# Needs: macOS 26 on Apple silicon, Xcode 26, and Homebrew (for CMake and
# Ninja) or those two on PATH. Slang is downloaded, pinned and checked, into
# build/mac-tools/.
#
# Options:
#   --debug-only    skip the release build
#   --no-update     test the checkout as it is, without pulling
#
# Written for the bash 3.2 that macOS ships.

set -u

presets="debug release"
update=1
for argument in "$@"; do
    case "$argument" in
    --debug-only) presets="debug" ;;
    --no-update) update=0 ;;
    *)
        echo "unknown option: $argument" >&2
        exit 2
        ;;
    esac
done

fail() {
    echo "" >&2
    echo "error: $*" >&2
    exit 1
}

say() {
    echo ""
    echo "==> $*"
}

repo="$(cd "$(dirname "$0")/.." && pwd)" || fail "can't find the Slag folder"
cd "$repo" || fail "can't enter $repo"
[ -f CMakePresets.json ] && [ -e .git ] || fail "$repo isn't a Slag checkout"

# --- Machine checks --------------------------------------------------------

[ "$(uname -s)" = Darwin ] || fail "this script is for macOS"
[ "$(uname -m)" = arm64 ] || fail "Slag's Metal backend needs Apple silicon (this Mac is $(uname -m))"
macos_major="$(sw_vers -productVersion | cut -d. -f1)"
[ "$macos_major" -ge 26 ] || fail "macOS 26 or later is needed (this Mac has $(sw_vers -productVersion))"

# --- Update ----------------------------------------------------------------

if [ "$update" = 1 ]; then
    say "Getting the latest commits"
    if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
        fail "the Slag folder has local changes; undo them (git checkout .) or run with --no-update"
    fi
    before="$(git rev-parse HEAD)"
    git pull --ff-only || fail "git pull failed"
    if [ "$(git rev-parse HEAD)" != "$before" ]; then
        # The script itself may have changed: run the new one.
        exec "$repo/tools/run-mac-tests.sh" --no-update "$@"
    fi
fi
commit="$(git rev-parse --short HEAD)"

# --- Tools -----------------------------------------------------------------

say "Checking tools"
if ! xcrun -sdk macosx metal --version >/dev/null 2>&1; then
    xcode-select -p >/dev/null 2>&1 || fail "Xcode isn't installed: install Xcode 26 from the App Store, open it once, then rerun"
    echo "Downloading Xcode's Metal toolchain (one time)"
    xcodebuild -downloadComponent MetalToolchain || fail "couldn't download the Metal toolchain"
    xcrun -sdk macosx metal --version >/dev/null 2>&1 ||
        fail "the Metal compiler still doesn't run; check that Xcode 26 is selected (sudo xcode-select -s /Applications/Xcode.app)"
fi

for tool in cmake ninja; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        command -v brew >/dev/null 2>&1 || fail "$tool isn't installed; install Homebrew (https://brew.sh), then rerun"
        echo "Installing $tool with Homebrew (one time)"
        brew install "$tool" || fail "brew install $tool failed"
    fi
done

# Slang: the version CI uses, from .github/workflows/ci.yml.
slang_version="$(sed -n 's/^ *SLANG_VERSION: *//p' .github/workflows/ci.yml | head -n 1)"
slang_sha256="$(sed -n 's/^ *SLANG_MACOS_SHA256: *//p' .github/workflows/ci.yml | head -n 1)"
[ -n "$slang_version" ] && [ -n "$slang_sha256" ] || fail "can't read the Slang version from .github/workflows/ci.yml"
slang_dir="$repo/build/mac-tools/slang-$slang_version"
if [ ! -x "$slang_dir/bin/slangc" ]; then
    echo "Downloading Slang $slang_version (one time)"
    mkdir -p "$repo/build/mac-tools" || fail "can't create build/mac-tools"
    archive="$repo/build/mac-tools/slang-$slang_version.tar.gz"
    curl -fsSL -o "$archive" \
        "https://github.com/shader-slang/slang/releases/download/v$slang_version/slang-$slang_version-macos-aarch64.tar.gz" ||
        fail "couldn't download Slang"
    echo "$slang_sha256  $archive" | shasum -a 256 -c - >/dev/null || fail "the Slang download doesn't match its checksum"
    rm -rf "$slang_dir.partial" && mkdir -p "$slang_dir.partial" || fail "can't unpack Slang"
    tar -xzf "$archive" -C "$slang_dir.partial" || fail "can't unpack Slang"
    rm -rf "$slang_dir" && mv "$slang_dir.partial" "$slang_dir" && rm -f "$archive"
fi
export PATH="$slang_dir/bin:$PATH"

# --- Results folder --------------------------------------------------------

stamp="$(date +%Y-%m-%d)"
name="slag-mac-results-$stamp-$commit"
results="$repo/build/mac-results/$name"
rm -rf "$results" && mkdir -p "$results" || fail "can't create $results"
start_marker="$results/.start"
touch "$start_marker"

{
    echo "commit: $(git rev-parse HEAD) ($(git rev-parse --abbrev-ref HEAD))"
    echo "date: $(date)"
    echo ""
    sw_vers
    echo "chip: $(sysctl -n machdep.cpu.brand_string)"
    echo "memory: $(($(sysctl -n hw.memsize) / 1073741824)) GB"
    echo ""
    xcodebuild -version
    xcrun -sdk macosx metal --version 2>&1 | head -n 1
    slangc -version 2>&1 | head -n 1
    cmake --version | head -n 1
    echo "ninja $(ninja --version)"
    echo ""
    system_profiler SPDisplaysDataType 2>/dev/null
} >"$results/system.txt" 2>&1

# --- Build and test --------------------------------------------------------

summary=""
for preset in $presets; do
    say "Building $preset (this takes a while)"
    log="$results/$preset-build.log"
    if cmake --preset "$preset" >"$log" 2>&1 && cmake --build --preset "$preset" >>"$log" 2>&1; then
        say "Testing $preset (sample windows will open and close)"
        ctest --preset "$preset" --timeout 600 --output-junit "$results/$preset-tests.xml" >"$results/$preset-tests.log" 2>&1
        status=$?
        cp "build/$preset/Testing/Temporary/LastTest.log" "$results/$preset-LastTest.log" 2>/dev/null
        line="$(grep -E 'tests passed' "$results/$preset-tests.log" | tail -n 1)"
        [ -n "$line" ] || line="ctest exited with $status"
        failed="$(sed -n '/The following tests FAILED/,$p' "$results/$preset-tests.log" | sed '1d; /^Errors while running/d')"
        summary="$summary$preset: $line
"
        [ -z "$failed" ] || summary="$summary$failed
"
    else
        summary="${summary}$preset: BUILD FAILED (see $preset-build.log)
"
        tail -n 30 "$log"
    fi
done

# Images from failed image checks (tests/backend/ImageCheck.h).
mkdir -p "$results/images"
find tests/golden -name '*.actual.rgba' -newer "$start_marker" -exec cp {} "$results/images/" \; 2>/dev/null
rmdir "$results/images" 2>/dev/null

# Crash reports written during the run.
mkdir -p "$results/crashes"
find "$HOME/Library/Logs/DiagnosticReports" -newer "$start_marker" \
    \( -name 'slag_*' -o -name 'triangle*' -o -name 'textured_quad*' -o -name 'compute*' \
    -o -name 'bindless*' -o -name 'multi_queue*' -o -name 'render_graph*' \) \
    -exec cp {} "$results/crashes/" \; 2>/dev/null
rmdir "$results/crashes" 2>/dev/null

printf "%s" "$summary" >"$results/summary.txt"
rm -f "$start_marker"

# --- Pack ------------------------------------------------------------------

zip="$HOME/Desktop/$name.zip"
rm -f "$zip"
ditto -c -k --keepParent "$results" "$zip" || fail "couldn't create $zip"

say "Done"
printf "%s" "$summary"
echo ""
echo "Please send this file back: $zip"
