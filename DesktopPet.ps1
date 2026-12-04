#requires -Version 5.1
<#
  LittleBluePet - a tiny always-on-top desktop companion.

  Everything the pet says lives in assets/strings.json (UTF-8), so the script
  itself stays pure ASCII and is safe for Windows PowerShell 5.1 to parse.

  Features
    * borderless, per-pixel transparent, always-on-top window
    * breathing, sway, leans toward the cursor, random little hops
    * click to poke, double-click to spin, drag and let go to watch it fall
    * right-click menu: talk, size, gravity, auto-chatter, topmost, quit
    * only the pixels that are actually drawn swallow mouse clicks; the rest
      passes through to whatever window is underneath

  Run: run.bat  (same as: powershell -Sta -ExecutionPolicy Bypass -File DesktopPet.ps1)
#>
[CmdletBinding()]
param(
    [ValidateSet('small', 'medium', 'large')]
    [string]$Size = 'medium',
    [switch]$NoTopmost
)

$ErrorActionPreference = 'Stop'

if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
    $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $exe -ArgumentList @('-NoProfile', '-Sta', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + $PSCommandPath + '"')) | Out-Null
    exit
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
Add-Type -AssemblyName System.Xaml

$here = $PSScriptRoot
if (-not $here) { $here = Split-Path -Parent $MyInvocation.MyCommand.Path }

$spritePath = Join-Path $here 'assets\pet.png'
if (-not (Test-Path -LiteralPath $spritePath)) { throw "Missing sprite: $spritePath" }

$script:logPath = Join-Path $here 'pet.log'
function Write-PetLog([string]$text) {
    try {
        $stamp = (Get-Date).ToString('HH:mm:ss')
        Add-Content -LiteralPath $script:logPath -Value "[$stamp] $text" -Encoding UTF8
    } catch { }
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class PetNative
{
    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X; public int Y; }

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }

    [StructLayout(LayoutKind.Sequential)]
    public struct MONITORINFO
    {
        public int cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
    }

    const uint MONITOR_DEFAULTTONEAREST = 2;
    const int GWL_EXSTYLE = -20;
    const int SM_XVIRTUALSCREEN = 76;
    const int SM_YVIRTUALSCREEN = 77;
    const int SM_CXVIRTUALSCREEN = 78;
    const int SM_CYVIRTUALSCREEN = 79;

    [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint flags);
    [DllImport("user32.dll")] static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFO info);
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr hWnd, int index);
    [DllImport("user32.dll")] static extern int SetWindowLong(IntPtr hWnd, int index, int value);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] static extern int GetSystemMetrics(int index);

    public static POINT Cursor()
    {
        POINT p;
        GetCursorPos(out p);
        return p;
    }

    public static RECT WorkArea(IntPtr hwnd)
    {
        IntPtr monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
        MONITORINFO info = new MONITORINFO();
        info.cbSize = Marshal.SizeOf(info);
        GetMonitorInfo(monitor, ref info);
        return info.rcWork;
    }

    public static RECT VirtualScreen()
    {
        RECT r;
        r.Left = GetSystemMetrics(SM_XVIRTUALSCREEN);
        r.Top = GetSystemMetrics(SM_YVIRTUALSCREEN);
        r.Right = r.Left + GetSystemMetrics(SM_CXVIRTUALSCREEN);
        r.Bottom = r.Top + GetSystemMetrics(SM_CYVIRTUALSCREEN);
        return r;
    }

    public static RECT WindowRect(IntPtr hwnd)
    {
        RECT r;
        GetWindowRect(hwnd, out r);
        return r;
    }

    public static void AddExStyle(IntPtr hwnd, int add)
    {
        int style = GetWindowLong(hwnd, GWL_EXSTYLE);
        SetWindowLong(hwnd, GWL_EXSTYLE, style | add);
    }

    public static void RemoveExStyle(IntPtr hwnd, int remove)
    {
        int style = GetWindowLong(hwnd, GWL_EXSTYLE);
        SetWindowLong(hwnd, GWL_EXSTYLE, style & ~remove);
    }
}

// WM_NCHITTEST hook. The ref-bool / IntPtr marshalling is done here instead of in
// PowerShell, where delegate ref parameters are unreliable.
public static class PetHitHook
{
    public static Func<int, int, bool> Test;

    public static IntPtr Hook(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg == 0x0084 && Test != null)
        {
            long value = lParam.ToInt64();
            int x = (short)(value & 0xFFFF);
            int y = (short)((value >> 16) & 0xFFFF);
            handled = true;
            return Test(x, y) ? new IntPtr(1) : new IntPtr(-1); // HTCLIENT : HTTRANSPARENT
        }
        return IntPtr.Zero;
    }
}
'@

# ------------------------------------------------------------------ settings --
$WS_EX_NOACTIVATE = 0x08000000
$WS_EX_TOOLWINDOW = 0x00000080
$WS_EX_TRANSPARENT = 0x00000020
$script:pad = 46.0
$script:sizes = @{ small = 190.0; medium = 280.0; large = 400.0 }
$script:aspect = 1.0
$script:rand = New-Object System.Random
$script:dpi = @(1.0, 1.0)

$stringsPath = Join-Path $here 'assets\strings.json'
$strings = $null
try {
    $strings = Get-Content -LiteralPath $stringsPath -Raw -Encoding UTF8 | ConvertFrom-Json
} catch {
    Write-PetLog "strings load failed: $_"
}
if (-not $strings) {
    throw "Cannot read $stringsPath"
}
$ui = $strings.ui
$script:lines = @{
    poke  = @($strings.lines.poke)
    idle  = @($strings.lines.idle)
    drag  = @($strings.lines.drag)
    land  = @($strings.lines.land)
    spin  = @($strings.lines.spin)
    about = @($strings.lines.about)
}

$settingsPath = Join-Path $here 'settings.json'
$script:settings = @{ size = $Size; gravity = $true; autoTalk = $true; topmost = $true }
if ($NoTopmost) { $script:settings.topmost = $false }
if (Test-Path -LiteralPath $settingsPath) {
    try {
        $loaded = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($loaded.size -and $script:sizes.ContainsKey([string]$loaded.size)) { $script:settings.size = [string]$loaded.size }
        if ($null -ne $loaded.gravity) { $script:settings.gravity = [bool]$loaded.gravity }
        if ($null -ne $loaded.autoTalk) { $script:settings.autoTalk = [bool]$loaded.autoTalk }
        if ($null -ne $loaded.topmost) { $script:settings.topmost = [bool]$loaded.topmost }
    } catch { Write-PetLog "settings load failed: $_" }
}
if ($NoTopmost) { $script:settings.topmost = $false }

function Save-Settings {
    try {
        $script:settings | ConvertTo-Json | Set-Content -LiteralPath $settingsPath -Encoding UTF8
    } catch { Write-PetLog "settings save failed: $_" }
}

# -------------------------------------------------------------------- sprite --
$bitmap = New-Object System.Windows.Media.Imaging.BitmapImage
$bitmap.BeginInit()
$bitmap.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
$bitmap.CreateOptions = [System.Windows.Media.Imaging.BitmapCreateOptions]::IgnoreImageCache
$bitmap.UriSource = New-Object System.Uri($spritePath)
$bitmap.EndInit()
$bitmap.Freeze()

$script:aspect = $bitmap.PixelWidth / $bitmap.PixelHeight
$script:sizeName = $script:settings.size
$script:petH = $script:sizes[$script:sizeName]
$script:petW = [Math]::Round($script:petH * $script:aspect)
$script:winW = $script:petW + 2 * $script:pad
$script:winH = $script:petH + 2 * $script:pad

# ----------------------------------------------------------------------- UI --
$petXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="LittleBluePet"
        Width="400" Height="400"
        WindowStyle="None"
        AllowsTransparency="True"
        Background="Transparent"
        ResizeMode="NoResize"
        ShowInTaskbar="False"
        ShowActivated="False"
        Topmost="True"
        UseLayoutRounding="True">
  <Grid x:Name="Stage" Background="{x:Null}">
    <Image x:Name="Pet" Stretch="Fill" RenderTransformOrigin="0.5,1"/>
  </Grid>
</Window>
'@

$bubbleXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="LittleBlueBubble"
        WindowStyle="None"
        AllowsTransparency="True"
        Background="Transparent"
        ResizeMode="NoResize"
        ShowInTaskbar="False"
        ShowActivated="False"
        Topmost="True"
        SizeToContent="WidthAndHeight"
        Opacity="0">
  <StackPanel x:Name="BubbleStack" Margin="12,12,12,0" HorizontalAlignment="Center" RenderTransformOrigin="0.5,1">
    <StackPanel.RenderTransform>
      <ScaleTransform x:Name="BubbleScale" ScaleX="1" ScaleY="1"/>
    </StackPanel.RenderTransform>
    <Border x:Name="BubbleBody" Background="#FCFCFF" BorderBrush="#8B9BE6" BorderThickness="1.5"
            CornerRadius="15" Padding="15,9" MaxWidth="270">
      <Border.Effect>
        <DropShadowEffect BlurRadius="14" ShadowDepth="2" Direction="270" Opacity="0.28" Color="#1C2440"/>
      </Border.Effect>
      <TextBlock x:Name="BubbleText" FontFamily="Microsoft YaHei UI" FontSize="13.5"
                 Foreground="#2A3352" TextWrapping="Wrap" TextAlignment="Center" LineHeight="20"/>
    </Border>
    <Path Fill="#FCFCFF" Stroke="#8B9BE6" StrokeThickness="1.5" StrokeLineJoin="Round"
          Data="M 1.5,0.5 L 12,11 L 22.5,0.5 Z" Width="24" Height="12"
          HorizontalAlignment="Center" Margin="0,-1.5,0,0"/>
  </StackPanel>
</Window>
'@

$styleXaml = @'
<ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
  <Style x:Key="MenuStyle" TargetType="ContextMenu">
    <Setter Property="FontFamily" Value="Microsoft YaHei UI"/>
    <Setter Property="FontSize" Value="12.5"/>
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="ContextMenu">
          <Border Margin="12" Padding="5" CornerRadius="12" Background="#FCFCFF"
                  BorderBrush="#C9D2EE" BorderThickness="1">
            <Border.Effect>
              <DropShadowEffect BlurRadius="18" ShadowDepth="3" Direction="270" Opacity="0.32" Color="#1C2440"/>
            </Border.Effect>
            <StackPanel IsItemsHost="True" KeyboardNavigation.DirectionalNavigation="Cycle"/>
          </Border>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
  </Style>

  <Style TargetType="MenuItem">
    <Setter Property="Foreground" Value="#2A3352"/>
    <Setter Property="Padding" Value="10,6"/>
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="MenuItem">
          <Border x:Name="Bd" Background="Transparent" CornerRadius="8" Padding="{TemplateBinding Padding}">
            <Grid>
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="14"/>
                <ColumnDefinition Width="*"/>
              </Grid.ColumnDefinitions>
              <TextBlock x:Name="Tick" Grid.Column="0" Text="&#9679;" FontSize="7.5" Foreground="#4C63D2"
                         VerticalAlignment="Center" Visibility="Hidden"/>
              <ContentPresenter Grid.Column="1" ContentSource="Header" VerticalAlignment="Center"
                                RecognizesAccessKey="False"/>
            </Grid>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsHighlighted" Value="True">
              <Setter TargetName="Bd" Property="Background" Value="#E8EDFF"/>
            </Trigger>
            <Trigger Property="IsChecked" Value="True">
              <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
            </Trigger>
            <Trigger Property="IsEnabled" Value="False">
              <Setter Property="Opacity" Value="0.4"/>
            </Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
  </Style>

  <Style TargetType="Separator">
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="Separator">
          <Border Height="1" Margin="8,5" Background="#E4E8F5"/>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
  </Style>
</ResourceDictionary>
'@

$styles = [System.Windows.Markup.XamlReader]::Parse($styleXaml)
$win = [System.Windows.Markup.XamlReader]::Parse($petXaml)
$bubble = [System.Windows.Markup.XamlReader]::Parse($bubbleXaml)

$petImage = $win.FindName('Pet')
$petImage.Source = $bitmap
$petImage.Width = $script:petW
$petImage.Height = $script:petH
$petImage.Margin = New-Object System.Windows.Thickness($script:pad)
[System.Windows.Media.RenderOptions]::SetBitmapScalingMode($petImage, [System.Windows.Media.BitmapScalingMode]::HighQuality)

$shadow = New-Object System.Windows.Media.Effects.DropShadowEffect
$shadow.BlurRadius = 18
$shadow.ShadowDepth = 6
$shadow.Direction = 270
$shadow.Opacity = 0.40
$shadow.Color = [System.Windows.Media.Colors]::Black
$petImage.Effect = $shadow

$scale = New-Object System.Windows.Media.ScaleTransform(1, 1)
$rotate = New-Object System.Windows.Media.RotateTransform(0)
$shift = New-Object System.Windows.Media.TranslateTransform(0, 0)
$group = New-Object System.Windows.Media.TransformGroup
$group.Children.Add($scale) | Out-Null
$group.Children.Add($rotate) | Out-Null
$group.Children.Add($shift) | Out-Null
$petImage.RenderTransform = $group

$bubbleText = $bubble.FindName('BubbleText')
$bubbleScale = $bubble.FindName('BubbleScale')

$win.Width = $script:winW
$win.Height = $script:winH
$win.Topmost = [bool]$script:settings.topmost
$bubble.Topmost = $true

$workArea = [System.Windows.SystemParameters]::WorkArea
$win.Left = [Math]::Max($workArea.Right - $script:winW - 70, $workArea.Left + 20)
$win.Top = $workArea.Bottom - $script:petH - $script:pad

# ------------------------------------------------------------ pixel hit test --
function New-HitGrid {
    $gw = 120
    $gh = [Math]::Max([int]($gw / $script:aspect), 1)
    $st = New-Object System.Windows.Media.ScaleTransform(($gw / $bitmap.PixelWidth), ($gh / $bitmap.PixelHeight))
    $scaled = New-Object System.Windows.Media.Imaging.TransformedBitmap
    $scaled.BeginInit()
    $scaled.Source = $bitmap
    $scaled.Transform = $st
    $scaled.EndInit()
    $conv = New-Object System.Windows.Media.Imaging.FormatConvertedBitmap
    $conv.BeginInit()
    $conv.Source = $scaled
    $conv.DestinationFormat = [System.Windows.Media.PixelFormats]::Bgra32
    $conv.EndInit()

    $w = $conv.PixelWidth
    $h = $conv.PixelHeight
    $stride = $w * 4
    $buffer = New-Object byte[] ($stride * $h)
    $conv.CopyPixels($buffer, $stride, 0)

    $grid = New-Object 'bool[,]' $w, $h
    for ($y = 0; $y -lt $h; $y++) {
        $rowBase = $y * $stride
        for ($x = 0; $x -lt $w; $x++) {
            $grid[$x, $y] = ($buffer[$rowBase + $x * 4 + 3] -gt 18)
        }
    }

    $grown = New-Object 'bool[,]' $w, $h
    for ($y = 0; $y -lt $h; $y++) {
        for ($x = 0; $x -lt $w; $x++) {
            $hit = $false
            for ($dy = -1; $dy -le 1 -and -not $hit; $dy++) {
                for ($dx = -1; $dx -le 1 -and -not $hit; $dx++) {
                    $nx = $x + $dx
                    $ny = $y + $dy
                    if ($nx -ge 0 -and $nx -lt $w -and $ny -ge 0 -and $ny -lt $h -and $grid[$nx, $ny]) { $hit = $true }
                }
            }
            $grown[$x, $y] = $hit
        }
    }
    @{ grid = $grown; w = $w; h = $h }
}

$script:hit = New-HitGrid

function Test-PetHit([int]$screenX, [int]$screenY) {
    try {
        $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle
        $rect = [PetNative]::WindowRect($hwnd)
        $lx = ($screenX - $rect.Left) / $script:dpi[0] - $script:pad
        $ly = ($screenY - $rect.Top) / $script:dpi[1] - $script:pad
        if ($lx -lt 0 -or $ly -lt 0 -or $lx -gt $script:petW -or $ly -gt $script:petH) { return $false }
        $gx = [int]($lx / $script:petW * ($script:hit.w - 1))
        $gy = [int]($ly / $script:petH * ($script:hit.h - 1))
        return $script:hit.grid[$gx, $gy]
    } catch {
        Write-PetLog "hit-test error: $_"
        return $true
    }
}

# ------------------------------------------------------------------- bubbles --
function Pick-Line([string]$kind) {
    $arr = $script:lines[$kind]
    $arr[$script:rand.Next(0, $arr.Count)]
}

$script:bubbleShown = $false
$script:bubbleTimer = New-Object System.Windows.Threading.DispatcherTimer

function New-Duration([double]$ms) {
    return New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds($ms))
}

function Hide-BubbleNow {
    try {
        $script:bubbleTimer.Stop()
        $script:bubbleShown = $false
        $bubble.BeginAnimation([System.Windows.Window]::OpacityProperty, $null)
        $bubble.Opacity = 0
        $bubble.Hide()
    } catch {
        Write-PetLog "bubble hide: $_"
    }
}

function Set-BubblePosition {
    if ($bubble.ActualWidth -le 0) { return }
    $wa = Get-WorkAreaDip
    $left = $win.Left + $script:winW / 2 - $bubble.ActualWidth / 2
    $top = $win.Top + $script:pad + 6 - $bubble.ActualHeight
    $left = [Math]::Max([Math]::Min($left, $wa.Right - $bubble.ActualWidth - 8), $wa.Left + 8)
    if ($top -lt $wa.Top + 8) { $top = $wa.Top + 8 }
    $bubble.Left = $left
    $bubble.Top = $top
}

function Show-Bubble([string]$text, [double]$seconds = 3.4) {
    try {
        $bubbleText.Text = $text
        if (-not $script:bubbleShown) {
            $bubble.Show()
            $script:bubbleShown = $true
        }
        $bubble.UpdateLayout()
        Set-BubblePosition

        $fade = New-Object System.Windows.Media.Animation.DoubleAnimation
        $fade.To = 1.0
        $fade.Duration = New-Duration 160
        $bubble.BeginAnimation([System.Windows.Window]::OpacityProperty, $fade)

        $pop = New-Object System.Windows.Media.Animation.DoubleAnimation
        $pop.From = 0.86
        $pop.To = 1.0
        $pop.Duration = New-Duration 280
        $ease = New-Object System.Windows.Media.Animation.BackEase
        $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
        $ease.Amplitude = 0.5
        $pop.EasingFunction = $ease
        $bubbleScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $pop)
        $bubbleScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $pop)

        $script:bubbleTimer.Stop()
        $script:bubbleTimer.Interval = [TimeSpan]::FromSeconds($seconds)
        $script:bubbleTimer.Start()
    } catch {
        Write-PetLog "bubble: $_"
    }
}

$bubbleTimer.Add_Tick({
    $script:bubbleTimer.Stop()
    try {
        $fade = New-Object System.Windows.Media.Animation.DoubleAnimation
        $fade.To = 0.0
        $fade.Duration = New-Duration 220
        $fade.Add_Completed({ Hide-BubbleNow })
        $bubble.BeginAnimation([System.Windows.Window]::OpacityProperty, $fade)
    } catch {
        Hide-BubbleNow
    }
})

# ------------------------------------------------------------------ pet state --
$script:S = @{
    t = 0.0
    pokeT = -1.0
    spinT = -1.0
    hopT = -1.0
    landT = -1.0
    vy = 0.0
    falling = $false
    dragging = $false
    moved = $false
    hover = $false
    gravity = [bool]$script:settings.gravity
    autoTalk = [bool]$script:settings.autoTalk
    nextHop = 9.0
    nextTalk = 70.0
}

$script:dragStartCursor = $null
$script:dragStartLeft = 0.0
$script:dragStartTop = 0.0

function Start-Poke {
    $script:S.pokeT = 0.0
    if ($script:rand.NextDouble() -lt 0.7) { Show-Bubble (Pick-Line 'poke') 2.8 }
}

function Start-Spin {
    $script:S.spinT = 0.0
    $script:S.hopT = 0.0
    Show-Bubble (Pick-Line 'spin') 2.2
}

function Start-Hop {
    $script:S.hopT = 0.0
}

function Get-WorkAreaDip {
    try {
        $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle
        $rect = [PetNative]::WorkArea($hwnd)
        @{
            Left = $rect.Left / $script:dpi[0]
            Top = $rect.Top / $script:dpi[1]
            Right = $rect.Right / $script:dpi[0]
            Bottom = $rect.Bottom / $script:dpi[1]
        }
    } catch {
        $wa = [System.Windows.SystemParameters]::WorkArea
        @{ Left = $wa.Left; Top = $wa.Top; Right = $wa.Right; Bottom = $wa.Bottom }
    }
}

function Set-PetSize([string]$name) {
    if (-not $script:sizes.ContainsKey($name)) { return }
    $oldCenterX = $win.Left + $script:winW / 2
    $oldBottom = $win.Top + $script:pad + $script:petH

    $script:sizeName = $name
    $script:settings.size = $name
    $script:petH = $script:sizes[$name]
    $script:petW = [Math]::Round($script:petH * $script:aspect)
    $script:winW = $script:petW + 2 * $script:pad
    $script:winH = $script:petH + 2 * $script:pad

    $petImage.Width = $script:petW
    $petImage.Height = $script:petH
    $win.Width = $script:winW
    $win.Height = $script:winH

    $wa = Get-WorkAreaDip
    $win.Left = [Math]::Max([Math]::Min($oldCenterX - $script:winW / 2, $wa.Right - $script:winW), $wa.Left)
    $win.Top = [Math]::Max($oldBottom - $script:pad - $script:petH, $wa.Top)
    if ($script:bubbleShown) { Set-BubblePosition }
    Save-Settings
}

# -------------------------------------------------------------------- context --
$menu = New-Object System.Windows.Controls.ContextMenu
$menu.Style = $styles['MenuStyle']
$menu.PlacementTarget = $win
$menu.Placement = [System.Windows.Controls.Primitives.PlacementMode]::MousePoint
$menu.Resources.Add([System.Windows.Controls.MenuItem], $styles[[System.Windows.Controls.MenuItem]])
$menu.Resources.Add([System.Windows.Controls.Separator], $styles[[System.Windows.Controls.Separator]])
$win.ContextMenu = $menu

function New-PetMenuItem([string]$header, [scriptblock]$onClick) {
    $item = New-Object System.Windows.Controls.MenuItem
    $item.Header = $header
    $item.Add_Click($onClick)
    $menu.Items.Add($item) | Out-Null
    return $item
}

function Size-Label([string]$name) {
    $ui.sizes.$name
}

$miTalk = New-PetMenuItem $ui.talk {
    Show-Bubble (Pick-Line 'idle') 3.2
}
$miSize = New-PetMenuItem ($ui.size -f (Size-Label $script:sizeName)) {
    $order = @('small', 'medium', 'large')
    $i = [Array]::IndexOf($order, $script:sizeName)
    Set-PetSize $order[($i + 1) % $order.Count]
    Update-MenuLabels
}
$miGravity = New-PetMenuItem ($ui.gravity -f $ui.on) {
    $script:S.gravity = -not $script:S.gravity
    $script:settings.gravity = $script:S.gravity
    Save-Settings
    Update-MenuLabels
}
$miAutoTalk = New-PetMenuItem ($ui.autoTalk -f $ui.on) {
    $script:S.autoTalk = -not $script:S.autoTalk
    $script:settings.autoTalk = $script:S.autoTalk
    Save-Settings
    Update-MenuLabels
}
$miTopmost = New-PetMenuItem ($ui.topmost -f $ui.on) {
    $script:settings.topmost = -not [bool]$win.Topmost
    $win.Topmost = [bool]$script:settings.topmost
    Save-Settings
    Update-MenuLabels
}
$sep = New-Object System.Windows.Controls.Separator
$menu.Items.Add($sep) | Out-Null
$miAbout = New-PetMenuItem $ui.about {
    Show-Bubble (Pick-Line 'about') 3.6
}
$miExit = New-PetMenuItem $ui.exit {
    $win.Close()
}

function Update-MenuLabels {
    $miGravity.Header = $ui.gravity -f $(if ($script:S.gravity) { $ui.on } else { $ui.off })
    $miGravity.IsChecked = [bool]$script:S.gravity
    $miAutoTalk.Header = $ui.autoTalk -f $(if ($script:S.autoTalk) { $ui.on } else { $ui.off })
    $miAutoTalk.IsChecked = [bool]$script:S.autoTalk
    $miTopmost.Header = $ui.topmost -f $(if ($win.Topmost) { $ui.on } else { $ui.off })
    $miTopmost.IsChecked = [bool]$win.Topmost
    $miSize.Header = $ui.size -f (Size-Label $script:sizeName)
}
$menu.Add_Opened({ Update-MenuLabels })

# -------------------------------------------------------------------- windows --
$win.Add_SourceInitialized({
    try {
        $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle
        [PetNative]::AddExStyle($hwnd, $script:WS_EX_NOACTIVATE -bor $script:WS_EX_TOOLWINDOW)

        $source = [System.Windows.Interop.HwndSource]::FromHwnd($hwnd)
        [PetHitHook]::Test = { param($x, $y) Test-PetHit $x $y }
        $hook = [System.Delegate]::CreateDelegate([System.Windows.Interop.HwndSourceHook], [PetHitHook].GetMethod('Hook'))
        $source.AddHook($hook) | Out-Null

        $ps = [System.Windows.PresentationSource]::FromVisual($win)
        if ($ps -and $ps.CompositionTarget) {
            $script:dpi = @($ps.CompositionTarget.TransformToDevice.M11, $ps.CompositionTarget.TransformToDevice.M22)
        }
    } catch {
        Write-PetLog "pet init: $_"
    }
})

$bubble.Add_SourceInitialized({
    try {
        $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($bubble)).Handle
        [PetNative]::AddExStyle($hwnd, $script:WS_EX_NOACTIVATE -bor $script:WS_EX_TOOLWINDOW -bor $script:WS_EX_TRANSPARENT)
    } catch {
        Write-PetLog "bubble init: $_"
    }
})

$win.Add_Loaded({
    Update-MenuLabels
    $script:welcomeTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:welcomeTimer.Interval = [TimeSpan]::FromSeconds(1.5)
    $script:welcomeTimer.Add_Tick({
        $script:welcomeTimer.Stop()
        Show-Bubble $ui.welcome 3.6
    })
    $script:welcomeTimer.Start()
})

$win.Add_Closed({
    Save-Settings
    try { $bubble.Close() } catch { }
    [System.Windows.Application]::Current.Shutdown()
})

# ---------------------------------------------------------------- interaction --
$win.Add_MouseLeftButtonDown({
    param($sender, $e)
    try {
        $S = $script:S
        if ($e.ClickCount -eq 2) { Start-Spin; return }
        $S.dragging = $true
        $S.moved = $false
        $S.falling = $false
        $S.vy = 0
        $script:dragStartCursor = [PetNative]::Cursor()
        $script:dragStartLeft = $win.Left
        $script:dragStartTop = $win.Top
        [void]$win.CaptureMouse()
        Hide-BubbleNow
        $e.Handled = $true
    } catch {
        Write-PetLog "down: $_"
    }
})

$win.Add_MouseMove({
    param($sender, $e)
    try {
        $S = $script:S
        if (-not $S.dragging) { return }
        if ($e.LeftButton -ne [System.Windows.Input.MouseButtonState]::Pressed) { return }
        $cp = [PetNative]::Cursor()
        $dx = ($cp.X - $script:dragStartCursor.X) / $script:dpi[0]
        $dy = ($cp.Y - $script:dragStartCursor.Y) / $script:dpi[1]
        if (-not $S.moved -and ([Math]::Abs($dx) -gt 3 -or [Math]::Abs($dy) -gt 3)) { $S.moved = $true }
        if ($S.moved) {
            $win.Left = $script:dragStartLeft + $dx
            $win.Top = $script:dragStartTop + $dy
        }
    } catch {
        Write-PetLog "move: $_"
    }
})

$win.Add_MouseLeftButtonUp({
    param($sender, $e)
    try {
        $S = $script:S
        if (-not $S.dragging) { return }
        $S.dragging = $false
        try { [void]$win.ReleaseMouseCapture() } catch { }

        if (-not $S.moved) { Start-Poke; return }

        if ($S.gravity) {
            $S.falling = $true
            $S.vy = 40
        } else {
            $wa = Get-WorkAreaDip
            $win.Left = [Math]::Max([Math]::Min($win.Left, $wa.Right - $script:winW), $wa.Left)
            $win.Top = [Math]::Max([Math]::Min($win.Top, $wa.Bottom - $script:petH - $script:pad), $wa.Top)
            $S.landT = 0.0
            Show-Bubble (Pick-Line 'drag') 2.2
        }
    } catch {
        Write-PetLog "up: $_"
    }
})

$win.Add_MouseEnter({ $script:S.hover = $true })
$win.Add_MouseLeave({ $script:S.hover = $false })

# --------------------------------------------------------------------- frames --
function Update-PetFrame {
    $S = $script:S
    $now = [DateTime]::Now
    $dt = ($now - $script:lastTick).TotalSeconds
    $script:lastTick = $now
    if ($dt -le 0) { $dt = 0.016 }
    if ($dt -gt 0.08) { $dt = 0.08 }

    $S.t += $dt

    $breathe = [Math]::Sin($S.t * 1.45)
    $sx = 1.0 - 0.011 * $breathe
    $sy = 1.0 + 0.014 * $breathe
    $rot = 1.1 * [Math]::Sin($S.t * 0.62)
    $ty = 2.2 * [Math]::Sin($S.t * 0.62 + 0.5)

    $cursor = [PetNative]::Cursor()
    $cx = $win.Left + $script:winW / 2
    $cy = $win.Top + $script:winH / 2
    $mdx = $cursor.X / $script:dpi[0] - $cx
    $mdy = $cursor.Y / $script:dpi[1] - $cy
    $lean = [Math]::Max(-1.0, [Math]::Min(1.0, $mdx / 430.0))
    $rot += $lean * 1.7
    if ([Math]::Abs($mdx) -lt $script:winW) {
        $ty += [Math]::Max(0.0, 1.0 - [Math]::Abs($mdy) / 500.0) * $lean * 1.5
    }

    if ($S.pokeT -ge 0) {
        $S.pokeT += $dt
        $u = $S.pokeT / 0.42
        if ($u -ge 1) { $S.pokeT = -1 } else {
            $e = [Math]::Sin([Math]::PI * $u)
            $sx *= 1.0 + 0.09 * $e
            $sy *= 1.0 - 0.11 * $e
            $ty -= 7.0 * $e
        }
    }

    if ($S.hopT -ge 0) {
        $S.hopT += $dt
        $u = $S.hopT / 0.5
        if ($u -ge 1) { $S.hopT = -1 } else {
            $e = [Math]::Sin([Math]::PI * $u)
            $ty -= 30.0 * $e
            $sy *= 1.0 + 0.035 * $e
        }
    }

    if ($S.spinT -ge 0) {
        $S.spinT += $dt
        $u = $S.spinT / 0.8
        if ($u -ge 1) { $S.spinT = -1 } else {
            $ease = 1.0 - [Math]::Pow(1.0 - $u, 3)
            $rot += 360.0 * $ease
        }
    }

    if ($S.landT -ge 0) {
        $S.landT += $dt
        $u = $S.landT / 0.32
        if ($u -ge 1) { $S.landT = -1 } else {
            $e = [Math]::Sin([Math]::PI * $u)
            $sx *= 1.0 + 0.10 * $e
            $sy *= 1.0 - 0.12 * $e
        }
    }

    if ($S.hover -and -not $S.dragging) {
        $sx *= 1.02
        $sy *= 1.02
    }

    if ($S.dragging -and $S.moved) {
        $sx *= 1.03
        $sy *= 1.03
        $rot = -5.0 + 2.0 * [Math]::Sin($S.t * 8.0)
        $ty -= 6.0
        $scale.ScaleX = $sx
        $scale.ScaleY = $sy
        $rotate.Angle = $rot
        $shift.Y = $ty
        return
    }

    if ($S.falling) {
        $S.vy += 3000.0 * $dt
        $top = $win.Top + $S.vy * $dt
        $wa = Get-WorkAreaDip
        $ground = $wa.Bottom - $script:petH - $script:pad
        if ($top -ge $ground) {
            $top = $ground
            if ($S.vy -gt 900) {
                $S.vy = -$S.vy * 0.32
                $S.landT = 0.0
                if ($script:rand.NextDouble() -lt 0.45) { Show-Bubble (Pick-Line 'land') 1.9 }
            } else {
                $S.vy = 0
                $S.falling = $false
                $S.landT = 0.0
            }
        }
        $win.Top = $top
        if ($script:bubbleShown) { Set-BubblePosition }
    }

    $S.nextHop -= $dt
    if ($S.nextHop -le 0) {
        $S.nextHop = 7.0 + $script:rand.NextDouble() * 12.0
        if (-not $S.dragging -and -not $S.falling) { Start-Hop }
    }
    $S.nextTalk -= $dt
    if ($S.nextTalk -le 0) {
        $S.nextTalk = 80.0 + $script:rand.NextDouble() * 140.0
        if ($S.autoTalk -and -not $S.dragging -and -not $S.falling) {
            Show-Bubble (Pick-Line 'idle') 3.4
        }
    }

    $scale.ScaleX = $sx
    $scale.ScaleY = $sy
    $rotate.Angle = $rot
    $shift.Y = $ty
}

$script:lastTick = [DateTime]::Now
$frameTimer = New-Object System.Windows.Threading.DispatcherTimer
$frameTimer.Interval = [TimeSpan]::FromMilliseconds(30)
$frameTimer.Add_Tick({
    try { Update-PetFrame } catch { Write-PetLog "frame: $_" }
})
$frameTimer.Start()

# ----------------------------------------------------------------------- run --
[System.Windows.Threading.Dispatcher]::CurrentDispatcher.Add_UnhandledException({
    param($sender, $e)
    Write-PetLog "dispatcher: $($e.Exception)"
    $e.Handled = $true
})

$app = New-Object System.Windows.Application
$app.ShutdownMode = [System.Windows.ShutdownMode]::OnMainWindowClose
Write-PetLog "started size=$($script:sizeName) pet=$($script:petW)x$($script:petH)"
$app.Run($win) | Out-Null
Write-PetLog 'stopped'
