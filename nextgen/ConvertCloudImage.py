"""Convert DST's pinned Canonical QCOW2 image into a fixed Hyper-V disk archive."""
import argparse
import hashlib
import math
from pathlib import Path
import struct
import uuid
import zipfile
import zlib


IMAGE_SHA256 = "04e8f2461a16a44e78a370284471f29616cdd9baf1893df25807b71f985b6c94"
VIRTUAL_SIZE = 3758096384
OFFSET_MASK = 0x00FFFFFFFFFFFE00


def read_at(source, offset, size):
    source.seek(offset)
    data = source.read(size)
    if len(data) != size:
        raise ValueError("The pinned Ubuntu disk contains a truncated block.")
    return data


def raw_blocks(source):
    header = struct.unpack(">4sIQIIQIIQQIIQ", read_at(source, 0, 72))
    magic, version, backing, backing_length, bits, size, encryption, l1_size, l1_offset, _, _, snapshots, _ = header
    features, compatible, autoclear, _, _ = struct.unpack(">QQQII", read_at(source, 72, 32))
    if (magic != b"QFI\xfb" or version != 3 or backing or backing_length or bits != 16 or
            size != VIRTUAL_SIZE or encryption or snapshots or features or compatible or autoclear):
        raise ValueError("The Ubuntu image does not use the supported QCOW2 layout.")
    block_size = 1 << bits
    entries = block_size // 8
    blocks = math.ceil(size / block_size)
    if l1_size != math.ceil(blocks / entries):
        raise ValueError("The Ubuntu image has an unexpected allocation table.")
    empty = bytes(block_size)
    l1 = struct.unpack(f">{l1_size}Q", read_at(source, l1_offset, l1_size * 8))
    size_shift = 62 - (bits - 8)
    size_mask = (1 << (bits - 8)) - 1

    for pointer in l1:
        offset = pointer & OFFSET_MASK
        table = struct.unpack(f">{entries}Q", read_at(source, offset, block_size)) if offset else (0,) * entries
        for descriptor in table[:min(entries, blocks)]:
            if descriptor & (1 << 62):
                offset = descriptor & ((1 << size_shift) - 1)
                sectors = ((descriptor >> size_shift) & size_mask) + 1
                encoded = read_at(source, offset, sectors * 512 - offset % 512)
                decoded = zlib.decompress(encoded, -15, block_size)
                if len(decoded) != block_size:
                    raise ValueError("An Ubuntu disk block has the wrong expanded size.")
                yield decoded
            elif descriptor & 1 or not descriptor & OFFSET_MASK:
                yield empty
            else:
                yield read_at(source, descriptor & OFFSET_MASK, block_size)
        blocks -= min(entries, blocks)


def fixed_vhd_footer(size):
    footer = bytearray(512)
    geometry = (min(65535, size // 512 // 16 // 63) << 16) | (16 << 8) | 63
    struct.pack_into(">8sIIQI4sI4sQQIII16sB", footer, 0, b"conectix", 2, 0x10000,
                     0xffffffffffffffff, 0, b"DST ", 0x10000, b"Wi2k", size,
                     size, geometry, 2, 0, uuid.uuid4().bytes, 0)
    struct.pack_into(">I", footer, 64, (~sum(footer)) & 0xffffffff)
    return footer


def convert(source, destination):
    if source.stat().st_size != 621284352:
        raise ValueError("Unexpected Ubuntu image size.")
    with source.open("rb") as image:
        if hashlib.file_digest(image, "sha256").hexdigest() != IMAGE_SHA256:
            raise ValueError("Ubuntu image checksum mismatch.")
        with zipfile.ZipFile(destination, "x", compression=zipfile.ZIP_DEFLATED, compresslevel=1) as archive:
            with archive.open("ubuntu.vhd", "w", force_zip64=True) as disk:
                for block in raw_blocks(image):
                    disk.write(block)
                disk.write(fixed_vhd_footer(VIRTUAL_SIZE))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    options = parser.parse_args()
    convert(options.source, options.destination)
