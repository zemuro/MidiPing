param([string]$Zig = 'zig', [string]$ExeName = 'MidiPing.exe')
$ErrorActionPreference = 'Stop'
$dest = New-Item -ItemType Directory -Force (Join-Path $PSScriptRoot '../../out/midi_ping')
$exe = Join-Path $dest.FullName $ExeName
Push-Location "$PSScriptRoot/../.."
try {
    $tc = if ($env:JL_TOOLCHAIN) { $env:JL_TOOLCHAIN } else { 'C:/JL/pi32/bin' }
    & "$PSScriptRoot/../wl82_mflr/build.ps1" -Toolchain $tc
    if ($LASTEXITCODE) { throw 'WL82 loader build failed' }
    $wl82 = 'out/wl82_mflr/mflr-probe-a.bin'
    if ((Get-FileHash -LiteralPath $wl82).Hash -ne '43CD513E0F52F893EEEA295B7F1FC01F3FF262E82DFA3F91C8825915FF0344E3') {
        throw 'Expected the reviewed WL82 MFLRRO1 image'
    }
    & "$tc/clang.exe" -target pi32v2 -mcpu=r3 -Os -ffreestanding -fno-builtin -c tools/looper/lost_tempo_nand_id.c -o out/midi_ping/nand.o
    if ($LASTEXITCODE) { throw "BR25 compile failed" }
    $relocs = & "$tc/llvm-objdump.exe" -r out/midi_ping/nand.o
    if ($LASTEXITCODE -or ($relocs -match 'RELOCATION RECORDS')) { throw 'BR25 probe needs linking' }
    & "$tc/llvm-objcopy.exe" -O binary -j .text out/midi_ping/nand.o out/midi_ping/nand.text
    if ($LASTEXITCODE) { throw 'BR25 text extraction failed' }
    & $Zig run tools/pack_br25.zig -O ReleaseSmall -- nand out/midi_ping/nand.text out/midi_ping/nand.transfer out/midi_ping/nand.readmask
    if ($LASTEXITCODE) { throw 'BR25 packaging failed' }
    & "$PSScriptRoot/../br25_mflr/build.ps1" -Toolchain $tc -Zig $Zig
    if ($LASTEXITCODE) { throw 'BR25 MFLR build failed' }
    $connectors = (Resolve-Path 'external/feribot/src/windows_connectors.zig').Path
    # Zig's assembler cache does not track the contents of .incbin files.
    $payloads = @('out/midi_ping/nand.transfer','out/midi_ping/nand.readmask','out/br25_mflr/br25-mflr-ro1.transfer',$wl82)
    $hashes = foreach ($path in $payloads) { (Get-FileHash -LiteralPath $path).Hash }
    $payloadObject = Join-Path $dest.FullName 'payloads.o'
    & $Zig cc -target x86_64-windows-gnu "-DMIDIPING_PAYLOADS_$($hashes -join '_')=1" -c "$PSScriptRoot/midi_ping_br25.S" -o $payloadObject
    if ($LASTEXITCODE) { throw 'Payload assembly failed' }
    $versionFlags = @()
    if ($env:MIDIPING_VERSION) {
        if ($env:MIDIPING_VERSION -notmatch '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$') { throw 'Expected version major.minor.patch' }
        $version = [version]$env:MIDIPING_VERSION
        if ([Math]::Max($version.Major,[Math]::Max($version.Minor,$version.Build)) -gt 65535) { throw 'Windows version component exceeds 65535' }
        $versionFlags = '-rcflags', "/DMIDI_VERSION=$env:MIDIPING_VERSION", "/DMIDI_MAJOR=$($version.Major)", "/DMIDI_MINOR=$($version.Minor)", "/DMIDI_PATCH=$($version.Build)", '--'
    }
    & $Zig build-exe "$PSScriptRoot/midi_ping_window.c" $payloadObject @versionFlags "$PSScriptRoot/midi_ping.rc" -lc -lwinmm -luser32 -lgdi32 -lcfgmgr32 -lsetupapi -lcomdlg32 -ladvapi32 -target x86_64-windows-gnu -mcpu baseline -O ReleaseSmall --dep feribot "-Mroot=$PSScriptRoot/midi_ping.zig" -target x86_64-windows-gnu -mcpu baseline -O ReleaseSmall "-Mferibot=$connectors" --subsystem windows "-femit-bin=$exe"
    if ($LASTEXITCODE) { throw "Zig exited with $LASTEXITCODE" }
    & $Zig run tools/pack_br25.zig -O ReleaseSmall -- verify $exe @payloads
    if ($LASTEXITCODE) { throw 'Built executable is missing a current RAM payload' }
} finally { Pop-Location }
Get-Item -LiteralPath $exe
