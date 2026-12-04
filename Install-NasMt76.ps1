# SPDX-License-Identifier: MIT
# Load / install / remove the self-built mt76 driver (built by Build-NasMt76.ps1 into <WorkDir>/out)
# together with the MT7925 firmware it is meant to run with (August 2026 build, see README "Firmware").
#   -Mode status   read-only: which mt76 files are loaded, firmware builds, Wi-Fi link, recent kernel messages
#   -Mode try      install the firmware, unload the stock mt76 modules, insmod the new ones from the build folder.
#                  The driver part is NOT persistent: a reboot brings back the stock driver (the firmware stays).
#                  Wi-Fi drops for ~30 s (use a cable connection).
#   -Mode persist  install the firmware, copy the new modules to /lib/modules/<kver>/updates/mt76 + depmod
#                  -> used at every boot; takes effect at the next reboot (or run -Mode try first)
#   -Mode undo     remove updates/mt76 + depmod (stock module files are never touched), put the original
#                  firmware back; reboot to finish
# Run "-Mode undo" BEFORE every UGOS update, then rebuild for the new kernel afterwards.
param([ValidateSet('status', 'try', 'persist', 'undo')][string]$Mode = 'status')
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. "$here\NasRemote.ps1"
$cfg = Get-NasConfig $here

# MT7925 firmware: linux-firmware commit 3c11e660d3a8 (MediaTek, 2026-08-18), patch 20260813113015a, RAM 20260813113118
$fwCommit = '3c11e660d3a8f8b35e12809b4b721a722b597148'
$fw = [ordered]@{
    'WIFI_MT7925_PATCH_MCU_1_1_hdr.bin' = '8eb46014d2a6b4124472eee7476d995008a6f40b1daffef87eb42f30d98699e1'
    'WIFI_RAM_CODE_MT7925_1_1.bin'      = '23ff53b4bb639b30481e2e06bb1688569ad1ba971b897936db539882abfbd120'
}
$fwNames = @($fw.Keys)

$remote = @'
export PATH=/usr/sbin:/sbin:/usr/bin:/bin
MODE=__MODE__; K=$(uname -r); SRC=__WORK__/out; UPD=/lib/modules/$K/updates/mt76
FW=/lib/firmware/mediatek/mt7925; FWBK=$FW/backup-original; P=__F1__; R=__F2__; HP=__H1__; HR=__H2__
# load order: core libraries first, then both chip families (only the one with hardware binds a device)
ORDER="mt76.ko mt76-usb.ko mt76-connac-lib.ko mt792x-lib.ko mt792x-usb.ko mt7921/mt7921-common.ko mt7921/mt7921u.ko mt7925/mt7925-common.ko mt7925/mt7925u.ko"
UNLOAD="mt7925u mt7921u mt7925e mt7921e mt7925_common mt7921_common mt792x_usb mt792x_lib mt76_connac_lib mt76_usb mt76"
fwbuilds() { for f in $P $R; do printf '   %-34s %s\n' $f "$(grep -aoE '20[0-9]{12}a?' $1/$f 2>/dev/null | sort -u | tr '\n' ' ')"; done; }
status() {
  echo "-- loaded mt76 modules (taint OE = out-of-tree + unsigned = this build; empty = stock UGOS driver):"
  for m in mt76 mt76_usb mt792x_lib mt792x_usb mt7921u mt7925u; do
    [ -d /sys/module/$m ] && printf '  %-12s taint=%-3s\n' $m "$(cat /sys/module/$m/taint 2>/dev/null)"
  done
  echo "-- modprobe would load mt76 from: $(modinfo -n mt76 2>/dev/null)"
  echo "-- updates dir: $([ -d $UPD ] && echo "present ($(find $UPD -name '*.ko' | wc -l) modules)" || echo absent)"
  echo "-- MT7925 firmware installed (August 2026 = 20260813...):"; fwbuilds $FW
  [ -d $FWBK ] && echo "-- original firmware backed up in $FWBK"
  echo "-- MT7925 firmware the chip loaded last:"; dmesg | grep -E 'mt7925u.*Build Time' | tail -2 | sed 's/^/   /'
  W=$(ls /sys/class/net | grep -E '^wl' | head -1)
  echo "-- wifi: ${W:-none} $( [ -n "$W" ] && iw dev $W link | head -1) $( [ -n "$W" ] && ip -4 -br addr show $W | awk '{print $3}')"
  echo "-- kernel log (mt76/wlan, last 15):"; dmesg -T | grep -iE 'mt79|mt76|wlan|semaphore|reset' | tail -15
}
fw_install() {
  echo "== installing the MT7925 firmware (August 2026)"
  ( cd /tmp && printf '%s  %s\n%s  %s\n' $HP $P $HR $R | sha256sum -c - ) || { echo "   uploaded firmware fails its SHA-256 check - stopping, nothing changed"; exit 1; }
  if [ -d $FWBK ]; then echo "   original firmware already backed up in $FWBK"
  elif [ "$(sha256sum $FW/$R 2>/dev/null | cut -d' ' -f1)" = "$HR" ]; then echo "   August firmware already installed"
  else mkdir -p $FWBK; cp -p $FW/$P $FW/$R $FWBK/ && echo "   original firmware copied to $FWBK"; fwbuilds $FWBK; fi
  mkdir -p $FW
  install -m 0644 -o root -g root /tmp/$P $FW/$P; install -m 0644 -o root -g root /tmp/$R $FW/$R
  rm -f /tmp/$P /tmp/$R; fwbuilds $FW
}
fw_restore() {
  if [ -d $FWBK ]; then
    install -m 0644 -o root -g root $FWBK/$P $FW/$P; install -m 0644 -o root -g root $FWBK/$R $FW/$R
    rm -rf $FWBK; echo "== original MT7925 firmware restored:"; fwbuilds $FW
  else echo "== no firmware backup in $FWBK - firmware left as it is"; fi
}
wait_link() {
  for i in $(seq 1 45); do
    W=$(ls /sys/class/net | grep -E '^wl' | head -1)
    if [ -n "$W" ] && iw dev $W link 2>/dev/null | grep -q Connected && ip -4 addr show $W | grep -q inet; then
      echo "   Wi-Fi back after ~$((i*2)) s"; return 0; fi
    sleep 2
  done; echo "   Wi-Fi not back after 90 s (check status; a reboot restores the stock driver)"; return 1
}
case $MODE in
  status) status ;;
  try)
    [ -f $SRC/mt76.ko ] || { echo "no build in $SRC"; exit 1; }
    fw_install
    echo "== unloading stock mt76 modules"; for m in $UNLOAD; do [ -d /sys/module/$m ] && rmmod $m && echo "   rmmod $m"; done
    echo "== loading new modules from $SRC"
    for f in $ORDER; do insmod $SRC/$f && echo "   insmod $f" || { echo "   FAILED insmod $f"; dmesg | tail -5; exit 1; }; done
    wait_link; status ;;
  persist)
    [ -f $SRC/mt76.ko ] || { echo "no build in $SRC"; exit 1; }
    fw_install
    rm -rf $UPD; mkdir -p $UPD; cp -r $SRC/. $UPD/; depmod -a $K
    echo "== installed $(find $UPD -name '*.ko' | wc -l) modules to $UPD"; for m in mt76 mt7925u mt7921u; do echo "   modprobe would use: $(modinfo -n $m)"; done
    echo "== takes effect at the next reboot" ;;
  undo)
    rm -rf $UPD; depmod -a $K; echo "== removed $UPD; modprobe now uses: $(modinfo -n mt76)"
    fw_restore; echo "== reboot to load the stock driver" ;;
esac
echo ==END
'@
$remote = $remote.Replace('__MODE__', $Mode).Replace('__F1__', $fwNames[0]).Replace('__F2__', $fwNames[1]).Replace('__H1__', $fw[$fwNames[0]]).Replace('__H2__', $fw[$fwNames[1]])

if ($Mode -in 'try', 'persist') {
    # Download the firmware on this PC, check it, and copy it to /tmp on the NAS for the script above.
    $dl = Join-Path ([IO.Path]::GetTempPath()) "mt7925-fw-$fwCommit"
    New-Item -ItemType Directory -Force $dl | Out-Null
    $paths = foreach ($n in $fwNames) {
        $p = Join-Path $dl $n
        if (-not (Test-Path $p) -or (Get-FileHash $p -Algorithm SHA256).Hash.ToLower() -ne $fw[$n]) {
            Write-Host "Downloading $n from linux-firmware ($($fwCommit.Substring(0, 12))) ..."
            Invoke-WebRequest -UseBasicParsing -OutFile $p "https://gitlab.com/kernel-firmware/linux-firmware/-/raw/$fwCommit/mediatek/mt7925/$n"
        }
        if ((Get-FileHash $p -Algorithm SHA256).Hash.ToLower() -ne $fw[$n]) { throw "SHA-256 mismatch for $n - nothing installed" }
        $p
    }
    Write-Host "Firmware SHA-256 OK. Copying it to /tmp on $($cfg.Nas) ..."
    $scpArgs = @('-O')   # classic SCP over the SSH login; UGOS confines SFTP to the shared folders
    if ($cfg.KeyPath -and (Test-Path $cfg.KeyPath)) { $scpArgs += @('-i', $cfg.KeyPath) }
    scp @scpArgs @paths "$($cfg.User)@$($cfg.Nas):/tmp"
    if ($LASTEXITCODE -ne 0) { throw "Firmware upload failed (scp exit $LASTEXITCODE) - nothing installed." }
}
Invoke-NasScript -Config $cfg -Script $remote -Tag install
