# Installs the app as a user would, starts it with made-up logs, works it through what a screen reader sees, checks what
# it costs while nothing happens, and removes it. It uses the signed-in user's own folders and settings, so it only runs
# on a computer that is thrown away, such as a CI runner.
param([Parameter(Mandatory)][string]$Setup, [string]$Pictures = "$PSScriptRoot/../.build/pictures")
$ErrorActionPreference = 'Stop'
if (-not $env:CI) { [Console]::Error.WriteLine('This changes your own Tokenboard. It only runs on CI.'); exit 64 }
$maximumCPUPercent = 1; $maximumPrivateMB = 40; $maximumGrowthMB = 4; $maximumThreads = 32
$settleSeconds = 10; $sampleSeconds = 20
$began = Get-Date

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms, System.Drawing
$automation = [System.Windows.Automation.AutomationElement]
$app = "$env:LOCALAPPDATA\Programs\Tokenboard\tokenboard-app.exe"
$data = "$env:LOCALAPPDATA\Tokenboard"
$log = "$env:USERPROFILE\.claude\projects\made-up\session.jsonl"
New-Item -ItemType Directory -Force $Pictures | Out-Null
$Pictures = (Resolve-Path $Pictures).Path

function Save-Screen([string]$name) {
  $area = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $image = [System.Drawing.Bitmap]::new($area.Width, $area.Height)
  [System.Drawing.Graphics]::FromImage($image).CopyFromScreen(0, 0, 0, 0, $image.Size)
  $image.Save("$Pictures\$name.png")
}
function Stop-With([string]$message) {
  Save-Screen 'failure'
  if ($process -and $process.HasExited) { $message += '; it had ended with 0x{0:X8}' -f $process.ExitCode }
  elseif ($process) { $message += "; it shows: $(@(Get-Elements | ForEach-Object { $_.Current.Name }) -join ' | ')" }
  if (Get-Command Get-ShellElements -ErrorAction SilentlyContinue) {
    Write-Host "taskbar: $(@(Get-ShellElements | ForEach-Object { "$($_.Current.Name -replace '\s+', ' ') [$($_.Current.ClassName)]" }) -join ' | ')"
    Write-Host "shell: $(@(Get-ElementsOf 'Windows.UI.Core.CoreWindow' | ForEach-Object { $_.Current.Name } | Where-Object { $_ } | Select-Object -First 60) -join ' | ')"
    Write-Host "windows: $(@(Get-Process | Where-Object MainWindowTitle | ForEach-Object { "$($_.Name) '$($_.MainWindowTitle)'" }) -join ' | ')"
  }
  Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Level = 2; StartTime = $began } -ErrorAction SilentlyContinue |
    Where-Object Message -like '*tokenboard*' | ForEach-Object { Write-Host $_.Message }
  Write-Host "Windows package check failed: $message"
  exit 1
}
function Wait-For([string]$what, [scriptblock]$condition, [int]$seconds = 20) {
  for ($end = (Get-Date).AddSeconds($seconds); (Get-Date) -lt $end; Start-Sleep -Milliseconds 200) {
    # A window may close while it is read.
    try { $found = & $condition } catch {
      if ($_.Exception.GetBaseException() -isnot [System.Windows.Automation.ElementNotAvailableException]) { throw }
      $found = $null
    }
    if ($found) { return $found }
  }
  Stop-With "no $what after $seconds seconds"
}
function Get-Windows {
  $mine = [System.Windows.Automation.PropertyCondition]::new($automation::ProcessIdProperty, $process.Id)
  $automation::RootElement.FindAll('Children', $mine)
}
function Get-Elements {
  Get-Windows | ForEach-Object { $_.FindAll('Descendants', [System.Windows.Automation.Condition]::TrueCondition) }
}
function Find-Element([string]$name) { Get-Elements | Where-Object { $_.Current.Name -like $name } | Select-Object -First 1 }
function Invoke-Element([string]$name) {
  $element = Wait-For "'$name'" { Find-Element $name }
  $element.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
}
function Get-Private { (Get-CimInstance Win32_PerfRawData_PerfProc_Process -Filter "IDProcess=$($process.Id)").WorkingSetPrivate / 1MB }

# What Windows does when someone clicks a notification: it asks for the app's activator, and starts the app for it if
# need be.
Add-Type @'
using System;
using System.Runtime.InteropServices;
[ComImport, Guid("53E31837-6600-4A81-9395-75CFFE746F94"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface INotificationActivationCallback {
  void Activate([MarshalAs(UnmanagedType.LPWStr)] string app, [MarshalAs(UnmanagedType.LPWStr)] string arguments, IntPtr data, uint count);
}
public static class Notification {
  public static void Click() {
    var activator = Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("6D0A5C1E-2B57-4F0C-9E31-5A7C42D890B6")));
    ((INotificationActivationCallback)activator).Activate("com.tokenboard.Tokenboard", "", IntPtr.Zero, 0);
  }
}
'@

# A notification in the app's name, clicked with the mouse: only a real one hands the keyboard to the app. Windows
# PowerShell shows it, because this one cannot.
function Invoke-Notification {
  powershell.exe -NoProfile -Command {
    $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
    $null = [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom, ContentType = WindowsRuntime]
    $text = [Windows.Data.Xml.Dom.XmlDocument]::new()
    $text.LoadXml('<toast duration="long"><visual><binding template="ToastGeneric"><text>Made-up reminder</text></binding></visual></toast>')
    $toast = [Windows.UI.Notifications.ToastNotification]::new($text)
    [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('com.tokenboard.Tokenboard').Show($toast)
  }
  $find = {
    Get-ElementsOf 'Windows.UI.Core.CoreWindow', 'ControlCenterWindow' | Where-Object {
      $_.Current.Name -like '*Made-up reminder*' -and $_.Current.BoundingRectangle.Width -gt 0
    } | Select-Object -Last 1
  }
  for ($i = 0; $i -lt 6 -and -not $banner; $i++) { Start-Sleep 1; $banner = & $find }
  if (-not $banner) {
    # Do Not Disturb keeps it in the list that opens from the clock.
    'the notification went straight to the list'
    Invoke-Click (Get-ShellElements | Where-Object { $_.Current.Name -match '^Notifications |^Action Center|^Clock ' } | Select-Object -Last 1)
    $banner = Wait-For 'the notification' $find
  }
  Start-Sleep 1
  Save-Screen 'notification'
  Invoke-Click $banner
}

# Install. Nobody has to be an administrator, and nothing is asked.
Start-Process -Wait $Setup '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/LOG=$Pictures\install.log"
if (-not (Test-Path $app)) { Stop-With 'it was not installed' }
if (-not (Test-Path "$([Environment]::GetFolderPath('Programs'))\Tokenboard.lnk")) { Stop-With 'it is not in the Start menu' }
$version = & $app --version | Out-String
if ($version.Trim() -ne (Get-Item $app).VersionInfo.ProductVersion) { Stop-With "it calls itself '$version'" }

. "$PSScriptRoot/windows-desktop-tools.ps1"
Clear-Desktop

# Midday, whatever the time is: just after midnight, half an hour of work would be mostly yesterday's, and the day could
# end during the check. The app follows the computer's time zone, so the zone where it is about noon now is chosen.
$zone = Get-TimeZone -ListAvailable |
  Sort-Object { [math]::Abs(([DateTime]::UtcNow + $_.GetUtcOffset([DateTime]::UtcNow)).TimeOfDay.TotalHours - 12) }, Id |
  Select-Object -First 1
Set-TimeZone -Id $zone.Id
"the time zone is $($zone.Id)"

# Half an hour of made-up work up to now.
New-Item -ItemType Directory -Force (Split-Path $log) | Out-Null
$now = [DateTime]::UtcNow
0..15 | ForEach-Object {
  $time = $now.AddMinutes(2 * $_ - 30).ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
  '{"type":"user","sessionId":"made-up","timestamp":"' + $time + '","cwd":"C:\\work\\app","message":{"content":"made up"}}'
  '{"type":"assistant","sessionId":"made-up","requestId":"r' + $_ + '","timestamp":"' + $time + '","cwd":"C:\\work\\app","message":{"id":"m' + $_ +
    '","model":"claude-sonnet-5-6","usage":{"input_tokens":1200,"cache_creation_input_tokens":0,"cache_read_input_tokens":90000,"output_tokens":800}}}'
} | Set-Content -Encoding utf8NoBOM $log

# The first start: the found tool, one button, and then the day.
$process = Start-Process $app -PassThru
$null = $process.Handle
Wait-For 'the found tool' { Find-Element '*Claude Code*' } | Out-Null
Save-Screen 'first-run'
# Nothing goes online before the user agreed. The app asks curl to, so both are looked at.
1..20 | ForEach-Object {
  if (Get-NetTCPConnection -OwningProcess $process.Id -ErrorAction SilentlyContinue) { Stop-With 'it opened a network connection' }
  if (Get-CimInstance Win32_Process -Filter "Name='curl.exe' AND ParentProcessId=$($process.Id)") { Stop-With 'it went online unasked' }
  Start-Sleep -Milliseconds 200
}
Invoke-Element 'Show My Day'
Wait-For 'today' { Find-Element 'Today' } | Out-Null
Wait-For 'the made-up tokens' { Find-Element 'Usage, *M*' } | Out-Null
Start-Sleep 1
Save-Screen 'front'
foreach ($place in "$data\ledger.sqlite", "$env:LOCALAPPDATA\com.tokenboard.Tokenboard.plist") {
  if (-not (Test-Path $place)) { Stop-With "$place is missing, where PRIVACY.md says it is" }
}
foreach ($page in 'Usage', 'Projects', 'Output', 'This week') {
  Invoke-Element "$page*"
  Wait-For "the way back from $page" { Find-Element 'Back' } | Out-Null
  Save-Screen ($page -replace ' ', '-').ToLower()
  Invoke-Element 'Back'
}

# A second start opens the copy that runs instead of a copy of its own.
$second = Start-Process $app -PassThru -Wait
if ($second.ExitCode -ne 0) { Stop-With 'a second start failed' }
if (@(Get-Process tokenboard-app).Count -ne 1) { Stop-With 'two copies run' }

# With Windows: the icon alone. Everything is remembered.
& { Start-Process -Wait $app '--quit' }
if (-not $process.WaitForExit(5000)) { Stop-With 'it did not end' }
if ($process.ExitCode -ne 0) { Stop-With "it ended with $($process.ExitCode)" }
$process = Start-Process $app '--background' -PassThru
$null = $process.Handle
Start-Sleep $settleSeconds
if ($process.HasExited) { Stop-With "it ended by itself with $($process.ExitCode)" }
if (@(Get-Elements).Count) { Stop-With 'it opened a window by itself' }
$process.Refresh(); $usedBefore = $process.TotalProcessorTime.TotalSeconds; $privateBefore = Get-Private
Start-Sleep $sampleSeconds
$process.Refresh(); $private = Get-Private; $threads = $process.Threads.Count
$percent = ($process.TotalProcessorTime.TotalSeconds - $usedBefore) / $sampleSeconds * 100
'idle CPU {0:N2}%, private memory {1:N1} MB (from {2:N1}), {3} threads' -f $percent, $private, $privateBefore, $threads
if ($percent -gt $maximumCPUPercent) { Stop-With "idle CPU is over $maximumCPUPercent%" }
if ($private -gt $maximumPrivateMB) { Stop-With "private memory is over $maximumPrivateMB MB" }
if ($private - $privateBefore -gt $maximumGrowthMB) { Stop-With "private memory grew by more than $maximumGrowthMB MB" }
if ($threads -gt $maximumThreads) { Stop-With "it has more than $maximumThreads threads" }
Clear-Desktop
Invoke-Notification
Wait-For 'the day after a click on a notification' { Find-Element 'Usage, *M*' } | Out-Null
Start-Sleep 1
Save-Screen 'from-notification'
'with its window open {0:N1} MB' -f (Get-Private)

Test-Desktop
[Notification]::Click()
$process = Wait-For 'a start for a notification' { Get-Process tokenboard-app -ErrorAction SilentlyContinue | Select-Object -First 1 }
$null = $process.Handle
Wait-For 'the day after that start' { Find-Element 'Usage, *M*' } | Out-Null

# Remove it while it runs: the app goes, the history stays.
Start-Process -Wait "$(Split-Path $app)\unins000.exe" '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART'
Wait-For 'the end of it' { -not (Test-Path $app) } | Out-Null
if (-not $process.HasExited) { Stop-With 'it still runs' }
if (Test-Path 'HKCU:\Software\Classes\AppUserModelId\com.tokenboard.Tokenboard') { Stop-With 'it left its registry entries' }
if (-not (Test-Path "$data\ledger.sqlite")) { Stop-With 'it took the history along' }
'Windows package check passed'
