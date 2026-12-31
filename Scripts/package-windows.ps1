# Builds the Windows app and its installer. Run on Windows with Swift, the Windows SDK and Inno Setup 6.
# Not signed: Windows warns about it when it is downloaded.
param(
  [Parameter(Mandatory)][string]$Version,
  [string]$Output = "$PSScriptRoot/../.build/artifacts"
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
function Stop-With([int]$code, [string]$message) { [Console]::Error.WriteLine($message); exit $code }

if ($Version -notmatch '^\d+\.\d+\.\d+$') { Stop-With 64 'version must use numeric semantic versioning, for example 0.1.0' }
$root = (Resolve-Path "$PSScriptRoot/..").Path
# One version for every system, in the Mac app's own list.
$list = Get-Content -Raw "$root/Resources/Info.plist"
$appVersion = [regex]::Match($list, '<key>CFBundleShortVersionString</key>\s*<string>([^<]+)</string>').Groups[1].Value
if ($appVersion -ne $Version) { Stop-With 65 "release version $Version does not match app version $appVersion" }
$discord = $env:TOKENBOARD_DISCORD_APPLICATION_ID
if ($discord -notmatch '^\d{17,20}$' -or $discord -notmatch '[1-9]') {
  Stop-With 78 'TOKENBOARD_DISCORD_APPLICATION_ID must be a 17-20 digit public application ID'
}
$programs = ${env:ProgramFiles(x86)}
$resourceCompiler = Get-ChildItem "$programs/Windows Kits/10/bin/*/x64/rc.exe" | Sort-Object { [version]$_.Directory.Parent.Name } |
  Select-Object -Last 1
$installerCompiler = Get-Item "$programs/Inno Setup 6/ISCC.exe" -ErrorAction SilentlyContinue
if (-not $resourceCompiler) { Stop-With 69 'the Windows SDK is not installed' }
if (-not $installerCompiler) { Stop-With 69 'Inno Setup 6 is not installed' }

New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$setup = "$Output\Tokenboard-$Version-windows-x64-setup.exe"
if ((Test-Path $setup) -or (Test-Path "$setup.sha256")) { Stop-With 73 "refusing to overwrite $setup" }
$stage = "$root\.build\windows-package"
if (Test-Path $stage) { Remove-Item -Recurse $stage }
New-Item -ItemType Directory $stage | Out-Null

# The icon in the sizes Windows asks for, from the one picture every system uses. An .ico is a list of pictures: a header,
# 16 bytes about each one, then the pictures.
Add-Type -AssemblyName System.Drawing
$picture = [System.Drawing.Image]::FromFile("$root\Resources\AppIcon.png")
function Get-Picture([int]$side) {
  $bitmap = [System.Drawing.Bitmap]::new($side, $side)
  $canvas = [System.Drawing.Graphics]::FromImage($bitmap)
  $canvas.InterpolationMode = 'HighQualityBicubic'
  $canvas.PixelOffsetMode = 'HighQuality'
  $canvas.DrawImage($picture, 0, 0, $side, $side)
  $stream = [System.IO.MemoryStream]::new()
  $bitmap.Save($stream, [System.Drawing.Imaging.ImageFormat]::Png)
  $canvas.Dispose(); $bitmap.Dispose()
  , $stream.ToArray()
}
$sides = 16, 20, 24, 32, 40, 48, 64, 256
$pictures = $sides | ForEach-Object { , (Get-Picture $_) }
$writer = [System.IO.BinaryWriter]::new([System.IO.File]::Create("$stage\tokenboard.ico"))
$writer.Write([uint16]0); $writer.Write([uint16]1); $writer.Write([uint16]$sides.Count)
$offset = 6 + 16 * $sides.Count
for ($index = 0; $index -lt $sides.Count; $index++) {
  $side = [byte]($sides[$index] % 256)
  $writer.Write($side); $writer.Write($side); $writer.Write([uint16]0)
  $writer.Write([uint16]1); $writer.Write([uint16]32)
  $writer.Write([uint32]$pictures[$index].Length); $writer.Write([uint32]$offset)
  $offset += $pictures[$index].Length
}
foreach ($bytes in $pictures) { $writer.Write([byte[]]$bytes) }
$writer.Close()
[System.IO.File]::WriteAllBytes("$stage\tokenboard.png", (Get-Picture 128))
$picture.Dispose()

# What Explorer shows about the program, its icon, and its manifest.
$numbers = ($Version -split '\.') -join ','
Copy-Item "$root\Resources\Windows\app.manifest" $stage
Set-Content -Encoding ascii "$stage\app.rc" @"
1 ICON "tokenboard.ico"
1 24 "app.manifest"
1 VERSIONINFO
FILEVERSION $numbers,0
PRODUCTVERSION $numbers,0
FILEOS 0x40004
FILETYPE 1
{
  BLOCK "StringFileInfo" { BLOCK "040904B0" {
    VALUE "CompanyName", "Tokenboard contributors"
    VALUE "FileDescription", "Tokenboard"
    VALUE "FileVersion", "$Version"
    VALUE "InternalName", "tokenboard-app"
    VALUE "OriginalFilename", "tokenboard-app.exe"
    VALUE "ProductName", "Tokenboard"
    VALUE "ProductVersion", "$Version"
  } }
  BLOCK "VarFileInfo" { VALUE "Translation", 0x409, 1200 }
}
"@
Push-Location $stage
& $resourceCompiler /nologo /fo app.res app.rc
Pop-Location

# Swift's own libraries go inside, so nothing has to be installed first. A program with windows, which gets no console.
$build = @(
  'build', '--package-path', $root, '--scratch-path', "$root\.build\windows-release", '-c', 'release',
  '--product', 'tokenboard-app', '--static-swift-stdlib'
) + (@('/SUBSYSTEM:WINDOWS', '/ENTRY:mainCRTStartup', '/OPT:REF', '/OPT:ICF', "$stage\app.res") | ForEach-Object { '-Xlinker', $_ })
# The SQLite package asks for the shared copy of Swift's library, which clashes with the one that goes inside. Its manifest
# leaves that out for one job of its own, by this name; there is no other way to say so.
$job = $env:GITHUB_JOB
try {
  $env:GITHUB_JOB = 'embedded-wasm-sdk-build'
  swift @build
  $folder = swift @build --show-bin-path
} finally { $env:GITHUB_JOB = $job }
Copy-Item "$folder\tokenboard-app.exe", "$root\Resources\tokenboard-pricing.json" $stage
Copy-Item -Recurse "$root\Resources\Fonts" "$stage\fonts"
[ordered]@{ version = $Version; discordApplicationID = $discord } | ConvertTo-Json -Compress |
  Set-Content -Encoding utf8NoBOM "$stage\about.json"

& $installerCompiler /Qp "/DVersion=$Version" "/DFiles=$stage" "/DOutput=$Output" "$root\Resources\Windows\installer.iss"
$sum = (Get-FileHash $setup).Hash.ToLower()
# With the line ending that shasum reads on every system.
$line = "$sum  $(Split-Path -Leaf $setup)"
Set-Content -NoNewline -Encoding ascii "$setup.sha256" "$line`n"
$line
'program {0:N1} MB, installer {1:N1} MB' -f ((Get-Item "$stage\tokenboard-app.exe").Length / 1MB), ((Get-Item $setup).Length / 1MB)
