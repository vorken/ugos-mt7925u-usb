# SPDX-License-Identifier: MIT
# Builds the mt76 Wi-Fi driver for the NAS's own kernel version plus the fixes in .\patches, inside a throwaway
# debian:12 container on the NAS, then runs the safety gate (nas\compare.py). INSTALLS NOTHING.
# Everything lands in WorkDir from nas-config.psd1 (delete that folder to clean up). Re-runs reuse the kernel tarball.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. "$here\NasRemote.ps1"
$cfg = Get-NasConfig $here
$remote = @'
export PATH=/usr/sbin:/sbin:/usr/bin:/bin
set -e
OUT=__WORK__; K=$(uname -r)
mkdir -p $OUT/nas/btf
echo "== collecting NAS kernel facts into $OUT/nas"
for b in vmlinux mac80211 cfg80211 $(ls /sys/kernel/btf | grep -E '^mt7'); do cp /sys/kernel/btf/$b $OUT/nas/btf/; done
cp /lib/modules/$K/modules.order /lib/modules/$K/modules.builtin $OUT/nas/
grep '/mt76/' /lib/modules/$K/modules.order > $OUT/nas/mt76-modules.txt
modinfo -F vermagic mt76 > $OUT/nas/vermagic.txt
awk '{print $3}' /proc/kallsyms | sort -u > $OUT/nas/kallsyms.txt
echo "kernel: $K   btf: $(ls $OUT/nas/btf | tr '\n' ' ')"; echo "mt76 modules on NAS: $(wc -l < $OUT/nas/mt76-modules.txt)"
echo __BUILD__ | base64 -d | gunzip > $OUT/build.sh
echo __ALIGN__ | base64 -d | gunzip > $OUT/align.py
echo __COMPARE__ | base64 -d | gunzip > $OUT/compare.py
rm -rf $OUT/patches; mkdir -p $OUT/patches
echo __PATCHES__ | base64 -d | tar -xz -C $OUT/patches
echo "patches: $(ls $OUT/patches | tr '\n' ' ')"
echo __EXTRACFG__ | base64 -d | gunzip > $OUT/extra-config.txt
echo "extra config: $(tr '\n' ' ' < $OUT/extra-config.txt)"
IMG=debian:12; docker image inspect kbuild-tools:1 >/dev/null 2>&1 && IMG=kbuild-tools:1
docker rm -f kbuild >/dev/null 2>&1 || true
docker run -d --name kbuild -v $OUT:/w $IMG bash /w/build.sh >/dev/null
echo "image: $IMG"
echo "== build container started (keeps running if this window closes; log: $OUT/build.log)"
docker logs -f kbuild || true
echo "== container exit code: $(docker inspect -f '{{.State.ExitCode}}' kbuild)"
'@
$remote = $remote.Replace('__BUILD__', (Get-GzB64 "$here\nas\build.sh")).Replace('__ALIGN__', (Get-GzB64 "$here\nas\align.py")).Replace('__COMPARE__', (Get-GzB64 "$here\nas\compare.py")).Replace('__EXTRACFG__', (Get-GzB64 "$here\nas\extra-config.txt"))
$tgz = Join-Path ([IO.Path]::GetTempPath()) 'ugos-mt7925u-patches.tgz'
tar -czf $tgz -C "$here\patches" .
$remote = $remote.Replace('__PATCHES__', [Convert]::ToBase64String([IO.File]::ReadAllBytes($tgz)))
Remove-Item $tgz
Invoke-NasScript -Config $cfg -Script $remote -Tag build
