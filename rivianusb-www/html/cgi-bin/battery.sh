#!/bin/bash

cat << EOF
HTTP/1.0 200 OK
Content-type: application/json

EOF

# read-battery prints: "<percent> <voltage> <ac>"  (ac: 1=AC present, 0=battery, -1=unknown)
if out=$(sudo -n /root/bin/read-battery 2>/dev/null); then
  set -- $out
  pct=${1:-0}
  volt=${2:-0}
  ac=${3:--1}

  if [ "$ac" = "1" ]; then
    charging=true
  elif [ "$ac" = "0" ]; then
    charging=false
  else
    # gpiod/GPIO6 unavailable: infer from the fuel-gauge trend over ~3 minutes
    # (rising = charging, falling/flat = not, too little history = unknown).
    charging=null
    hist=/tmp/battery-history
    now=$(date +%s)
    echo "$now $volt $pct" >> "$hist" 2>/dev/null || true
    awk -v n="$now" '($1 >= n-180)' "$hist" > "$hist.tmp" 2>/dev/null && mv "$hist.tmp" "$hist" 2>/dev/null || true
    read -r ov osoc < <(awk 'NR==1{print $2, $3; exit}' "$hist" 2>/dev/null)
    span=$(awk 'NR==1{f=$1} END{print $1-f}' "$hist" 2>/dev/null)
    if [ -n "$ov" ] && [ "${span:-0}" -ge 60 ]; then
      if awk "BEGIN{ exit !((${volt})-(${ov}) >= 0.015 || (${pct})-(${osoc}) >= 1) }"; then
        charging=true
      else
        charging=false
      fi
    fi
  fi

  echo "{ \"available\": true, \"percent\": ${pct}, \"voltage\": ${volt}, \"charging\": ${charging} }"
else
  echo "{ \"available\": false }"
fi
