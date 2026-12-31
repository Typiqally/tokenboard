# The part of verify-windows-package.ps1 that uses the desktop as a person does: a real mouse on the icon, its menus, a
# click elsewhere, Enter, dark mode, a scaled screen and a restart of File Explorer. That script reads this one in, and
# calls Test-Desktop while the app runs with its window open; afterwards the app has ended.

Add-Type @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public static class Desktop {
  [StructLayout(LayoutKind.Sequential)] struct Id { public uint low; public int high; }
  [StructLayout(LayoutKind.Sequential)] struct Header { public int type; public int size; public Id adapter; public uint id; }
  [StructLayout(LayoutKind.Sequential)] struct GetScaleData { public Header header; public int lowest, current, highest; }
  [StructLayout(LayoutKind.Sequential)] struct SetScaleData { public Header header; public int scale; }

  [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extra);
  [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)]
  static extern IntPtr SendMessageTimeout(IntPtr window, uint message, UIntPtr word, string text, uint flags, uint wait, out UIntPtr result);
  [DllImport("user32.dll")] static extern int GetDisplayConfigBufferSizes(uint flags, out uint paths, out uint modes);
  [DllImport("user32.dll")]
  static extern int QueryDisplayConfig(uint flags, ref uint paths, byte[] pathData, ref uint modes, byte[] modeData, IntPtr topology);
  [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo(ref GetScaleData data);
  [DllImport("user32.dll")] static extern int DisplayConfigSetDeviceInfo(ref SetScaleData data);

  [StructLayout(LayoutKind.Sequential)] struct IconId { public int size; public IntPtr window; public uint id; public Guid guid; }
  [StructLayout(LayoutKind.Sequential)] struct Box { public int left, top, right, bottom; }
  [DllImport("shell32.dll")] static extern int Shell_NotifyIconGetRect(ref IconId icon, out Box box);

  /// Where Windows says the icon is: left, top, width, height.
  public static int[] IconBox(string owner) {
    var icon = new IconId { id = 1 };
    icon.size = Marshal.SizeOf(icon);
    Box box;
    foreach (var window in WindowsOf(owner, true)) {
      icon.window = window;
      if (Shell_NotifyIconGetRect(ref icon, out box) == 0) return new[] { box.left, box.top, box.right - box.left, box.bottom - box.top };
    }
    return null;
  }

  [DllImport("user32.dll", CharSet = CharSet.Unicode)]
  static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string kind, string title);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);

  /// Also those of Windows itself, such as its notifications, which the usual lists of windows leave out.
  public static IntPtr[] WindowsOf(string kind, bool hiddenToo) {
    var found = new List<IntPtr>();
    for (var window = IntPtr.Zero; (window = FindWindowEx(IntPtr.Zero, window, kind, null)) != IntPtr.Zero;)
      if (hiddenToo || IsWindowVisible(window)) found.Add(window);
    return found.ToArray();
  }

  [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr word, IntPtr value);
  [DllImport("user32.dll")] static extern int GetMenuItemCount(IntPtr menu);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)]
  static extern int GetMenuString(IntPtr menu, uint item, StringBuilder text, int length, uint flags);
  [DllImport("user32.dll")] static extern bool GetMenuItemRect(IntPtr window, IntPtr menu, uint item, out Box box);

  public class MenuLine { public string Title; public int X, Y, Width, Height; }

  /// The lines of the open menus, the newest menu first.
  public static MenuLine[] MenuLines() {
    var lines = new List<MenuLine>();
    foreach (var window in WindowsOf("#32768", false)) {
      var menu = SendMessage(window, 0x01E1, IntPtr.Zero, IntPtr.Zero);
      for (uint item = 0; item < GetMenuItemCount(menu); item++) {
        var text = new StringBuilder(256);
        Box box;
        if (GetMenuString(menu, item, text, text.Capacity, 0x400) == 0 || !GetMenuItemRect(window, menu, item, out box)) continue;
        lines.Add(new MenuLine {
          Title = text.ToString(), X = box.left, Y = box.top, Width = box.right - box.left, Height = box.bottom - box.top
        });
      }
    }
    return lines.ToArray();
  }

  /// Places in pixels, whatever the scale of the screen is.
  public static void UsePixels() { SetThreadDpiAwarenessContext(new IntPtr(-4)); }

  public static void Click(double x, double y, bool secondary) {
    UsePixels();
    SetCursorPos((int)x - 3, (int)y);
    Thread.Sleep(60);
    SetCursorPos((int)x, (int)y);
    Thread.Sleep(120);
    mouse_event(secondary ? 8u : 2u, 0, 0, 0, UIntPtr.Zero);
    Thread.Sleep(40);
    mouse_event(secondary ? 16u : 4u, 0, 0, 0, UIntPtr.Zero);
  }

  /// What Settings does after a change of the colors.
  public static void TellColorsChanged() {
    UIntPtr result;
    SendMessageTimeout(new IntPtr(0xFFFF), 0x001A, UIntPtr.Zero, "ImmersiveColorSet", 2, 2000, out result);
  }

  static Header First(int type, int size) {
    uint paths, modes;
    GetDisplayConfigBufferSizes(2, out paths, out modes);
    // A path is 72 bytes and starts with the adapter and number of its source; a mode is 64.
    var path = new byte[paths * 72];
    var mode = new byte[modes * 64];
    if (QueryDisplayConfig(2, ref paths, path, ref modes, mode, IntPtr.Zero) != 0 || paths == 0) throw new Exception("no screen");
    return new Header {
      type = type, size = size, id = BitConverter.ToUInt32(path, 8),
      adapter = new Id { low = BitConverter.ToUInt32(path, 0), high = BitConverter.ToInt32(path, 4) }
    };
  }

  /// Steps of the scale away from what Windows recommends: lowest, current, highest. Settings uses the same calls.
  public static int[] Scale() {
    var data = new GetScaleData();
    data.header = First(-3, Marshal.SizeOf(data));
    if (DisplayConfigGetDeviceInfo(ref data) != 0) throw new Exception("the scale is not known");
    return new[] { data.lowest, data.current, data.highest };
  }
  public static bool SetScale(int step) {
    var data = new SetScaleData { scale = step };
    data.header = First(-4, Marshal.SizeOf(data));
    return DisplayConfigSetDeviceInfo(ref data) == 0;
  }
}
'@
[Desktop]::UsePixels()
$colors = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'

function Get-Middle($element) {
  $box = $element.Current.BoundingRectangle
  [pscustomobject]@{ X = $box.X + $box.Width / 2; Y = $box.Y + $box.Height / 2 }
}
# What Invoke-Click takes, for what is no element of UI Automation.
function New-Place($x, $y, $width, $height) {
  [pscustomobject]@{ Current = [pscustomobject]@{ BoundingRectangle = [System.Windows.Rect]::new($x, $y, $width, $height) } }
}
function Invoke-Click($element, [switch]$Secondary) {
  $at = Get-Middle $element
  [Desktop]::Click($at.X, $at.Y, [bool]$Secondary)
}
function Get-ElementsOf([string[]]$kinds) {
  $kinds | ForEach-Object { [Desktop]::WindowsOf($_, $false) } | ForEach-Object {
    try { $automation::FromHandle($_).FindAll('Descendants', [System.Windows.Automation.Condition]::TrueCondition) }
    catch [System.Windows.Automation.ElementNotAvailableException] { }
  }
}
# The taskbar and the flyout with the icons that do not fit in it, on Windows 10 and on 11.
function Get-ShellElements { Get-ElementsOf 'Shell_TrayWnd', 'TopLevelWindowForOverflowXamlIsland', 'NotifyIconOverflowWindow' }
function Find-Icon {
  $elements = @(Get-ShellElements)
  # Not its tooltip, which says the same.
  $icon = $elements | Where-Object {
    $_.Current.ClassName -eq 'SystemTray.NormalButton' -and $_.Current.Name -like '*estimated focus*' -and -not $_.Current.IsOffscreen -and $_.Current.BoundingRectangle.Width -gt 0
  } | Select-Object -First 1
  if ($icon) { return $icon }
  # PowerShell does not see into the flyout of Windows 10, but Windows knows where each icon is.
  if ($elements | Where-Object { $_.Current.Name -eq 'Overflow Notification Area' }) {
    $box = [Desktop]::IconBox('com.tokenboard.Tokenboard.host')
    if ($box -and $box[2] -gt 0) { New-Place @box }
  }
}
# Windows 11 keeps a new icon behind the arrow beside the clock.
function Get-Icon {
  Wait-For 'the icon in the notification area' {
    # Not in a flyout that is just closing.
    if (Find-Icon) { Start-Sleep -Milliseconds 600; $icon = Find-Icon; if ($icon) { return $icon } }
    $arrow = Get-ShellElements | Where-Object {
      # The arrow has no name on Windows 10.
      $_.Current.Name -match 'hidden icons' -or ($_.Current.ClassName -eq 'Button' -and -not $_.Current.Name)
    } | Select-Object -First 1
    if ($arrow) { $script:isHidden = $true; Invoke-Click $arrow; Start-Sleep -Milliseconds 800; Find-Icon }
  }
}
function Get-Popover { Get-Windows | Where-Object { $_.Current.Name -eq 'Tokenboard' } | Select-Object -First 1 }
function Wait-Closed([string]$after) {
  Wait-For "closed window after $after" { -not (Get-Popover) } 5 | Out-Null
  # The flyout with the hidden icons takes a moment to go too.
  Start-Sleep 1
}
function Wait-Day([string]$after) {
  Wait-For "day after $after" { Find-Element 'Usage, *M*' } 8 | Out-Null
  Start-Sleep -Milliseconds 700
  if (-not (Get-Popover)) { Stop-With "the day did not stay open after $after" }
}
function Invoke-ClickElsewhere {
  $screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  [Desktop]::Click($screen.Width * 0.5, $screen.Height * 0.04, $false)
}
# The whole title, or its start: a submenu's title is followed by the choice made in it. UI Automation in PowerShell does
# not see into menus, so Windows is asked.
function Get-MenuItem([string]$title) {
  $line = Wait-For "menu item '$title'" {
    $lines = [Desktop]::MenuLines()
    @($lines | Where-Object Title -eq $title) + @($lines | Where-Object Title -like "$title*") | Select-Object -First 1
  } 8
  Start-Sleep -Milliseconds 400
  New-Place $line.X $line.Y $line.Width $line.Height
}
function Wait-NoMenu([string]$after) { Wait-For "closed menu after $after" { -not @([Desktop]::WindowsOf('#32768', $false)).Count } 5 | Out-Null }
# From 0, black, to 255.
function Get-Lightness([double]$x, [double]$y) {
  $dot = [System.Drawing.Bitmap]::new(1, 1)
  [System.Drawing.Graphics]::FromImage($dot).CopyFromScreen([int]$x, [int]$y, 0, 0, $dot.Size)
  $dot.GetPixel(0, 0).GetBrightness() * 255
}
# On the page of Windows' settings that is opening, as a person does. Windows notices a change of its registry only later.
function Get-SettingsWindow {
  $named = [System.Windows.Automation.PropertyCondition]::new($automation::NameProperty, 'Settings')
  $automation::RootElement.FindFirst('Children', $named)
}
function Switch-Notifications([string]$to) {
  $switch = Wait-For "switch for Tokenboard in Windows' settings" {
    $window = Get-SettingsWindow
    if ($window) {
      $window.FindFirst('Descendants', [System.Windows.Automation.AndCondition]::new(
        [System.Windows.Automation.PropertyCondition]::new($automation::NameProperty, 'Tokenboard'),
        [System.Windows.Automation.PropertyCondition]::new($automation::IsTogglePatternAvailableProperty, $true)
      ))
    }
  }
  Start-Sleep 1
  $toggle = $switch.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern)
  if ("$($toggle.Current.ToggleState)" -eq $to) { Stop-With "notifications were already $to in Windows' settings" }
  $toggle.Toggle()
  Wait-For "notifications $to in Windows' settings" { "$($toggle.Current.ToggleState)" -eq $to } 5 | Out-Null
  Start-Sleep 1
  (Get-SettingsWindow).GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Close()
  Wait-For "end of Windows' settings" { -not (Get-SettingsWindow) } 5 | Out-Null
}
function Open-NotificationsMenu {
  Invoke-Click (Get-Icon); Wait-Day 'a click on the icon'
  Invoke-Click (Wait-For 'the settings button' { Find-Element 'Settings' })
  Invoke-Click (Get-MenuItem 'Notifications')
}
function Send-Key([string]$key) { [System.Windows.Forms.SendKeys]::SendWait($key); Start-Sleep -Milliseconds 300 }
# On the screen, clear of the taskbar, and at the size it should have.
function Test-Place([string]$name) {
  $popover = (Get-Popover).Current.BoundingRectangle
  $area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
  Write-Host ('{0}: the window is {1} x {2} at {3}, {4}; the free part of the screen is {5} x {6}' -f
    $name, $popover.Width, $popover.Height, $popover.X, $popover.Y, $area.Width, $area.Height)
  $popover
}

# GitHub's Windows 11 has half of WSL, and keeps opening a window that asks to install the rest. It takes the keyboard, and Windows then
# closes whatever menu or popover is open. Whoever starts it now gets a program of Windows that ends at once.
function Block-LinuxPrompt {
  $options = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\wsl.exe'
  New-Item -Force $options | Out-Null
  Set-ItemProperty $options Debugger "$env:SystemRoot\System32\systray.exe"
  foreach ($prompt in @(Get-CimInstance Win32_Process -Filter "Name='wsl.exe'")) {
    $starter = Get-CimInstance Win32_Process -Filter "ProcessId=$($prompt.ParentProcessId)"
    Write-Host "ended '$($prompt.CommandLine)', started by '$($starter.Name)' $($starter.CommandLine)"
    Stop-Process -Id $prompt.ProcessId -Force -ErrorAction SilentlyContinue
  }
  Get-Process WindowsTerminal -ErrorAction SilentlyContinue | Where-Object MainWindowTitle -like '*wsl.exe*' | Stop-Process -Force
}

# Nothing else in the way: the console of the runner, a dialog of Windows, and on Windows 11 the page over the whole
# screen that asks a new user about privacy. That one is ended, not answered.
function Clear-Desktop {
  $policy = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OOBE'
  New-Item -Force $policy | Out-Null
  Set-ItemProperty $policy DisablePrivacyExperience 1 -Type DWord
  Get-Process WWAHost, UserOOBEBroker, CloudExperienceHost -ErrorAction SilentlyContinue | Stop-Process -Force
  Start-Sleep 2
  if (-not (Get-Process explorer -ErrorAction SilentlyContinue)) { Start-Process explorer; Start-Sleep 5 }
  # Windows complains about the paging file of a rented computer, and then opens its settings.
  foreach ($title in 'System Properties', 'Performance Options') {
    $named = [System.Windows.Automation.PropertyCondition]::new($automation::NameProperty, $title)
    $dialog = $automation::RootElement.FindFirst('Children', $named)
    if ($dialog) { $dialog.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Close(); Start-Sleep 2 }
  }
  Block-LinuxPrompt
  (New-Object -ComObject Shell.Application).MinimizeAll()
  Start-Sleep 1
  # The Start menu, which a first sign-in opens.
  Invoke-ClickElsewhere
  Start-Sleep 1
}

function Test-Desktop {
  # The window that a notification opened closes as any other.
  Invoke-ClickElsewhere
  Wait-Closed 'a click elsewhere, opened by a notification'

  $script:isHidden = $false
  $icon = Get-Icon
  Save-Screen 'icon'
  Invoke-Click $icon
  Wait-Day 'a click on the icon'
  Save-Screen 'from-icon'
  "the icon is behind the arrow: $script:isHidden"
  $popover = Test-Place 'plain screen'
  $area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
  if ($popover.Width -ne 350) { Stop-With "the window is $($popover.Width) wide" }
  if ($popover.Bottom -gt $area.Bottom -or $popover.Right -gt $area.Right) { Stop-With 'the window covers the taskbar or leaves the screen' }
  if ($area.Bottom - $popover.Bottom -gt 80) { Stop-With 'the window is not beside the taskbar' }
  Invoke-ClickElsewhere
  Wait-Closed 'a click elsewhere'

  # Enter on the icon, which Windows can send twice.
  $icon = Get-Icon
  if ($icon -is [System.Windows.Automation.AutomationElement]) {
    $icon.SetFocus(); Start-Sleep -Milliseconds 300
    Send-Key '{ENTER}'
    Wait-Day 'Enter on the icon'
  } else { Invoke-Click $icon; Wait-Day 'a third click on the icon' }

  Send-Key '{ESC}'
  Wait-Closed 'Escape'

  # Dragged out to the taskbar, as a user would once; then it opens and closes in turn.
  $kept = Get-ChildItem 'HKCU:\Control Panel\NotifyIconSettings' -ErrorAction SilentlyContinue |
    Where-Object { (Get-ItemProperty $_.PSPath).ExecutablePath -like '*tokenboard-app.exe' } | Select-Object -First 1
  if ($kept) {
    Set-ItemProperty $kept.PSPath IsPromoted 1 -Type DWord
    $script:isHidden = $false
    $icon = Wait-For 'the icon on the taskbar' { Find-Icon }
    Write-Host "its name is '$($icon.Current.Name -replace '\s+', ' ')'"
    Invoke-Click $icon; Wait-Day 'a click on the icon on the taskbar'
    Save-Screen 'on-taskbar'
    Invoke-Click (Find-Icon); Wait-Closed 'a click on the icon while it is open'
    if (Get-Popover) { Stop-With 'the click that closed the day opened it again' }
  }
  Invoke-Click (Get-Icon); Wait-Day 'a click on the icon'

  # The settings menu, and a choice in it that changes the day.
  Invoke-Click (Wait-For 'the settings button' { Find-Element 'Settings' })
  $headline = Get-MenuItem 'Headline'
  Save-Screen 'settings-menu'
  Invoke-Click $headline
  Start-Sleep -Milliseconds 700
  Save-Screen 'settings-submenu'
  Invoke-Click (Get-MenuItem 'Tokens')
  Wait-For 'the tokens as the headline' { Find-Element '*tokens, *estimated focus' } | Out-Null
  Save-Screen 'tokens-headline'
  Send-Key '{ESC}'
  Wait-Closed 'Escape'

  # Turned off in Windows' settings: the menu says so and leads back there. Turned on again, it says nothing.
  Start-Process 'ms-settings:notifications'
  Switch-Notifications 'Off'
  Open-NotificationsMenu
  $allow = Get-MenuItem 'Allow in Windows Settings'
  Save-Screen 'notifications-refused'
  Invoke-Click $allow
  Switch-Notifications 'On'
  Open-NotificationsMenu
  Get-MenuItem 'Weekly Insight' | Out-Null
  if (@([Desktop]::MenuLines() | Where-Object Title -like 'Allow in Windows Settings*').Count) {
    Stop-With 'the menu still says that notifications are off'
  }
  # One for the submenu, one for the menu.
  Send-Key '{ESC}'
  Send-Key '{ESC}'
  Wait-NoMenu 'Escape in the notifications menu'
  if (Get-Popover) { Send-Key '{ESC}' }
  Wait-Closed 'Escape'

  # The icon's own menu; Escape leaves everything as it is.
  Invoke-Click (Get-Icon) -Secondary
  $last = (Get-MenuItem 'Quit Tokenboard').Current.BoundingRectangle
  Save-Screen 'icon-menu'
  if ($last.Bottom -gt [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea.Bottom) { Stop-With 'the menu covers the taskbar' }
  Send-Key '{ESC}'
  Wait-NoMenu 'Escape'

  # Dark, while the window is open.
  $wasLight = (Get-ItemProperty $colors -ErrorAction SilentlyContinue)
  Invoke-Click (Get-Icon); Wait-Day 'a click on the icon'
  'AppsUseLightTheme', 'SystemUsesLightTheme' | ForEach-Object { Set-ItemProperty $colors $_ 0 -Type DWord }
  [Desktop]::TellColorsChanged()
  Start-Sleep 2
  if (-not (Get-Popover)) { Invoke-Click (Get-Icon); Wait-Day 'a click on the icon in the dark' }
  Save-Screen 'dark'
  Invoke-Click (Wait-For 'the settings button' { Find-Element 'Settings' })
  $line = (Get-MenuItem 'Headline').Current.BoundingRectangle
  Save-Screen 'dark-menu'
  $box = (Get-Popover).Current.BoundingRectangle
  if ((Get-Lightness ($box.X + 6) ($box.Y + 6)) -gt 90) { Stop-With 'the window stayed light' }
  if ((Get-Lightness ($line.X + $line.Width / 2) ($line.Y + 3)) -gt 90) { Stop-With 'the menu stayed light' }
  Send-Key '{ESC}'
  Wait-NoMenu 'Escape in the dark'
  Send-Key '{ESC}'
  Wait-Closed 'Escape in the dark'
  foreach ($name in 'AppsUseLightTheme', 'SystemUsesLightTheme') {
    $value = if ($null -ne $wasLight.$name) { $wasLight.$name } else { 1 }
    Set-ItemProperty $colors $name $value -Type DWord
  }
  [Desktop]::TellColorsChanged()

  # A scaled screen, changed while the app runs, as when a laptop is put on its desk.
  $steps = [Desktop]::Scale()
  "steps of the screen's scale: $($steps -join ', ')"
  if ($steps[2] -gt $steps[1] -and [Desktop]::SetScale($steps[1] + 1)) {
    Start-Sleep 4
    Invoke-Click (Get-Icon); Wait-Day 'a click on the icon on a scaled screen'
    Save-Screen 'scaled'
    $popover = Test-Place 'scaled screen'
    if ($popover.Width -le 350) { Stop-With 'the window did not follow the scale of the screen' }
    Send-Key '{ESC}'
    Wait-Closed 'Escape on a scaled screen'
    [Desktop]::SetScale($steps[1]) | Out-Null
    Start-Sleep 4
  } else { 'this screen has one scale only; not checked' }

  # File Explorer starts again and has forgotten every icon.
  $explorer = Get-Process explorer
  $explorer | Stop-Process -Force
  Wait-For 'a new taskbar' {
    if (-not (Get-Process explorer -ErrorAction SilentlyContinue)) { Start-Process explorer }
    @(Get-ShellElements).Count
  } 40 | Out-Null
  Start-Sleep 3
  Invoke-Click (Get-Icon); Wait-Day 'a click on the icon after File Explorer started again'
  Save-Screen 'after-explorer'
  Send-Key '{ESC}'
  Wait-Closed 'Escape after File Explorer started again'

  Invoke-Click (Get-Icon) -Secondary
  Invoke-Click (Get-MenuItem 'Quit Tokenboard')
  if (-not $process.WaitForExit(5000)) { Stop-With 'Quit in the menu of the icon did not end it' }
  'desktop checked'
}
