<#
  fix-offscreen.ps1  —  把跑到屏幕外的窗口拉回可见区域

  只依赖 Windows 自带的 .NET Framework + PowerShell，不需要 Python。
  可搭配同目录的 fix-offscreen.bat 使用（那个会自动提权）。

  参数：
    -List              只列出屏外窗口，不做修改
    -DryRun            预演，显示会挪到哪里
    -Process <名字>    只处理指定进程（如 -Process geek64）
#>
[CmdletBinding()]
param(
    [switch]$List,
    [switch]$DryRun,
    [string]$Process
)

$ErrorActionPreference = 'Stop'

$src = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public class MonInfo {
    public long Handle;
    public string Device;
    public int L, T, R, B;
    public int WL, WT, WR, WB;
    public bool Primary;
}

public class WinInfo {
    public long Handle;
    public string Title = "";
    public string Class = "";
    public string Proc = "";
    public int Pid;
    public int L, T, R, B, W, H;
    public bool Iconic;
    public bool Tiny;
    public bool Offscreen;
    public double AreaFrac;
    public double BarFrac;
    public string Monitor = "";
    public int NL, NT, NR, NB;
}

public static class WinX {
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int L, T, R, B; }

    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X, Y; }

    [StructLayout(LayoutKind.Sequential)]
    public struct WINDOWPLACEMENT {
        public int length;
        public int flags;
        public int showCmd;
        public POINT ptMin;
        public POINT ptMax;
        public RECT rcNormal;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct MONITORINFOEX {
        public int cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
        public string szDevice;
    }

    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    public delegate bool MonitorEnumProc(IntPtr hMon, IntPtr hdc, IntPtr rect, IntPtr data);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool EnumWindows(EnumWindowsProc cb, IntPtr p);
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MonitorEnumProc cb, IntPtr d);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassNameW(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", SetLastError = true)] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out int pid);
    [DllImport("user32.dll")] public static extern IntPtr MonitorFromWindow(IntPtr h, uint f);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern bool GetMonitorInfoW(IntPtr h, ref MONITORINFOEX mi);
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr c);
    [DllImport("user32.dll", SetLastError = true)] public static extern bool GetWindowPlacement(IntPtr h, ref WINDOWPLACEMENT wp);
    [DllImport("user32.dll", SetLastError = true)] public static extern bool SetWindowPlacement(IntPtr h, ref WINDOWPLACEMENT wp);
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);

    const uint SWP_NOZORDER = 0x0004;
    const uint SWP_NOACTIVATE = 0x0010;
    const uint SWP_SHOWWINDOW = 0x0040;

    static List<MonInfo> mons;

    public static List<MonInfo> Monitors() {
        var list = new List<MonInfo>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, delegate(IntPtr h, IntPtr hdc, IntPtr r, IntPtr d) {
            var mi = new MONITORINFOEX();
            mi.cbSize = Marshal.SizeOf(typeof(MONITORINFOEX));
            if (GetMonitorInfoW(h, ref mi)) {
                var m = new MonInfo();
                m.Handle = h.ToInt64();
                m.Device = mi.szDevice;
                m.L = mi.rcMonitor.L; m.T = mi.rcMonitor.T;
                m.R = mi.rcMonitor.R; m.B = mi.rcMonitor.B;
                m.WL = mi.rcWork.L; m.WT = mi.rcWork.T;
                m.WR = mi.rcWork.R; m.WB = mi.rcWork.B;
                m.Primary = (mi.dwFlags & 1) != 0;
                list.Add(m);
            }
            return true;
        }, IntPtr.Zero);
        return list;
    }

    static int Overlap(int al, int at, int ar, int ab, int bl, int bt, int br, int bb) {
        int l = Math.Max(al, bl);
        int t = Math.Max(at, bt);
        int r = Math.Min(ar, br);
        int b = Math.Min(ab, bb);
        if (r - l <= 0 || b - t <= 0) return 0;
        return (r - l) * (b - t);
    }

    static MonInfo PickMon(int l, int t, int r, int b) {
        MonInfo best = null;
        int bestArea = 0;
        foreach (var m in mons) {
            int a = Overlap(l, t, r, b, m.L, m.T, m.R, m.B);
            if (a > bestArea) { bestArea = a; best = m; }
        }
        if (best == null) {
            foreach (var m in mons) { if (m.Primary) return m; }
            if (mons.Count > 0) return mons[0];
        }
        return best;
    }

    static void Clamp(int l, int t, int r, int b, MonInfo m, out int nl, out int nt, out int nr, out int nb) {
        int w = r - l;
        int h = b - t;
        int maxW = m.WR - m.WL;
        int maxH = m.WB - m.WT;
        if (w > maxW) w = maxW;
        if (h > maxH) h = maxH;
        if (l < m.WL || r > m.WR) l = m.WL + Math.Max(0, (maxW - w) / 2);
        if (t < m.WT || b > m.WB) t = m.WT + Math.Max(0, (maxH - h) / 2);
        if (l < m.WL) l = m.WL;
        if (t < m.WT) t = m.WT;
        if (l + w > m.WR) l = m.WR - w;
        if (t + h > m.WB) t = m.WB - h;
        nl = l; nt = t; nr = l + w; nb = t + h;
    }

    public static List<WinInfo> Scan() {
        try { SetProcessDpiAwarenessContext(new IntPtr(-4)); } catch { }
        mons = Monitors();
        var res = new List<WinInfo>();
        if (mons.Count == 0) return res;

        EnumWindows(delegate(IntPtr h, IntPtr l) {
            if (!IsWindowVisible(h)) return true;

            var tb = new StringBuilder(1024);
            GetWindowTextW(h, tb, tb.Capacity);
            string title = tb.ToString();
            if (title.Trim().Length == 0) return true;

            RECT r;
            if (!GetWindowRect(h, out r)) return true;

            int pid;
            GetWindowThreadProcessId(h, out pid);

            var cb = new StringBuilder(256);
            GetClassNameW(h, cb, cb.Capacity);

            string proc = "?";
            try { proc = System.Diagnostics.Process.GetProcessById(pid).ProcessName; } catch { }

            var w = new WinInfo();
            w.Handle = h.ToInt64();
            w.Title = title;
            w.Class = cb.ToString();
            w.Proc = proc;
            w.Pid = pid;
            w.L = r.L; w.T = r.T; w.R = r.R; w.B = r.B;
            w.W = r.R - r.L; w.H = r.B - r.T;
            w.Iconic = IsIconic(h);
            w.Tiny = (w.W < 40) || (w.H < 40);

            int area = 0;
            int barH = Math.Min(30, Math.Max(1, w.H));
            int barArea = 0;
            foreach (var m in mons) {
                area += Overlap(w.L, w.T, w.R, w.B, m.L, m.T, m.R, m.B);
                barArea += Overlap(w.L, w.T, w.R, w.T + barH, m.L, m.T, m.R, m.B);
            }
            int full = Math.Max(1, w.W * w.H);
            w.AreaFrac = (double)area / full;
            w.BarFrac = (double)barArea / Math.Max(1, w.W * barH);
            w.Offscreen = (!w.Iconic) && (!w.Tiny) && (w.BarFrac < 0.4 || w.AreaFrac < 0.5);

            var own = PickMon(w.L, w.T, w.R, w.B);
            if (own != null) {
                w.Monitor = own.Device;
                Clamp(w.L, w.T, w.R, w.B, own, out w.NL, out w.NT, out w.NR, out w.NB);
            }

            res.Add(w);
            return true;
        }, IntPtr.Zero);

        return res;
    }

    public static string Move(long hwnd, int l, int t, int r, int b) {
        IntPtr h = new IntPtr(hwnd);
        var wp = new WINDOWPLACEMENT();
        wp.length = Marshal.SizeOf(typeof(WINDOWPLACEMENT));
        if (GetWindowPlacement(h, ref wp)) {
            wp.rcNormal.L = l; wp.rcNormal.T = t;
            wp.rcNormal.R = r; wp.rcNormal.B = b;
            if (wp.showCmd == 0 || wp.showCmd == 2) wp.showCmd = 1;   // hidden/minimized -> normal
            if (SetWindowPlacement(h, ref wp)) {
                if (wp.showCmd == 1) {
                    SetWindowPos(h, IntPtr.Zero, l, t, r - l, b - t, SWP_NOZORDER | SWP_NOACTIVATE);
                }
                return "";
            }
        }
        if (SetWindowPos(h, IntPtr.Zero, l, t, r - l, b - t, SWP_NOZORDER | SWP_NOACTIVATE | SWP_SHOWWINDOW)) {
            return "";
        }
        return "Win32 错误码 " + Marshal.GetLastWin32Error();
    }
}
'@

if (-not ('WinX' -as [type])) {
    Add-Type -TypeDefinition $src -Language CSharp -ErrorAction Stop
}

$mons = [WinX]::Monitors()
if ($mons.Count -eq 0) {
    Write-Host "没有检测到显示器，退出。" -ForegroundColor Red
    exit 1
}

Write-Host "=== 显示器 ===" -ForegroundColor Cyan
foreach ($m in $mons) {
    $tag = if ($m.Primary) { " (主屏)" } else { "" }
    Write-Host ("  {0}{1}  {2}x{3} 于 ({4},{5})  工作区 {6},{7}-{8},{9}" -f `
        $m.Device, $tag, ($m.R - $m.L), ($m.B - $m.T), $m.L, $m.T, $m.WL, $m.WT, $m.WR, $m.WB)
}

$all = [WinX]::Scan()
$targets = @($all | Where-Object { $_.Offscreen })
if ($Process) {
    $targets = @($targets | Where-Object { $_.Proc -like "*$Process*" })
}

if ($targets.Count -eq 0) {
    Write-Host "`n没有发现跑到屏幕外的窗口，一切正常。" -ForegroundColor Green
    exit 0
}

Write-Host ("`n=== 发现 {0} 个屏外窗口 ===" -f $targets.Count) -ForegroundColor Yellow
foreach ($w in $targets) {
    $oldVis = [math]::Round($w.AreaFrac * 100)
    Write-Host ("  {0,-22} {1,-8} {2}x{3} 于 ({4},{5})  可见 {6}%  {7}" -f `
        $w.Proc, ('0x{0:X}' -f $w.Handle), $w.W, $w.H, $w.L, $w.T, $oldVis, $w.Title)
    Write-Host ("      将移动到 ({0},{1}) - ({2},{3})" -f $w.NL, $w.NT, $w.NR, $w.NB) -ForegroundColor DarkGray
}

if ($List) {
    Write-Host "`n（-List 模式，未做修改）" -ForegroundColor DarkGray
    exit 0
}
if ($DryRun) {
    Write-Host "`n（-DryRun 预演，未做修改）" -ForegroundColor DarkGray
    exit 0
}

Write-Host ""
$okCount = 0
$failCount = 0
foreach ($w in $targets) {
    $err = [WinX]::Move($w.Handle, $w.NL, $w.NT, $w.NR, $w.NB)
    if ($err -eq "") {
        $okCount++
        Write-Host ("  [成功] {0} {1}" -f $w.Proc, $w.Title) -ForegroundColor Green
    } else {
        $failCount++
        Write-Host ("  [失败] {0} {1}  原因: {2}" -f $w.Proc, $w.Title, $err) -ForegroundColor Red
        if ($err -match "5$") {
            Write-Host "         该程序以管理员身份运行，本工具需要同样以管理员身份运行。" -ForegroundColor DarkYellow
        }
    }
}

Write-Host ("`n完成：成功 {0} 个，失败 {1} 个。" -f $okCount, $failCount)
if ($okCount -gt 0) {
    Write-Host "提示：之后请正常关闭该程序，它才会把新位置写回自己的配置文件。" -ForegroundColor DarkGray
}
