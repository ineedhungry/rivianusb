#!/bin/bash -eu

if [ "${BASH_SOURCE[0]}" != "$0" ]
then
  echo "${BASH_SOURCE[0]} must be executed, not sourced"
  return 1 # shouldn't use exit when sourced
fi

if [ "${FLOCKED:-}" != "$0" ]
then
  mkdir -p /backingfiles/snapshots
  if FLOCKED="$0" flock -E 99 /backingfiles/snapshots "$0" "$@" || case "$?" in
  99) echo "failed to lock snapshots dir"
      exit 99
      ;;
  *)  exit $?
      ;;
  esac
  then
    # success
    exit 0
  fi
fi

# The Rivian writes camera footage into several top-level folders on the USB
# drive (GearGuardVideo, RoadCam, IncidentCam). We mirror each of those folder
# trees, as symlinks, into a single mirror root ($CAM_MIRROR_DIR), preserving
# whatever subfolder structure the car used. Non-camera junk the car also puts
# on the drive (LOST.DIR, benchmark.log, riv_video_data.txt, etc.) is ignored
# by only mirroring the folders named in $CAM_DIRS.
CAM_DIRS="${CAM_DIRS:-GearGuardVideo RoadCam IncidentCam}"
CAM_MIRROR_DIR="${CAM_MIRROR_DIR:-/mutable/cam}"

function make_links_for_snapshot {
  local curmnt="$1"
  local finalmnt="$2"
  mkdir -p "$CAM_MIRROR_DIR"
  log "making links for $curmnt, retargeted to $finalmnt"
  local d camroot rel linkpath f
  for d in $CAM_DIRS
  do
    # keep the category folder present in the mirror even when the car hasn't
    # written anything to it, so it still shows up in the recordings UI
    mkdir -p "$CAM_MIRROR_DIR/$d"
    camroot="$curmnt/$d"
    [ -d "$camroot" ] || continue
    while IFS= read -r -d '' f
    do
      rel="${f#"$curmnt"/}"
      linkpath="$CAM_MIRROR_DIR/$rel"
      mkdir -p "$(dirname "$linkpath")"
      ln -sf "${f/"$curmnt"/$finalmnt}" "$linkpath"
    done < <(find "$camroot" -type f -print0)
  done
  log "made all links for $curmnt"
}

function snapshot {
  # since taking a snapshot doesn't take much extra space, do that first,
  # before cleaning up old snapshots to maintain free space.
  local oldnum=-1
  local newnum=0
  if stat /backingfiles/snapshots/snap-*/snap.bin > /dev/null 2>&1
  then
    oldnum=$(find /backingfiles/snapshots/snap-* -maxdepth 1 -name snap.bin | sort | tail -1 | tr -c -d '[:digit:]' | sed 's/^0*//' )
    newnum=$((oldnum + 1))
  fi
  local oldname
  local newsnapdir
  oldname=/backingfiles/snapshots/snap-$(printf "%06d" "$oldnum")/snap.bin

  # check that the previous snapshot is complete
  if [ ! -e "${oldname}.toc" ] && [ "$oldnum" != "-1" ]
  then
    log "previous snapshot was incomplete, deleting"
    rm -rf "$(dirname "$oldname")"
    newnum=$((oldnum))
    oldnum=$((oldnum - 1))
    oldname=/backingfiles/snapshots/snap-$(printf "%06d" "$oldnum")/snap.bin
  fi

  newsnapdir=/backingfiles/snapshots/snap-$(printf "%06d" $newnum)
  newsnapmnt=/tmp/snapshots/snap-$(printf "%06d" $newnum)

  local newsnapname=$newsnapdir/snap.bin
  log "taking snapshot of cam disk in $newsnapdir"

  if mount | grep /backingfiles/cam_disk.bin
  then
    echo "snapshot already mounted"
  fi

  SNAPDIR=$(dirname "$newsnapname")
  if [ ! -d "$SNAPDIR" ]
  then
    mkdir -p "$SNAPDIR"
  fi

  if [ -e "$newsnapname" ]
  then
    umount "$newsnapmnt" || true
    rm -rf "$newsnapname"
  fi

  # make a copy-on-write snapshot of the current image
  cp --reflink=always /backingfiles/cam_disk.bin "$newsnapname"
  # at this point we have a snapshot of the cam image, which is completely
  # independent of the still in-use image exposed to the car

  # create loopback and scan the partition table, this will create an additional
  # loop device in addition to the main loop device, e.g. /dev/loop0 and
  # /dev/loop0p1

  # Use -p repair arg. It works with vfat and exfat.
  LOOP=$(losetup_find_show -P "$newsnapname")
  PARTLOOP=${LOOP}p1

  if [ "$1" = "fsck" ]
  then
    fsck "$PARTLOOP" -- -p || true
  fi

  losetup -d "$LOOP"

  # if needed, manually mount the image and check/fix timestamps
  if [ "$(getconf LONG_BIT)" = "32" ] && [ "$(. /etc/os-release && echo "${VERSION_ID:-}")" = "12" ]
  then
    local -r tmpmnt=$(mktemp -d)
    /root/bin/mountimage "$newsnapname" "$tmpmnt" rw
    find "$tmpmnt" -newerat 20380101 | xargs -r touch
    umount "$tmpmnt"
    rmdir "$tmpmnt"
  fi

  while ! systemctl --quiet is-active autofs
  do
    log "waiting for autofs to be active"
    sleep 1
  done
  log "took snapshot"

  # check whether this snapshot is actually different from the previous one
  find "$newsnapmnt" -type f -printf '%s %P\n' > "${newsnapname}.toc_"
  log "comparing new snapshot with $oldname"
  if [[ ! -e "${oldname}.toc" ]] || diff "${oldname}.toc" "${newsnapname}.toc_" | grep -qe '^>'
  then
    ln -s "$newsnapmnt" "$newsnapdir/mnt"
    make_links_for_snapshot "$newsnapmnt" "$newsnapdir/mnt"
    mv "${newsnapname}.toc_" "${newsnapname}.toc"
  else
    log "new snapshot is identical to previous one, discarding"
    /root/bin/release_snapshot.sh "$newsnapdir"
    rm -rf "$newsnapdir"
  fi
}

if ! snapshot "${1:-fsck}"
then
  log "failed to take snapshot"
fi
