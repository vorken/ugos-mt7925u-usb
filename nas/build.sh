#!/bin/bash
# SPDX-License-Identifier: MIT
# Runs INSIDE a debian:12 container on the NAS (/w = the work folder).
# Builds the mt76 Wi-Fi driver of the NAS's kernel version plus the fixes in /w/patches, then checks struct
# layouts and symbols against the NAS's own BTF (compare.py). Installs nothing.
set -eo pipefail
exec > >(tee /w/build.log) 2>&1
BASE=$(cut -d' ' -f1 /w/nas/vermagic.txt)   # e.g. "6.18.15" from "6.18.15 SMP preempt mod_unload"
case $BASE in [0-9]*.[0-9]*) ;; *) echo "unexpected kernel version '$BASE' in vermagic"; exit 1;; esac
S=/w/src/linux-$BASE; MT=drivers/net/wireless/mediatek/mt76
export DEBIAN_FRONTEND=noninteractive
cd /w

echo "== [1/7] build tools (debian:12, gcc-12 = same compiler as the UGOS 6.18 kernel)"
if ! command -v pahole >/dev/null || ! command -v patch >/dev/null; then
  apt-get -qq update
  apt-get -qq install -y build-essential bc flex bison libelf-dev libssl-dev dwarves curl ca-certificates xz-utils kmod python3 cpio patch >/dev/null
fi
gcc --version | head -1; echo "pahole $(pahole --version)"

echo "== [2/7] kernel source $BASE + mt76 fixes (/w/patches)"
[ -s linux-$BASE.tar.xz ] || curl -fsSL -o linux-$BASE.tar.xz https://cdn.kernel.org/pub/linux/kernel/v${BASE%%.*}.x/linux-$BASE.tar.xz
rm -rf /w/src; mkdir -p /w/src
tar -xJf linux-$BASE.tar.xz -C /w/src
for p in /w/patches/*.patch; do
  patch -d $S -p1 --forward --quiet < "$p" || { echo "  PATCH FAILED: $p (made for 6.18.15; this kernel is $BASE)"; exit 1; }
  echo "  applied $(basename $p): $(grep -m1 '^Subject' $p | cut -c18-90)"
done

echo "== [3/7] base config from a Debian amd64 kernel package"
cat > /etc/apt/sources.list.d/extra.list <<EOF
deb http://deb.debian.org/debian trixie-backports main
deb http://deb.debian.org/debian trixie main
EOF
apt-get -qq update
pick() { apt-cache search --names-only "$1" | awk '{print $1}' | grep -vE -- '-(rt|cloud)-amd64' | sort -V | tail -1 || true; }
MM=$(echo $BASE | cut -d. -f1,2 | sed 's/\./\\./')
PKG=$(pick "^linux-image-$MM\.[0-9.+~a-z-]*-amd64-unsigned\$")
[ -n "$PKG" ] || PKG=$(pick '^linux-image-6\.[0-9.+~a-z-]*-amd64-unsigned$')
echo "base config package: ${PKG:-NONE}"; [ -n "$PKG" ]
rm -rf /w/deb; mkdir /w/deb; cd /w/deb
apt-get download "$PKG" >/dev/null
dpkg-deb --fsys-tarfile ./*.deb | tar x --wildcards './boot/config-*'
cp boot/config-* $S/.config; cd $S

echo "== [4/7] align config with the NAS (module lists) + UGOS facts"
python3 /w/align.py $S /w/nas/modules.order /w/nas/modules.builtin $S/.config
# vermagic on UGOS: "<version> SMP preempt mod_unload" -> no MODVERSIONS, no local version; modules are unsigned
scripts/config --disable MODULE_SIG --disable MODVERSIONS --set-str LOCALVERSION "" --disable LOCALVERSION_AUTO \
  --set-str SYSTEM_TRUSTED_KEYS "" --set-str SYSTEM_REVOCATION_KEYS "" \
  --enable DEBUG_INFO_BTF --enable DEBUG_INFO_BTF_MODULES --disable DEBUG_INFO_NONE --disable DEBUG_INFO_REDUCED --disable DEBUG_INFO_SPLIT
[ -f /w/extra-config.txt ] && while read -r a b; do [ -n "$a" ] && scripts/config $a $b; done < /w/extra-config.txt
make olddefconfig >/dev/null
grep -E '^CONFIG_(MT76|MT79|MT792)' .config | tr '\n' ' '; echo

echo "== [5/7] modules_prepare"
make -j"$(nproc)" modules_prepare > /w/prepare.log 2>&1 || { tail -30 /w/prepare.log; exit 1; }
echo "kernel release: $(cat include/config/kernel.release)"

echo "== [6/7] build mt76"
make -j"$(nproc)" M=$MT modules KBUILD_MODPOST_WARN=1 > /w/mt76build.log 2>&1 || { grep -iE 'error' /w/mt76build.log | head -40; exit 1; }
find $MT -name '*.ko' | sort > /w/built.txt
echo "built $(wc -l < /w/built.txt) modules:"; sed "s#$MT/##" /w/built.txt | tr '\n' ' '; echo

echo "== [7/7] verify against the NAS"
python3 /w/compare.py $S/$MT /w/nas
rm -rf /w/out; mkdir -p /w/out
while read -r k; do d=/w/out/$(dirname ${k#$MT/}); mkdir -p $d; strip --strip-debug -o $d/$(basename $k) $k; done < /w/built.txt
echo "stripped modules ready in <work folder>/out (NOT installed)"
