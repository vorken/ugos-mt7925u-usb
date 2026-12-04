# SPDX-License-Identifier: MIT
# Wi-Fi freeze logger for mt7925u on the NAS. Every 10 s appends one line to <WorkDir>/wifimon.log:
#   time  rx_MBs  tx_MBs  adapter_temp_C  signal_dBm  txrate_Mbit  load1  event
# event = FREEZE when a new "mt7925u ... Message ... timeout" appears in the kernel log, else "-".
# Runs in the background (setsid), stops at reboot or with -Mode stop. Changes nothing else.
#   -Mode start | status | report | stop
param([ValidateSet('start', 'status', 'report', 'stop')][string]$Mode = 'status')
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. "$here\NasRemote.ps1"
$cfg = Get-NasConfig $here
$remote = @'
export PATH=/usr/sbin:/sbin:/usr/bin:/bin
MODE=__MODE__; DIR=__WORK__; LOG=$DIR/wifimon.log; PIDF=$DIR/wifimon.pid; LOOP=$DIR/wifimon.sh
mkdir -p $DIR
cat > $LOOP <<'EOS'
#!/bin/sh
export PATH=/usr/sbin:/sbin:/usr/bin:/bin
LOG=$1
IF=$(ls /sys/class/net | grep -E '^wl' | head -1); IF=${IF:-wlan0}
rd() { awk -v i=$1 '$1==i":" {print $2, $10}' /proc/net/dev; }
temp() { for h in /sys/class/hwmon/hwmon*; do case "$(cat $h/name 2>/dev/null)" in mt79*) echo $(( $(cat $h/temp1_input 2>/dev/null || echo 0) / 1000 )); return;; esac; done; echo na; }
seen=$(dmesg | grep -c 'mt7925u.*Message .* timeout')
set -- $(rd $IF); pr=${1:-0}; pt=${2:-0}
[ -s $LOG ] || echo "time rx_MBs tx_MBs temp_C signal_dBm txrate_Mbit load1 event" > $LOG
while true; do
  sleep 10
  set -- $(rd $IF); r=${1:-0}; t=${2:-0}
  rx=$(awk -v a=$r -v b=$pr 'BEGIN{printf "%.1f", (a-b)/10/1e6}'); tx=$(awk -v a=$t -v b=$pt 'BEGIN{printf "%.1f", (a-b)/10/1e6}'); pr=$r; pt=$t
  L=$(iw dev $IF link 2>/dev/null); sig=$(echo "$L" | awk '/signal/{print $2}'); rate=$(echo "$L" | awk '/tx bitrate/{print $3}')
  n=$(dmesg | grep -c 'mt7925u.*Message .* timeout'); ev=-; [ "$n" -gt "$seen" ] && ev=FREEZE; seen=$n
  echo "$(date +%FT%T) $rx $tx $(temp) ${sig:-down} ${rate:-down} $(cut -d' ' -f1 /proc/loadavg) $ev" >> $LOG
done
EOS
running() { [ -f $PIDF ] && kill -0 "$(cat $PIDF)" 2>/dev/null; }
case $MODE in
  start)
    if running; then echo "already running (pid $(cat $PIDF))"; else
      setsid sh $LOOP $LOG >/dev/null 2>&1 < /dev/null & echo $! > $PIDF; sleep 12; echo "started pid $(cat $PIDF)"; fi
    echo "adapter temperature sensor: $(for h in /sys/class/hwmon/hwmon*; do n=$(cat $h/name); case $n in mt79*) echo "$h ($n)";; esac; done)"
    tail -3 $LOG ;;
  status) running && echo "running (pid $(cat $PIDF))" || echo "not running"; echo "lines: $(wc -l < $LOG 2>/dev/null)"; tail -5 $LOG ;;
  stop) running && kill "$(cat $PIDF)" && echo stopped || echo "not running"; rm -f $PIDF ;;
  report)
    [ -s $LOG ] || { echo "no log"; exit 0; }
    awk 'NR==1{next} $2<0||$3<0{next} {n++; rx+=$2; tx+=$3; if($4!="na"){tc++; ts+=$4; if($4>tmax)tmax=$4}}
         END{printf "samples %d (%.1f h)  avg rx %.1f MB/s  avg tx %.1f MB/s  avg temp %s C  max temp %s C\n", n, n*10/3600, rx/n, tx/n, (tc?sprintf("%.0f",ts/tc):"na"), (tc?tmax:"na")}' $LOG
    echo "freezes: $(grep -c FREEZE $LOG)"
    echo "-- the 2 minutes before each freeze (time rx tx temp signal rate load):"
    awk 'NR>1{buf[NR]=$0} $8=="FREEZE"{print "== FREEZE"; for(i=NR-12;i<=NR;i++) if(i in buf) print "  " buf[i]}' $LOG | tail -80 ;;
esac
'@ -replace '__MODE__', $Mode
Invoke-NasScript -Config $cfg -Script $remote -Tag wifilog
