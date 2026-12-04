param(
    [string]$Title = 'LittleBluePet',
    [string]$Out = 'C:\Users\w\Documents\deepseek-harness\default-workspace\DesktopPet\assets\shot.png',
    [int]$Pad = 0
)

Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class WinFinder
{
    public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }

    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder text, int count);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);

    public static List<IntPtr> Find(string title)
    {
        List<IntPtr> hits = new List<IntPtr>();
        EnumWindows(delegate(IntPtr h, IntPtr l)
        {
            StringBuilder sb = new StringBuilder(512);
            GetWindowText(h, sb, 512);
            if (sb.ToString() == title && IsWindowVisible(h)) hits.Add(h);
            return true;
        }, IntPtr.Zero);
        return hits;
    }

    public static RECT Rect(IntPtr h)
    {
        RECT r;
        GetWindowRect(h, out r);
        return r;
    }

    public static string Text(IntPtr h)
    {
        StringBuilder sb = new StringBuilder(512);
        GetWindowText(h, sb, 512);
        return sb.ToString();
    }
}
'@

$hits = [WinFinder]::Find($Title)
if ($hits.Count -eq 0) {
    Write-Output "window not found: $Title"
    exit 1
}
$hwnd = $hits[0]
$rect = [WinFinder]::Rect($hwnd)
$w = $rect.Right - $rect.Left
$h = $rect.Bottom - $rect.Top
Write-Output ("window 0x{0:X} at {1},{2} size {3}x{4}" -f $hwnd.ToInt64(), $rect.Left, $rect.Top, $w, $h)

$bmp = New-Object System.Drawing.Bitmap(($w + 2 * $Pad), ($h + 2 * $Pad))
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen(($rect.Left - $Pad), ($rect.Top - $Pad), 0, 0, (New-Object System.Drawing.Size(($w + 2 * $Pad), ($h + 2 * $Pad))))
$g.Dispose()
$bmp.Save($Out, [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()
Write-Output "saved $Out"
