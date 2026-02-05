#!/usr/bin/env bash
# ============================================================================
# fetch-kernel.sh — Download or build FreeBSD kernel for cosmo-bsd
# ============================================================================
# Downloads a pre-built FreeBSD kernel from the official mirrors and strips
# it for use in the cosmo-bsd image. Optionally builds a custom kernel
# from source for minimal size and APE-specific tweaks.
#
# Arguments:
#   $1 — FREEBSD_MIRROR (base URL)
#   $2 — FREEBSD_RELEASE (e.g., "14.2-RELEASE")
#   $3 — FREEBSD_ARCH (e.g., "amd64")
#   $4 — KERNEL_DIR (output directory)
#   $5 — KERNEL_CONF (custom kernel config, optional)
#   $6 — VERBOSE (0 or 1)
# ============================================================================

set -euo pipefail

FREEBSD_MIRROR="${1:-https://download.freebsd.org/releases/amd64/14.2-RELEASE}"
FREEBSD_RELEASE="${2:-14.2-RELEASE}"
FREEBSD_ARCH="${3:-amd64}"
KERNEL_DIR="${4:-build/kernel}"
KERNEL_CONF="${5:-}"
VERBOSE="${6:-0}"

STAGING_DIR="$(dirname "$KERNEL_DIR")/staging"
KERNEL_CACHE="${STAGING_DIR}/kernel.txz"

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
log()  { echo "[kernel] $*"; }
vlog() { [[ "$VERBOSE" == "1" ]] && echo "[kernel]   $*" || true; }
die()  { echo "[kernel] ERROR: $*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Download pre-built kernel
# ---------------------------------------------------------------------------
download_kernel() {
    log "Downloading FreeBSD ${FREEBSD_RELEASE} kernel..."

    mkdir -p "$STAGING_DIR" "$KERNEL_DIR"

    local kernel_url="${FREEBSD_MIRROR}/kernel.txz"

    if [[ -f "$KERNEL_CACHE" ]]; then
        log "  Using cached kernel.txz"
    else
        log "  URL: $kernel_url"
        curl -fSL --retry 3 --progress-bar -o "$KERNEL_CACHE" "$kernel_url" || \
            die "Failed to download kernel from $kernel_url"
    fi

    log "  Extracting kernel..."
    tar -xf "$KERNEL_CACHE" -C "$KERNEL_DIR" --strip-components=2 \
        "boot/kernel/kernel" 2>/dev/null || \
    tar -xf "$KERNEL_CACHE" -C "$KERNEL_DIR" 2>/dev/null

    # Find the kernel binary (it might be in different locations)
    if [[ ! -f "${KERNEL_DIR}/kernel" ]]; then
        # Search for it
        local found
        found=$(find "$KERNEL_DIR" -name "kernel" -type f | head -1)
        if [[ -n "$found" ]]; then
            mv "$found" "${KERNEL_DIR}/kernel"
        else
            die "Could not find kernel binary after extraction"
        fi
    fi

    # Extract essential kernel modules
    log "  Extracting kernel modules..."
    local modules=(
        "boot/kernel/if_bridge.ko"
        "boot/kernel/bridgestp.ko"
        "boot/kernel/tmpfs.ko"
        "boot/kernel/nullfs.ko"
        "boot/kernel/ext2fs.ko"
        "boot/kernel/geom_md.ko"
        "boot/kernel/linux64.ko"
        "boot/kernel/linuxkpi.ko"
    )

    mkdir -p "${KERNEL_DIR}/modules"
    for mod in "${modules[@]}"; do
        tar -xf "$KERNEL_CACHE" -C "${KERNEL_DIR}/modules" \
            --strip-components=2 "$mod" 2>/dev/null || \
            vlog "Module not found: $(basename "$mod")"
    done

    # Strip debug symbols to reduce size
    if command -v strip >/dev/null 2>&1; then
        local before_size
        before_size=$(du -h "${KERNEL_DIR}/kernel" | cut -f1)
        strip --strip-debug "${KERNEL_DIR}/kernel" 2>/dev/null || true
        local after_size
        after_size=$(du -h "${KERNEL_DIR}/kernel" | cut -f1)
        log "  Stripped kernel: ${before_size} -> ${after_size}"
    fi

    log "  Kernel ready at ${KERNEL_DIR}/kernel"
}

# ---------------------------------------------------------------------------
# Build custom kernel (requires FreeBSD source tree)
# ---------------------------------------------------------------------------
build_custom_kernel() {
    log "Building custom FreeBSD kernel..."

    local src_dir="/usr/src"
    if [[ ! -d "$src_dir/sys" ]]; then
        die "FreeBSD source not found at $src_dir. Install with: svnlite checkout https://svn.freebsd.org/base/release/${FREEBSD_RELEASE} /usr/src"
    fi

    if [[ ! -f "$KERNEL_CONF" ]]; then
        die "Custom kernel config not found at $KERNEL_CONF"
    fi

    local conf_name
    conf_name=$(basename "$KERNEL_CONF")

    # Install kernel config
    cp "$KERNEL_CONF" "${src_dir}/sys/${FREEBSD_ARCH}/conf/${conf_name}"

    # Build
    log "  Building with config: $conf_name"
    cd "$src_dir"
    make buildkernel KERNCONF="$conf_name" -j"$(sysctl -n hw.ncpu)" || \
        die "Kernel build failed"

    # Install to staging
    make installkernel KERNCONF="$conf_name" DESTDIR="${KERNEL_DIR}/.." || \
        die "Kernel install failed"

    # Move kernel to expected location
    if [[ -f "${KERNEL_DIR}/../boot/kernel/kernel" ]]; then
        mkdir -p "$KERNEL_DIR"
        mv "${KERNEL_DIR}/../boot/kernel/kernel" "${KERNEL_DIR}/kernel"
        mv "${KERNEL_DIR}/../boot/kernel/"*.ko "${KERNEL_DIR}/modules/" 2>/dev/null || true
    fi

    # Strip
    strip --strip-debug "${KERNEL_DIR}/kernel" 2>/dev/null || true

    log "  Custom kernel built and installed."
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
    mkdir -p "$KERNEL_DIR"

    if [[ -f "${KERNEL_DIR}/kernel" ]]; then
        log "Kernel already exists at ${KERNEL_DIR}/kernel, skipping."
        return 0
    fi

    if [[ -n "$KERNEL_CONF" ]] && [[ -f "$KERNEL_CONF" ]] && [[ "$(uname -s)" == "FreeBSD" ]]; then
        build_custom_kernel
    else
        download_kernel
    fi
}

main
