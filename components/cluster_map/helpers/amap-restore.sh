#!/bin/sh
# NAC CN Wave 4 - 06 CarPlay cluster: restore the OEM Amap (Eaglet) frame on
# the instrument cluster after a CarPlay session ends.
#
# The display program draws the CarPlay map into the second fb2 buffer; on CN
# builds the stock map may not come back by itself when the session ends.
# This watcher greps the clustermap log for the "session is over" line, waits
# a moment, then pans /dev/fb2 back to the buffer that still holds the
# untouched OEM Amap frame (y=960). Self-guarding: it only acts when fb2 has
# the expected double-buffer layout (virtual_size = W,1440, two 720-row
# buffers); on any other layout it stays idle, so keeping this installed is
# harmless on firmwares we have not verified yet.

LOG=/tmp/nacu06-clustermap.log
OUT=/tmp/nacu06-amap-restore.log
FB=/sys/class/graphics/fb2
PAT="the session is over - the cluster goes back to the NAC map"

echo "$(date -u '+%F %T') amap-restore started" >> "$OUT"

last=$(grep "$PAT" "$LOG" 2>/dev/null | tail -n 1)
while :; do
    cur=$(grep "$PAT" "$LOG" 2>/dev/null | tail -n 1)
    if [ -n "$cur" ] && [ "$cur" != "$last" ]; then
        last=$cur
        usleep 250000 2>/dev/null || sleep 0
        case "$(cat "$FB/virtual_size" 2>/dev/null)" in
            *,1440)
                echo "0,960" > "$FB/pan" 2>/dev/null
                echo "$(date -u '+%T') CarPlay ended -> panned fb2 to 0,960 (now $(cat "$FB/pan" 2>/dev/null))" >> "$OUT"
                ;;
        esac
    fi
    sleep 1
done
