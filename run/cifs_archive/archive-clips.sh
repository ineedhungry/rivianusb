#!/bin/bash -eu

function connectionmonitor {
  while true
  do
    for _ in {1..5}
    do
      if timeout 6 /root/bin/archive-is-reachable.sh "$ARCHIVE_SERVER"
      then
        # sleep and then continue outer loop
        sleep 5
        continue 2
      fi
      sleep 1
    done
    log "connection dead, killing archive-clips"
    # Since there can be a substantial delay before rsync deletes archived
    # source files, give it an opportunity to delete them before killing it
    # hard.
    killall rsync || true
    sleep 2
    killall -9 rsync || true
    kill -9 "$1" || true
    return
  done
}

connectionmonitor $$ &

# Persistent partial directory on the share. When the car cuts USB power mid-
# upload, rsync is killed and the partially-transferred file is preserved here
# (not restarted from scratch); the next run resumes it. rsync moves a partial
# out to its final location once the file completes, so only complete files
# appear in the recordings tree. This dir is intentionally NOT deleted between
# runs; orphaned partials (whose source snapshot is gone) are pruned after a week.
partialdir=".rivianusb-partial"
mkdir -p "$ARCHIVE_MOUNT/$partialdir"
find "$ARCHIVE_MOUNT/$partialdir" -type f -mtime +7 -delete 2>/dev/null || true

rm -f /tmp/archive-rsync-cmd.log /tmp/archive-error.log

while [ -n "${1+x}" ]
do
  if ! (rsync -avhRL --info=progress2 --remove-source-files --partial --partial-dir="$partialdir" --no-perms --omit-dir-times --stats \
        --log-file=/tmp/archive-rsync-cmd.log --ignore-missing-args \
        --files-from="$2" "$1/" "$ARCHIVE_MOUNT" &> /tmp/rsynclog || [[ "$?" = "24" ]] )
  then
    cat /tmp/archive-rsync-cmd.log /tmp/rsynclog > /tmp/archive-error.log
    exit 1
  fi

  shift 2
done

kill %1 || true
