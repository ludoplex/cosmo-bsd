#!/usr/bin/env bash
# =============================================================================
# test-helpers.sh — Common test infrastructure for cosmo-bsd tests
# =============================================================================
# Source this from any test script to get logging, timing, and result tracking.
#
# Usage:
#   SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
#   source "${SCRIPT_DIR}/lib/test-helpers.sh"
# =============================================================================

set -euo pipefail

# ---------------------------------------------------------------------------
# Paths
# ---------------------------------------------------------------------------

# Project root (relative to scripts/)
PROJECT_ROOT="${PROJECT_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
BUILD_DIR="${BUILD_DIR:-${PROJECT_ROOT}/build}"
IMAGE_DIR="${IMAGE_DIR:-${BUILD_DIR}/image}"
TEST_RESULTS_DIR="${TEST_RESULTS_DIR:-${BUILD_DIR}/test-results}"
SCRIPTS_DIR="${SCRIPTS_DIR:-${PROJECT_ROOT}/scripts}"
TESTS_DIR="${TESTS_DIR:-${PROJECT_ROOT}/tests}"

# Default artifacts
ISO_FILE="${ISO_FILE:-${IMAGE_DIR}/cosmo-bsd.iso}"
RAW_FILE="${RAW_FILE:-${IMAGE_DIR}/cosmo-bsd.img}"

# Ensure test results directory exists
mkdir -p "$TEST_RESULTS_DIR"

# ---------------------------------------------------------------------------
# Source sub-libraries
# ---------------------------------------------------------------------------

source "${SCRIPTS_DIR}/lib/tap-output.sh"
source "${SCRIPTS_DIR}/lib/qemu-helpers.sh"

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------

# Test name (set by each test script)
TEST_NAME="${TEST_NAME:-unknown}"

# QEMU defaults
QEMU_MEMORY="${QEMU_MEMORY:-1024}"
QEMU_CPUS="${QEMU_CPUS:-2}"

# Timeouts (seconds)
BOOT_TIMEOUT="${BOOT_TIMEOUT:-120}"
SSH_TIMEOUT="${SSH_TIMEOUT:-60}"
TEST_TIMEOUT="${TEST_TIMEOUT:-600}"

# Verbosity
VERBOSE="${VERBOSE:-0}"

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------

parse_common_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --memory)
                QEMU_MEMORY="$2"
                shift 2
                ;;
            --cpus)
                QEMU_CPUS="$2"
                shift 2
                ;;
            --timeout)
                BOOT_TIMEOUT="$2"
                shift 2
                ;;
            --iso)
                ISO_FILE="$2"
                shift 2
                ;;
            --raw)
                RAW_FILE="$2"
                shift 2
                ;;
            --verbose|-v)
                VERBOSE=1
                shift
                ;;
            --display)
                # Override QEMU display (for debugging)
                QEMU_DISPLAY="$2"
                shift 2
                ;;
            --pause-on-fail)
                PAUSE_ON_FAIL=1
                shift
                ;;
            --help|-h)
                echo "Usage: $0 [options]"
                echo ""
                echo "Options:"
                echo "  --memory MB       QEMU RAM (default: $QEMU_MEMORY)"
                echo "  --cpus N          QEMU CPUs (default: $QEMU_CPUS)"
                echo "  --timeout SECS    Boot timeout (default: $BOOT_TIMEOUT)"
                echo "  --iso PATH        ISO image path"
                echo "  --raw PATH        Raw disk image path"
                echo "  --verbose/-v      Verbose output"
                echo "  --display TYPE    QEMU display (sdl, gtk, none)"
                echo "  --pause-on-fail   Drop to shell on failure"
                echo "  --help/-h         This message"
                exit 0
                ;;
            *)
                echo "Unknown option: $1" >&2
                exit 1
                ;;
        esac
    done
}

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------

log_info() {
    echo "[INFO] $*" >&2
}

log_warn() {
    echo "[WARN] $*" >&2
}

log_error() {
    echo "[ERROR] $*" >&2
}

log_debug() {
    if [[ "$VERBOSE" == "1" ]]; then
        echo "[DEBUG] $*" >&2
    fi
}

# ---------------------------------------------------------------------------
# Timing
# ---------------------------------------------------------------------------

_TIMER_START=""

timer_start() {
    _TIMER_START=$(date +%s)
}

timer_elapsed() {
    local now=$(date +%s)
    echo $(( now - _TIMER_START ))
}

timer_report() {
    local label="$1"
    local elapsed=$(timer_elapsed)
    log_info "$label completed in ${elapsed}s"
}

# ---------------------------------------------------------------------------
# Precondition checks
# ---------------------------------------------------------------------------

require_qemu() {
    if ! command -v "$QEMU_BIN" &>/dev/null; then
        log_error "QEMU not found: $QEMU_BIN"
        log_error "Install with: sudo apt-get install qemu-system-x86"
        exit 1
    fi
}

require_image() {
    local type="${1:-iso}"
    if [[ "$type" == "iso" ]]; then
        if [[ ! -f "$ISO_FILE" ]]; then
            log_error "ISO image not found: $ISO_FILE"
            log_error "Run 'make image' first"
            exit 1
        fi
    elif [[ "$type" == "raw" ]]; then
        if [[ ! -f "$RAW_FILE" ]]; then
            log_error "Raw image not found: $RAW_FILE"
            log_error "Run 'make image' first"
            exit 1
        fi
    fi
}

require_tools() {
    local tools=("$@")
    for tool in "${tools[@]}"; do
        if ! command -v "$tool" &>/dev/null; then
            log_error "Required tool not found: $tool"
            exit 1
        fi
    done
}

# ---------------------------------------------------------------------------
# Test execution with timeout
# ---------------------------------------------------------------------------

# Run a function with a wall-clock timeout
# Args: $1=timeout_seconds $2=function_name [args...]
run_with_timeout() {
    local timeout="$1"
    shift

    # Run in background and wait
    "$@" &
    local pid=$!

    # Monitor timeout
    (
        sleep "$timeout"
        if kill -0 "$pid" 2>/dev/null; then
            log_error "TIMEOUT: '$*' exceeded ${timeout}s"
            kill -TERM "$pid" 2>/dev/null
            sleep 2
            kill -9 "$pid" 2>/dev/null
        fi
    ) &
    local watchdog=$!

    wait "$pid" 2>/dev/null
    local rc=$?

    kill "$watchdog" 2>/dev/null
    wait "$watchdog" 2>/dev/null

    return $rc
}
