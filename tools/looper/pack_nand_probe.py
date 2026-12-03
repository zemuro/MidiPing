"""Build exactly one BR25 recovery transfer with an empty result mailbox."""
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / "external/jl-uboot-tool"))
from jltech.cipher import cipher_bytes, jl_crc_cipher

folder = root / "out/midi_ping"
code = (folder / "nand.text").read_bytes()
if not 0 < len(code) <= 0x180:
    raise ValueError("BR25 probe overlaps the result mailbox")
(folder / "nand.transfer").write_bytes(cipher_bytes(jl_crc_cipher, code.ljust(512, b'\0')))
(folder / "nand.readmask").write_bytes(cipher_bytes(jl_crc_cipher, bytes(12)))
