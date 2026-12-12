PORTNAME=	cosmocc
DISTVERSION=	5.0.0
PORTREVISION=	1
CATEGORIES=	devel
MASTER_SITES=	https://cosmo.zip/pub/cosmocc/
DIST_SUBDIR=	cosmocc

MAINTAINER=	ports@FreeBSD.org
COMMENT=	Cosmopolitan C/C++ toolchain for Actually Portable Executables
WWW=		https://github.com/jart/cosmopolitan

ONLY_FOR_ARCHS=	amd64

USES=		zip
NO_BUILD=	yes
NO_WRKSUBDIR=	yes
STRIP=

COSMOCC_DIRS=	aarch64-linux-cosmo bin include lib libexec x86_64-linux-cosmo

do-install:
	@${MKDIR} ${STAGEDIR}${PREFIX}/cosmocc
	(cd ${WRKSRC} && ${TAR} -cf - ${COSMOCC_DIRS} LICENSE.* README.md) | \
		${TAR} -C ${STAGEDIR}${PREFIX}/cosmocc -xpf -
	${INSTALL_SCRIPT} ${FILESDIR}/cosmocc-ports.sh ${STAGEDIR}${PREFIX}/cosmocc/bin/cosmocc-ports
	${INSTALL_SCRIPT} ${FILESDIR}/cosmocc-ports.sh ${STAGEDIR}${PREFIX}/cosmocc/bin/cosmoc++-ports

post-install:
	@(cd ${STAGEDIR}${PREFIX} && ${FIND} cosmocc \( -type f -o -type l \) | \
		${SORT}) >> ${TMPPLIST}

.include <bsd.port.mk>
