# SPDX-License-Identifier: MIT
# Re-runs ONLY the safety gate (nas\compare.py) on the already-built mt76 tree on the NAS; on PASS copies stripped
# modules to <WorkDir>/out. Saves the build container's tools as image kbuild-tools:1 for reuse. Installs nothing.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. "$here\NasRemote.ps1"
$cfg = Get-NasConfig $here
$remote = @'
export PATH=/usr/sbin:/sbin:/usr/bin:/bin
set -e
OUT=__WORK__; SRC=$(ls -d $OUT/src/linux-* | head -1); MT=${SRC#$OUT/}/drivers/net/wireless/mediatek/mt76
[ -d $OUT/$MT ] || { echo "no built tree in $OUT/src - run Build-NasMt76.ps1 first"; exit 1; }
echo __COMPARE__ | base64 -d | gunzip > $OUT/compare.py
if ! docker image inspect kbuild-tools:1 >/dev/null 2>&1; then docker commit kbuild kbuild-tools:1 >/dev/null && echo "saved tools image kbuild-tools:1"; fi
docker run --rm -v $OUT:/w kbuild-tools:1 bash -c "
  set -e; cd /w; python3 compare.py /w/$MT /w/nas
  rm -rf /w/out; mkdir -p /w/out
  find /w/$MT -name '*.ko' | while read -r k; do r=\${k#/w/$MT/}; mkdir -p /w/out/\$(dirname \$r); strip --strip-debug -o /w/out/\$r \$k; done
  echo \"stripped modules ready in $OUT/out (NOT installed): \$(find /w/out -name '*.ko' | wc -l)\""
'@
$remote = $remote.Replace('__COMPARE__', (Get-GzB64 "$here\nas\compare.py"))
Invoke-NasScript -Config $cfg -Script $remote -Tag test
