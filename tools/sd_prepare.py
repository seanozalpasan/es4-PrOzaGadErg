#!/usr/bin/env python3
"""Prepare a microSD card for the Etch-A-Sketch's save files (run on the laptop).

Creates DRAW01.BMP .. DRAW16.BMP in the card's root directory: blank (white)
240x180 drawings in exactly the format the FPGA writes later. The FPGA never
creates files or touches the FAT; it finds these files at power-up
(VGA/fat32_locator.sv) and overwrites their contents in place.

Requirements (the FPGA checks them and blinks an error otherwise):
  * FAT32 with an MBR partition table. On a Mac: Disk Utility -> View ->
    Show All Devices -> select the card DEVICE (not the volume) -> Erase ->
    Format "MS-DOS (FAT)", Scheme "Master Boot Record".
  * Run this script on the FRESHLY formatted card. Files written one after
    another onto an empty FAT32 volume are stored contiguously, and the FPGA
    relies on that: sector k of a file = its first sector + k.

Usage:
    python3 tools/sd_prepare.py /Volumes/<CARD>

Afterwards: copy pictures OFF the card freely, but don't edit, rename or
delete the DRAWxx.BMP files on the card (that can move their sectors).
To reset the card, reformat it and run this script again.
"""

import argparse
import os
import plistlib
import struct
import subprocess
import sys

# ---- image format (must match the FPGA: VGA/fat32_locator.sv FILE_BYTES) ----
WIDTH = 240                 # canvas grid width (canvas.sv)
HEIGHT = 180                # canvas grid height
NUM_COLORS = 64             # 6-bit color RRGGBB, 2 bits per channel
NUM_FILES = 16              # DRAW01 .. DRAW16 (fat32_locator.sv NUM_SLOTS)
WHITE = 0x3F                # RRGGBB = 11 11 11

FILE_HEADER_BYTES = 14
INFO_HEADER_BYTES = 40
PALETTE_BYTES = NUM_COLORS * 4
PIXEL_OFFSET = FILE_HEADER_BYTES + INFO_HEADER_BYTES + PALETTE_BYTES   # 310
ROW_BYTES = WIDTH           # 1 byte per pixel; 240 is a multiple of 4: no padding
PIXEL_BYTES = ROW_BYTES * HEIGHT                                       # 43,200
FILE_BYTES = PIXEL_OFFSET + PIXEL_BYTES                                # 43,510

# Files macOS (or Windows) may put on a fresh volume; anything else means the
# card is not freshly formatted.
SYSTEM_ENTRIES = {".fseventsd", ".Spotlight-V100", ".Trashes", ".TemporaryItems",
                  "System Volume Information"}


def file_name(slot):
    """8.3 name of save slot 0..15 -> DRAW01.BMP .. DRAW16.BMP."""
    return "DRAW%02d.BMP" % (slot + 1)


def channel(v2):
    """2-bit channel value -> 8-bit intensity (0, 85, 170, 255)."""
    return v2 * 85


def bmp_header():
    """The constant 310-byte header: file header, info header, 64-color palette.

    8-bit indexed BMP, bottom-up rows. Palette entry i is the 6-bit color
    i = RRGGBB, so each pixel byte is simply the color the screen shows.
    """
    file_header = struct.pack(
        "<2sIHHI",
        b"BM",
        FILE_BYTES,        # bfSize
        0, 0,              # reserved
        PIXEL_OFFSET)      # bfOffBits
    info_header = struct.pack(
        "<IiiHHIIiiII",
        INFO_HEADER_BYTES, # biSize
        WIDTH,
        HEIGHT,            # positive = bottom-up (first row in the file is the bottom row)
        1,                 # planes
        8,                 # bits per pixel
        0,                 # BI_RGB (no compression)
        PIXEL_BYTES,       # biSizeImage
        2835, 2835,        # 72 dpi
        NUM_COLORS,        # colors used
        0)                 # all colors important
    palette = bytearray()
    for i in range(NUM_COLORS):
        r, g, b = (i >> 4) & 3, (i >> 2) & 3, i & 3
        palette += bytes((channel(b), channel(g), channel(r), 0))   # B, G, R, reserved
    header = file_header + info_header + bytes(palette)
    assert len(header) == PIXEL_OFFSET
    return header


def blank_drawing():
    return bmp_header() + bytes([WHITE]) * PIXEL_BYTES


def volume_info(volume):
    """`diskutil info` for the volume and for its whole disk, as dicts."""
    def info(target):
        out = subprocess.run(["diskutil", "info", "-plist", target],
                             capture_output=True, check=True).stdout
        return plistlib.loads(out)
    vol = info(volume)
    disk = info(vol["ParentWholeDisk"])
    return vol, disk


def check_card(volume, force):
    """Refuse anything that isn't a fresh FAT32 + MBR volume (unless --force)."""
    if not os.path.ismount(volume):
        sys.exit("error: %s is not a mounted volume (expected /Volumes/<CARD>)" % volume)

    try:
        vol, disk = volume_info(volume)
    except (subprocess.CalledProcessError, KeyError, FileNotFoundError) as e:
        sys.exit("error: could not query %s with diskutil (%s)" % (volume, e))

    fs = vol.get("FilesystemUserVisibleName", "?")
    scheme = disk.get("Content", "?")
    print("volume:  %s  (%s, %s on %s)" % (volume, fs, scheme, vol["ParentWholeDisk"]))
    # Safety: only removable media or external drives. (Don't test "Internal":
    # a Mac's built-in SD slot reports Internal = True for the card in it.)
    if not vol.get("RemovableMediaOrExternalDevice", False):
        sys.exit("error: %s is a fixed internal disk, not an SD card" % volume)
    if "FAT32" not in fs:
        sys.exit("error: filesystem is %s; the FPGA needs MS-DOS (FAT32). Reformat the card." % fs)
    if scheme != "FDisk_partition_scheme":
        sys.exit("error: partition scheme is %s; the FPGA needs Master Boot Record. "
                 "Reformat the card DEVICE (View -> Show All Devices)." % scheme)

    existing = [e for e in os.listdir(volume)
                if e not in SYSTEM_ENTRIES and not e.startswith("._")]
    if existing and not force:
        sys.exit("error: the card is not empty (%s). Files written now might not be\n"
                 "contiguous. Reformat the card first (or use --force if you know\n"
                 "the card was just formatted)." % ", ".join(sorted(existing)[:5]))


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("volume", help="mounted card, e.g. /Volumes/NO NAME")
    parser.add_argument("--force", action="store_true",
                        help="write even if the card already has files on it")
    args = parser.parse_args()
    volume = os.path.abspath(args.volume)

    check_card(volume, args.force)

    data = blank_drawing()
    assert len(data) == FILE_BYTES
    for slot in range(NUM_FILES):
        path = os.path.join(volume, file_name(slot))
        # One file at a time, flushed to the card before the next one starts,
        # so the filesystem places them one after another.
        with open(path, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        print("wrote %s (%d bytes)" % (file_name(slot), FILE_BYTES))

    # macOS adds "._" metadata files on FAT volumes; remove them.
    subprocess.run(["dot_clean", "-m", volume], check=False)
    subprocess.run(["sync"], check=False)
    print("\nDone: %d blank drawings on the card." % NUM_FILES)
    print("Eject before removing the card:  diskutil eject \"%s\"" % volume)


if __name__ == "__main__":
    main()
