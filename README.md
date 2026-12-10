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

- A Raspberry Pi (or other SBC) that supports USB OTG.
- Storage **at least 128 GB** (Rivian's minimum) — a microSD card, or an NVMe/SSD
  (see [Storage layout](#storage-layout)).
- A cable from the Pi's USB **data/OTG** port to the Rivian's **USB-C data port**
  (the left USB-C port on R1T/R1S). USB-A/C or C/C depending on your Pi.
- The camera drive is **FAT32** (Rivian will not read ExFAT) with a
  case-sensitive `GearGuardvideo/` folder. Setup creates this for you.

Optional:

- A case/cooler for the SBC.
- A UPS/battery HAT to keep the Pi powered while the car is parked/asleep
  (recommended if you want any chance of capturing parked footage — see caveats).

### Storage layout

By default the boot drive also holds the recordings. You can instead **boot from
a microSD and keep the recordings on a separate NVMe/SSD** by setting
`DATA_DRIVE` in the config (e.g. `export DATA_DRIVE=/dev/nvme0n1`). The named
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
3. Optionally set `DATA_DRIVE` to store recordings on a separate NVMe/SSD.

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
