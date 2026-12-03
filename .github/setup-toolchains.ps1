$ErrorActionPreference = 'Stop'
$dir = New-Item -ItemType Directory -Path "$env:RUNNER_TEMP/midiping-tools" -Force
function Fetch($url, $name, $expected) {
    $path = Join-Path $dir $name
    curl.exe --fail --location --silent --show-error --retry 3 --output $path $url
    if ($LASTEXITCODE -or (Get-FileHash $path).Hash -ne $expected) { throw "Download or checksum failed: $name" }
    return $path
}
$zig = Fetch 'https://ziglang.org/download/0.16.0/zig-x86_64-windows-0.16.0.zip' 'zig.zip' '68659eb5f1e4eb1437a722f1dd889c5a322c9954607f5edcf337bc3684a75a7e'
tar -xf $zig -C $dir
if ($LASTEXITCODE) { throw 'Zig extraction failed' }
"$dir/zig-x86_64-windows-0.16.0" >> $env:GITHUB_PATH

$extractor = Fetch 'https://constexpr.org/innoextract/files/innoextract-1.9-windows.zip' 'inno.zip' '6989342c9b026a00a72a38f23b62a8e6a22cc5de69805cf47d68ac2fec993065'
Expand-Archive $extractor "$dir/inno"
$jl = Fetch 'https://jl-update.oss-cn-shenzhen.aliyuncs.com/2.5.2.exe' 'jl.exe' '1ec78e3315a5987d4e82ecd002536c84240e5c832b1875beff7ce55450124ee5'
& "$dir/inno/innoextract.exe" -s -d "$dir/jl" $jl
if ($LASTEXITCODE) { throw 'JieLi extraction failed' }
$bin = Get-ChildItem "$dir/jl" -Directory | ForEach-Object { Join-Path $_.FullName 'JL/pi32/bin' } | Where-Object { Test-Path "$_/clang.exe" } | Select-Object -First 1
if (!$bin) { throw 'Missing JieLi compiler' }
"JL_TOOLCHAIN=$bin" >> $env:GITHUB_ENV
