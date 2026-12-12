# Build a port as Actually Portable Executables with cosmocc.
#
# Feature:	cosmopolitan
# Usage:	USES=cosmopolitan
# Valid ARGS:	none
#
# Put "USES+=cosmopolitan" in the port's Makefile.local; the port itself
# does not change. Keep these packages in their own repository: they use a
# different ABI from native FreeBSD libraries.

.if !defined(_INCLUDE_USES_COSMOPOLITAN_MK)
_INCLUDE_USES_COSMOPOLITAN_MK=	yes
_USES_POST+=	cosmopolitan
PKGNAMESUFFIX:=	${PKGNAMESUFFIX}-cosmo

.  if !empty(cosmopolitan_ARGS)
IGNORE=		USES=cosmopolitan takes no arguments: ${cosmopolitan_ARGS}
.  endif

COSMOCC_PREFIX?=	${LOCALBASE}/cosmocc/bin
BUILD_DEPENDS+=		${COSMOCC_PREFIX}/cosmocc:devel/cosmocc

CC=		${COSMOCC_PREFIX}/cosmocc-ports
CXX=		${COSMOCC_PREFIX}/cosmoc++-ports
CPP=		${CC} -E
AR=		${COSMOCC_PREFIX}/cosmoar
RANLIB=		${TRUE}
LD=		${CC}
NM=		${COSMOCC_PREFIX}/x86_64-linux-cosmo-nm
# Stripping an APE corrupts it without an error, so never strip.
STRIP=
STRIP_CMD=	${TRUE}

_COSMO_ENV=	AR="${AR}" RANLIB="${RANLIB}" LD="${LD}" NM="${NM}" \
		STRIP="${STRIP_CMD}" \
		INSTALL="${COSMOCC_PREFIX}/cosmoinstall"
CONFIGURE_ENV+=	${_COSMO_ENV} COSMOCC_PORTS_DIR=${WRKDIR}/.cosmocc-ports
MAKE_ENV+=	COSMOCC_PORTS_DIR=${WRKDIR}/.cosmocc-ports
CONFIGURE_ARGS+=	--disable-shared --enable-static

# Cosmopolitan has no __stack_chk_fail, so the stack protector cannot link.
SSP_UNSAFE=	cosmopolitan

# The cached answers in Templates/config.site describe FreeBSD libc.
CONFIG_SITE=	/dev/null

_USES_stage+=	993:cosmopolitan-stage

.endif

.if defined(_POSTMKINCLUDED) && !defined(_INCLUDE_USES_COSMOPOLITAN_POST_MK)
_INCLUDE_USES_COSMOPOLITAN_POST_MK=	yes

# There are no shared libraries: depend on the static archive instead.
.  for _d in ${LIB_DEPENDS}
BUILD_DEPENDS+=	${LOCALBASE}/lib/${_d:C/^(lib[^:]+)\.so.*$/\1/}.a:${_d:C/^[^:]+://}
.  endfor
LIB_DEPENDS=
.undef USE_LDCONFIG

# cmake.mk asks for shared libraries through its own flags; the last one wins.
CMAKE_ARGS+=	-DBUILD_SHARED_LIBS:BOOL=OFF \
		-DCMAKE_AR:FILEPATH=${AR} -DCMAKE_RANLIB:FILEPATH=${RANLIB} \
		-DCMAKE_C_COMPILER_AR:FILEPATH=${AR} \
		-DCMAKE_C_COMPILER_RANLIB:FILEPATH=${RANLIB} \
		-DCMAKE_STRIP:FILEPATH=${STRIP_CMD}

# 1. Stage the arm64 half of each static library, which installers miss.
# 2. Fail if a native binary was staged.
# 3. Write the packing list from what was staged.
cosmopolitan-stage:
	@${FIND} ${WRKDIR} -path ${STAGEDIR} -prune -o \
		-path '*/.aarch64/*.a' -print | while read a; do \
		${FIND} ${STAGEDIR} -name "$${a##*/}" ! -path '*/.aarch64/*' | \
		while read s; do \
			${MKDIR} "$${s%/*}/.aarch64"; \
			${INSTALL} -m 644 "$$a" "$${s%/*}/.aarch64/"; \
		done; \
	done
	@bad=0; for f in $$(${FIND} ${STAGEDIR} -type f -perm +111); do \
		case "$$(${HEAD} -c 4 $$f | od -An -tx1 | ${TR} -d ' \n')" in \
		4d5a*) ${ECHO_MSG} "====> APE: $${f#${STAGEDIR}}" ;; \
		7f454c46) ${ECHO_MSG} "====> NOT an APE: $${f#${STAGEDIR}}"; bad=1 ;; \
		esac; \
	done; exit $$bad
	@${GREP} '^@' ${TMPPLIST} > ${TMPPLIST}.at || ${TRUE}
	@(cd ${STAGEDIR} && ${FIND} . \( -type f -o -type l \) | \
		${SED} 's|^\.||' | ${SORT}) > ${TMPPLIST}
	@${CAT} ${TMPPLIST}.at >> ${TMPPLIST}
.endif
