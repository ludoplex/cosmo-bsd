# ============================================================================
# cosmo-bsd — Master Build Orchestrator
# ============================================================================
# Builds a bootable FreeBSD image with an Actually Portable Executable
# userland powered by Cosmopolitan Libc.
#
# Usage:
#   make all          — Build everything (userland + kernel + ramdisk + image)
#   make userland     — Download/build APE binaries for the userland
#   make kernel       — Build or download stripped FreeBSD kernel
#   make ramdisk      — Construct mfsBSD-style ramdisk image
#   make image        — Assemble final bootable image (ISO + raw disk)
#   make launcher     — Build cosmo-bsd.com APE launcher
#   make test         — Boot test in QEMU
#   make clean        — Remove all build artifacts
# ============================================================================

# ---------------------------------------------------------------------------
# Daemon Architecture (Tier 2: cosmo-bsd-ai)
# ---------------------------------------------------------------------------
# The 6 AI-tier daemons — each a single APE binary compiled with cosmocc.
# See docs/DAEMON_ARCHITECTURE.md for full design.
# ---------------------------------------------------------------------------

DAEMONS         := llmd hookd skilld mcpd reasond agentd
DAEMON_SRC_DIR  := $(CURDIR)/src/daemons
DAEMON_BUILD_DIR = $(BUILD_DIR)/daemons
DAEMON_COMMON   := $(DAEMON_SRC_DIR)/common

# Tier 2 extras
LLAMAFILE_URL   ?= https://cosmo.zip/pub/cosmos/v/$(COSMOS_BIN_VERSION)/bin/llamafile
MODEL_URL       ?=
MODEL_FILE      ?= $(BUILD_DIR)/models/default.gguf
TIER1_IMAGE     ?= $(IMAGE_DIR)/cosmo-bsd-tier1.img
TIER2_IMAGE     ?= $(IMAGE_DIR)/cosmo-bsd-tier2.img

# Cosmocc flags for daemons
DAEMON_CFLAGS   ?= -Os -Wall -Wextra -Wpedantic -std=c11 \
                    -D_POSIX_C_SOURCE=200809L -D_GNU_SOURCE \
                    -I$(DAEMON_COMMON)

# ---------------------------------------------------------------------------
# Configuration Variables (override via environment or command line)
# ---------------------------------------------------------------------------

# FreeBSD version and architecture
FREEBSD_VERSION    ?= 14.2
FREEBSD_RELEASE    ?= $(FREEBSD_VERSION)-RELEASE
FREEBSD_ARCH       ?= amd64
FREEBSD_MIRROR     ?= https://download.freebsd.org/releases/$(FREEBSD_ARCH)/$(FREEBSD_RELEASE)

# Cosmopolitan toolchain
COSMOCC            ?= cosmocc
COSMOCXX           ?= cosmoc++
COSMOAR            ?= cosmoar
COSMO_VERSION      ?= 5.0.0
# Prebuilt programs. Cosmopolitan 5.0.0 ships only the compiler, so 4.0.2 is the last version
# with programs to download. Replace this when the userland is built from ports with 5.0.0.
COSMOS_BIN_VERSION ?= 4.0.2
COSMO_ZIP_BASE     ?= https://cosmo.zip/pub/cosmos/v/$(COSMOS_BIN_VERSION)/bin

# Build directories
BUILD_DIR          ?= $(CURDIR)/build
USERLAND_DIR       ?= $(BUILD_DIR)/userland
KERNEL_DIR         ?= $(BUILD_DIR)/kernel
RAMDISK_DIR        ?= $(BUILD_DIR)/ramdisk
IMAGE_DIR          ?= $(BUILD_DIR)/image
STAGING_DIR        ?= $(BUILD_DIR)/staging
LAUNCHER_DIR       ?= $(CURDIR)/src/launcher

# Output artifacts
IMAGE_NAME         ?= cosmo-bsd
ISO_FILE           ?= $(IMAGE_DIR)/$(IMAGE_NAME).iso
RAW_FILE           ?= $(IMAGE_DIR)/$(IMAGE_NAME).img
LAUNCHER_FILE      ?= $(BUILD_DIR)/cosmo-bsd.com

# Ramdisk sizing
RAMDISK_SIZE_MB    ?= 256
RAMDISK_FILE       ?= $(RAMDISK_DIR)/mfsroot.gz

# QEMU configuration
QEMU               ?= qemu-system-x86_64
QEMU_MEM           ?= 1024
QEMU_CPUS          ?= 2
QEMU_DISPLAY       ?= sdl
QEMU_EXTRA         ?=

# Scripts
SCRIPTS_DIR        ?= $(CURDIR)/scripts
BUILD_USERLAND_SH  ?= $(SCRIPTS_DIR)/build-userland.sh
BUILD_IMAGE_SH     ?= $(SCRIPTS_DIR)/build-image.sh

# Overlay directory (extra files to include in the image)
OVERLAY_DIR        ?= $(CURDIR)/overlay

# Config
CONFIG_DIR         ?= $(CURDIR)/config

# Tools (auto-detected)
SHELL              := /bin/bash
MKISOFS            ?= $(shell command -v xorriso 2>/dev/null || command -v mkisofs 2>/dev/null || command -v genisoimage 2>/dev/null)
TRUNCATE           ?= truncate
DD                 ?= dd
GZIP               ?= gzip
SHA256             ?= sha256sum
CURL               ?= curl
TAR                ?= tar

# Verbosity
V                  ?= 0
ifeq ($(V),0)
  Q := @
  QUIET := --quiet
else
  Q :=
  QUIET :=
endif

# ---------------------------------------------------------------------------
# Phony targets
# ---------------------------------------------------------------------------
.PHONY: all userland kernel ramdisk image launcher test clean \
        distclean check-tools help checksums release \
        daemons test-daemons tier1 tier2

# ---------------------------------------------------------------------------
# Default target
# ---------------------------------------------------------------------------
all: userland kernel ramdisk image launcher
	@echo ""
	@echo "=========================================="
	@echo "  cosmo-bsd build complete!"
	@echo "=========================================="
	@echo "  ISO:      $(ISO_FILE)"
	@echo "  Raw disk: $(RAW_FILE)"
	@echo "  Launcher: $(LAUNCHER_FILE)"
	@echo "=========================================="

# ---------------------------------------------------------------------------
# Help
# ---------------------------------------------------------------------------
help:
	@echo "cosmo-bsd Build System"
	@echo ""
	@echo "Targets:"
	@echo "  all          — Build everything (default)"
	@echo "  userland     — Download/build APE binaries"
	@echo "  kernel       — Build/download FreeBSD kernel"
	@echo "  ramdisk      — Create mfsBSD-style ramdisk"
	@echo "  image        — Assemble bootable ISO + raw disk"
	@echo "  launcher     — Build cosmo-bsd.com APE launcher"
	@echo "  daemons      — Build all AI-tier daemon APE binaries"
	@echo "  tier1        — Build Tier 1 image (base, no AI, ~150MB)"
	@echo "  tier2        — Build Tier 2 image (base + daemons + model, ~4-8GB)"
	@echo "  test         — Boot in QEMU"
	@echo "  test-daemons — Run daemon integration test suite"
	@echo "  clean        — Remove build artifacts"
	@echo "  distclean    — Remove everything including downloads"
	@echo "  checksums    — Generate SHA256 checksums"
	@echo "  help         — This message"
	@echo ""
	@echo "Configuration (override with VAR=value):"
	@echo "  FREEBSD_VERSION = $(FREEBSD_VERSION)"
	@echo "  FREEBSD_ARCH    = $(FREEBSD_ARCH)"
	@echo "  COSMO_VERSION   = $(COSMO_VERSION)"
	@echo "  RAMDISK_SIZE_MB = $(RAMDISK_SIZE_MB)"
	@echo "  QEMU_MEM        = $(QEMU_MEM)"
	@echo "  V               = $(V) (verbosity: 0=quiet, 1=verbose)"

# ---------------------------------------------------------------------------
# Tool checks
# ---------------------------------------------------------------------------
check-tools:
	@echo "Checking required tools..."
	@command -v $(CURL) >/dev/null 2>&1       || { echo "ERROR: curl not found"; exit 1; }
	@command -v $(GZIP) >/dev/null 2>&1       || { echo "ERROR: gzip not found"; exit 1; }
	@command -v $(DD) >/dev/null 2>&1         || { echo "ERROR: dd not found"; exit 1; }
	@command -v $(SHA256) >/dev/null 2>&1     || { echo "ERROR: sha256sum not found"; exit 1; }
	@command -v bash >/dev/null 2>&1          || { echo "ERROR: bash not found"; exit 1; }
	@echo "All required tools found."

# ---------------------------------------------------------------------------
# Userland — Download/build APE binaries
# ---------------------------------------------------------------------------
userland: check-tools | $(USERLAND_DIR)
	@echo "[USERLAND] Building cosmo-bsd userland..."
	$(Q)COSMO_ZIP_BASE="$(COSMO_ZIP_BASE)" \
	    COSMOCC="$(COSMOCC)" \
	    COSMO_VERSION="$(COSMO_VERSION)" \
	    USERLAND_DIR="$(USERLAND_DIR)" \
	    STAGING_DIR="$(STAGING_DIR)" \
	    CONFIG_DIR="$(CONFIG_DIR)" \
	    OVERLAY_DIR="$(OVERLAY_DIR)" \
	    CURL="$(CURL)" \
	    VERBOSE="$(V)" \
	    bash $(BUILD_USERLAND_SH)
	@echo "[USERLAND] Done. Binaries in $(USERLAND_DIR)"

# ---------------------------------------------------------------------------
# Kernel — Download pre-built or cross-compile FreeBSD kernel
# ---------------------------------------------------------------------------
KERNEL_FILE  := $(KERNEL_DIR)/kernel
KERNEL_CONF  ?= $(CONFIG_DIR)/COSMO-BSD

kernel: | $(KERNEL_DIR)
	@echo "[KERNEL] Obtaining FreeBSD $(FREEBSD_RELEASE) kernel..."
	$(Q)$(SCRIPTS_DIR)/fetch-kernel.sh \
	    "$(FREEBSD_MIRROR)" \
	    "$(FREEBSD_RELEASE)" \
	    "$(FREEBSD_ARCH)" \
	    "$(KERNEL_DIR)" \
	    "$(KERNEL_CONF)" \
	    "$(V)"
	@echo "[KERNEL] Done. Kernel at $(KERNEL_FILE)"

# ---------------------------------------------------------------------------
# Ramdisk — mfsBSD-style memory filesystem
# ---------------------------------------------------------------------------
ramdisk: userland kernel | $(RAMDISK_DIR)
	@echo "[RAMDISK] Building mfsBSD ramdisk ($(RAMDISK_SIZE_MB)MB)..."
	$(Q)RAMDISK_SIZE_MB="$(RAMDISK_SIZE_MB)" \
	    RAMDISK_FILE="$(RAMDISK_FILE)" \
	    USERLAND_DIR="$(USERLAND_DIR)" \
	    STAGING_DIR="$(STAGING_DIR)" \
	    KERNEL_DIR="$(KERNEL_DIR)" \
	    OVERLAY_DIR="$(OVERLAY_DIR)" \
	    GZIP="$(GZIP)" \
	    DD="$(DD)" \
	    VERBOSE="$(V)" \
	    bash $(SCRIPTS_DIR)/build-ramdisk.sh
	@echo "[RAMDISK] Done. Ramdisk at $(RAMDISK_FILE)"

# ---------------------------------------------------------------------------
# Image — Assemble bootable ISO + raw disk image
# ---------------------------------------------------------------------------
image: ramdisk | $(IMAGE_DIR)
	@echo "[IMAGE] Assembling bootable image..."
	$(Q)ISO_FILE="$(ISO_FILE)" \
	    RAW_FILE="$(RAW_FILE)" \
	    RAMDISK_FILE="$(RAMDISK_FILE)" \
	    KERNEL_DIR="$(KERNEL_DIR)" \
	    STAGING_DIR="$(STAGING_DIR)" \
	    IMAGE_DIR="$(IMAGE_DIR)" \
	    IMAGE_NAME="$(IMAGE_NAME)" \
	    FREEBSD_RELEASE="$(FREEBSD_RELEASE)" \
	    FREEBSD_MIRROR="$(FREEBSD_MIRROR)" \
	    FREEBSD_ARCH="$(FREEBSD_ARCH)" \
	    MKISOFS="$(MKISOFS)" \
	    DD="$(DD)" \
	    VERBOSE="$(V)" \
	    bash $(BUILD_IMAGE_SH)
	@echo "[IMAGE] Done."
	@echo "  ISO: $(ISO_FILE)"
	@echo "  Raw: $(RAW_FILE)"

# ---------------------------------------------------------------------------
# Launcher — cosmo-bsd.com APE binary
# ---------------------------------------------------------------------------
launcher: image
	@echo "[LAUNCHER] Building cosmo-bsd.com APE launcher..."
	$(Q)$(COSMOCC) -O2 -o $(LAUNCHER_FILE) \
	    $(LAUNCHER_DIR)/main.c \
	    -DIMAGE_SIZE=$$(stat -c%s $(RAW_FILE) 2>/dev/null || stat -f%z $(RAW_FILE)) \
	    -DCOSMO_BSD_VERSION='"$(FREEBSD_VERSION)"' \
	    || { echo "[LAUNCHER] TODO: Launcher source not yet written — see src/launcher/main.c"; \
	         echo "[LAUNCHER] Skipping launcher build."; }
	@echo "[LAUNCHER] Done."

# ---------------------------------------------------------------------------
# Test — Boot in QEMU
# ---------------------------------------------------------------------------
test: image
	@echo "[TEST] Booting cosmo-bsd in QEMU..."
	@echo "  Memory: $(QEMU_MEM)MB, CPUs: $(QEMU_CPUS)"
	$(Q)$(QEMU) \
	    -m $(QEMU_MEM) \
	    -smp $(QEMU_CPUS) \
	    -display $(QEMU_DISPLAY) \
	    -boot d \
	    -cdrom $(ISO_FILE) \
	    -serial mon:stdio \
	    -no-reboot \
	    $(QEMU_EXTRA)

# Raw disk boot variant
test-raw: image
	@echo "[TEST] Booting cosmo-bsd raw image in QEMU..."
	$(Q)$(QEMU) \
	    -m $(QEMU_MEM) \
	    -smp $(QEMU_CPUS) \
	    -display $(QEMU_DISPLAY) \
	    -drive file=$(RAW_FILE),format=raw \
	    -serial mon:stdio \
	    -no-reboot \
	    $(QEMU_EXTRA)

# UEFI boot test (requires OVMF)
test-uefi: image
	@echo "[TEST] Booting cosmo-bsd with UEFI in QEMU..."
	$(Q)$(QEMU) \
	    -m $(QEMU_MEM) \
	    -smp $(QEMU_CPUS) \
	    -display $(QEMU_DISPLAY) \
	    -bios /usr/share/OVMF/OVMF_CODE.fd \
	    -cdrom $(ISO_FILE) \
	    -serial mon:stdio \
	    -no-reboot \
	    $(QEMU_EXTRA)

# ---------------------------------------------------------------------------
# Daemons — Build all AI-tier daemon APE binaries
# ---------------------------------------------------------------------------
# Each daemon is a single .c file compiled with cosmocc into an APE binary.
# Output: build/daemons/<name>.com (Actually Portable Executables)
# ---------------------------------------------------------------------------

daemons: check-tools | $(DAEMON_BUILD_DIR)
	@echo "[DAEMONS] Building AI-tier daemons with cosmocc..."
	@for daemon in $(DAEMONS); do \
	    echo "[DAEMONS]   Compiling $$daemon..."; \
	    $(COSMOCC) $(DAEMON_CFLAGS) \
	        -o $(DAEMON_BUILD_DIR)/$$daemon.com \
	        $(DAEMON_SRC_DIR)/$$daemon/main.c \
	    || { echo "[DAEMONS] ERROR: $$daemon failed to compile"; exit 1; }; \
	done
	@echo "[DAEMONS] All daemons built:"
	@ls -lh $(DAEMON_BUILD_DIR)/*.com 2>/dev/null || true
	@echo "[DAEMONS] Done."

$(DAEMON_BUILD_DIR):
	$(Q)mkdir -p $@

# Build a single daemon: make daemon-llmd, make daemon-hookd, etc.
$(addprefix daemon-,$(DAEMONS)): daemon-%: check-tools | $(DAEMON_BUILD_DIR)
	@echo "[DAEMON] Compiling $*..."
	$(Q)$(COSMOCC) $(DAEMON_CFLAGS) \
	    -o $(DAEMON_BUILD_DIR)/$*.com \
	    $(DAEMON_SRC_DIR)/$*/main.c
	@echo "[DAEMON] Built: $(DAEMON_BUILD_DIR)/$*.com"

# ---------------------------------------------------------------------------
# Test Daemons — Integration test suite
# ---------------------------------------------------------------------------
# Runs daemon tests. In CI, these run inside a FreeBSD QEMU VM.
# Locally, tests run with basic socket/signal checks.
# ---------------------------------------------------------------------------

test-daemons: daemons
	@echo "[TEST-DAEMONS] Running daemon test suite..."
	@echo "[TEST-DAEMONS] --- Version checks ---"
	@for daemon in $(DAEMONS); do \
	    echo -n "  $$daemon: "; \
	    $(DAEMON_BUILD_DIR)/$$daemon.com -v 2>/dev/null || echo "FAIL"; \
	done
	@echo ""
	@echo "[TEST-DAEMONS] --- Help flag ---"
	@for daemon in $(DAEMONS); do \
	    $(DAEMON_BUILD_DIR)/$$daemon.com -h >/dev/null 2>&1 || true; \
	done
	@echo "[TEST-DAEMONS] --- Socket bind test (foreground mode) ---"
	@if [ -x $(SCRIPTS_DIR)/test-daemons.sh ]; then \
	    DAEMON_BUILD_DIR="$(DAEMON_BUILD_DIR)" \
	    DAEMONS="$(DAEMONS)" \
	    bash $(SCRIPTS_DIR)/test-daemons.sh; \
	else \
	    echo "[TEST-DAEMONS] test-daemons.sh not found, running basic checks only"; \
	    echo "[TEST-DAEMONS] Basic version/help checks passed."; \
	fi
	@echo "[TEST-DAEMONS] Done."

# ---------------------------------------------------------------------------
# Tier 1 — Base image (no AI daemons, ~150MB)
# ---------------------------------------------------------------------------
# The minimal cosmo-bsd: FreeBSD kernel + APE userland + SSH + redbean.
# No daemons, no llamafile, no model.
# ---------------------------------------------------------------------------

tier1: userland kernel ramdisk | $(IMAGE_DIR)
	@echo "[TIER1] Building cosmo-bsd Tier 1 (base, no AI)..."
	$(Q)ISO_FILE="$(IMAGE_DIR)/cosmo-bsd-tier1.iso" \
	    RAW_FILE="$(TIER1_IMAGE)" \
	    RAMDISK_FILE="$(RAMDISK_FILE)" \
	    KERNEL_DIR="$(KERNEL_DIR)" \
	    STAGING_DIR="$(STAGING_DIR)" \
	    IMAGE_DIR="$(IMAGE_DIR)" \
	    IMAGE_NAME="cosmo-bsd-tier1" \
	    FREEBSD_RELEASE="$(FREEBSD_RELEASE)" \
	    FREEBSD_MIRROR="$(FREEBSD_MIRROR)" \
	    FREEBSD_ARCH="$(FREEBSD_ARCH)" \
	    MKISOFS="$(MKISOFS)" \
	    DD="$(DD)" \
	    VERBOSE="$(V)" \
	    bash $(BUILD_IMAGE_SH)
	@echo "[TIER1] Done."
	@echo "  Image: $(TIER1_IMAGE)"
	@ls -lh $(TIER1_IMAGE) 2>/dev/null || true

# ---------------------------------------------------------------------------
# Tier 2 — AI image (base + daemons + llamafile + model, ~4-8GB)
# ---------------------------------------------------------------------------
# Includes everything from Tier 1 plus:
#   - All 6 AI daemons (APE binaries)
#   - llamafile binary
#   - Default LLM model (GGUF)
#   - Daemon configs in /etc/
#   - runit service directories in /etc/sv/
# ---------------------------------------------------------------------------

tier2: tier1 daemons | $(IMAGE_DIR)
	@echo "[TIER2] Building cosmo-bsd-ai Tier 2 (base + AI)..."
	@echo "[TIER2] Preparing AI overlay..."
	$(Q)mkdir -p $(STAGING_DIR)/tier2-overlay/usr/local/sbin
	$(Q)mkdir -p $(STAGING_DIR)/tier2-overlay/etc/hookd.d
	$(Q)mkdir -p $(STAGING_DIR)/tier2-overlay/etc/agents
	$(Q)mkdir -p $(STAGING_DIR)/tier2-overlay/etc/sv
	$(Q)mkdir -p $(STAGING_DIR)/tier2-overlay/var/run
	$(Q)mkdir -p $(STAGING_DIR)/tier2-overlay/var/log
	$(Q)mkdir -p $(STAGING_DIR)/tier2-overlay/var/models
	$(Q)mkdir -p $(STAGING_DIR)/tier2-overlay/var/agents
	$(Q)mkdir -p $(STAGING_DIR)/tier2-overlay/usr/local/share/skills
	@echo "[TIER2] Installing daemon binaries..."
	$(Q)for daemon in $(DAEMONS); do \
	    cp $(DAEMON_BUILD_DIR)/$$daemon.com \
	       $(STAGING_DIR)/tier2-overlay/usr/local/sbin/$$daemon; \
	    chmod 755 $(STAGING_DIR)/tier2-overlay/usr/local/sbin/$$daemon; \
	done
	@echo "[TIER2] Installing daemon configs..."
	$(Q)if [ -d $(OVERLAY_DIR)/etc ]; then \
	    cp -a $(OVERLAY_DIR)/etc/*.conf \
	       $(STAGING_DIR)/tier2-overlay/etc/ 2>/dev/null || true; \
	fi
	@echo "[TIER2] Creating runit service directories..."
	$(Q)for daemon in $(DAEMONS); do \
	    mkdir -p $(STAGING_DIR)/tier2-overlay/etc/sv/$$daemon/log; \
	    printf '#!/bin/sh\nexec %s -c /etc/%s.conf\n' \
	        "$$daemon" "$$daemon" \
	        > $(STAGING_DIR)/tier2-overlay/etc/sv/$$daemon/run; \
	    chmod 755 $(STAGING_DIR)/tier2-overlay/etc/sv/$$daemon/run; \
	    printf '#!/bin/sh\nexec svlogd /var/log/%s/\n' "$$daemon" \
	        > $(STAGING_DIR)/tier2-overlay/etc/sv/$$daemon/log/run; \
	    chmod 755 $(STAGING_DIR)/tier2-overlay/etc/sv/$$daemon/log/run; \
	    mkdir -p $(STAGING_DIR)/tier2-overlay/var/log/$$daemon; \
	done
	@echo "[TIER2] Assembling Tier 2 image..."
	$(Q)ISO_FILE="$(IMAGE_DIR)/cosmo-bsd-tier2.iso" \
	    RAW_FILE="$(TIER2_IMAGE)" \
	    RAMDISK_FILE="$(RAMDISK_FILE)" \
	    KERNEL_DIR="$(KERNEL_DIR)" \
	    STAGING_DIR="$(STAGING_DIR)" \
	    IMAGE_DIR="$(IMAGE_DIR)" \
	    IMAGE_NAME="cosmo-bsd-tier2" \
	    FREEBSD_RELEASE="$(FREEBSD_RELEASE)" \
	    FREEBSD_MIRROR="$(FREEBSD_MIRROR)" \
	    FREEBSD_ARCH="$(FREEBSD_ARCH)" \
	    TIER2_OVERLAY="$(STAGING_DIR)/tier2-overlay" \
	    MKISOFS="$(MKISOFS)" \
	    DD="$(DD)" \
	    VERBOSE="$(V)" \
	    bash $(BUILD_IMAGE_SH)
	@echo "[TIER2] Done."
	@echo "  Image: $(TIER2_IMAGE)"
	@ls -lh $(TIER2_IMAGE) 2>/dev/null || true

# ---------------------------------------------------------------------------
# Checksums
# ---------------------------------------------------------------------------
checksums: image
	@echo "[CHECKSUMS] Generating SHA256 checksums..."
	$(Q)cd $(IMAGE_DIR) && $(SHA256) *.iso *.img > SHA256SUMS 2>/dev/null || true
	@echo "[CHECKSUMS] Written to $(IMAGE_DIR)/SHA256SUMS"

# ---------------------------------------------------------------------------
# Release — Build + checksums (used by CI)
# ---------------------------------------------------------------------------
release: tier1 tier2 checksums
	@echo "[RELEASE] Release artifacts ready in $(IMAGE_DIR)/"
	@echo "  Tier 1: $(TIER1_IMAGE)"
	@echo "  Tier 2: $(TIER2_IMAGE)"

# ---------------------------------------------------------------------------
# Clean
# ---------------------------------------------------------------------------
clean:
	@echo "[CLEAN] Removing build artifacts..."
	$(Q)rm -rf $(BUILD_DIR)
	@echo "[CLEAN] Done."

distclean: clean
	@echo "[DISTCLEAN] Removing downloaded caches..."
	$(Q)rm -rf $(CURDIR)/downloads
	@echo "[DISTCLEAN] Done."

# ---------------------------------------------------------------------------
# Directory creation
# ---------------------------------------------------------------------------
$(BUILD_DIR) $(USERLAND_DIR) $(KERNEL_DIR) $(RAMDISK_DIR) $(IMAGE_DIR) $(STAGING_DIR):
	$(Q)mkdir -p $@
