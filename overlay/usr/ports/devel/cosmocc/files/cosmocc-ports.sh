#!/bin/sh
# cosmocc refuses arguments that contain spaces, but configure scripts pass
# some, such as -DPACKAGE_STRING="jq 1.8.2". Put those definitions in a header.
# The headers stay in COSMOCC_PORTS_DIR, because make's dependency files name them.
# Installed as cosmocc-ports and cosmoc++-ports.

prog=${0##*/}
n=$#
while [ "$n" -gt 0 ]; do
	x=$1
	shift
	n=$((n - 1))
	case $x in
	-D*=*' '*)
		def=${x#-D}
		dir=${COSMOCC_PORTS_DIR:?must name a directory that only the builder can write}
		mkdir -p "$dir" || exit 1
		hdr=$dir/$(printf %s "$def" | cksum | tr ' ' -).h
		if [ ! -f "$hdr" ]; then
			printf '#define %s %s\n' "${def%%=*}" "${def#*=}" > "$hdr.$$" &&
			    mv "$hdr.$$" "$hdr" || exit 1
		fi
		set -- "$@" -include "$hdr"
		;;
	*)
		set -- "$@" "$x"
		;;
	esac
done
exec "${0%/*}/${prog%-ports}" "$@"
