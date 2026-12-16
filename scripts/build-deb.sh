#!/bin/bash
# Build a self-contained linux-image .deb (Image.gz + all MSM8916 DTBs +
# modules) for OpenStick / MSM8916 devices booting with lk2nd + extlinux.
#
# Inputs (environment):
#   O         kernel build directory (default: <tree>/out)
#   STAGE     modules_install root (default: $O/stage)
#   PKGVER    Debian package version (default: 1)
#   DEB_OUT   output directory for the .deb (default: current directory)
#   KVER      override kernel release (default: read from the build)
#
# Prerequisites: the tree built with
#   make O=$O ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- LOCALVERSION= \
#        Image.gz modules dtbs
#   make O=$O ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- LOCALVERSION= \
#        modules_install INSTALL_MOD_PATH=$STAGE
set -euo pipefail

SRC=$(cd "$(dirname "$0")/.." && pwd)
O=${O:-$SRC/out}
STAGE=${STAGE:-$O/stage}
DEB_OUT=${DEB_OUT:-$PWD}
PKG=$(mktemp -d)
trap 'rm -rf "$PKG"' EXIT
PKGVER=${PKGVER:-1}

if [ -z "${KVER:-}" ]; then
	if [ -s "$O/include/config/kernel.release" ]; then
		KVER=$(cat "$O/include/config/kernel.release")
	else
		echo "build-deb: $O/include/config/kernel.release missing; build the kernel first or set KVER" >&2
		exit 1
	fi
fi
VER=$KVER
NAME=linux-image-$VER
KUP=${VER%-msm8916}

[ -s "$O/arch/arm64/boot/Image.gz" ] || { echo "build-deb: $O/arch/arm64/boot/Image.gz missing" >&2; exit 1; }
[ -d "$STAGE/lib/modules/$VER" ] || { echo "build-deb: $STAGE/lib/modules/$VER missing (run modules_install INSTALL_MOD_PATH=$STAGE)" >&2; exit 1; }

rm -rf "$PKG"
mkdir -p "$PKG/DEBIAN" \
	 "$PKG/boot/dtbs/$VER/qcom" \
	 "$PKG/lib/modules"

# ---- payload --------------------------------------------------------------
install -m 0644 "$O/arch/arm64/boot/Image.gz" "$PKG/boot/vmlinuz-$VER"
install -m 0644 "$O/.config" "$PKG/boot/config-$VER"

# every MSM8916 board DTB listed in the qcom Makefile and built by
# `make dtbs`, not a hand-picked subset, so the package covers all boards.
DTBDIR="$O/arch/arm64/boot/dts/qcom"
MK="$SRC/arch/arm64/boot/dts/qcom/Makefile"
[ -d "$DTBDIR" ] || { echo "build-deb: $DTBDIR missing (run make dtbs)" >&2; exit 1; }
EXPECTED=$(grep -oE 'msm8916-[A-Za-z0-9_.-]+\.dtb' "$MK" | sort -u)
[ -n "$EXPECTED" ] || { echo "build-deb: no msm8916 dtbs listed in $MK" >&2; exit 1; }
MISSING=0
N_DTB=0
while IFS= read -r b; do
	[ -n "$b" ] || continue
	if [ ! -f "$DTBDIR/$b" ]; then
		echo "build-deb: missing $DTBDIR/$b (run make dtbs)" >&2
		MISSING=$((MISSING + 1))
		continue
	fi
	install -m 0644 "$DTBDIR/$b" "$PKG/boot/dtbs/$VER/qcom/$b"
	N_DTB=$((N_DTB + 1))
done <<EOF
$EXPECTED
EOF
echo "== dtbs: $N_DTB boards (Makefile lists $(printf '%s\n' "$EXPECTED" | wc -l)) =="
if [ "$MISSING" -ne 0 ]; then
	echo "build-deb: $MISSING msm8916 dtbs not built, refusing to package an incomplete kernel" >&2
	exit 1
fi

cp -a "$STAGE/lib/modules/$VER" "$PKG/lib/modules/"
rm -f "$PKG/lib/modules/$VER/build" "$PKG/lib/modules/$VER/source"
# drop only the depmod generated indexes (postinst regenerates them); the
# build-provided modules.order / modules.builtin* must stay in the package
rm -f "$PKG/lib/modules/$VER"/modules.alias \
	"$PKG/lib/modules/$VER"/modules.alias.bin \
	"$PKG/lib/modules/$VER"/modules.dep \
	"$PKG/lib/modules/$VER"/modules.dep.bin \
	"$PKG/lib/modules/$VER"/modules.softdep \
	"$PKG/lib/modules/$VER"/modules.symbols \
	"$PKG/lib/modules/$VER"/modules.symbols.bin \
	"$PKG/lib/modules/$VER"/modules.devname

# ---- control --------------------------------------------------------------
SIZE=$(du -sk --exclude=DEBIAN "$PKG" | cut -f1)

cat > "$PKG/DEBIAN/control" <<EOF
Package: $NAME
Version: $PKGVER
Architecture: arm64
Maintainer: local build <root@openstick-debian>
Section: kernel
Priority: optional
Depends: kmod
Provides: linux-image, linux-image-arm64
Installed-Size: $SIZE
Description: Linux kernel $VER for Qualcomm MSM8916 OpenStick devices
 Kernel Image.gz, all MSM8916 device trees from the build and the
 matching modules (msm8916-mainline $KUP with the
 OpenWrt hardware patch series).
 .
 postinst installs the image as /boot/vmlinuz (what the lk2nd extlinux
 entry loads), keeps the replaced kernel as /boot/vmlinuz-\$(uname -r),
 rewrites the extlinux entry preserving its fdt and cmdline, and runs
 depmod for the new modules.
EOF

cat > "$PKG/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e

VER="@VER@"
CONF="/boot/extlinux/extlinux.conf"
DTBDIR="/dtbs/$VER/qcom"
DEFAULT_FDT="$DTBDIR/msm8916-thwc-ufi001c.dtb"

# Pick the board DTB from the live device tree instead of guessing. The old
# code defaulted to ufi001c, which silently mis-configures every other board
# (HMUF02-V5 keeps its LEDs on GPIO 71/72/73 and needs SIM/BAT hogs).
fdt_for_board() {
	COMPAT="$(tr '\0' '\n' < /proc/device-tree/compatible 2>/dev/null | head -n 1)"
	case "$COMPAT" in
	thwc,ufi001c|thwc,ufi001b)	echo "$DTBDIR/msm8916-thwc-ufi001c.dtb" ;;
	thwc,uf896)			echo "$DTBDIR/msm8916-thwc-uf896.dtb" ;;
	yiming,uz801*)		echo "$DTBDIR/msm8916-yiming-uz801v3.dtb" ;;
	hmuf02v5,*)			echo "$DTBDIR/msm8916-generic-hmuf02v5.dtb" ;;
	uf02,*)				echo "$DTBDIR/msm8916-generic-uf02.dtb" ;;
	ufi001b,*)			echo "$DTBDIR/msm8916-generic-ufi001b.dtb" ;;
	mf800b,*)			echo "$DTBDIR/msm8916-generic-mf800b.dtb" ;;
	mf800,*)			echo "$DTBDIR/msm8916-generic-mf800.dtb" ;;
	jz08c-v50,*)			echo "$DTBDIR/msm8916-generic-jz08c-v50.dtb" ;;
	*)				echo "" ;;
	esac
}

case "$1" in
configure)
	CUR="$(uname -r)"
	NEW="/boot/vmlinuz-$VER"

	# ---- preflight: an interrupted copy here leaves lk2nd without a kernel
	# and the stick dead (LED on, no USB, no Wi-Fi). Refuse up front.
	if [ ! -s "$NEW" ]; then
		echo "linux-image-$VER: $NEW missing or empty, refusing" >&2
		exit 1
	fi
	NEWSZ=$(stat -c %s "$NEW")
	FREEK=$(df -Pk /boot | awk 'NR==2 {print $4}')
	NEEDK=$(( NEWSZ / 1024 + 2048 ))
	if [ "$FREEK" -lt "$NEEDK" ]; then
		echo "linux-image-$VER: /boot needs ${NEEDK}K, only ${FREEK}K free." >&2
		echo "  free space first (rm old /boot/vmlinuz-*), nothing was changed." >&2
		exit 1
	fi

	# keep the kernel we are replacing so a bad boot can be undone
	if [ -f /boot/vmlinuz ] && [ ! -f "/boot/vmlinuz-$CUR" ]; then
		cp -p /boot/vmlinuz "/boot/vmlinuz-$CUR" || true
	fi

	# lk2nd loads /boot/vmlinuz through extlinux: swap it atomically
	install -m 0644 "$NEW" /boot/vmlinuz.new
	sync
	if [ "$(stat -c %s /boot/vmlinuz.new)" != "$NEWSZ" ]; then
		echo "linux-image-$VER: short write to /boot/vmlinuz.new, aborting" >&2
		rm -f /boot/vmlinuz.new
		exit 1
	fi
	mv -f /boot/vmlinuz.new /boot/vmlinuz
	sync

	# ---- fdt: prefer the live board, then the previous entry, then default
	FDT="$(fdt_for_board)"
	[ -n "$FDT" ] || FDT=""
	APPEND=""
	OLD_FDT=""
	if [ -f "$CONF" ]; then
		OLD_FDT="$(sed -n 's/^[[:space:]]*fdt[[:space:]]\{1,\}//p' "$CONF" | head -n 1)"
		OLD_APPEND="$(sed -n 's/^[[:space:]]*append[[:space:]]\{1,\}//p' "$CONF" | head -n 1)"
		[ -n "$OLD_APPEND" ] && APPEND="$OLD_APPEND"
		cp -p "$CONF" "$CONF.bak" || true
	fi
	if [ -z "$FDT" ]; then
		case "$OLD_FDT" in
		*/qcom/*.dtb) [ -f "/boot$OLD_FDT" ] && FDT="$OLD_FDT" ;;
		esac
	fi
	[ -n "$FDT" ] || FDT="$DEFAULT_FDT"
	if [ ! -f "/boot$FDT" ]; then
		echo "linux-image-$VER: $FDT not shipped, keeping previous entry" >&2
		exit 1
	fi

	if [ -z "$APPEND" ]; then
		ROOTPART="$(awk '$2 == "/" { print $1; exit }' /etc/fstab)"
		case "$ROOTPART" in
		PARTUUID=*|/dev/*) APPEND="root=$ROOTPART rw rootwait console=ttyMSM0,115200" ;;
		*) APPEND="root=/dev/mmcblk0p14 rw rootwait console=ttyMSM0,115200" ;;
		esac
	fi

	mkdir -p /boot/extlinux
	# lk1st/lk2nd reject an extlinux.conf without a label
	# ("No labels in the extlinux.conf / Failed to parse extlinux.conf").
	{
		printf '# lk1st/lk2nd reject a config without a label:\n'
		printf '#   No labels in the extlinux.conf / Failed to parse extlinux.conf\n'
		printf 'default openstick\n\n'
		printf 'label openstick\n'
		printf '    linux /vmlinuz\n'
		printf '    fdt %s\n' "$FDT"
		printf '    append %s\n' "$APPEND"
	} > "$CONF.new"
	sync
	mv -f "$CONF.new" "$CONF"
	sync

	if command -v depmod >/dev/null 2>&1; then
		depmod -a "$VER" || true
	fi

	echo "linux-image-$VER: /boot/vmlinuz -> $VER, fdt $FDT"
	;;
esac

exit 0
EOF

cat > "$PKG/DEBIAN/prerm" <<'EOF'
#!/bin/sh
set -e

VER="@VER@"

case "$1" in
remove)
	# put the previous kernel back, otherwise /boot/vmlinuz would be left
	# pointing at an image whose modules are about to be removed
	PREV="$(ls -1 /boot/vmlinuz-*-msm8916 2>/dev/null | grep -v "/vmlinuz-$VER$" | head -n 1)"
	if [ -n "$PREV" ] && [ -f "$PREV" ]; then
		install -m 0644 "$PREV" /boot/vmlinuz.new
		sync
		mv -f /boot/vmlinuz.new /boot/vmlinuz
		sync
		if [ -f /boot/extlinux/extlinux.conf.bak ]; then
			cp -p /boot/extlinux/extlinux.conf.bak /boot/extlinux/extlinux.conf
		fi
		echo "linux-image-$VER: restored $PREV as /boot/vmlinuz"
	fi
	;;
esac

exit 0
EOF

sed -i "s|@VER@|$VER|g" "$PKG/DEBIAN/postinst" "$PKG/DEBIAN/prerm"
chmod 0755 "$PKG/DEBIAN/postinst" "$PKG/DEBIAN/prerm"
chmod 0644 "$PKG/DEBIAN/control"

# ---- build ----------------------------------------------------------------
mkdir -p "$DEB_OUT"
DEB="$DEB_OUT/${NAME}_${PKGVER}_arm64.deb"
rm -f "$DEB"
dpkg-deb --root-owner-group -Zzstd --build "$PKG" "$DEB"

echo "== built =="
ls -l "$DEB"
dpkg-deb --info "$DEB" | sed -n '1,20p'
echo "== payload sample =="
dpkg-deb --contents "$DEB" | grep -E "boot/|modules/$VER/modules\.|/wcn36xx\.ko|bam_dmux" | head -15 || true
echo "== module count =="
dpkg-deb --contents "$DEB" | grep -c "\.ko$"
