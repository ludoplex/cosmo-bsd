# $FreeBSD$

PORTNAME=	cosmocc
DISTVERSION=	4.0.2
CATEGORIES=	devel
MASTER_SITES=	https://cosmo.zip/pub/cosmocc/
DISTNAME=	cosmocc-${DISTVERSION}
EXTRACT_SUFX=	.zip

MAINTAINER=	cosmo-bsd@FreeBSD.org
COMMENT=	Cosmopolitan C/C++ toolchain for building Actually Portable Executables
WWW=		https://github.com/jart/cosmopolitan

LICENSE=	ISC
# LICENSE_FILE=	${WRKSRC}/LICENSE

# cosmocc is a pre-built cross-compilation toolchain.
# It ships its own GCC, binutils, and the Cosmopolitan Libc sysroot.
# No compilation step is needed.
NO_BUILD=	yes

# cosmocc tools are APE binaries — they need either:
#   (a) the APE binfmt loader registered with the kernel, or
#   (b) assimilation to native ELF at install time (our approach)
# We choose (b) to avoid requiring a running APE loader just for build tools.

# bash is required because cosmocc/cosmoc++ are bash wrapper scripts
RUN_DEPENDS+=	bash:shells/bash

# cosmocc is x86_64 only (the host tools; it can produce aarch64 output)
ONLY_FOR_ARCHS=		amd64
ONLY_FOR_ARCHS_REASON=	cosmocc host tools are x86_64 APE binaries

# The extracted toolchain is ~500MB
DIST_SUBDIR=	cosmocc

# Do not strip cross-compiler binaries
STRIP=		# empty

# Do not try to fix up shebangs (cosmocc has its own internal paths)
SHEBANG_FILES=	# empty
NO_MTREE=	yes

# cosmocc installs into its own prefix to avoid conflicts
COSMOCC_DIR=	${PREFIX}/cosmocc

do-install:
	@${MKDIR} ${STAGEDIR}${COSMOCC_DIR}
	@${ECHO_MSG} "===> Installing cosmocc toolchain to ${COSMOCC_DIR}"
	# Install the full toolchain
	(cd ${WRKSRC} && ${COPYTREE_BIN} bin ${STAGEDIR}${COSMOCC_DIR}/)
	(cd ${WRKSRC} && ${COPYTREE_SHARE} include ${STAGEDIR}${COSMOCC_DIR}/)
	(cd ${WRKSRC} && ${COPYTREE_SHARE} lib ${STAGEDIR}${COSMOCC_DIR}/)
	(cd ${WRKSRC} && ${COPYTREE_SHARE} libexec ${STAGEDIR}${COSMOCC_DIR}/)
	# Assimilate APE binaries to native FreeBSD ELF for host execution.
	# This removes the APE loader requirement for running the compiler itself.
	@${ECHO_MSG} "===> Assimilating APE binaries to native ELF"
	@for f in ${STAGEDIR}${COSMOCC_DIR}/bin/*; do \
		if [ -f "$$f" ] && [ -x "$$f" ]; then \
			case "$$(head -c 4 "$$f" 2>/dev/null | od -An -tx1 | tr -d ' ')" in \
			4d5a*) \
				"$$f" --assimilate 2>/dev/null && \
				${ECHO_MSG} "  assimilated: $${f##*/}" || \
				${ECHO_MSG} "  skipped: $${f##*/} (assimilate failed)" ;; \
			esac; \
		fi; \
	done
	# Create convenience symlinks in ${PREFIX}/bin
	@${MKDIR} ${STAGEDIR}${PREFIX}/bin
	${LN} -sf ../cosmocc/bin/cosmocc ${STAGEDIR}${PREFIX}/bin/cosmocc
	${LN} -sf ../cosmocc/bin/cosmoc++ ${STAGEDIR}${PREFIX}/bin/cosmoc++
	${LN} -sf ../cosmocc/bin/cosmoar ${STAGEDIR}${PREFIX}/bin/cosmoar

# Generate the packing list dynamically since the toolchain contents vary
post-install:
	@${ECHO_MSG} "===> Generating packing list"
	@(cd ${STAGEDIR}${PREFIX} && \
		${FIND} cosmocc -type f -o -type l | ${SORT}; \
		echo "bin/cosmocc"; \
		echo "bin/cosmoc++"; \
		echo "bin/cosmoar"; \
	) > ${TMPPLIST}

.include <bsd.port.mk>
