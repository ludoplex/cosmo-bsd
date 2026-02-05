# $FreeBSD$
#
# Mk/Uses/cosmopolitan.mk - Build ports as Cosmopolitan APE binaries
#
# USES=cosmopolitan[:ARGS]
#
# Arguments:
#   ape        - Build as APE (Actually Portable Executable) format (default)
#   elf        - Build as static Cosmopolitan ELF (no APE header)
#   nofat      - Don't build fat binary (x86_64 only, smaller output)
#   mode=MODE  - Optimization mode: tiny, opt, rel, dbg (default: opt)
#
# Port-settable variables (set BEFORE .include <bsd.port.mk>):
#   COSMO_BROKEN=reason    - Mark this port as Cosmopolitan-incompatible
#   COSMO_UNSAFE=yes       - Port uses platform-specific APIs; may fail
#   COSMO_EXTRA_CFLAGS=... - Additional C compiler flags for cosmocc
#   COSMO_EXTRA_LDFLAGS=.. - Additional linker flags for cosmocc
#
# Provided variables (available AFTER this file is loaded):
#   COSMOCC_PREFIX         - Path to cosmocc toolchain bin/ directory
#   COSMO_CC               - Full path to cosmocc
#   COSMO_CXX              - Full path to cosmoc++
#   COSMO_AR               - Full path to cosmoar
#
# MAINTAINER: cosmo-bsd@FreeBSD.org
#

.if !defined(_INCLUDE_USES_COSMOPOLITAN_MK)
_INCLUDE_USES_COSMOPOLITAN_MK= yes

# ===================================================================
# Argument parsing
# ===================================================================
_COSMO_ARGS=		${cosmopolitan_ARGS}

# Output format: ape (default) or elf
_COSMO_FORMAT=		ape
.if ${_COSMO_ARGS:Melf}
_COSMO_FORMAT=		elf
.endif

# Fat binary: yes (default) or no
_COSMO_FAT=		yes
.if ${_COSMO_ARGS:Mnofat}
_COSMO_FAT=		no
.endif

# Optimization mode
_COSMO_MODE=		opt
.if ${_COSMO_ARGS:Mmode=*}
_COSMO_MODE=		${_COSMO_ARGS:Mmode=*:C/mode=//}
.endif

# ===================================================================
# Toolchain paths
# ===================================================================
COSMOCC_PREFIX?=	${LOCALBASE}/cosmocc/bin

COSMO_CC=		${COSMOCC_PREFIX}/cosmocc
COSMO_CXX=		${COSMOCC_PREFIX}/cosmoc++
COSMO_AR=		${COSMOCC_PREFIX}/cosmoar
COSMO_RANLIB=		${COSMOCC_PREFIX}/cosmoar s
COSMO_NM=		${COSMOCC_PREFIX}/x86_64-unknown-cosmo-nm
COSMO_STRIP=		${COSMOCC_PREFIX}/x86_64-unknown-cosmo-strip
COSMO_OBJDUMP=		${COSMOCC_PREFIX}/x86_64-unknown-cosmo-objdump
COSMO_OBJCOPY=		${COSMOCC_PREFIX}/x86_64-unknown-cosmo-objcopy

# ===================================================================
# Dependency: require the cosmocc toolchain
# ===================================================================
BUILD_DEPENDS+=		cosmocc:devel/cosmocc

# ===================================================================
# Break check: known-incompatible ports
# ===================================================================
.if defined(COSMO_BROKEN)
BROKEN=			Cosmopolitan: ${COSMO_BROKEN}
.endif

# Auto-detect broken categories
.for _bcat in x11 x11-clocks x11-drivers x11-fm x11-fonts x11-servers \
    x11-themes x11-toolkits x11-wm wayland
.  if !empty(CATEGORIES:M${_bcat})
BROKEN=			Cosmopolitan: category ${_bcat} requires display server APIs
.  endif
.endfor

# Warn about potentially unsafe ports
.if defined(COSMO_UNSAFE) && ${COSMO_UNSAFE} == yes
WARNINGS+=		"This port uses platform-specific APIs and may not build with Cosmopolitan"
.endif

# ===================================================================
# Override compiler toolchain
# ===================================================================
CC=			${COSMO_CC}
CXX=			${COSMO_CXX}
CPP=			${COSMO_CC} -E
AR=			${COSMO_AR}
RANLIB=			${COSMO_RANLIB}
LD=			${COSMO_CC}
NM=			${COSMO_NM}
STRIP_CMD=		${COSMO_STRIP}
OBJDUMP=		${COSMO_OBJDUMP}
OBJCOPY=		${COSMO_OBJCOPY}

# ===================================================================
# Compiler and linker flags
# ===================================================================

# Static linking (cosmocc implies this, but explicit for build systems that check)
CFLAGS+=		-static
CXXFLAGS+=		-static
LDFLAGS+=		-static

# Expose full POSIX API surface
CFLAGS+=		-D_COSMO_SOURCE
CXXFLAGS+=		-D_COSMO_SOURCE

# Optimization mode
.if ${_COSMO_MODE} == "tiny"
CFLAGS+=		-Os -DNDEBUG
CXXFLAGS+=		-Os -DNDEBUG
.elif ${_COSMO_MODE} == "opt"
CFLAGS+=		-O2
CXXFLAGS+=		-O2
.elif ${_COSMO_MODE} == "rel"
CFLAGS+=		-O2 -DNDEBUG
CXXFLAGS+=		-O2 -DNDEBUG
.elif ${_COSMO_MODE} == "dbg"
CFLAGS+=		-g -O0
CXXFLAGS+=		-g -O0
.endif

# User-supplied extras
.if defined(COSMO_EXTRA_CFLAGS)
CFLAGS+=		${COSMO_EXTRA_CFLAGS}
CXXFLAGS+=		${COSMO_EXTRA_CFLAGS}
.endif
.if defined(COSMO_EXTRA_LDFLAGS)
LDFLAGS+=		${COSMO_EXTRA_LDFLAGS}
.endif

# ===================================================================
# Disable shared libraries
# ===================================================================

# Autotools (configure)
CONFIGURE_ARGS+=	--disable-shared --enable-static

# Tell configure this is a cross-compilation
CONFIGURE_ARGS+=	--host=x86_64-unknown-cosmo

# Libtool workarounds
CONFIGURE_ENV+=		lt_cv_deplibs_check_method=pass_all

# CMake
.if ${USES:Mcmake*}
CMAKE_ARGS+=		-DBUILD_SHARED_LIBS=OFF \
			-DCMAKE_FIND_LIBRARY_SUFFIXES=".a" \
			-DCMAKE_EXE_LINKER_FLAGS="-static" \
			-DCMAKE_C_COMPILER="${CC}" \
			-DCMAKE_CXX_COMPILER="${CXX}" \
			-DCMAKE_AR="${AR}" \
			-DCMAKE_RANLIB="${RANLIB}" \
			-DCMAKE_NM="${NM}" \
			-DCMAKE_STRIP="${STRIP_CMD}" \
			-DCMAKE_OBJDUMP="${OBJDUMP}" \
			-DCMAKE_OBJCOPY="${OBJCOPY}"
.endif

# Meson
.if ${USES:Mmeson*}
MESON_ARGS+=		-Ddefault_library=static
.endif

# ===================================================================
# Environment for build systems
# ===================================================================
_COSMO_TOOL_ENV=	CC="${CC}" CXX="${CXX}" CPP="${CPP}" \
			AR="${AR}" RANLIB="${RANLIB}" LD="${LD}" \
			NM="${NM}" STRIP="${STRIP_CMD}" \
			OBJDUMP="${OBJDUMP}" OBJCOPY="${OBJCOPY}"

MAKE_ENV+=		${_COSMO_TOOL_ENV}
CONFIGURE_ENV+=		${_COSMO_TOOL_ENV}

# ===================================================================
# Package naming and metadata
# ===================================================================

# Append -cosmo to package name to distinguish from native builds
PKGNAMESUFFIX:=		${PKGNAMESUFFIX}-cosmo

# Packing list substitutions
PLIST_SUB+=		COSMO_SUFFIX=".com" \
			COSMO_FORMAT="${_COSMO_FORMAT}" \
			COSMO_MODE="${_COSMO_MODE}"

# Package annotations
PKG_NOTES+=		cosmopolitan
PKG_NOTE_cosmopolitan=	"Built with Cosmopolitan Libc as an Actually Portable Executable (APE)"

# ===================================================================
# Post-build verification
# ===================================================================

# After staging, verify that produced binaries are APE format
.if ${_COSMO_FORMAT} == "ape"
_COSMO_VERIFY_CMD=	@${ECHO_MSG} "===> Verifying APE binary format"; \
	_cosmo_ok=0; _cosmo_fail=0; \
	for f in $$(find ${STAGEDIR}${PREFIX}/bin -type f -perm +111 2>/dev/null); do \
		if head -c 2 "$$f" 2>/dev/null | grep -q 'MZ'; then \
			_cosmo_ok=$$((_cosmo_ok + 1)); \
		else \
			${ECHO_MSG} "  WARNING: $$f is not APE format"; \
			_cosmo_fail=$$((_cosmo_fail + 1)); \
		fi; \
	done; \
	${ECHO_MSG} "  APE binaries: $$_cosmo_ok verified, $$_cosmo_fail warnings"
.else
_COSMO_VERIFY_CMD=	@${ECHO_MSG} "===> Cosmopolitan ELF mode: skipping APE verification"
.endif

post-stage: _cosmo-verify
_cosmo-verify:
	${_COSMO_VERIFY_CMD}

.endif # !defined(_INCLUDE_USES_COSMOPOLITAN_MK)
