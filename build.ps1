param([string]$Zig = 'zig')
$ErrorActionPreference = 'Stop'
& "$PSScriptRoot/tools/looper/build_midi_ping.ps1" -Zig $Zig
