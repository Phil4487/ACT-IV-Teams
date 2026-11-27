# Windows PowerShell 5.1 tray watcher for ACT-IV TEAMS.bat.
$ErrorActionPreference = 'Stop'
$script:baseDir = $PSScriptRoot
$script:errorLog = Join-Path $PSScriptRoot 'waechter.error.log'

function Write-ErrorLog([string]$Text) {
    try {
        ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Text) |
            Add-Content -LiteralPath $script:errorLog -Encoding UTF8
    } catch { }
}

try {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    # The hooks observe input timing only. Key names and text are not stored.
    # Keyboard and mouse input marked as injected by Windows is ignored.
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

public static class ToolkitInputObserver {
    private delegate IntPtr HookProc(int code, IntPtr wParam, IntPtr lParam);
    private static readonly HookProc KeyboardCallback = KeyboardHook;
    private static readonly HookProc MouseCallback = MouseHook;
    private static IntPtr keyboardHandle = IntPtr.Zero;
    private static IntPtr mouseHandle = IntPtr.Zero;
    public static long LastRealInput { get; private set; }
    public static long Now { get { return (long)(System.Diagnostics.Stopwatch.GetTimestamp() * (1000.0 / System.Diagnostics.Stopwatch.Frequency)); } }

    [StructLayout(LayoutKind.Sequential)]
    private struct KeyboardData {
        public uint vkCode, scanCode, flags, time;
        public UIntPtr extraInfo;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct Point { public int x, y; }
    [StructLayout(LayoutKind.Sequential)]
    private struct MouseData {
        public Point point;
        public uint mouseData, flags, time;
        public UIntPtr extraInfo;
    }
    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr SetWindowsHookEx(int id, HookProc proc, IntPtr module, uint thread);
    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool UnhookWindowsHookEx(IntPtr hook);
    [DllImport("user32.dll")]
    private static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr wParam, IntPtr lParam);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr GetModuleHandle(string name);

    public static void Start() {
        LastRealInput = Now;
        IntPtr module = GetModuleHandle(null);
        keyboardHandle = SetWindowsHookEx(13, KeyboardCallback, module, 0);
        if (keyboardHandle == IntPtr.Zero)
            throw new Win32Exception(Marshal.GetLastWin32Error());
        mouseHandle = SetWindowsHookEx(14, MouseCallback, module, 0);
        if (mouseHandle == IntPtr.Zero) {
            int error = Marshal.GetLastWin32Error();
            Stop();
            throw new Win32Exception(error);
        }
    }
    public static void Stop() {
        if (keyboardHandle != IntPtr.Zero) {
            UnhookWindowsHookEx(keyboardHandle);
            keyboardHandle = IntPtr.Zero;
        }
        if (mouseHandle != IntPtr.Zero) {
            UnhookWindowsHookEx(mouseHandle);
            mouseHandle = IntPtr.Zero;
        }
    }
    private static IntPtr KeyboardHook(int code, IntPtr wParam, IntPtr lParam) {
        if (code >= 0) {
            KeyboardData data = (KeyboardData)Marshal.PtrToStructure(lParam, typeof(KeyboardData));
            if ((data.flags & 0x12) == 0)
                LastRealInput = Now;
        }
        return CallNextHookEx(keyboardHandle, code, wParam, lParam);
    }
    private static IntPtr MouseHook(int code, IntPtr wParam, IntPtr lParam) {
        if (code >= 0) {
            MouseData data = (MouseData)Marshal.PtrToStructure(lParam, typeof(MouseData));
            if ((data.flags & 0x03) == 0)
                LastRealInput = Now;
        }
        return CallNextHookEx(mouseHandle, code, wParam, lParam);
    }
}
'@
}
catch {
    Write-ErrorLog ($_ | Out-String)
    try {
        [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Watcher: Startup Error')
    } catch { }
    exit 1
}

# One watcher per toolkit folder and Windows session.
$sha = [Security.Cryptography.SHA256]::Create()
try {
    $hash = ([BitConverter]::ToString($sha.ComputeHash(
        [Text.Encoding]::UTF8.GetBytes($PSScriptRoot.ToLowerInvariant())
    ))).Replace('-', '')
} finally { $sha.Dispose() }
$mutex = New-Object Threading.Mutex($false, "Local\TeamsWaechter_$hash")
$ownsMutex = $false
try { $ownsMutex = $mutex.WaitOne(0) }
catch [Threading.AbandonedMutexException] { $ownsMutex = $true }
if (-not $ownsMutex) {
    [void][System.Windows.Forms.MessageBox]::Show(
        'The watcher is already running. Use the shield icon beside the clock.', 'W.E.C.H.T.E.R'
    )
    $mutex.Dispose()
    exit 0
}

$script:timeoutSeconds = 240
$script:activity = $null
$script:inputAtStart = 0L
$script:paused = $false
$script:failure = ''
$script:stopping = $false
$script:tray = New-Object System.Windows.Forms.NotifyIcon
$script:tray.Icon = [System.Drawing.SystemIcons]::Shield
$script:tray.Text = 'W.E.C.H.T.E.R'
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$script:statusItem = $menu.Items.Add('Show Status')
$pauseItem = $menu.Items.Add('Pause')
$errorItem = $menu.Items.Add('Open Error Log')
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$quitItem = $menu.Items.Add('Quit Watcher and F15 Loop')
$script:tray.ContextMenuStrip = $menu
$script:timer = New-Object System.Windows.Forms.Timer
$script:timer.Interval = 500

function Test-Activity {
    if ($null -eq $script:activity) { return $false }
    $script:activity.Refresh()
    return (-not $script:activity.HasExited)
}

function Stop-Activity {
    if (Test-Activity) {
        # Stop only this CMD process and its PowerShell children.
        $kill = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\taskkill.exe') `
            -ArgumentList @('/PID', [string]$script:activity.Id, '/T', '/F') `
            -WindowStyle Hidden -Wait -PassThru
        try {
            if ($kill.ExitCode -ne 0 -and (Test-Activity)) {
                throw "The F15 process tree could not be stopped (code $($kill.ExitCode))."
            }
        } finally { $kill.Dispose() }
    }
    if ($null -ne $script:activity) {
        $script:activity.Dispose()
        $script:activity = $null
    }
}

function Start-Activity {
    $target = Join-Path $script:baseDir 'ACT-IV TEAMS.bat'
    if (-not (Test-Path -LiteralPath $target -PathType Leaf)) {
        throw "File missing: $target"
    }
    # CMD remains active until the BAT ends and owns the F15 PowerShell child.
    $arguments = '/d /s /c ""{0}""' -f $target
    $script:inputAtStart = [ToolkitInputObserver]::LastRealInput
    $script:activity = Start-Process `
        -FilePath (Join-Path $env:SystemRoot 'System32\cmd.exe') `
        -ArgumentList $arguments -WorkingDirectory $script:baseDir `
        -WindowStyle Hidden -PassThru `
        -RedirectStandardOutput (Join-Path $script:baseDir 'activity.stdout.log') `
        -RedirectStandardError (Join-Path $script:baseDir 'activity.stderr.log')
}

function Get-StatusText {
    if ($script:failure) { return 'Error - paused' }
    if ($script:paused) { return 'Paused' }
    if (Test-Activity) { return 'F15 loop active' }
    return 'Waiting for 240 seconds of inactivity'
}

function Update-Status {
    $text = Get-StatusText
    $script:tray.Text = 'W.E.C.H.T.E.R: ' + $text
    $script:statusItem.Text = $text + ' (Details)'
}

function Report-Failure([string]$Message) {
    $script:failure = $Message
    $script:paused = $true
    $pauseItem.Text = 'Resume / retry'
    Write-ErrorLog $Message
    try { Stop-Activity } catch { Write-ErrorLog $_.Exception.Message }
    Update-Status
    $script:tray.ShowBalloonTip(5000, 'W.E.C.H.T.E.R: Error',
        'Paused. See Status or the Error Log for details.', [System.Windows.Forms.ToolTipIcon]::Error)
}

function Show-Status {
    $idle = [int](([ToolkitInputObserver]::Now - [ToolkitInputObserver]::LastRealInput) / 1000)
    $text = (Get-StatusText) + "`r`nSeconds since last real input: $idle"
    $text += "`r`nStart after 240 seconds; send F15 every 240 seconds."
    $text += "`r`nMouse movement, mouse clicks, or keyboard input stop the F15 loop."
    if ($script:failure) { $text += "`r`n`r`n" + $script:failure }
    [void][System.Windows.Forms.MessageBox]::Show($text, 'W.E.C.H.T:E.R')
}

$script:statusItem.Add_Click({ Show-Status })
$script:tray.Add_DoubleClick({ Show-Status })
$errorItem.Add_Click({
    if (Test-Path -LiteralPath $script:errorLog) {
        Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\notepad.exe') `
            -ArgumentList ('"{0}"' -f $script:errorLog)
    } else {
        [void][System.Windows.Forms.MessageBox]::Show('No errors have been logged yet.', 'W.E.C.H.T.E.R')
    }
})
$pauseItem.Add_Click({
    try {
        if ($script:paused) {
            $script:failure = ''
            [ToolkitInputObserver]::Stop()
            [ToolkitInputObserver]::Start()
            $script:paused = $false
            $pauseItem.Text = 'Pause'
        } else {
            $script:paused = $true
            Stop-Activity
            $pauseItem.Text = 'Resume'
        }
        Update-Status
    } catch { Report-Failure $_.Exception.Message }
})
$quitItem.Add_Click({
    try {
        Stop-Activity
        $script:stopping = $true
        [System.Windows.Forms.Application]::ExitThread()
    } catch { Report-Failure $_.Exception.Message }
})
$script:timer.Add_Tick({
    if ($script:paused -or $script:stopping) { return }
    try {
        $last = [ToolkitInputObserver]::LastRealInput
        if ($null -ne $script:activity) {
            if (-not (Test-Activity)) {
                $code = $script:activity.ExitCode
                Stop-Activity
                throw "ACT-IV TEAMS.bat stopped (exit code $code). See activity.stderr.log."
            }
            if ($last -ne $script:inputAtStart) { Stop-Activity }
        }
        $idleSeconds = ([ToolkitInputObserver]::Now - $last) / 1000
        if ($null -eq $script:activity -and $idleSeconds -ge $script:timeoutSeconds) {
            Start-Activity
        }
        Update-Status
    } catch { Report-Failure $_.Exception.Message }
})

try {
    [ToolkitInputObserver]::Start()
    $script:tray.Visible = $true
    Update-Status
    $script:timer.Start()
    [System.Windows.Forms.Application]::Run()
}
catch {
    Write-ErrorLog ($_ | Out-String)
    [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Watcher: Error')
}
finally {
    $script:timer.Stop()
    [ToolkitInputObserver]::Stop()
    try { Stop-Activity } catch { Write-ErrorLog $_.Exception.Message }
    $script:tray.Visible = $false
    $script:tray.Dispose()
    $script:timer.Dispose()
    $menu.Dispose()
    if ($ownsMutex) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
