#!/bin/bash

(sudo /root/bin/setup-rivianusb diagnose) &> /tmp/diagnostics.txt

"$(dirname "$0")/reload.sh" "Sync triggered"
