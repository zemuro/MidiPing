param([string]$Zig = 'zig')
$ErrorActionPreference = 'Stop'
function RunZig {
    & $Zig @args
    if ($LASTEXITCODE) { throw "zig failed: $args" }
}
function RunTest([string]$path) {
    & $path
    if ($LASTEXITCODE) { throw "Test failed: $path" }
}
Push-Location $PSScriptRoot
try {
    if (!(Test-Path 'out/midi_ping/payloads.o')) { & ./build.ps1 -Zig $Zig }
    $dir = 'out/midi_ping'
    $libs = '-lwinmm','-luser32','-lgdi32','-lcfgmgr32','-lsetupapi','-lcomdlg32','-ladvapi32'
    $modules = '--dep','feribot','-Mroot=tools/looper/midi_ping.zig','-Mferibot=external/feribot/src/windows_connectors.zig'
    RunZig test @modules
    foreach ($name in 'usb','backup','wl82') {
        $exe = "$dir/test-$name.exe"
        RunZig cc "tools/looper/test_midi_ping_$name.c" "$dir/payloads.o" @libs -o $exe
        RunTest $exe
    }
    RunZig build-exe tools/looper/test_midi_ping_connectors.c "$dir/payloads.o" -lc @libs @modules "-femit-bin=$dir/test-connectors.exe"
    RunTest "$dir/test-connectors.exe"
    RunZig cc -DLOADER_ADDRESS=0x12000 -DLOADER_READ_ONLY=1 -DLOADER_RUN_APP=1 -DLOADER_WRITE_GATE=0 -Iexternal/m-bootloader/include tools/br25_mflr/test_br25_mflr.c external/m-bootloader/src/loader.c external/m-bootloader/src/core.c -o "$dir/test-br25.exe"
    RunTest "$dir/test-br25.exe"
} finally { Pop-Location }
