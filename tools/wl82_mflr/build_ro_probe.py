#!/usr/bin/env python3
"""Build MFLRRO1 read-only RAM probe from shared external/m-bootloader sources."""

from __future__ import annotations

import hashlib
import os
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT_DIR = ROOT / "out/wl82_mflr"
MB_DIR = ROOT / "external/m-bootloader"
TOOLS = Path(os.environ.get("JL_TOOLCHAIN", "C:/JL/pi32/bin"))

CFLAGS = [
    "-target", "pi32v2", "-integrated-as", "-mcpu=r3", "-std=c99", "-Oz",
    "-ffreestanding", "-fno-builtin", "-fno-common",
    "-ffunction-sections", "-fdata-sections",
    "-Wall", "-Wextra", "-Werror",
    "-I", str(Path(__file__).parent / "include"), "-I", str(MB_DIR / "include"),
]


def run(args: list[str], cwd: Path | None = None) -> str:
    res = subprocess.run(args, cwd=cwd, capture_output=True, text=True)
    if res.returncode != 0:
        raise SystemExit(f"CMD FAILED ({res.returncode}): {' '.join(args)}\n{res.stdout}\n{res.stderr}")
    return res.stdout


def build_variant(name: str, extra_defs: list[str], out_prefix: Path) -> dict:
    obj_dir = OUT_DIR / "obj" / name
    obj_dir.mkdir(parents=True, exist_ok=True)
    sources = ["core.c", "platform.c", "display.c", "runtime.c", "loader.c", "loader_target.c"]
    objs = []
    for src in sources:
        obj = obj_dir / (src + ".o")
        source = Path(__file__).parent / "src" / src
        if not source.is_file():
            source = MB_DIR / "src" / src
        run([str(TOOLS / "clang.exe"), *CFLAGS, *extra_defs, "-c", str(source), "-o", str(obj)])
        objs.append(str(obj))

    ld_script = obj_dir / "target.ld"
    run([
        str(TOOLS / "clang.exe"), "-E", "-P", "-x", "c",
        "-DENTRY_SYMBOL=loader_entry", "-DRAM_ORIGIN=0x1c20000", "-DRAM_LENGTH=0x8000",
        "-DLOADER_BUILD", str(MB_DIR / "tools/target.ld.S"), "-o", str(ld_script),
    ])

    elf = out_prefix.with_suffix(".elf")
    map_file = out_prefix.with_suffix(".map")
    lst_file = out_prefix.with_suffix(".lst")
    bin_file = out_prefix.with_suffix(".bin")

    run([
        str(TOOLS / "pi32v2-lto-wrapper.exe"),
        "--relax", "--gc-sections",
        "-T", str(ld_script),
        f"-M={map_file}",
        "-o", str(elf),
        *objs,
    ])
    run([str(TOOLS / "llvm-objcopy.exe"), "-O", "binary", "-j", ".text", str(elf), str(bin_file)])
    lst_file.write_text(run([str(TOOLS / "llvm-objdump.exe"), "-d", str(elf)]), encoding="utf-8")

    data = bin_file.read_bytes()
    assert len(data) <= 0x8000, f"{name} exceeds 32 KiB slot: {len(data)}"
    return {
        "bin": str(bin_file.relative_to(ROOT)),
        "elf": str(elf.relative_to(ROOT)),
        "map": str(map_file.relative_to(ROOT)),
        "lst": str(lst_file.relative_to(ROOT)),
        "size_bytes": len(data),
        "sha256": hashlib.sha256(data).hexdigest(),
    }


def main() -> None:
    ro_info = build_variant(
        "ro1",
        ["-DLOADER_ADDRESS=0x1c20000", "-DLOADER_READ_ONLY=1", "-DLOADER_RUN_APP=1"],
        OUT_DIR / "mflr-probe-a",
    )
    print("MFLRRO1:", ro_info["size_bytes"], "bytes, sha256 =", ro_info["sha256"])


if __name__ == "__main__":
    main()
