#!/bin/bash -eu

function connectionmonitor {
  while true
  do
    for _ in {1..5}
    do
      if timeout 6 /root/bin/archive-is-reachable.sh "$ARCHIVE_SERVER"
      then
        sleep 5
        continue 2
      fi
      sleep 1
    done
    log "connection dead, killing archive-clips"
    killall rsync || true
    sleep 2
    killall -9 rsync || true
    kill -9 "$1" || true
    return
  done
}

connectionmonitor $$ &

# Persistent partial directory so uploads interrupted by the car cutting power
# resume next run instead of restarting. Not deleted between runs; orphaned
# partials are pruned after a week.
partialdir=".rivianusb-partial"
mkdir -p "$ARCHIVE_MOUNT/$partialdir"
find "$ARCHIVE_MOUNT/$partialdir" -type f -mtime +7 -delete 2>/dev/null || true

rm -f /tmp/archive-rsync-cmd.log /tmp/archive-error.log

while [ -n "${1+x}" ]
do
  # Using --no-o --no-g to prevent permission errors on NFS root squashed shares
  if ! (rsync -avhRL --info=progress2 --no-o --no-g --remove-source-files --partial --partial-dir="$partialdir" --no-perms --omit-dir-times --stats \
        --log-file=/tmp/archive-rsync-cmd.log --ignore-missing-args \
        --files-from="$2" "$1/" "$ARCHIVE_MOUNT" &> /tmp/rsynclog || [[ "$?" = "24" ]] )
  then
    cat /tmp/archive-rsync-cmd.log /tmp/rsynclog > /tmp/archive-error.log
    exit 1
  fi
  shift 2
done

kill %1 || true
