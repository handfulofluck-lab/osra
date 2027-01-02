# #624: an update and a removal of OSRA Kids close its tray program (OSRA.exe) for everybody, and Windows never stops to ask
# about it. With Windows Installer's own small window, as in Windows Settings: a quiet run never asks, so it proves nothing.
# Two accounts run the tray here, on one desktop. Two desktops at once are part of the hand check.
# #1133: the pairing file belongs to the service. The pairing window and the lock page are used here as a person would use
# them: type, press the button, read the words. The desktop belongs to an administrator; a standard account tries the file.
param([string]$MsiPath, [string]$OldMsiPath, [string]$ProbeExe, [string]$LogDir)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:OSRA_WINDOWS_WEB_FILTER_TEST -ne '1') { throw 'It changes DNS, accounts and the firewall. Only on a disposable GitHub runner.' }
$msi = (Resolve-Path $MsiPath).Path; $oldMsi = (Resolve-Path $OldMsiPath).Path; $probe = (Resolve-Path $ProbeExe).Path
New-Item -ItemType Directory -Force $LogDir | Out-Null; $LogDir = (Resolve-Path $LogDir).Path
$installDir = "$env:ProgramFiles\OSRA"; $tray = "$installDir\OSRA.exe"; $account = 'OsraTrayChild'
$database = "$env:SystemRoot\System32\config\systemprofile\AppData\Local\OSRA\agent.db"
$failures = [Collections.Generic.List[string]]::new()
function Assert-Ok([string]$What, [bool]$Ok) { if ($Ok) { Write-Host "PASS: $What" } else { Write-Host "FAIL: $What"; $failures.Add($What) } }
function Wait-Until([int]$Seconds, [scriptblock]$Condition) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    do { if (& $Condition) { return $true }; Start-Sleep -Milliseconds 500 } while ($watch.Elapsed.TotalSeconds -lt $Seconds)
    return $false
}
function Get-Trays { return @(Get-CimInstance Win32_Process -Filter "Name='OSRA.exe'" | Where-Object ExecutablePath -eq $tray) }
function Get-Owner($Process) { return (Invoke-CimMethod -InputObject $Process -MethodName GetOwner).User }
function Invoke-WithWindow([string[]]$Arguments, [string]$What) {
    $p = Start-Process msiexec.exe -ArgumentList ($Arguments + @('/qb', '/norestart', '/l*v', "$LogDir\tray-$($What.Replace(' ', '-')).log")) -PassThru
    $null = $p.Handle # without it, the exit code is lost
    $done = $p.WaitForExit(120000)
    Assert-Ok "${What}: it finishes without a question, and asks for no restart ($(if ($done) { "exit $($p.ExitCode)" } else { 'still waiting after 2 minutes' }))" ($done -and $p.ExitCode -eq 0)
    if (-not $done) { Get-Process msiexec | Stop-Process -Force; Start-Sleep 5 }
}
function Start-SecondTray([string]$When) {
    Start-Process $tray -Credential $credential -LoadUserProfile -WorkingDirectory $env:PUBLIC
    Start-Sleep 5
    $owners = @(Get-Trays | ForEach-Object { Get-Owner $_ })
    Assert-Ok "${When}: the tray runs for two people ($($owners -join ', '))" ($owners.Count -eq 2 -and $owners -contains $account)
}

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class Ui {
    delegate bool Found(IntPtr window, IntPtr unused);
    [DllImport("user32.dll")] static extern bool EnumWindows(Found found, IntPtr unused);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, Found found, IntPtr unused);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr window, StringBuilder name, int length);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr length, StringBuilder text);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr unused, string text);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr window, uint message, IntPtr first, IntPtr second);
    public static IntPtr[] Windows(uint process) {
        var all = new List<IntPtr>();
        EnumWindows((w, _) => { uint owner; GetWindowThreadProcessId(w, out owner); if (owner == process && IsWindowVisible(w)) all.Add(w); return true; }, IntPtr.Zero);
        return all.ToArray();
    }
    public static IntPtr[] Parts(IntPtr window, string kind) {
        var all = new List<IntPtr>();
        EnumChildWindows(window, (w, _) => { var name = new StringBuilder(256); GetClassName(w, name, 256); if (name.ToString().ToUpperInvariant().Contains("." + kind + ".")) all.Add(w); return true; }, IntPtr.Zero);
        return all.ToArray();
    }
    public static string Read(IntPtr window) { var text = new StringBuilder(1000); SendMessage(window, 0x000D, (IntPtr)1000, text); return text.ToString(); }
    public static void Type(IntPtr window, string text) { SendMessage(window, 0x000C, IntPtr.Zero, text); }
    public static void Press(IntPtr window) { PostMessage(window, 0x00F5, IntPtr.Zero, IntPtr.Zero); }

    [StructLayout(LayoutKind.Sequential)] struct Place { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] struct Box { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct Mode {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Device;
        public ushort SpecVersion, DriverVersion, Size, DriverExtra; public uint Fields;
        public int PositionX, PositionY; public uint Orientation, FixedOutput;
        public short Color, Duplex, YResolution, TTOption, Collate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Form;
        public ushort LogPixels; public uint Bits, Width, Height, Flags, Frequency, IcmMethod, IcmIntent, Media, Dither, Reserved1, Reserved2, PanningWidth, PanningHeight;
    }
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Place place);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr window, out Box box);
    [DllImport("user32.dll")] static extern int GetSystemMetrics(int index);
    [DllImport("user32.dll")] static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplaySettings(string device, int index, ref Mode mode);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int ChangeDisplaySettings(ref Mode mode, uint flags);
    [DllImport("ntdll.dll")] static extern int NtSuspendProcess(IntPtr process);
    static uint OwnerOf(IntPtr window) { uint owner; GetWindowThreadProcessId(window, out owner); return owner; }
    public static uint At(int x, int y) { return OwnerOf(WindowFromPoint(new Place { X = x, Y = y })); }
    [StructLayout(LayoutKind.Sequential)] struct ThreadState { public int Size; public uint Flags; public IntPtr Active, Focus, Capture, MenuOwner, MoveSize, Caret; public Box CaretBox; }
    [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint thread, ref ThreadState state);
    // The program's file name only: no window title and no path.
    static string NameOf(uint owner) { try { using (var p = System.Diagnostics.Process.GetProcessById((int)owner)) return p.ProcessName; } catch { return "gone"; } }
    // Which window is in front, whose it is, and which part of it gets the keys. Never what is in it.
    public static string Front(IntPtr page, IntPtr field) {
        var front = GetForegroundWindow(); uint owner; var thread = GetWindowThreadProcessId(front, out owner);
        var state = new ThreadState(); state.Size = Marshal.SizeOf(typeof(ThreadState));
        var known = GetGUIThreadInfo(thread, ref state); var kind = new StringBuilder(256); GetClassName(state.Focus, kind, 256);
        return (front == page && page != IntPtr.Zero ? "page" : "window " + front + " of program " + owner + " (" + NameOf(owner) + ")") + ", keys go to " +
            (!known ? "an unknown part" : state.Focus == IntPtr.Zero ? "no part" : state.Focus == field ? "the field" : kind.ToString());
    }
    [StructLayout(LayoutKind.Sequential)] struct Message { public IntPtr Window; public uint Number; public IntPtr First, Second; public uint Time; public Place At; public uint Private; }
    [DllImport("user32.dll")] static extern bool PeekMessage(out Message message, IntPtr window, uint from, uint to, uint remove);
    [DllImport("user32.dll", SetLastError = true)] static extern bool AttachThreadInput(uint one, uint other, bool attach);
    [DllImport("user32.dll", SetLastError = true)] static extern IntPtr SetFocus(IntPtr window);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    // The part of the page that gets the keys, or nothing where Windows doesn't say so.
    static bool Focus(uint thread, out IntPtr part) {
        var state = new ThreadState(); state.Size = Marshal.SizeOf(typeof(ThreadState));
        var known = GetGUIThreadInfo(thread, ref state); part = state.Focus; return known;
    }
    public static IntPtr PartWithKeys(IntPtr page) { uint owner; IntPtr part; return Focus(GetWindowThreadProcessId(page, out owner), out part) ? part : IntPtr.Zero; }
    static string Kind(IntPtr part) { if (part == IntPtr.Zero) return "no part"; var kind = new StringBuilder(256); GetClassName(part, kind, 256); return kind.ToString(); }
    public sealed class Loss { public bool Taken; public int Back = -1; public List<string> Log = new List<string>(); }
    // The page stays in front, and none of its parts gets the keys any more. The page may give them back before anybody has
    // looked, so only the taking is tried again, until one look has seen it. What the page does after that look counts once.
    public static Loss TakeTheKeysAway(IntPtr page, IntPtr part, int most) {
        var loss = new Loss(); var clock = System.Diagnostics.Stopwatch.StartNew(); var since = new System.Diagnostics.Stopwatch();
        Message none; PeekMessage(out none, IntPtr.Zero, 0, 0, 0); // Windows joins only threads that have a queue
        uint owner; uint its = GetWindowThreadProcessId(page, out owner), mine = GetCurrentThreadId(); IntPtr now;
        for (var number = 1; number <= 10 && !loss.Taken; number++) {
            if (number > 1) System.Threading.Thread.Sleep(50);
            var what = "try " + number + ", " + clock.ElapsedMilliseconds + " ms: ";
            if (!AttachThreadInput(mine, its, true)) { loss.Log.Add(what + "not joined, error " + Marshal.GetLastWin32Error()); continue; }
            try {
                if (GetForegroundWindow() != page) { loss.Log.Add(what + "the page was not in front"); continue; }
                if (!Focus(its, out now)) { loss.Log.Add(what + "Windows didn't say who has the keys"); continue; }
                if (part == IntPtr.Zero || now != part) { loss.Log.Add(what + "before it the keys went to " + Kind(now)); continue; }
                var before = SetFocus(IntPtr.Zero); var error = Marshal.GetLastWin32Error();
                var known = Focus(its, out now); since.Restart();
                loss.Taken = known && now == IntPtr.Zero && GetForegroundWindow() == page;
                loss.Log.Add(what + (before == IntPtr.Zero ? "refused, error " + error : "taken from " + Kind(before)) + "; right after it: " + (known ? Kind(now) : "not known"));
            }
            finally { AttachThreadInput(mine, its, false); }
        }
        while (loss.Taken && since.ElapsedMilliseconds <= most) {
            var known = Focus(its, out now);
            if (known && now != IntPtr.Zero) {
                if (now == part && GetForegroundWindow() == page) loss.Back = (int)since.ElapsedMilliseconds;
                loss.Log.Add("after " + since.ElapsedMilliseconds + " ms the keys go to " + Kind(now) + (now == part ? "" : ", another part"));
                break;
            }
            System.Threading.Thread.Sleep(5);
        }
        return loss;
    }
    // Writes down each change of what is in front and of the part that gets the keys, as kinds only.
    static volatile bool watching; static System.Threading.Thread watcher; static List<string> changes;
    public static void Watch(IntPtr page, IntPtr field) {
        changes = new List<string>(); watching = true; uint our; GetWindowThreadProcessId(page, out our);
        watcher = new System.Threading.Thread(() => {
            var clock = System.Diagnostics.Stopwatch.StartNew(); var last = "";
            while (watching) {
                var front = GetForegroundWindow(); uint owner; GetWindowThreadProcessId(front, out owner); var now = Front(page, field);
                if (front != page) now = (front == IntPtr.Zero ? "no window" : owner == our ? "another window of OSRA" : "a window of another program") + now.Substring(now.IndexOf(','));
                if (now != last && changes.Count < 200) changes.Add(clock.ElapsedMilliseconds + " ms: " + now);
                last = now; System.Threading.Thread.Sleep(5);
            }
        });
        watcher.IsBackground = true; watcher.Start();
    }
    public static string[] Watched() { if (watcher == null) return new string[0]; watching = false; watcher.Join(); watcher = null; return changes.ToArray(); }
    public static uint HasTheKeys() { return OwnerOf(GetForegroundWindow()); }
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, int x, int y, uint data, UIntPtr extra);
    public static void Click(int x, int y) {
        SetCursorPos(x, y); System.Threading.Thread.Sleep(200); mouse_event(2, 0, 0, 0, UIntPtr.Zero);
        System.Threading.Thread.Sleep(60); mouse_event(4, 0, 0, 0, UIntPtr.Zero);
    }
    public static int[] Screen() { return new[] { GetSystemMetrics(0), GetSystemMetrics(1) }; }
    public static int[] Area(IntPtr window) { Box b; GetWindowRect(window, out b); return new[] { b.Left, b.Top, b.Right - b.Left, b.Bottom - b.Top }; }
    public static void Keys(params byte[] keys) {
        foreach (var key in keys) keybd_event(key, 0, 0, UIntPtr.Zero);
        for (var i = keys.Length - 1; i >= 0; i--) keybd_event(keys[i], 0, 2, UIntPtr.Zero);
    }
    static Mode Now() { var mode = new Mode(); mode.Size = (ushort)Marshal.SizeOf(typeof(Mode)); EnumDisplaySettings(null, -1, ref mode); return mode; }
    // 0 means that Windows has done it.
    public static int Resolution(int width, int height) { var mode = Now(); mode.Width = (uint)width; mode.Height = (uint)height; mode.Fields = 0x180000; return ChangeDisplaySettings(ref mode, 0); }
    public static int Turn(uint orientation) { var mode = Now(); var width = mode.Width; mode.Width = mode.Height; mode.Height = width; mode.Orientation = orientation; mode.Fields = 0x180080; return ChangeDisplaySettings(ref mode, 0); }
    public static int Freeze(IntPtr process) { return NtSuspendProcess(process); }
}
'@
# The windows of the tray that the service talks to: those that a person can type into.
function Get-TypingWindows { return @(Get-Trays | ForEach-Object { [Ui]::Windows([uint32]$_.ProcessId) } | Where-Object { @([Ui]::Parts($_, 'EDIT')).Count -gt 0 }) }
function Get-Words($Window) { return (@([Ui]::Parts($Window, 'STATIC')) | ForEach-Object { [Ui]::Read($_) }) -join ' | ' }
# When, which programs and which windows: for the day a page is not where it should be.
function Show-Look([string]$What) {
    Write-Host "  $([DateTime]::UtcNow.ToString('HH:mm:ss.f')) ${What}: $(@(Get-Trays | ForEach-Object { "OSRA.exe $($_.ProcessId) since $($_.CreationDate.ToUniversalTime().ToString('HH:mm:ss')) with windows [$(@([Ui]::Windows([uint32]$_.ProcessId) | Where-Object { @([Ui]::Parts($_, 'EDIT')).Count -gt 0 }) -join ', ')]" }) -join '; ')"
}
# For the day the service's answer doesn't come: did the window lose it, or did the service never have one? It changes no row.
function Show-Silence($Window, [DateTime]$Since) {
    Show-Look 'no answer'
    Write-Host "  services: $(@(Get-CimInstance Win32_Service -Filter "Name LIKE 'OSRA%'" | ForEach-Object { "$($_.Name) $($_.State) $($_.ProcessId)" }) -join '; ')"
    Write-Host "  the server's name leads to: $(try { [Net.Dns]::GetHostAddresses('api.osratech.com') -join ', ' } catch { $_.Exception.Message })"
    Start-Sleep 20 # longer than a request may take
    Write-Host "  $([int]((Get-Date) - $Since).TotalSeconds) seconds after the button, the window says: $(Get-Words $Window)"
    Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $Since.AddMinutes(-1); Level = 1, 2, 3 } -ErrorAction SilentlyContinue | Sort-Object TimeCreated |
        ForEach-Object { Write-Host "  $($_.TimeCreated.ToUniversalTime().ToString('HH:mm:ss')) $($_.ProviderName): $($_.Message)" }
}
# After another program had the front, the lock page asks for the PIN again, at most three times in a row. Then a person types it again.
function Send-Entry($Window, [string]$Button, [string[]]$Entries) {
    foreach ($round in 1..4) {
        $boxes = @([Ui]::Parts($Window, 'EDIT'))
        for ($i = 0; $i -lt $Entries.Count; $i++) { [Ui]::Type($boxes[$i], $Entries[$i]) }
        [Ui]::Press(@([Ui]::Parts($Window, 'BUTTON') | Where-Object { [Ui]::Read($_) -eq $Button })[0])
        Start-Sleep -Milliseconds 300
        if ((Get-Words $Window) -notlike '*got in the way*') { return }
        Write-Host "  entry ${round}: the page asked for the PIN again"
    }
}
# "answered" empties the field; without an answer the page says so, and the field stays as it is.
function Send-WrongPin($Window, [string]$Pin) {
    Send-Entry $Window 'Unlock' @($Pin)
    Start-Sleep -Milliseconds 500 # the words of the try before go first
    $script:said = 'nothing'
    $null = Wait-Until 20 {
        if ([Ui]::Read(@([Ui]::Parts($Window, 'EDIT'))[0]) -eq '') { $script:said = 'answered' }
        elseif ((Get-Words $Window) -like "*$silence*") { $script:said = 'not answering' }
        $script:said -ne 'nothing' }
    return $script:said
}
# #1133: the page is in front when a person sees it at each of these points, and what they type goes to it.
function Get-InFrontOfThePage {
    $trays = @(Get-Trays | ForEach-Object { [uint32]$_.ProcessId })
    $page = @(Get-TypingWindows | Select-Object -First 1)
    if ($page.Count -eq 0) { return 'there is no page' }
    $screen = [Ui]::Screen(); $wide = $screen[0]; $high = $screen[1]
    $points = [ordered]@{ 'the middle' = @([int]($wide / 2), [int]($high / 2)); 'the Start button' = @(20, ($high - 15))
        'the middle of the taskbar' = @([int]($wide / 2), ($high - 15)); 'a corner' = @(($wide - 10), 10) }
    foreach ($part in 'EDIT', 'BUTTON') {
        $area = [Ui]::Area(@([Ui]::Parts($page[0], $part))[0])
        $points[$part] = @(($area[0] + [int]($area[2] / 2)), ($area[1] + [int]($area[3] / 2)))
    }
    $other = @(foreach ($name in $points.Keys) {
        $owner = [Ui]::At($points[$name][0], $points[$name][1])
        if ($owner -notin $trays) { "${name}: $((Get-Process -Id $owner -ErrorAction SilentlyContinue).ProcessName)" } })
    $keys = [Ui]::HasTheKeys()
    if ($keys -notin $trays) { $other += "the keys: $((Get-Process -Id $keys -ErrorAction SilentlyContinue).ProcessName)" }
    return $other -join ', '
}
# On GitHub's machines a window of Windows itself can be the one in front. Another program's may not. Windows' own first page
# runs in WWAHost, and once it is answered that program has no business there. Mutant of the test: let it pass until the end.
$windowsOwn = @('StartMenuExperienceHost', 'SearchHost', 'SearchApp', 'ShellExperienceHost', 'WWAHost', 'explorer')
function Test-OnlyWindows([string]$Over) {
    return $Over -and @($Over -split ', ' | Where-Object { ($_ -split ': ')[-1] -notin $script:windowsOwn }).Count -eq 0
}
function Get-FrontName { return [string](Get-Process -Id ([Ui]::HasTheKeys()) -ErrorAction SilentlyContinue | ForEach-Object ProcessName) }
# What a person reads on the screen. Windows gives the parts of its own first page to nobody, so it is read from a picture.
function Get-ScreenWords([string]$Name = 'words') {
    $file = "$LogDir\$Name.png"
    try {
        Add-Type -AssemblyName System.Drawing
        $size = [Ui]::Screen(); $picture = [Drawing.Bitmap]::new($size[0], $size[1]); $on = [Drawing.Graphics]::FromImage($picture)
        try { $on.CopyFromScreen(0, 0, 0, 0, $picture.Size); $picture.Save($file, [Drawing.Imaging.ImageFormat]::Png) } finally { $on.Dispose(); $picture.Dispose() }
        return @(powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\read-words.ps1" $file | ConvertFrom-Json | ForEach-Object { $_ })
    }
    catch { Write-Host "  the screen can't be read: $_"; return @() }
}
# What the service has written down about it, and what the parent's phone goes by.
function Get-Record {
    foreach ($again in 1..20) {
        try { $all = @(Get-Content "$env:ProgramData\OSRA\lock-page.json" -Raw -ErrorAction Stop | ConvertFrom-Json); break } catch { $all = @(); Start-Sleep -Milliseconds 100 }
    }
    if ($all.Count -eq 1) { return $all[0] }
    return [pscustomobject]@{ session = 0; page = '(none)'; inFront = $null }
}
# Within this time the page has to be in front, and it has to stay there. Where a window of Windows itself is in front, the
# service has to know that. Mutants: write "in front" for every open page; let another program stay in front.
# Each sample says when it was taken and why: the first one, a change, the end of the time, and the look one second after a good one.
# What lies over the page and who has the keys stand apart, as kinds of programs.
$samples = [Collections.Generic.List[string]]::new()
function Add-Sample([string]$Kind, [Diagnostics.Stopwatch]$Since, [string]$Over) {
    $kinds = @{ over = @(); keys = @() }
    foreach ($part in @($Over -split ', ' | Where-Object { $_ })) {
        $where, $name = $part -split ': ', 2
        $what = if (-not $name) { $where } elseif ($name -in $script:windowsOwn) { 'Windows' } elseif ($name -eq 'OSRA') { 'another OSRA' } else { 'another program' }
        $kinds[$(if ($where -eq 'the keys') { 'keys' } else { 'over' })] += $what
    }
    $list = { param($all) if ($all.Count) { ($all | Group-Object | ForEach-Object { "$($_.Name) x$($_.Count)" }) -join ', ' } else { 'ours' } }
    $script:samples.Add("$Kind at $($Since.ElapsedMilliseconds) ms: points $(& $list $kinds.over); keys $(& $list $kinds.keys)")
}
function Add-Record([string]$Kind, [Diagnostics.Stopwatch]$Since) { $script:samples.Add("service, $Kind at $($Since.ElapsedMilliseconds) ms: page $($script:record.page), in front $($script:record.inFront)") }
function Wait-Record([bool]$InFront, [Diagnostics.Stopwatch]$Since) {
    $script:reads = 0
    $known = Wait-Until 5 {
        $script:record = Get-Record; $script:reads++
        if ($script:reads -eq 1) { Add-Record 'first read' $Since }
        $script:record.page -eq 'tray' -and $script:record.inFront -eq $InFront }
    if ($script:reads -gt 1) { Add-Record 'last read' $Since }
    return $known
}
function Show-Samples([bool]$Good) {
    if (-not $Good -or $script:samples.Count -gt 3) { $script:samples | Select-Object -First 10 | ForEach-Object { Write-Host "    sample: $_" }; $script:samples | Select-Object -Skip 10 | Select-Object -Last 30 | ForEach-Object { Write-Host "    sample: $_" } }
}
# Which program has the keys and who started it, when it isn't ours. Only for the log, which is public: never with what it was started with.
function Show-KeysOwner {
    try {
        $id = [Ui]::HasTheKeys(); if ($id -in @(Get-Trays | ForEach-Object { [uint32]$_.ProcessId })) { return }
        foreach ($step in 'has the keys', 'started by', 'started by') {
            $one = Get-CimInstance Win32_Process -Filter "ProcessId=$id" -ErrorAction SilentlyContinue
            if (-not $one) { Write-Host "    ${step}: $id, which is gone"; return }
            Write-Host "    ${step}: $($one.Name) $id since $($one.CreationDate)"; $id = $one.ParentProcessId
        }
    }
    catch { Write-Host "    who has the keys can't be read: $_" }
}
# The look one second after a good one. It counts like the others, and says so.
function Get-Recheck([scriptblock]$Look, [Diagnostics.Stopwatch]$Since) {
    Start-Sleep 1; $over = & $Look
    Add-Sample 'one-second recheck' $Since $over
    return $over
}
function Assert-InFront([string]$When, [int]$Seconds = 5, [Diagnostics.Stopwatch]$Since = [Diagnostics.Stopwatch]::StartNew()) {
    $script:inFront = 'not looked'; $covered = [Diagnostics.Stopwatch]::new(); $script:samples.Clear(); $before = $null
    do {
        $script:inFront = [string](Get-InFrontOfThePage)
        if ($null -eq $before) { Add-Sample 'initial' $Since $script:inFront } elseif ($before -ne $script:inFront) { Add-Sample 'change' $Since $script:inFront }
        $before = $script:inFront
        if (Test-OnlyWindows $script:inFront) { $covered.Start() } else { $covered.Reset() }
        if ($script:inFront) { Start-Sleep -Milliseconds 100 }
    } while ($script:inFront -and $covered.Elapsed.TotalSeconds -lt 4 -and $Since.Elapsed.TotalSeconds -lt $Seconds)
    if ($script:inFront) { Add-Sample 'timeout' $Since $script:inFront }
    if ($script:inFront -and -not (Test-OnlyWindows $script:inFront)) { Show-KeysOwner }
    if (Test-OnlyWindows $script:inFront) {
        $known = Wait-Record $false $Since
        Show-Samples $known
        Assert-Ok "${When}: a window of Windows is in front ($((@($script:inFront -split ', ' | ForEach-Object { ($_ -split ': ')[-1] }) | Select-Object -Unique) -join ', ')), and the service knows it ($([Math]::Round($Since.Elapsed.TotalSeconds, 1)) seconds; $($script:record | ConvertTo-Json -Compress))" $known
        return
    }
    $took = $Since.Elapsed.TotalSeconds
    if (-not $script:inFront) { $script:inFront = [string](Get-Recheck { Get-InFrontOfThePage } $Since) }
    Assert-Ok "${When}: the page is in front ($([Math]::Round($took, 1)) seconds; over it: $(if ($script:inFront) { $script:inFront } else { 'nothing' }))" (-not $script:inFront)
    $known = Wait-Record $true $Since
    Show-Samples ($known -and -not $script:inFront)
    Assert-Ok "${When}: and the service knows that too" $known
}
# The check on itself, with made-up looks: nothing lies over the page both times, and the keys go away in the second before the
# last look. Then the same with the keys still there. The names below count only in here, so a real failure stays one.
# Mutants: judge only the first look; begin the time anew for the second one.
function Test-Recheck {
    function Get-Record { return [pscustomobject]@{ session = 1; page = 'tray'; inFront = $true } }
    function Assert-Ok([string]$What, [bool]$Ok) { $rows.Add($Ok) }
    function Get-InFrontOfThePage { $looks.Add(1); if ($looks.Count -gt 1) { return $later } else { return '' } }
    function Get-Rows([string]$later) {
        $rows = [Collections.Generic.List[bool]]::new(); $looks = [Collections.Generic.List[int]]::new()
        $since = [Diagnostics.Stopwatch]::StartNew(); Start-Sleep -Milliseconds 240
        Assert-InFront 'made up' -Since $since 6>$null
        return "$($rows -join ' ') | $($script:samples[0]) | $($script:samples[1])"
    }
    $lost = Get-Rows 'the keys: some-program'; $kept = Get-Rows ''
    $first = '^{0} True \| initial at (\d+) ms: points ours; keys ours \| one-second recheck at (\d+) ms: points ours; keys {1}$'
    & $script:assertOk "the check itself: keys that go away in the last second are red, and the sample says when ($lost)" ($lost -match ($first -f 'False', 'another program x1') -and [int]$Matches[1] -ge 200 -and [int]$Matches[2] - [int]$Matches[1] -ge 950)
    & $script:assertOk "the check itself: keys that stay are green ($kept)" ($kept -match ($first -f 'True', 'ours'))
}
$assertOk = ${function:Assert-Ok}
$opened = [Collections.Generic.List[object]]::new()
# A window of another program, as $Code makes it, and its console. Hidden, Windows would hide the window as well. It has said that it is there before the row looks.
function Open-Window([string]$Code, [string]$Program = 'pwsh.exe') {
    $ready = "$other\ready-$([Guid]::NewGuid().ToString('N'))"
    $script = "Add-Type -AssemblyName System.Windows.Forms; `$f = [Windows.Forms.Form]::new(); $Code; `$f.Add_Shown({ `$f.Activate(); [IO.File]::WriteAllText('$ready', '') }); [Windows.Forms.Application]::Run(`$f)"
    $p = Start-Process $Program -PassThru -ArgumentList '-NoProfile', '-STA', '-EncodedCommand', ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($script)))
    $opened.Add($p)
    Assert-Ok 'the check itself: the other window has opened' (Wait-Until 30 { Test-Path $ready })
}
function Test-Sos([string]$When) {
    $before = @(Get-Trays | ForEach-Object { [Ui]::Windows([uint32]$_.ProcessId) })
    Send-Keys Shift, F11
    $script:answer = @()
    $null = Wait-Until 5 { $script:answer = @(Get-Trays | ForEach-Object { [Ui]::Windows([uint32]$_.ProcessId) } | Where-Object { $_ -notin $before }); $script:answer.Count -gt 0 }
    Assert-Ok "the SOS key works ${When} ($($script:answer.Count) new window)" ($script:answer.Count -eq 1)
    Assert-InFront "${When}, with the answer to the SOS"
}
function Close-Windows { foreach ($p in $opened) { if (-not $p.HasExited) { $p.Kill(); $p.WaitForExit() } }; $opened.Clear() }
# Shift, Control, Windows and the arrow and function keys, by Windows' own numbers.
$key = @{ Shift = 0x10; Control = 0x11; Enter = 0x0D; Escape = 0x1B; Left = 0x25; Right = 0x27; Windows = 0x5B; D = 0x44; F4 = 0x73; F11 = 0x7A }
function Send-Keys([string[]]$Names) { [Ui]::Keys([byte[]]@($Names | ForEach-Object { $key[$_] })) }
function Get-WrongPins {
    # The service may be writing it at this moment.
    $stream = $null
    foreach ($again in 1..20) {
        try { $stream = [IO.File]::Open("$env:ProgramData\OSRA\pin-tries.json", 'Open', 'Read', 'ReadWrite, Delete'); break } catch { Start-Sleep -Milliseconds 100 }
    }
    if (-not $stream) { throw 'The count of PIN tries could not be read' }
    try { return [int]([IO.StreamReader]::new($stream).ReadToEnd() | ConvertFrom-Json).failures } finally { $stream.Dispose() }
}
function Get-CountedPins { try { return "$(Get-WrongPins)" } catch { return 'none written' } }
# Why a PIN hasn't opened the page: how many characters are in the field, one word, and the service's count. The log is
# public, so never the digits and never the page's words.
function Show-Entry([string]$Before) {
    $after = Get-CountedPins; $page = @(Get-TypingWindows | Select-Object -First 1)
    if ($page.Count -eq 0) { Write-Host "  the entry: open by now; counted before $Before, after $after"; return }
    $length = [Ui]::Read(@([Ui]::Parts($page[0], 'EDIT'))[0]).Length; $words = Get-Words $page[0]
    $state = if ($words -like '*Too many tries*') { 'wait' } elseif ($words -like "*$silence*" -or $words -like "*can't check the PIN*") { 'no answer' }
    elseif ($words -like '*got in the way*') { 'asked to type again' } elseif ($after -ne $Before) { 'wrong' }
    elseif ($length -eq 0) { 'empty' } elseif ($length -lt $digits.Length) { 'partly' } else { 'complete, still there' }
    Write-Host "  the entry: $state, $length of $($digits.Length) characters in the field; counted before $Before, after $after"
}
# What the standard account can do with the pairing file: "yes" or the reason why not.
function Test-AsChild([string]$Do) {
    $script = "try { $Do; exit 10 } catch [UnauthorizedAccessException] { exit 11 } catch { exit 12 }"
    $p = Start-Process powershell.exe -Credential $credential -LoadUserProfile -WorkingDirectory $env:PUBLIC -WindowStyle Hidden -PassThru -ArgumentList '-NoProfile', '-EncodedCommand', ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($script)))
    $null = $p.Handle
    if (-not $p.WaitForExit(60000)) { $p.Kill(); return 'no answer' }
    return $(switch ($p.ExitCode) { 10 { "yes" } 11 { "refused" } default { "code $_" } })
}
function Assert-OnlyTheService([string]$When) {
    $answers = @(
        Test-AsChild "[IO.File]::OpenRead('$pairing').Dispose()"
        Test-AsChild "[IO.File]::OpenWrite('$pairing').Dispose()"
        Test-AsChild "[IO.File]::Delete('$pairing')"
        Test-AsChild "[IO.File]::Copy('$pairing', (Join-Path `$env:TEMP 'copy.json'))")
    Assert-Ok "${When}: a standard account can neither read, write, delete nor copy the pairing file ($($answers -join ', '))" (@($answers | Where-Object { $_ -ne 'refused' }).Count -eq 0)
    $acl = Get-Acl $pairing
    $who = @($acl.Access | ForEach-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } | Sort-Object) -join ', '
    Assert-Ok "${When}: only SYSTEM and administrators are on its list ($who)" ($who -eq 'S-1-5-18, S-1-5-32-544' -and $acl.AreAccessRulesProtected)
    Assert-Ok "${When}: an administrator can read it, and it is unchanged" ((Get-FileHash $pairing).Hash -eq $pairingHash)
}
# The day's use lies in the service's own store, which isn't encrypted, so its place has to keep other accounts out (osra#635, box 7).
function Assert-StoreIsClosed([string]$When) {
    $folder = Split-Path $database; $files = @(Get-ChildItem $folder -File -Force | Where-Object Name -notlike '*-journal')
    $answers = @(Test-AsChild "`$null = [IO.Directory]::GetFiles('$folder')") + @($files | ForEach-Object { Test-AsChild "[IO.File]::Open('$($_.FullName)', 'Open', 'Read', 'ReadWrite').Dispose()" })
    Assert-Ok "${When}: a standard account can neither list nor read the service's store: $(@('the folder') + $files.Name -join ', ') ($($answers -join ', '))" ($files.Name -contains 'agent.db' -and @($answers | Where-Object { $_ -ne 'refused' }).Count -eq 0)
    foreach ($item in @(Get-Item $folder) + $files) { Write-Host "  $($item.Name): $(@((Get-Acl $item.FullName).Access | ForEach-Object { "$($_.IdentityReference) $($_.FileSystemRights)" }) -join '; ')" }
    try { [IO.File]::Open($database, 'Open', 'Read', 'ReadWrite').Dispose(); $read = 'yes' } catch { $read = $_.Exception.GetType().Name }
    Write-Host "NOTE: an administrator reads the store: $read"
}
$silence = "OSRA Kids isn't answering. Wait a minute, then try again. If that doesn't help, restart the computer."
$pairing = "$installDir\agent.config.json"; $copy = "$installDir\agent.config.copy.json"; $locks = "$env:ProgramData\OSRA\restrictions.json"; $hosts = "$env:SystemRoot\System32\drivers\etc\hosts"
$hostsBefore = [IO.File]::ReadAllBytes($hosts); $zone = tzutil.exe /g

$password = ConvertTo-SecureString ('Osra-' + [Guid]::NewGuid().ToString('N').Substring(0, 12) + 'A1!') -AsPlainText -Force
$credential = [PSCredential]::new($account, $password)
New-LocalUser $account -Password $password | Out-Null
Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $account
$other = New-Item -ItemType Directory -Force "$env:TEMP\osra-other"; $stranger = $null
try {
    New-Item -ItemType Directory -Force (Split-Path $database) | Out-Null
    & $probe $database 'ci-tray' 'example.org' 'example.com'
    if ($LASTEXITCODE -ne 0) { throw 'The rules were not written' }
    Copy-Item "$env:SystemRoot\System32\PING.EXE" "$other\OSRA.exe"
    # A day long, so that it never ends by itself while this test runs. The end of the test stops it.
    $stranger = Start-Process "$other\OSRA.exe" -ArgumentList '-n', '86400', '127.0.0.1' -WindowStyle Hidden -PassThru

    # The web filter test makes the folder itself before one of its installations, and Windows Installer never takes away a
    # folder that it has not made. A family's computer has no such folder, so this test starts without it too.
    if (Test-Path $installDir) {
        Assert-Ok 'the folder from the test before is empty' (@(Get-ChildItem $installDir -Force).Count -eq 0)
        Rename-Item $installDir 'OSRA-from-the-test-before'
    }
    # The server is out of reach until the end, so this never pairs anything: it shows that the window asks the service, and the service the server.
    Add-Content $hosts "`r`n127.0.0.1 api.osratech.com`r`n::1 api.osratech.com"; Clear-DnsClientCache
    Invoke-WithWindow @('/i', $oldMsi) 'first installation'
    Assert-Ok 'the service starts the tray' (Wait-Until 60 { @(Get-Trays).Count -eq 1 })
    Assert-Ok 'without a pairing, the window to connect the computer comes by itself' (Wait-Until 60 { @(Get-TypingWindows).Count -eq 1 })
    $window = @(Get-TypingWindows)[0]
    do { $digits = '{0:D6}' -f (Get-Random -Maximum 1000000) } while ($digits -in '123456', '654321' -or @($digits.ToCharArray() | Select-Object -Unique).Count -lt 3)
    Send-Entry $window 'Pair' @('123456', $digits, $digits)
    # Mutants: let the window ask the server itself; swallow the service's answer.
    $pressed = Get-Date
    $answered = Wait-Until 90 { (Get-Words $window) -like '*Pairing failed:*' }
    Assert-Ok "the service answers the window ($(Get-Words $window))" $answered
    $seconds = [int]((Get-Date) - $pressed).TotalSeconds
    Write-Host "  the answer took $seconds seconds"
    # Nothing listens there, so it is quick. A slow one means that the request went somewhere else.
    if ($seconds -gt 12) { Show-Silence $window $pressed }
    Assert-Ok 'and no pairing file is written' (-not (Test-Path $pairing))
    Stop-Service 'OSRA Service'; Start-Sleep 3
    Send-Entry $window 'Pair' @('123456', $digits, $digits)
    Assert-Ok "without the service, the window says so ($(Get-Words $window))" (Wait-Until 20 { (Get-Words $window) -like "*$silence*" })
    Get-Trays | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }

    # The rows from here on are about the tray's own page, which is the way back when there is no desktop for the lock page.
    # That one has its own test, run-windows-lock-screen.ps1.
    if (-not (Test-Path HKLM:\SOFTWARE\OSRA)) { New-Item HKLM:\SOFTWARE\OSRA | Out-Null }
    Set-ItemProperty HKLM:\SOFTWARE\OSRA LockPageOnItsOwnDesktop 0 -Type DWord

    # A computer that an earlier version has paired, with the file as that version left it.
    $salt = [byte[]]::new(16); [Security.Cryptography.RandomNumberGenerator]::Fill($salt)
    $hash = [Security.Cryptography.Rfc2898DeriveBytes]::Pbkdf2($digits, $salt, 120000, [Security.Cryptography.HashAlgorithmName]::SHA256, 32)
    @{ deviceJwt = 'ci-made-up'; deviceId = 'ci-device'; childId = 'ci-child'; hmacSecret = 'ci-made-up'; localEnrollmentId = 'ci-tray'
        parentPin = "pbkdf2`$120000`$$([Convert]::ToBase64String($salt))`$$([Convert]::ToBase64String($hash))" } | ConvertTo-Json | Set-Content $pairing -Encoding utf8
    $pairingHash = (Get-FileHash $pairing).Hash
    Assert-Ok 'the check itself: before the service has seen the file, the standard account gets a yes' ((Test-AsChild "[IO.File]::OpenRead('$pairing').Dispose()") -eq 'yes')
    # Whether a standard account may change the time zone of Windows. Only written down: it is a setting of this machine.
    $answer = Test-AsChild "tzutil.exe /s 'Tokyo Standard Time'; if (`$LASTEXITCODE) { exit 13 }"
    Write-Host "NOTE: a standard account changes the time zone of Windows: $answer; the zone was $zone and is now $(tzutil.exe /g)"
    tzutil.exe /s $zone
    # A store in the account's own folder has to go.
    $accountData = "$env:LOCALAPPDATA\OSRA\agent.db"
    & $probe $accountData 'ci-tray' 'old-list.example' ''
    if ($LASTEXITCODE -ne 0) { throw "The tray's rules were not written ($LASTEXITCODE)" }
    Assert-Ok 'the check itself: a made-up site is in the store of the account''s folder' ([Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes($accountData)).Contains('old-list.example'))
    Start-Service 'OSRA Service'
    Assert-Ok 'the service starts the tray of a paired computer' (Wait-Until 60 { @(Get-Trays).Count -eq 1 })
    Start-SecondTray 'before the update'
    Start-Sleep 5
    Assert-Ok 'on a paired computer no window asks to connect it, for neither account' (@(Get-TypingWindows).Count -eq 0)
    $before = @(Get-Trays | ForEach-Object ProcessId)
    & icacls.exe $pairing /reset | Out-Null # as an earlier version left it
    Assert-Ok 'the check itself: just before the update the standard account gets a yes' ((Test-AsChild "[IO.File]::OpenRead('$pairing').Dispose()") -eq 'yes')

    # The update removes the old version first, so the old installer closes its own tray.
    Invoke-WithWindow @('/i', $msi) 'update'
    Assert-Ok 'after the update the old tray programs are gone' (@(Get-Trays | Where-Object ProcessId -in $before).Count -eq 0)
    Assert-Ok 'after the update the service starts the new tray' (Wait-Until 60 { @(Get-Trays).Count -ge 1 })

    # Mutants: protect only a new file; let the update write or delete it.
    Assert-OnlyTheService 'after the update'
    Assert-StoreIsClosed 'after the update'
    # Mutant: leave it there.
    Assert-Ok "the account's folder has no store any more" (Wait-Until 30 { -not (Test-Path $accountData) })
    # A parent's lock, as the service keeps it, and the PIN from before the update.
    Stop-Service 'OSRA Service'
    # The account's folder says that protection has ended. Mutant: let that decide about the page.
    Get-Trays | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    & $probe $accountData 'an-earlier-pairing' '' '' ended 1
    if ($LASTEXITCODE -ne 0) { throw "The store in the account's folder was not written ($LASTEXITCODE)" }
    '[{"sessionId":0,"locked":true}]' | Set-Content $locks -Encoding utf8
    Start-Service 'OSRA Service'
    Assert-Ok 'the lock page comes' (Wait-Until 60 { @(Get-TypingWindows).Count -ge 1 })
    $page = @(Get-TypingWindows)[0]
    # Mutant: let the screen time's check, once a minute, close a page that is not its own.
    Show-Look 'the lock page has come'; Start-Sleep 65; Show-Look 'a minute later'
    Assert-Ok 'after the screen time has been checked, the lock page is still the same window' (@(Get-TypingWindows) -contains $page)

    # The page stays in front. Mutants: open it without taking the front; take the front only once; look at one point only.
    Test-Recheck
    Assert-InFront 'when the lock page has come'
    Open-Window "`$f.Text = 'a program'; `$f.WindowState = 'Maximized'"
    Assert-InFront 'after another program was opened'
    Start-Process cmd.exe -ArgumentList '/k', 'title a console'; Start-Sleep 2
    Assert-InFront 'after a console was opened'
    Get-CimInstance Win32_Process -Filter "Name='cmd.exe'" | Where-Object CommandLine -like '*title a console*' | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    Send-Keys Windows; Start-Sleep 1
    Assert-InFront 'after the Windows key'
    Send-Keys Escape; Start-Sleep 1 # closes what the key has opened
    # Mutant: raise the page above ordinary windows only.
    Open-Window "`$f.TopMost = `$true; `$f.StartPosition = 'CenterScreen'"
    Assert-InFront 'after a window that is always in front'
    Open-Window "`$f.TopMost = `$true; `$f.FormBorderStyle = 'None'; `$f.WindowState = 'Maximized'"
    Assert-InFront 'after a program that fills the screen'
    # Windows' on-screen keyboard may lie over the page. Mutant: go by the name of the program.
    $twin = Join-Path $PSHOME 'osk.exe'; Copy-Item (Join-Path $PSHOME 'pwsh.exe') $twin
    Open-Window "`$f.TopMost = `$true; `$f.FormBorderStyle = 'None'; `$f.WindowState = 'Maximized'" $twin
    Assert-InFront 'after another program with the name of the on-screen keyboard'
    Close-Windows

    # Mutant: read the list of screens only when the reason changes.
    $screen = [Ui]::Screen(); $sizes = @(@(1280, 720), @(1024, 768), @(800, 600) | Where-Object { $_[0] -ne $screen[0] -or $_[1] -ne $screen[1] })
    $changed = $false
    foreach ($size in $sizes) { if ([Ui]::Resolution($size[0], $size[1]) -eq 0) { $changed = $true; break } }
    Assert-Ok "the check itself: this machine changes its resolution ($($screen -join ' x ') to $([Ui]::Screen() -join ' x '))" $changed
    Assert-InFront 'after the resolution was changed'
    $area = [Ui]::Area($page); $now = [Ui]::Screen()
    Assert-Ok "the same window covers the screen ($($area -join ', '))" ($area[0] -eq 0 -and $area[1] -eq 0 -and $area[2] -eq $now[0] -and $area[3] -eq $now[1])
    $turned = [Ui]::Turn(1)
    if ($turned -eq 0) { Assert-InFront 'after the screen was turned'; $null = [Ui]::Turn(0) }
    else { Write-Host "  this machine can't turn its screen ($turned): LockPageTests turns the list, and the hand check a real screen" }
    $null = [Ui]::Resolution($screen[0], $screen[1])
    Assert-InFront 'after the old resolution came back'

    # Another virtual desktop, made during the lock. Mutant: a page that belongs to one desktop.
    Send-Keys Windows, Control, D; Start-Sleep 2
    Assert-InFront 'on a new virtual desktop'
    Send-Keys Windows, Control, Left; Start-Sleep 2
    Assert-InFront 'back on the first virtual desktop'

    # On Windows 11 everything up to here was behind Windows' own first page for a new account, "Choose privacy settings for your
    # device". It stays until somebody answers it, so a person does that now, and from here on our page has to be in front.
    $client = (Get-CimInstance Win32_OperatingSystem).ProductType -eq 1
    if ($client) {
        $first = Wait-Until 30 { (Get-FrontName) -eq 'WWAHost' -and @(Get-ScreenWords 'first-page' | Where-Object text -like '*privacy settings*').Count -ge 1 }
        Write-Host "  in front: $(Get-FrontName); on the screen: $((@(Get-ScreenWords 'first-page') | Select-Object -First 12 | ForEach-Object text) -join ' | ')"
        Assert-Ok "the check itself: Windows' own first page is there" $first
        # A click that hits nothing leaves the page there, and then this is the last row.
        $watch = [Diagnostics.Stopwatch]::StartNew(); $pressed = @()
        while ($watch.Elapsed.TotalSeconds -lt 60 -and (Get-FrontName) -eq 'WWAHost') {
            $word = Get-ScreenWords | Where-Object text -in 'Next', 'Accept' | Select-Object -First 1
            if ($word) { [Ui]::Click($word.x, $word.y); $pressed += $word.text; $null = Wait-Until 3 { (Get-FrontName) -ne 'WWAHost' } }
        }
        $gone = $pressed.Count -gt 0 -and (Get-FrontName) -ne 'WWAHost'
        Assert-Ok "the check itself: Windows' own first page can be answered (pressed: $($pressed -join ', '))" $gone
        if (-not $gone) { throw "Windows' own first page stays, so nothing after it can be judged." }
        $windowsOwn = @($windowsOwn | Where-Object { $_ -ne 'WWAHost' })
        $over = 'not looked'; $null = Wait-Until 10 { -not ($script:over = Get-InFrontOfThePage) }
        Assert-Ok "after Windows' own first page our page is in front (over it: $(if ($over) { $over } else { 'nothing' }))" (-not $over)
        Assert-Ok 'and the service says so' (Wait-Until 5 { (Get-Record).inFront -eq $true })
    }

    # The page is in front, and Windows gives the keys to none of its parts. Mutants: ask only which window is in front; give
    # them to the PIN field although the person was on the button; empty or select what is typed.
    # Mutant of the test: go on without the page. When it can't take a PIN in time, that is red and no key is sent.
    $typing = $field = [IntPtr]::Zero; $state = 'not looked'
    $ready = Wait-Until 30 {
        $script:state = 'there is no page'
        $script:typing = Get-TypingWindows | Select-Object -First 1; if (-not $script:typing) { return $false }
        $script:field = [Ui]::Parts($script:typing, 'EDIT') | Select-Object -First 1; if (-not $script:field) { $script:state = 'the page has no PIN field'; return $false }
        $script:state = [Ui]::Front($script:typing, $script:field)
        if ($script:state -ne 'page, keys go to the field') { return $false }
        $there = Get-InFrontOfThePage; if ($there) { $script:state = "in front: $there" }
        return -not $there
    }
    Assert-Ok "the check itself: the page is in front and its PIN field has the keys ($state)" $ready
    if ($ready) {
        function Wait-Keys([string]$Part) {
            $watch = [Diagnostics.Stopwatch]::StartNew()
            while ($watch.Elapsed.TotalSeconds -lt 2) { if ([Ui]::Front($typing, $field) -like "page, keys go to $Part") { return "$([int]$watch.ElapsedMilliseconds) ms" }; Start-Sleep -Milliseconds 20 }
            return ''
        }
        # Without a loss that was seen there is nothing to say about the way back, so then the first row is red and the second is not written.
        function Test-Loss([string]$Part, [IntPtr]$Handle) {
            $loss = [Ui]::TakeTheKeysAway($typing, $Handle, 2000); $loss.Log | ForEach-Object { Write-Host "    $_" }
            Assert-Ok "the check itself: the keys are taken from $Part while the page stays in front" $loss.Taken
            if (-not $loss.Taken) { return }
            Assert-Ok "the page gives the keys back to $Part ($(if ($loss.Back -lt 0) { "not within two seconds: $([Ui]::Front($typing, $field))" } else { "$($loss.Back) ms" }))" ($loss.Back -ge 0)
        }
        [Ui]::Watch($typing, $field)
        foreach ($digit in $digits.Substring(0, 3).ToCharArray()) { [Ui]::Keys([byte][char]$digit); Start-Sleep -Milliseconds 100 }
        Test-Loss 'the PIN field' $field
        foreach ($digit in $digits.Substring(3).ToCharArray()) { [Ui]::Keys([byte][char]$digit); Start-Sleep -Milliseconds 100 }
        Assert-Ok "what was typed before it and after it is in the field ($([Ui]::Read($field).Length) of $($digits.Length) characters)" ([Ui]::Read($field) -ceq $digits)
        [Ui]::Keys([byte]0x09) # Tab, to the button
        Assert-Ok 'the check itself: the button has the keys' ([bool](Wait-Keys '*BUTTON*'))
        Start-Sleep 1
        Assert-Ok 'the button keeps the keys while the person is there' ([Ui]::Front($typing, $field) -like 'page, keys go to *BUTTON*')
        Test-Loss 'the button' ([Ui]::PartWithKeys($typing))
        Write-Host '  each change:'; [Ui]::Watched() | ForEach-Object { Write-Host "    $_" }
        # The page can't know whether a digit went nowhere meanwhile. The button still has the keys. Mutant: send the PIN, which opens the page here.
        $before = Get-CountedPins
        Send-Keys Enter
        Assert-Ok 'a PIN during which the keys went nowhere: the field is empty, and the page asks for it again' (Wait-Until 5 { [Ui]::Read($field) -eq '' -and (Get-Words $typing) -like '*got in the way*' })
        Start-Sleep 2
        Assert-Ok "and it is no try (counted before $before, after $(Get-CountedPins))" ((Get-CountedPins) -eq $before -and @(Get-TypingWindows) -contains $typing)
        [Ui]::Type($field, '')
        [Ui]::Keys([byte]0x09) # and back to the field
    }

    # SOS. Its answer lies over the page and doesn't take the keys. Mutants: cover it; let it take the keys.
    Test-Sos 'on the lock page'

    # The program ends, and the program hangs. The second one is for the service to notice.
    foreach ($how in 'was ended', 'hangs') {
        $old = @(Get-Trays)[0].ProcessId
        $watch = [Diagnostics.Stopwatch]::StartNew()
        if ($how -eq 'hangs') { Assert-Ok 'the check itself: the program stands still' ([Ui]::Freeze((Get-Process -Id $old).Handle) -eq 0) }
        else { Stop-Process -Id $old -Force }
        $most = if ($how -eq 'hangs') { 60 } else { 30 }
        $null = Wait-Until $most { @(Get-Trays | Where-Object ProcessId -eq $old).Count -eq 0 -and @(Get-TypingWindows).Count -ge 1 }
        Assert-InFront "the program ${how}, and the page is back" $most $watch
        Show-Look "the program ${how}"
    }
    # It hangs again and again. The second new start comes as soon as the first; then there is a pause of a minute, in which
    # a slow program can be used. Mutant: start it again every 20 seconds.
    foreach ($time in 2, 3) {
        $old = @(Get-Trays)[0].ProcessId
        $watch = [Diagnostics.Stopwatch]::StartNew()
        Assert-Ok "the check itself: the program stands still, time $time" ([Ui]::Freeze((Get-Process -Id $old).Handle) -eq 0)
        if ($time -eq 3) { Start-Sleep 30; Assert-Ok 'the third time, the service waits before it starts the program again' (@(Get-Trays | Where-Object ProcessId -eq $old).Count -eq 1) }
        $null = Wait-Until 110 { @(Get-Trays | Where-Object ProcessId -eq $old).Count -eq 0 -and @(Get-TypingWindows).Count -ge 1 }
        Assert-InFront "the program hangs, time $time, and the page is back" $(if ($time -eq 3) { 110 } else { 60 }) $watch
        if ($time -eq 2) { Test-Sos 'between two new starts' }
    }

    # Another program has the front while the field is empty, and the first digit goes there. Mutants: send the other five as a try;
    # shut the field; say nothing; refuse the whole PIN after that too.
    if ($client) {
        $typing = @(Get-TypingWindows)[0]; $field = @([Ui]::Parts($typing, 'EDIT'))[0]; $before = Get-CountedPins
        [Ui]::Type($field, ''); [Ui]::Watch($typing, $field)
        Open-Window ''
        Close-Windows
        # Not longer: ten quiet seconds before the first digit would mean that nothing is missing.
        Assert-Ok 'the check itself: the page has the keys again' (Wait-Until 5 { [Ui]::Front($typing, $field) -eq 'page, keys go to the field' })
        $changes = @([Ui]::Watched()); $changes | Select-Object -Last 20 | ForEach-Object { Write-Host "    $_" }
        Assert-Ok 'the check itself: the other program had the keys' (@($changes | Where-Object { $_ -like '*a window of another program*' }).Count -gt 0)
        foreach ($digit in $digits.Substring(1).ToCharArray()) { [Ui]::Keys([byte][char]$digit); Start-Sleep -Milliseconds 250 }
        Assert-Ok 'the check itself: five digits are in the field' ([Ui]::Read($field).Length -eq 5)
        Send-Keys Enter
        Assert-Ok 'a PIN without its first digit: the field is empty, and the page asks for the PIN again' (Wait-Until 5 { [Ui]::Read($field) -eq '' -and (Get-Words $typing) -like '*got in the way*' })
        Start-Sleep 2
        Assert-Ok "and it is no try (counted before $before, after $(Get-CountedPins))" ((Get-CountedPins) -eq $before)
        foreach ($digit in $digits.ToCharArray()) { [Ui]::Keys([byte][char]$digit); Start-Sleep -Milliseconds 250 }
        Send-Keys Enter
        Assert-Ok 'and the whole PIN, typed at once after that, opens the page' (Wait-Until 20 { @(Get-TypingWindows).Count -eq 0 })
        Stop-Service 'OSRA Service'; Get-Trays | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }; Start-Service 'OSRA Service'
        Assert-Ok 'the check itself: the lock page is there again' (Wait-Until 60 { @(Get-TypingWindows).Count -ge 1 })
    }

    # The PIN with real keys, at the speed of a person, while another program wants the front all the time. The page may ask
    # for the PIN again, at most three times in a row. Then it is typed again, as a person would.
    # Mutants: empty the field or open a new window when the page takes the front back; ask a fourth time; count what wasn't sent.
    $typing = @(Get-TypingWindows)[0]
    if ($typing) { [Ui]::Watch($typing, @([Ui]::Parts($typing, 'EDIT'))[0]) }
    Open-Window "`$f.TopMost = `$true; `$t = [Windows.Forms.Timer]::new(); `$t.Interval = 300; `$t.Add_Tick({ `$f.TopMost = `$false; `$f.TopMost = `$true }); `$t.Start()"
    Assert-InFront 'while another window wants to be in front all the time'
    $before = Get-CountedPins; $seen = @()
    # Where the page doesn't have the keys, the PIN goes straight into the field, but not on Windows 11: nothing may lie over
    # the page there any more. Mutant of the test: let the way around the keys count there too.
    $there = Get-InFrontOfThePage
    if ($client -and $there) { $null = Wait-Until 10 { -not ($script:there = Get-InFrontOfThePage) } }
    $way = if (-not $there) { 'with real keys' } elseif ($client) { 'nowhere, because the page is not in front' } else { 'straight into the field' }
    if ($client) { Assert-Ok "on Windows 11 the PIN is typed with real keys (over the page: $(if ($there) { $there } else { 'nothing' }))" ($way -eq 'with real keys') }
    if ($way -eq 'straight into the field') { Send-Entry @(Get-TypingWindows)[0] 'Unlock' @($digits) }
    elseif ($way -eq 'with real keys') {
        # For the day a digit is lost: who was in front at each key, and how many digits there were. Never which.
        $typing = @(Get-TypingWindows)[0]; $field = @([Ui]::Parts($typing, 'EDIT'))[0]; $seen = @(); $clock = [Diagnostics.Stopwatch]::StartNew()
        foreach ($round in 1..4) {
            foreach ($digit in $digits.ToCharArray()) {
                $who = [Ui]::Front($typing, $field); [Ui]::Keys([byte][char]$digit); Start-Sleep -Milliseconds 250
                $seen += "$($clock.ElapsedMilliseconds) ms: before the key $who; after it $([Ui]::Front($typing, $field)); $([Ui]::Read($field).Length) in the field"
            }
            $atEnter = [Ui]::Front($typing, $field); Send-Keys Enter; $seen += "$($clock.ElapsedMilliseconds) ms: Enter, round ${round}; before it $atEnter"; Start-Sleep 1
            if ((Get-Words $typing) -notlike '*got in the way*') { break }
            Write-Host "  round ${round}: the page asked for the PIN again"
            Assert-Ok "round ${round}: what was typed is no try" ((Get-CountedPins) -eq $before)
        }
    }
    $opened20 = Wait-Until 20 { @(Get-TypingWindows).Count -eq 0 }
    Write-Host "  the PIN went $way"
    # The page asks three times in a row at most. A fourth entry goes to the service, also when a digit was lost in it. Said apart, so
    # that nobody reads a try that was counted for that reason as a wrong PIN.
    if ($seen) { Write-Host "  rounds typed: ${round}; tries counted before ${before}, after $(Get-CountedPins)$(if ($round -eq 4 -and -not $opened20) { '; the fourth one was sent although keys may have been lost' })" }
    # Also when it is green: how often the front changed, and whether a part had the keys each time.
    $changes = @([Ui]::Watched()); Write-Host "  each change until the PIN was in ($($changes.Count)):"
    $changes | Select-Object -Last 60 | ForEach-Object { Write-Host "    $_" }
    if (-not $opened20) { if ($seen) { $seen | ForEach-Object { Write-Host "  $_" } }; Show-Entry $before }
    Assert-Ok 'the PIN that was typed meanwhile opens the page, at the latest when it is typed for the fourth time' $opened20
    Close-Windows
    # The page comes while the second virtual desktop is there, and then somebody goes to it.
    Stop-Service 'OSRA Service'; Get-Trays | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }; Start-Service 'OSRA Service'
    Assert-Ok 'the lock page comes once more' (Wait-Until 60 { @(Get-TypingWindows).Count -ge 1 })
    Assert-InFront 'when it has come once more'
    Send-Keys Windows, Control, Right; Start-Sleep 2
    Assert-InFront 'on a virtual desktop that was there before the page'
    Send-Keys Windows, Control, F4; Start-Sleep 2
    Assert-InFront 'after that desktop was closed'
    $page = @(Get-TypingWindows)[0]

    # Mutants: open for any PIN; open when nobody answers; say nothing.
    Send-Entry $page 'Unlock' @(-join ($digits.ToCharArray() | ForEach-Object { 9 - [int][string]$_ }))
    Assert-Ok 'a wrong PIN empties the field, and the page stays' ((Wait-Until 20 { [Ui]::Read(@([Ui]::Parts($page, 'EDIT'))[0]) -eq '' }) -and @(Get-TypingWindows) -contains $page)
    Stop-Service 'OSRA Service'; Start-Sleep 3
    Send-Entry $page 'Unlock' @($digits)
    Assert-Ok "without the service the right PIN opens nothing, and the page says so ($(Get-Words $page))" ((Wait-Until 20 { (Get-Words $page) -like "*$silence*" }) -and @(Get-TypingWindows) -contains $page)
    Start-Service 'OSRA Service'
    Assert-Ok 'with the service back, the PIN from before the update opens the page' (Wait-Until 60 {
        foreach ($open in @(Get-TypingWindows)) { Send-Entry $open 'Unlock' @($digits) }
        Start-Sleep 3
        @(Get-TypingWindows).Count -eq 0 })
    # The lock is still on. For a moment another program holds the pairing file, and the service starts just then.
    # Mutant: take a file that cannot be read for "not paired" or "no PIN".
    Stop-Service 'OSRA Service'
    Assert-Ok 'the pairing file has a copy with the same content' ((Get-FileHash $copy).Hash -eq $pairingHash)
    $held = @($pairing, $copy | ForEach-Object { [IO.File]::Open($_, 'Open', 'Read', 'None') })
    try {
        Start-Service 'OSRA Service'; Start-Sleep 8
        Show-Look 'while the pairing file is held'
        Assert-Ok 'while the pairing file cannot be read, nobody is asked to pair the computer' (@(Get-TypingWindows).Count -eq 0)
    }
    finally { $held | ForEach-Object { $_.Dispose() } }
    Assert-Ok 'when it can be read again, the lock page comes' (Wait-Until 60 { @(Get-TypingWindows).Count -ge 1 })
    Show-Look 'after that'
    # Mutants: give up although the copy is good; leave the damaged file.
    Stop-Service 'OSRA Service'; Set-Content $pairing '{ "deviceJwt": "ci-' ; Start-Service 'OSRA Service'
    Assert-Ok 'a damaged pairing file is written again from its copy' (Wait-Until 30 { (Get-FileHash $pairing).Hash -eq $pairingHash })
    Assert-OnlyTheService 'written again'
    # Mutants: say nothing when neither can be read; cover the desktop.
    $good = [IO.File]::ReadAllBytes($pairing)
    Stop-Service 'OSRA Service'; Set-Content $pairing '{'; Set-Content $copy ''
    Get-Trays | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    Start-Service 'OSRA Service'
    Assert-Ok 'when neither can be read, a window asks for a parent' (Wait-Until 60 { @(Get-Trays | ForEach-Object { [Ui]::Windows([uint32]$_.ProcessId) } | Where-Object { [Ui]::Read($_) -eq 'OSRA Kids needs a parent' }).Count -eq 1 })
    Start-Sleep 30
    Assert-Ok 'and nothing covers this desktop' (@(Get-TypingWindows).Count -eq 0)
    Stop-Service 'OSRA Service'; [IO.File]::WriteAllBytes($pairing, $good); [IO.File]::WriteAllBytes($copy, $good)
    Get-Trays | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    # The PIN pages share one count. The right PIN above has cleared it.
    Start-Service 'OSRA Service'
    Assert-Ok 'the lock page comes again' (Wait-Until 60 { @(Get-TypingWindows).Count -ge 1 })
    # The page may be the one from before, and it needs its connection again.
    $page = @(Get-TypingWindows)[0]
    $wrong = -join ($digits.ToCharArray() | ForEach-Object { 9 - [int][string]$_ })
    # Mutant: say nothing when the service has not answered.
    $said = Send-WrongPin $page $wrong
    Assert-Ok "a PIN typed just after a restart of the service gets an answer, or the page says that there is none ($said)" ($said -ne 'nothing')
    # Only what the service has counted counts, so ask its own file and not the page.
    $null = Wait-Until 90 { (Get-WrongPins) -ge 4 -or $(Write-Host "  a wrong PIN: $(Send-WrongPin $page $wrong); the service has counted $(Get-WrongPins)"; $false) }
    Assert-Ok "four wrong PINs have no wait (counted: $(Get-WrongPins); $(Get-Words $page))" ((Get-WrongPins) -eq 4 -and (Get-Words $page) -notlike '*Too many tries*')
    $said = Send-WrongPin $page $wrong
    Assert-Ok "the fifth has one minute (counted: $(Get-WrongPins); $(Get-Words $page))" ((Get-WrongPins) -eq 5 -and (Get-Words $page) -like '*Too many tries. Try again in 1 minute*')
    $watch = [Diagnostics.Stopwatch]::StartNew()
    Stop-Service 'OSRA Service'; Start-Service 'OSRA Service'; Start-Sleep 15 # the page needs its connection again
    $page = @(Get-TypingWindows)[0]
    # Mutant: keep the count in memory only.
    Send-Entry $page 'Unlock' @($digits); Start-Sleep 3
    Assert-Ok "after a restart of the service the right PIN has to wait too ($(Get-Words $page))" ((Get-Words $page) -like '*Too many tries*' -and @(Get-TypingWindows) -contains $page)
    while ($watch.Elapsed.TotalSeconds -lt 65) { Start-Sleep 1 }
    Show-Look 'after the minute'
    Send-Entry $page 'Unlock' @($digits)
    Assert-Ok 'after the minute the right PIN opens the page' (Wait-Until 20 { @(Get-TypingWindows).Count -eq 0 })
    # The lock itself is still on; without this the service would lock the desktop when the tray goes away.
    Stop-Service 'OSRA Service'; Remove-Item $locks -Force
    # Mutant: let the program in the account decide from its own folder.
    & $probe limit $database 'ci-tray'
    if ($LASTEXITCODE -ne 0) { throw "The daily limit was not written ($LASTEXITCODE)" }
    Start-Service 'OSRA Service'
    Assert-Ok 'when the time of the day is used up, the page comes by itself' (Wait-Until 120 { @(Get-TypingWindows).Count -ge 1 })
    # Mutants: let the page stay although a parent has given more time; let it stay away when that is used too.
    & $probe more $database 'ci-tray' 15 0
    if ($LASTEXITCODE -ne 0) { throw "The extra time was not written ($LASTEXITCODE)" }
    Assert-Ok 'with extra time from a parent the page goes by itself' (Wait-Until 90 { @(Get-TypingWindows).Count -eq 0 })
    & $probe more $database 'ci-tray' 0 15
    if ($LASTEXITCODE -ne 0) { throw "The used time was not written ($LASTEXITCODE)" }
    Assert-Ok 'when the extra time is used too, the page comes back' (Wait-Until 90 { @(Get-TypingWindows).Count -ge 1 })
    # A zone where it is another day now, for a program that starts now; the service keeps the one from its start.
    tzutil.exe /s $(if ([DateTime]::UtcNow.Hour -lt 12) { 'Dateline Standard Time' } else { 'New Zealand Standard Time' })
    Get-Trays | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    # Mutant: let the program in the account ask its own clock.
    Assert-Ok "with another time zone ($(tzutil.exe /g)) the page of the used-up day comes too" (Wait-Until 150 { @(Get-TypingWindows).Count -ge 1 })
    tzutil.exe /s $zone
    # Mutant: take the page away when the service is away.
    Stop-Service 'OSRA Service'; Start-Sleep 70 # longer than from one look at the time to the next
    Assert-Ok 'without the service the page of the used-up day stays' (@(Get-TypingWindows).Count -ge 1)
    & $probe $database 'ci-tray' '' ''
    if ($LASTEXITCODE -ne 0) { throw "The rules without a limit were not written ($LASTEXITCODE)" }
    Start-Service 'OSRA Service'
    Assert-Ok 'and it goes when there is no limit any more' (Wait-Until 120 { @(Get-TypingWindows).Count -eq 0 })
    Assert-OnlyTheService 'after all that'
    Start-SecondTray 'before the removal'

    # Mutants: leave CloseTray out; close it only for the person who removes OSRA; let Windows look for open files.
    $alive = -not $stranger.HasExited
    Invoke-WithWindow @('/x', $msi) 'removal'
    Assert-Ok 'after the removal no tray runs for anybody' (@(Get-Trays).Count -eq 0)
    # Without the first question PowerShell looks for this name in all of Program Files, for minutes.
    $left = @(if (Test-Path $installDir) { Get-ChildItem $installDir -Recurse -Force | ForEach-Object Name })
    # Mutant: leave the pairing file behind.
    Assert-Ok "after the removal nothing is left, not even the folder ($($left -join ', '))" (-not (Test-Path $installDir))
    $could = if ($alive) { '' } else { " (couldn't be measured: it had ended before the removal)" }
    Assert-Ok "another program with the same name still runs$could" ($alive -and -not $stranger.HasExited)
}
finally {
    [IO.File]::WriteAllBytes($hosts, $hostsBefore); tzutil.exe /s $zone
    Close-Windows
    if ($stranger -and -not $stranger.HasExited) { $stranger.Kill(); $stranger.WaitForExit() }
    Remove-Item $other -Recurse -Force -ErrorAction SilentlyContinue
    Remove-LocalUser $account
}
if ($failures.Count) { throw "$($failures.Count) rows failed:`n$($failures -join "`n")" }
Write-Host 'Tray test finished.'
