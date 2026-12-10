#!/bin/bash -eu


NAME=$(basename "$1")

if [[ "$NAME" != snap-* ]]
then
  log "invalid snapshot name"
  exit
fi

log "releasing snapshot $1"
IMAGE="/backingfiles/snapshots/$NAME/snap.bin"
umount "$IMAGE" || true

# delete the snapshot folders
rm -rf "/backingfiles/snapshots/$NAME"

CAM_MIRROR_DIR="${CAM_MIRROR_DIR:-/mutable/cam}"

# delete all obsolete links
find "${CAM_MIRROR_DIR}/" -lname "*/${NAME}/*" -delete || true

# delete empty event subfolders, but keep the top-level camera category folders
# (mindepth 2) so they still show in the recordings UI even when empty.
find "${CAM_MIRROR_DIR}/" -mindepth 2 -depth -type d -empty -exec rmdir "{}" \; || true
