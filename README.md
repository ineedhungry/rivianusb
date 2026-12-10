# rivianusb

Turn a Raspberry Pi into a smart dashcam drive for your **Rivian** (R1T / R1S,
and other models that record camera footage to a USB drive).

## Intro

A Raspberry Pi (or other [SBC](## "Single Board Computer") that supports USB
OTG) can emulate a USB flash drive, so it can act as the drive your Rivian writes
**Gear Guard / Drive Cam** footage to. Because the Pi has full access to that
emulated drive, it can:

- automatically copy recordings to an archive server (NAS, etc.) when you get home
- serve a web UI to view or download the recordings
- automatically repair filesystem corruption caused by the car cutting power to
  the USB port without cleanly unmounting
- retain far more footage than fits on the drive the car sees, by snapshotting

## How it works

The Pi presents a virtual FAT32 flash drive to the car over its USB gadget/OTG
port. That virtual drive is really a large backing file managed by the Pi. The
Rivian writes footage into a top-level `GearGuardvideo/` folder on it, exactly as
it would to any USB stick. In the background the Pi periodically snapshots the
drive, mirrors everything under `GearGuardvideo/`, and archives it to your
network share — keeping a continuous record even as the car overwrites older
footage.

## Requirements

- A Raspberry Pi (or other SBC) that supports USB OTG — a **Raspberry Pi 5** is
  recommended (see [Recommended hardware](#recommended-hardware)).
- An **NVMe SSD of at least 128 GB** (Rivian's minimum) for the recordings. A
  microSD card is **not** recommended for recordings: it can't keep up with the
  car's multi-camera writes plus snapshotting and archiving. Use the microSD only
  to boot (see [Storage layout](#storage-layout)).
- A cable from the Pi's USB **data/OTG** port to the Rivian's **USB-C data port**
  (the left USB-C port on R1T/R1S). USB-A/C or C/C depending on your Pi.
- The camera drive is **FAT32** (Rivian will not read ExFAT) with a
  case-sensitive `GearGuardvideo/` folder. Setup creates this for you.

Optional:

- A case/cooler for the SBC.

### Recommended hardware

This is the tested build:

1. **Raspberry Pi 5**
2. [Geekworm X1200 5V UPS HAT for Raspberry Pi 5](https://www.amazon.com/dp/B0CRYVC8C5)
   — the battery HAT. Takes two 18650 cells, which you'll need to buy separately.
3. [Geekworm X1200-C1 metal case for Raspberry Pi 5 + X1200](https://www.amazon.com/dp/B0D5CK5JW6)
4. [GeeekPi N04 M.2 NVMe to PCIe adapter for Raspberry Pi 5](https://www.amazon.com/dp/B0CRK4YB4C)
   — supports 2230/2242/2260/2280 SSDs.
5. An **M.2 NVMe SSD, 128 GB or larger**, for the recordings.
6. A microSD card to boot from (it doesn't hold recordings, so a small one is fine).

### Wiring in the car

The Pi needs **two** USB-C connections to the car:

- **Car USB-C data port → the Raspberry Pi 5's own USB-C port.** Use the port
  you'd normally plug a USB flash drive into for Gear Guard / Drive Cam (the left
  USB-C port on R1T/R1S). This is the data link: the car sees the Pi as its
  dashcam drive.
- **Another car USB-C port → the battery HAT's USB-C input.** This is the only
  way the battery charges. The HAT powers the Pi through its pogo pins and
  bridges the gap when the car cuts USB power as it goes to sleep.

Don't plug the charging cable into the Pi's USB-C port instead: the Pi will run,
but the battery HAT won't charge (and reports that it's on battery). With the
battery HAT in use, also set `BATTERY_MONITOR_ENABLED=true` in the config for the
battery readout and safe low-battery shutdown.

### Storage layout

**Boot from a microSD and keep the recordings on an NVMe SSD** by setting
`DATA_DRIVE` in the config (e.g. `export DATA_DRIVE=/dev/nvme0n1`). Keeping the
recordings on the microSD is supported but not recommended: it's too slow for
reliable recording and wears out quickly. The named
drive is wiped and repartitioned into a small `mutable` partition plus a large
`backingfiles` partition (XFS with reflink, for snapshots) that holds the
emulated drive. A Raspberry Pi 5 with an M.2 HAT is a good fit: boot from
microSD, recordings on NVMe, USB-C OTG to the car.

## Important caveats (Rivian-specific, not fixable in software)

1. **Drive Cam (while driving) works well.** Footage recorded while you're
   driving is written to the USB drive automatically, and rivianusb archives it
   normally — this is the solid, working use case.

2. **Parked Gear Guard footage may not fully transfer.** Rivian stores parked
   Gear Guard events on the truck's internal drive and, on current firmware,
   often requires a manual "copy to USB" action to move them to the drive. If the
   car doesn't auto-write parked events to USB, no USB-emulation trick can
   capture them — the data never leaves the truck.

3. **USB-C power while parked is not guaranteed.** The Pi needs continuous power
   to catch parked events. Whether the USB-C port stays powered while the car is
   asleep depends on the vehicle's firmware/settings. The reliable fix is to
   power the Pi from a battery/UPS HAT instead of the car's USB port.

## Installing

### Quick install (existing Raspberry Pi OS / Armbian / Debian)

On a freshly-imaged Pi you can bootstrap everything with a one-liner:

```bash
curl -fsSL https://raw.githubusercontent.com/ineedhungry/rivianusb/main/install.sh | sudo bash
```

Then edit the config it drops in and complete setup:

```bash
sudo nano /rivianusb/rivianusb_setup_variables.conf
```

```bash
sudo /etc/rc.local
```

(`/rivianusb` is a symlink to the boot partition. Running `/etc/rc.local` — or
simply rebooting — fetches and runs `setup-rivianusb` for you.)

### Prebuilt image

Alternatively, for a Raspberry Pi, flash the prebuilt image and follow the
[one step setup instructions](doc/OneStepSetup.md). The annotated configuration
file, with every option documented, is at
[`pi-gen-sources/00-rivianusb-tweaks/files/rivianusb_setup_variables.conf.sample`](pi-gen-sources/00-rivianusb-tweaks/files/rivianusb_setup_variables.conf.sample).

Key settings for a Rivian:

1. Use a **FAT32** image and set `CAM_SIZE` to **at least 128G**. Do not enable
   `USE_EXFAT`.
2. Set your archive method (CIFS, rsync, rclone, or NFS) and Wifi.
3. Set `DATA_DRIVE` (e.g. `/dev/nvme0n1`) to store recordings on the NVMe SSD.

Setup pre-creates the empty, case-sensitive `GearGuardvideo` folder on the
emulated drive so the Rivian recognizes it.

### Verifying it in the car

After setup, plug the Pi into the Rivian's left USB-C port. In the Rivian, open
Gear Guard and confirm the drive is detected (e.g. the download/copy-to-USB
control becomes available). Footage recorded from that point should appear in the
web UI and be archived to your share when you're on your home wifi.

## Credits

Built on an open-source, MIT-licensed dashcam-archiving project for Raspberry Pi
([upstream repository](https://github.com/marcone/teslausb)). rivianusb adapts
the car-specific pieces for Rivian; all credit for the original design and the
bulk of the code goes to that project's authors and contributors. See
[`LICENSE`](LICENSE).

## Contributing

Issues and pull requests welcome. For changes to the core (non-Rivian) behavior,
consider contributing them upstream.
