#!/usr/bin/env bash
# ============================================================================
# build-userland.sh — Download/build APE binaries for cosmo-bsd userland
# ============================================================================
# Downloads pre-built Actually Portable Executables from cosmo.zip and builds
# any missing ones using cosmocc. Organizes into a FHS-style hierarchy.
#
# Environment variables (set by Makefile):
#   COSMO_ZIP_BASE  — Base URL for cosmo.zip binary downloads
#   COSMOCC         — Path to cosmocc compiler
#   COSMO_VERSION   — Cosmopolitan version string
#   USERLAND_DIR    — Output directory for organized userland
#   STAGING_DIR     — Temporary staging area
#   CONFIG_DIR      — Config directory (userland manifest, etc.)
#   OVERLAY_DIR     — Extra files to overlay
#   CURL            — curl binary path
#   VERBOSE         — Verbosity (0=quiet, 1=verbose)
# ============================================================================

set -euo pipefail

# ---------------------------------------------------------------------------
# Defaults
# ---------------------------------------------------------------------------
COSMO_ZIP_BASE="${COSMO_ZIP_BASE:-https://cosmo.zip/pub/cosmos/v/4.0.2/bin}"
COSMOCC="${COSMOCC:-cosmocc}"
USERLAND_DIR="${USERLAND_DIR:-build/userland}"
STAGING_DIR="${STAGING_DIR:-build/staging}"
CONFIG_DIR="${CONFIG_DIR:-config}"
OVERLAY_DIR="${OVERLAY_DIR:-overlay}"
CURL="${CURL:-curl}"
VERBOSE="${VERBOSE:-0}"
DOWNLOAD_DIR="${STAGING_DIR}/downloads"

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
log()  { echo "[userland] $*"; }
vlog() { [[ "$VERBOSE" == "1" ]] && echo "[userland]   $*" || true; }
die()  { echo "[userland] ERROR: $*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# APE Binaries Manifest
# ---------------------------------------------------------------------------
# Format: TARGET_PATH  DOWNLOAD_NAME  [ALTERNATIVE_SOURCE]
#
# These are the core utilities needed for a functional BSD system.
# The download names correspond to cosmo.zip binary names.
# If a binary isn't available on cosmo.zip, we mark it for local build.
# ---------------------------------------------------------------------------

declare -A COSMO_BINS=(
    # /bin — Essential user commands
    ["bin/sh"]="dash"
    ["bin/bash"]="bash"
    ["bin/cat"]="cat"
    ["bin/cp"]="cp"
    ["bin/date"]="date"
    ["bin/dd"]="dd"
    ["bin/df"]="df"
    ["bin/echo"]="echo"
    ["bin/ed"]="ed"
    ["bin/expr"]="expr"
    ["bin/hostname"]="hostname"
    ["bin/kill"]="kill"
    ["bin/ln"]="ln"
    ["bin/ls"]="ls"
    ["bin/mkdir"]="mkdir"
    ["bin/mv"]="mv"
    ["bin/pwd"]="pwd"
    ["bin/rm"]="rm"
    ["bin/rmdir"]="rmdir"
    ["bin/sed"]="sed"
    ["bin/sleep"]="sleep"
    ["bin/stty"]="stty"
    ["bin/sync"]="sync"
    ["bin/test"]="test"
    ["bin/true"]="true"
    ["bin/false"]="false"

    # /usr/bin — Standard utilities
    ["usr/bin/awk"]="gawk"
    ["usr/bin/basename"]="basename"
    ["usr/bin/bc"]="bc"
    ["usr/bin/bzip2"]="bzip2"
    ["usr/bin/cal"]="cal"
    ["usr/bin/cksum"]="cksum"
    ["usr/bin/clear"]="clear"
    ["usr/bin/comm"]="comm"
    ["usr/bin/curl"]="curl"
    ["usr/bin/cut"]="cut"
    ["usr/bin/diff"]="diff"
    ["usr/bin/dirname"]="dirname"
    ["usr/bin/du"]="du"
    ["usr/bin/env"]="env"
    ["usr/bin/expand"]="expand"
    ["usr/bin/find"]="find"
    ["usr/bin/fold"]="fold"
    ["usr/bin/grep"]="grep"
    ["usr/bin/gzip"]="gzip"
    ["usr/bin/head"]="head"
    ["usr/bin/id"]="id"
    ["usr/bin/join"]="join"
    ["usr/bin/less"]="less"
    ["usr/bin/logger"]="logger"
    ["usr/bin/make"]="make"
    ["usr/bin/md5sum"]="md5sum"
    ["usr/bin/mktemp"]="mktemp"
    ["usr/bin/nano"]="nano"
    ["usr/bin/nl"]="nl"
    ["usr/bin/nproc"]="nproc"
    ["usr/bin/od"]="od"
    ["usr/bin/paste"]="paste"
    ["usr/bin/patch"]="patch"
    ["usr/bin/printf"]="printf"
    ["usr/bin/readlink"]="readlink"
    ["usr/bin/seq"]="seq"
    ["usr/bin/sha256sum"]="sha256sum"
    ["usr/bin/sort"]="sort"
    ["usr/bin/split"]="split"
    ["usr/bin/strings"]="strings"
    ["usr/bin/tail"]="tail"
    ["usr/bin/tar"]="tar"
    ["usr/bin/tee"]="tee"
    ["usr/bin/touch"]="touch"
    ["usr/bin/tr"]="tr"
    ["usr/bin/tree"]="tree"
    ["usr/bin/uname"]="uname"
    ["usr/bin/unexpand"]="unexpand"
    ["usr/bin/uniq"]="uniq"
    ["usr/bin/vim"]="vim"
    ["usr/bin/wc"]="wc"
    ["usr/bin/which"]="which"
    ["usr/bin/xargs"]="xargs"
    ["usr/bin/xz"]="xz"
    ["usr/bin/yes"]="yes"

    # /usr/bin — Development tools
    ["usr/bin/git"]="git"
    ["usr/bin/lua"]="lua"
    ["usr/bin/python3"]="python"
    ["usr/bin/ssh"]="ssh"
    ["usr/bin/scp"]="scp"

    # /usr/local/bin — Extra utilities
    ["usr/local/bin/jq"]="jq"
    ["usr/local/bin/rsync"]="rsync"
    ["usr/local/bin/tmux"]="tmux"
    ["usr/local/bin/htop"]="htop"
    ["usr/local/bin/file"]="file"
    ["usr/local/bin/unzip"]="unzip"
    ["usr/local/bin/zip"]="zip"
)

# Symlinks to create (target -> source)
declare -A SYMLINKS=(
    ["bin/["]="bin/test"
    ["usr/bin/egrep"]="usr/bin/grep"
    ["usr/bin/fgrep"]="usr/bin/grep"
    ["usr/bin/gunzip"]="usr/bin/gzip"
    ["usr/bin/zcat"]="usr/bin/gzip"
    ["usr/bin/bunzip2"]="usr/bin/bzip2"
    ["usr/bin/bzcat"]="usr/bin/bzip2"
    ["usr/bin/unxz"]="usr/bin/xz"
    ["usr/bin/xzcat"]="usr/bin/xz"
    ["usr/bin/vi"]="usr/bin/vim"
    ["usr/bin/python"]="usr/bin/python3"
    ["usr/bin/pager"]="usr/bin/less"
)

# ---------------------------------------------------------------------------
# Create directory structure
# ---------------------------------------------------------------------------
create_directories() {
    log "Creating directory structure..."
    mkdir -p "$USERLAND_DIR"/{bin,sbin,usr/{bin,sbin,lib,share,local/bin},etc,tmp,var/{log,run,tmp},dev,proc,root}
    mkdir -p "$DOWNLOAD_DIR"
    chmod 1777 "$USERLAND_DIR/tmp"
    chmod 700  "$USERLAND_DIR/root"
}

# ---------------------------------------------------------------------------
# Download a binary from cosmo.zip
# ---------------------------------------------------------------------------
download_binary() {
    local name="$1"
    local output="$2"

    local url="${COSMO_ZIP_BASE}/${name}"
    local cache="${DOWNLOAD_DIR}/${name}"

    # Use cached version if available
    if [[ -f "$cache" ]]; then
        vlog "Using cached: $name"
        cp "$cache" "$output"
        chmod +x "$output"
        return 0
    fi

    vlog "Downloading: $url"
    if $CURL -fsSL --retry 3 --retry-delay 2 -o "$cache" "$url" 2>/dev/null; then
        cp "$cache" "$output"
        chmod +x "$output"
        return 0
    else
        vlog "Download failed for: $name"
        rm -f "$cache"
        return 1
    fi
}

# ---------------------------------------------------------------------------
# Download all binaries
# ---------------------------------------------------------------------------
download_all() {
    local total=${#COSMO_BINS[@]}
    local downloaded=0
    local failed=0
    local failed_list=()

    log "Downloading $total APE binaries from cosmo.zip..."

    for target_path in "${!COSMO_BINS[@]}"; do
        local bin_name="${COSMO_BINS[$target_path]}"
        local output="${USERLAND_DIR}/${target_path}"

        # Ensure parent directory exists
        mkdir -p "$(dirname "$output")"

        if download_binary "$bin_name" "$output"; then
            downloaded=$((downloaded + 1))
            vlog "  ✓ $target_path ($bin_name)"
        else
            failed=$((failed + 1))
            failed_list+=("$target_path=$bin_name")
            vlog "  ✗ $target_path ($bin_name) — will try to build"
        fi
    done

    log "Downloaded: $downloaded/$total (failed: $failed)"

    # Save failed list for build step
    if [[ $failed -gt 0 ]]; then
        printf '%s\n' "${failed_list[@]}" > "${STAGING_DIR}/failed-downloads.txt"
    fi
}

# ---------------------------------------------------------------------------
# Build missing binaries from source using cosmocc
# ---------------------------------------------------------------------------
build_missing() {
    local failed_file="${STAGING_DIR}/failed-downloads.txt"

    if [[ ! -f "$failed_file" ]]; then
        log "All binaries downloaded successfully, no builds needed."
        return 0
    fi

    if ! command -v "$COSMOCC" >/dev/null 2>&1; then
        log "WARNING: cosmocc not found, cannot build missing binaries."
        log "The following binaries are unavailable:"
        cat "$failed_file"
        return 0
    fi

    log "Building missing binaries with cosmocc..."

    while IFS='=' read -r target_path bin_name; do
        local output="${USERLAND_DIR}/${target_path}"
        mkdir -p "$(dirname "$output")"

        # TODO: Implement source-based builds for common utilities
        # This would require downloading source tarballs and building with cosmocc.
        # For now, we log the missing binary.
        # 
        # Potential approach for each:
        #   1. Download source tarball (e.g., from GNU mirrors)
        #   2. Configure with: CC=cosmocc ./configure --host=x86_64-linux
        #   3. Build and install
        #
        log "  TODO: Build $bin_name -> $target_path (source build not yet implemented)"
    done < "$failed_file"
}

# ---------------------------------------------------------------------------
# Create symlinks
# ---------------------------------------------------------------------------
create_symlinks() {
    log "Creating symlinks..."
    for link_path in "${!SYMLINKS[@]}"; do
        local target="${SYMLINKS[$link_path]}"
        local link="${USERLAND_DIR}/${link_path}"
        local target_full="${USERLAND_DIR}/${target}"

        if [[ -f "$target_full" ]]; then
            mkdir -p "$(dirname "$link")"
            # Use relative symlink
            local rel_target
            rel_target=$(realpath --relative-to="$(dirname "$link")" "$target_full" 2>/dev/null || echo "$target_full")
            ln -sf "$rel_target" "$link"
            vlog "  $link_path -> $target"
        else
            vlog "  Skipping $link_path (target $target not found)"
        fi
    done
}

# ---------------------------------------------------------------------------
# Install base system config files
# ---------------------------------------------------------------------------
install_config() {
    log "Installing base configuration..."

    # /etc/rc — Init script
    cat > "${USERLAND_DIR}/etc/rc" << 'INITRC'
#!/bin/sh
# cosmo-bsd init script
echo ""
echo "  ╔═══════════════════════════════════════╗"
echo "  ║         cosmo-bsd is starting         ║"
echo "  ║   FreeBSD kernel + APE userland       ║"
echo "  ╚═══════════════════════════════════════╝"
echo ""

# Mount essential filesystems
/bin/mount -t devfs devfs /dev 2>/dev/null || true
/bin/mount -t procfs proc /proc 2>/dev/null || true
/bin/mount -t tmpfs tmpfs /tmp 2>/dev/null || true

# Set hostname
/bin/hostname cosmo-bsd

# Basic network (loopback)
ifconfig lo0 127.0.0.1 netmask 255.0.0.0 up 2>/dev/null || true

# Set PATH for APE binaries
export PATH="/bin:/sbin:/usr/bin:/usr/sbin:/usr/local/bin"

echo "cosmo-bsd ready. Type 'help' for available commands."
echo ""

# Drop to shell
exec /bin/sh
INITRC
    chmod +x "${USERLAND_DIR}/etc/rc"

    # /etc/passwd
    cat > "${USERLAND_DIR}/etc/passwd" << 'EOF'
root:*:0:0:Charlie &:/root:/bin/sh
daemon:*:1:1:Owner of many system processes:/root:/usr/sbin/nologin
nobody:*:65534:65534:Unprivileged user:/nonexistent:/usr/sbin/nologin
EOF

    # /etc/group
    cat > "${USERLAND_DIR}/etc/group" << 'EOF'
wheel:*:0:root
daemon:*:1:
nobody:*:65534:
EOF

    # /etc/hosts
    cat > "${USERLAND_DIR}/etc/hosts" << 'EOF'
127.0.0.1   localhost cosmo-bsd
::1         localhost cosmo-bsd
EOF

    # /etc/resolv.conf
    cat > "${USERLAND_DIR}/etc/resolv.conf" << 'EOF'
nameserver 8.8.8.8
nameserver 1.1.1.1
EOF

    # /etc/motd
    cat > "${USERLAND_DIR}/etc/motd" << 'EOF'

  ╔═══════════════════════════════════════════════════╗
  ║              Welcome to cosmo-bsd                 ║
  ║                                                   ║
  ║  FreeBSD kernel + Actually Portable Executables   ║
  ║  Powered by Cosmopolitan Libc                     ║
  ╚═══════════════════════════════════════════════════╝

EOF

    # /etc/profile
    cat > "${USERLAND_DIR}/etc/profile" << 'PROFILE'
# cosmo-bsd shell profile
export PATH="/bin:/sbin:/usr/bin:/usr/sbin:/usr/local/bin"
export HOME="${HOME:-/root}"
export TERM="${TERM:-xterm}"
export EDITOR="vim"
export PAGER="less"
export PS1='\[\e[1;32m\]cosmo-bsd\[\e[0m\]:\[\e[1;34m\]\w\[\e[0m\]\$ '

alias ll='ls -la'
alias la='ls -A'
alias l='ls -CF'
PROFILE

    # /root/.profile
    cat > "${USERLAND_DIR}/root/.profile" << 'EOF'
# root profile
. /etc/profile
cd /root
EOF
}

# ---------------------------------------------------------------------------
# Apply overlay
# ---------------------------------------------------------------------------
apply_overlay() {
    if [[ -d "$OVERLAY_DIR" ]] && [[ "$(ls -A "$OVERLAY_DIR" 2>/dev/null)" ]]; then
        log "Applying overlay from $OVERLAY_DIR..."
        cp -a "$OVERLAY_DIR"/. "$USERLAND_DIR"/
    fi
}

# ---------------------------------------------------------------------------
# Generate manifest
# ---------------------------------------------------------------------------
generate_manifest() {
    log "Generating userland manifest..."
    find "$USERLAND_DIR" -type f -o -type l | sort > "${STAGING_DIR}/userland-manifest.txt"
    local count
    count=$(wc -l < "${STAGING_DIR}/userland-manifest.txt")
    log "Userland contains $count files/links."
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
    log "Starting cosmo-bsd userland build..."
    log "  Cosmo.zip base: $COSMO_ZIP_BASE"
    log "  Output: $USERLAND_DIR"

    create_directories
    download_all
    build_missing
    create_symlinks
    install_config
    apply_overlay
    generate_manifest

    log "Userland build complete."
}

main "$@"
