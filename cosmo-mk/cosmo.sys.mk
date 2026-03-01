# cosmo.sys.mk - Cosmopolitan build system overlay for BSD make
#
# This replaces FreeBSD's sys.mk with Cosmopolitan-compatible settings.
# Include this BEFORE bsd.prog.mk to build APE binaries.

# Cosmopolitan toolchain
CC?=		cosmocc
CXX?=		cosmoc++
CPP?=		${CC} -E
LD?=		${CC}
AR?=		cosmoar
RANLIB?=	cosmoranlib

# APE-compatible flags
CFLAGS+=	-mcosmo -Os
LDFLAGS+=	-mcosmo

# Disable FreeBSD-specific features
MK_DEBUG_FILES=	no
MK_CTF=		no
MK_PIE=		no
MK_RELRO=	no
MK_BIND_NOW=	no

# Target settings
MACHINE=	amd64
MACHINE_ARCH=	x86_64
MACHINE_CPUARCH=amd64

# Output suffix for APE
.SUFFIXES: .com
PROG_EXT=	.com
