param([string]$Toolchain = 'C:/JL/pi32/bin', [string]$Zig = 'zig')
$ErrorActionPreference = 'Stop'
$repo = Resolve-Path "$PSScriptRoot/../.."
$out = New-Item -ItemType Directory -Force (Join-Path $repo 'out/br25_mflr')
$clang = Join-Path $Toolchain 'clang.exe'
$ld = Join-Path $Toolchain 'pi32v2-ld.exe'
$objcopy = Join-Path $Toolchain 'llvm-objcopy.exe'

$cflags = @(
    '-target', 'pi32v2', '-mcpu=r3', '-std=c99', '-Oz',
    '-ffreestanding', '-fno-builtin', '-fno-common',
    '-ffunction-sections', '-fdata-sections',
    '-Wall', '-Wextra', '-Werror',
    '-DLOADER_READ_ONLY=1', '-DLOADER_RUN_APP=1', '-DLOADER_WRITE_GATE=0',
    '-DLOADER_ADDRESS=0x12000',
    "-I$repo/external/m-bootloader/include"
)

Push-Location $repo
try {
    & $clang @cflags -c 'external/m-bootloader/src/core.c' -o "$out/core.o"
    if ($LASTEXITCODE) { throw 'core.c failed' }
    & $clang @cflags -c 'external/m-bootloader/src/runtime.c' -o "$out/runtime.o"
    if ($LASTEXITCODE) { throw 'runtime.c failed' }
    & $clang @cflags -c 'external/m-bootloader/src/loader.c' -o "$out/loader.o"
    if ($LASTEXITCODE) { throw 'loader.c failed' }
    & $clang @cflags -c 'tools/br25_mflr/loader_br25_target.c' -o "$out/loader_br25_target.o"
    if ($LASTEXITCODE) { throw 'loader_br25_target.c failed' }
    & $clang @cflags -c 'tools/br25_mflr/platform_br25.c' -o "$out/platform_br25.o"
    if ($LASTEXITCODE) { throw 'platform_br25.c failed' }

    & $clang -E -P -x c -DENTRY_SYMBOL=loader_entry -DRAM_ORIGIN=0x12000 -DRAM_LENGTH=0x10000 -DLOADER_BUILD 'external/m-bootloader/tools/target.ld.S' -o "$out/target.ld"
    if ($LASTEXITCODE) { throw 'target.ld failed' }

    & $ld --gc-sections -T "$out/target.ld" -Map "$out/loader.map" -o "$out/br25-mflr-ro1.elf" "$out/core.o" "$out/runtime.o" "$out/loader.o" "$out/loader_br25_target.o" "$out/platform_br25.o"
    if ($LASTEXITCODE) { throw 'link failed' }

    & $objcopy -O binary -j .text "$out/br25-mflr-ro1.elf" "$out/br25-mflr-ro1.bin"
    if ($LASTEXITCODE) { throw 'objcopy failed' }
} finally {
    Pop-Location
}

$bin = Get-Item "$out/br25-mflr-ro1.bin"
$hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $bin.FullName).Hash.ToLowerInvariant()
Write-Output ("Built: {0} ({1} bytes) sha256={2}" -f $bin.FullName, $bin.Length, $hash)

& $Zig run "$PSScriptRoot/../pack_br25.zig" -O ReleaseSmall -- loader $bin.FullName "$out/br25-mflr-ro1.transfer"
if ($LASTEXITCODE) { throw 'BR25 loader packaging failed' }
