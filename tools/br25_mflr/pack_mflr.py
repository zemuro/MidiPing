"""Pack br25-mflr-ro1.bin into 512-byte BR25 CrcDecode transfer blocks."""
import hashlib
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / "external/jl-uboot-tool"))
from jltech.cipher import cipher_bytes, jl_crc_cipher

out = root / "out/br25_mflr"
raw = (out / "br25-mflr-ro1.bin").read_bytes()
if not 0 < len(raw) <= 0x8000:
    raise ValueError(f"Unexpected br25-mflr-ro1.bin size: {len(raw)}")

padded = raw.ljust((len(raw) + 511) // 512 * 512, b"\0")
transfer = b"".join(
    cipher_bytes(jl_crc_cipher, padded[off : off + 512])
    for off in range(0, len(padded), 512)
)
decoded = b"".join(
    cipher_bytes(jl_crc_cipher, transfer[off : off + 512])
    for off in range(0, len(transfer), 512)
)
if decoded[: len(raw)] != raw or any(decoded[len(raw) :]):
    raise ValueError("BR25 CrcDecode roundtrip mismatch")

dest = out / "br25-mflr-ro1.transfer"
dest.write_bytes(transfer)
print(
    f"Packed: {dest} ({len(transfer)} bytes, raw={len(raw)}) "
    f"sha256={hashlib.sha256(transfer).hexdigest()}"
)
