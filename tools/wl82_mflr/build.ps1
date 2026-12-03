param([string]$Toolchain = 'C:/JL/pi32/bin')
$ErrorActionPreference = 'Stop'
$root = Resolve-Path "$PSScriptRoot/../.."
$shared = "$root/external/m-bootloader"
$out = New-Item -ItemType Directory -Force "$root/out/wl82_mflr"
$flags = '-target','pi32v2','-integrated-as','-mcpu=r3','-std=c99','-Oz','-ffreestanding','-fno-builtin','-fno-common','-ffunction-sections','-fdata-sections','-Wall','-Wextra','-Werror',"-I$PSScriptRoot/include","-I$shared/include",'-DLOADER_ADDRESS=0x1c20000','-DLOADER_READ_ONLY=1','-DLOADER_RUN_APP=1'
$objects = foreach ($file in 'core.c','platform.c','display.c','runtime.c','loader.c','loader_target.c') {
    $source = "$PSScriptRoot/src/$file"
    if (!(Test-Path $source)) { $source = "$shared/src/$file" }
    & "$Toolchain/clang.exe" @flags -c $source -o "$out/$file.o"
    if ($LASTEXITCODE) { throw "WL82 compile failed: $file" }
    "$out/$file.o"
}
& "$Toolchain/clang.exe" -E -P -x c -DENTRY_SYMBOL=loader_entry -DRAM_ORIGIN=0x1c20000 -DRAM_LENGTH=0x8000 -DLOADER_BUILD "$shared/tools/target.ld.S" -o "$out/target.ld"
if ($LASTEXITCODE) { throw 'WL82 linker script failed' }
& "$Toolchain/pi32v2-lto-wrapper.exe" --relax --gc-sections -T "$out/target.ld" "-M=$out/mflr-probe-a.map" -o "$out/mflr-probe-a.elf" @objects
if ($LASTEXITCODE) { throw 'WL82 link failed' }
& "$Toolchain/llvm-objcopy.exe" -O binary -j .text "$out/mflr-probe-a.elf" "$out/mflr-probe-a.bin"
if ($LASTEXITCODE) { throw 'WL82 image extraction failed' }
