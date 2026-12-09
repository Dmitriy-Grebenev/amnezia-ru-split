#Requires -Version 5.1
<#
.SYNOPSIS
    Amnezia RU Split - simple GUI.

.DESCRIPTION
    One window, one toggle button and a live process log. Everything heavy runs
    in a background PowerShell runspace, so the UI never freezes.

    The script self-elevates (WFP and route changes need Administrator).
    It is installed next to AmneziaRuSplit.psm1 and usually started from the
    "Amnezia RU Split" Start Menu shortcut or the .cmd launcher.

.PARAMETER NoElevate
    Do not relaunch elevated (for testing; the tool will fail without admin).
#>
[CmdletBinding()]
param(
    [switch]$NoElevate
)

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

function Test-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-Administrator)) {
    if ($NoElevate) {
        [void][System.Windows.Forms.MessageBox]::Show(
            'Запустите от имени администратора.', 'Amnezia RU Split',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning)
        exit 1
    }
    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $PSCommandPath
    try {
        Start-Process -FilePath $psExe -ArgumentList $arguments -Verb RunAs | Out-Null
    } catch {
        [void][System.Windows.Forms.MessageBox]::Show(
            "Не удалось запросить права администратора: $($_.Exception.Message)",
            'Amnezia RU Split', [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error)
        exit 1
    }
    exit 0
}

$modulePath = Join-Path $PSScriptRoot 'AmneziaRuSplit.psm1'
if (-not (Test-Path -LiteralPath $modulePath)) {
    $modulePath = Join-Path $env:ProgramFiles 'amnezia-ru-split\AmneziaRuSplit.psm1'
}
if (-not (Test-Path -LiteralPath $modulePath)) {
    [void][System.Windows.Forms.MessageBox]::Show(
        "AmneziaRuSplit.psm1 не найден рядом с GUI или в Program Files.",
        'Amnezia RU Split', [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error)
    exit 1
}
Import-Module $modulePath -Force

$paths = Get-RuSplitPaths
$cidrFile = $paths.DataFile
if (-not (Test-Path -LiteralPath $cidrFile)) {
    $repoData = Join-Path (Split-Path -Parent $PSScriptRoot) 'data\ru_cidrs.txt'
    if (Test-Path -LiteralPath $repoData) { $cidrFile = $repoData }
}

[System.Windows.Forms.Application]::EnableVisualStyles()
[System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)

# --------------------------------------------------------- modern controls --
$buttonSource = @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

public class ModernButton : Button
{
    public Color GradientStart = Color.FromArgb(45, 212, 191);
    public Color GradientEnd = Color.FromArgb(139, 92, 246);

    private bool hover;
    private bool pressed;

    public ModernButton()
    {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        FlatStyle = FlatStyle.Flat;
        FlatAppearance.BorderSize = 0;
        BackColor = Color.Transparent;
        Cursor = Cursors.Hand;
        TabStop = true;
    }

    protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hover = false; pressed = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnMouseDown(MouseEventArgs e) { pressed = true; Invalidate(); base.OnMouseDown(e); }
    protected override void OnMouseUp(MouseEventArgs e) { pressed = false; Invalidate(); base.OnMouseUp(e); }
    protected override void OnEnabledChanged(EventArgs e) { Invalidate(); base.OnEnabledChanged(e); }

    private static GraphicsPath RoundedRect(Rectangle r, int radius)
    {
        GraphicsPath path = new GraphicsPath();
        int d = radius * 2;
        path.AddArc(r.X, r.Y, d, d, 180, 90);
        path.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        path.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        path.CloseFigure();
        return path;
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;

        Color parent = Parent != null ? Parent.BackColor : Color.FromArgb(14, 26, 43);
        using (SolidBrush bg = new SolidBrush(parent)) g.FillRectangle(bg, ClientRectangle);

        Rectangle r = new Rectangle(0, 0, Width - 1, Height - 1);
        Color c1 = GradientStart;
        Color c2 = GradientEnd;
        if (!Enabled)
        {
            c1 = Color.FromArgb(51, 65, 85);
            c2 = Color.FromArgb(71, 85, 105);
        }
        else if (pressed)
        {
            c1 = ControlPaint.Dark(c1, 0.08f);
            c2 = ControlPaint.Dark(c2, 0.08f);
        }
        else if (hover)
        {
            c1 = ControlPaint.Light(c1, 0.12f);
            c2 = ControlPaint.Light(c2, 0.12f);
        }

        using (GraphicsPath path = RoundedRect(r, 11))
        using (LinearGradientBrush brush = new LinearGradientBrush(r, c1, c2, 20f))
        {
            g.FillPath(brush, path);
            using (Pen pen = new Pen(Color.FromArgb(55, 255, 255, 255), 1f))
            {
                g.DrawPath(pen, path);
            }
        }

        Color textColor = Enabled ? Color.FromArgb(7, 16, 24) : Color.FromArgb(148, 163, 184);
        TextRenderer.DrawText(g, Text, Font, r, textColor,
            TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter |
            TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
    }
}
'@
Add-Type -TypeDefinition $buttonSource -ReferencedAssemblies System.Windows.Forms, System.Drawing

$hotkeySource = @'
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public static class HotKeyApi
{
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool UnregisterHotKey(IntPtr hWnd, int id);
}

public class HotKeyForm : Form
{
    public const int WM_HOTKEY = 0x0312;
    public event EventHandler HotKeyPressed;

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == WM_HOTKEY)
        {
            EventHandler handler = HotKeyPressed;
            if (handler != null) handler(this, EventArgs.Empty);
        }
        base.WndProc(ref m);
    }
}
'@
Add-Type -TypeDefinition $hotkeySource -ReferencedAssemblies System.Windows.Forms

function Get-MonoFontName {
    try {
        $families = (New-Object System.Drawing.Text.InstalledFontCollection).Families |
            ForEach-Object { $_.Name }
        foreach ($candidate in @('Cascadia Code', 'Cascadia Mono', 'JetBrains Mono', 'Consolas')) {
            if ($families -contains $candidate) { return $candidate }
        }
    } catch { }
    return 'Consolas'
}

# ---------------------------------------------------------------- palette ---
$mono = Get-MonoFontName
$c = @{
    bg      = [System.Drawing.Color]::FromArgb(8, 12, 24)
    header  = [System.Drawing.Color]::FromArgb(14, 26, 43)
    panel   = [System.Drawing.Color]::FromArgb(11, 17, 32)
    border  = [System.Drawing.Color]::FromArgb(36, 50, 74)
    teal    = [System.Drawing.Color]::FromArgb(45, 212, 191)
    tealDim = [System.Drawing.Color]::FromArgb(153, 246, 228)
    purple  = [System.Drawing.Color]::FromArgb(139, 92, 246)
    lilac   = [System.Drawing.Color]::FromArgb(196, 181, 253)
    text    = [System.Drawing.Color]::FromArgb(226, 232, 240)
    muted   = [System.Drawing.Color]::FromArgb(148, 163, 184)
    dim     = [System.Drawing.Color]::FromArgb(100, 116, 139)
    red     = [System.Drawing.Color]::FromArgb(248, 113, 113)
    amber   = [System.Drawing.Color]::FromArgb(251, 191, 36)
    green   = [System.Drawing.Color]::FromArgb(52, 211, 153)
}

[System.Windows.Forms.Application]::EnableVisualStyles()

# ------------------------------------------------------------------ layout --
$form = New-Object HotKeyForm
$form.Text = 'Amnezia RU Split'
$form.ClientSize = New-Object System.Drawing.Size(860, 580)
$form.MinimumSize = New-Object System.Drawing.Size(700, 460)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font($mono, 9)
$form.BackColor = $c.bg
$form.ForeColor = $c.text

$amneziaExe = Join-Path $env:ProgramFiles 'AmneziaVPN\AmneziaVPN.exe'
if (Test-Path -LiteralPath $amneziaExe) {
    try { $form.Icon = [System.Drawing.Icon]::ExtractAssociatedIcon($amneziaExe) } catch { }
}

$root = New-Object System.Windows.Forms.TableLayoutPanel
$root.Dock = 'Fill'
$root.ColumnCount = 1
$root.RowCount = 4
$root.BackColor = $c.bg
$root.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100))) | Out-Null
$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 100))) | Out-Null
$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 3))) | Out-Null
$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100))) | Out-Null
$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 30))) | Out-Null
$form.Controls.Add($root)

$header = New-Object System.Windows.Forms.TableLayoutPanel
$header.Dock = 'Fill'
$header.ColumnCount = 2
$header.RowCount = 1
$header.Padding = New-Object System.Windows.Forms.Padding(20, 12, 18, 12)
$header.BackColor = $c.header
$header.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100))) | Out-Null
$header.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, 250))) | Out-Null
$root.Controls.Add($header, 0, 0)

$left = New-Object System.Windows.Forms.TableLayoutPanel
$left.Dock = 'Fill'
$left.ColumnCount = 1
$left.RowCount = 2
$left.BackColor = $c.header
$left.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 38))) | Out-Null
$left.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100))) | Out-Null
$header.Controls.Add($left, 0, 0)

$caption = New-Object System.Windows.Forms.Label
$caption.Text = 'AMNEZIA RU SPLIT'
$caption.Font = New-Object System.Drawing.Font($mono, 15, [System.Drawing.FontStyle]::Bold)
$caption.ForeColor = $c.tealDim
$caption.AutoSize = $true
$caption.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 0)
$left.Controls.Add($caption, 0, 0)

$statusLabel = New-Object System.Windows.Forms.Label
$statusLabel.Text = 'чтение состояния…'
$statusLabel.Dock = 'Fill'
$statusLabel.Font = New-Object System.Drawing.Font($mono, 9)
$statusLabel.ForeColor = $c.muted
$statusLabel.TextAlign = 'MiddleLeft'
$left.Controls.Add($statusLabel, 0, 1)

$button = New-Object ModernButton
$button.Text = 'ПРОВЕРКА…'
$button.Enabled = $false
$button.Size = New-Object System.Drawing.Size(228, 46)
$button.Anchor = 'None'
$button.Margin = New-Object System.Windows.Forms.Padding(10)
$button.Font = New-Object System.Drawing.Font($mono, 10, [System.Drawing.FontStyle]::Bold)
$button.GradientStart = $c.teal
$button.GradientEnd = $c.purple
$header.Controls.Add($button, 1, 0)

$accent = New-Object System.Windows.Forms.Panel
$accent.Dock = 'Fill'
$accent.Margin = New-Object System.Windows.Forms.Padding(0)
$accent.Add_Paint({
        param($sender, $eventArgs)
        $rect = $sender.ClientRectangle
        if ($rect.Width -le 0 -or $rect.Height -le 0) { return }
        $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
            $rect,
            [System.Drawing.Color]::FromArgb(45, 212, 191),
            [System.Drawing.Color]::FromArgb(139, 92, 246),
            0.0)
        $eventArgs.Graphics.FillRectangle($brush, $rect)
        $brush.Dispose()
    })
$root.Controls.Add($accent, 0, 1)

$logPanel = New-Object System.Windows.Forms.Panel
$logPanel.Dock = 'Fill'
$logPanel.Padding = New-Object System.Windows.Forms.Padding(18, 14, 18, 12)
$logPanel.BackColor = $c.bg
$root.Controls.Add($logPanel, 0, 2)

$logFrame = New-Object System.Windows.Forms.Panel
$logFrame.Dock = 'Fill'
$logFrame.Padding = New-Object System.Windows.Forms.Padding(1)
$logFrame.BackColor = $c.border
$logPanel.Controls.Add($logFrame)

$log = New-Object System.Windows.Forms.RichTextBox
$log.Dock = 'Fill'
$log.ReadOnly = $true
$log.BorderStyle = 'None'
$log.BackColor = $c.panel
$log.ForeColor = $c.text
$log.Font = New-Object System.Drawing.Font($mono, 9.5)
$log.WordWrap = $true
$log.DetectUrls = $false
$log.HideSelection = $false
$log.ScrollBars = 'Vertical'
$logFrame.Controls.Add($log)

$strip = New-Object System.Windows.Forms.Panel
$strip.Dock = 'Fill'
$strip.BackColor = $c.header
$strip.Add_Paint({
        param($sender, $eventArgs)
        $rect = New-Object System.Drawing.Rectangle(0, 0, $sender.ClientSize.Width, 1)
        $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
            $rect,
            [System.Drawing.Color]::FromArgb(45, 212, 191),
            [System.Drawing.Color]::FromArgb(139, 92, 246),
            0.0)
        $eventArgs.Graphics.FillRectangle($brush, $rect)
        $brush.Dispose()
    })
$root.Controls.Add($strip, 0, 3)

$stripLabel = New-Object System.Windows.Forms.Label
$stripLabel.Dock = 'Fill'
$stripLabel.Padding = New-Object System.Windows.Forms.Padding(18, 0, 12, 0)
$stripLabel.TextAlign = 'MiddleLeft'
$stripLabel.Font = New-Object System.Drawing.Font($mono, 8.5)
$stripLabel.ForeColor = $c.muted
$stripLabel.Text = 'готово'
$strip.Controls.Add($stripLabel)

# ------------------------------------------------------------- ui helpers --
$script:Queue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
$script:Busy = $false
$script:Pipeline = $null
$script:Runspace = $null
$script:Handle = $null
$script:Snapshot = $null
$script:StartedAt = $null
$script:Spinner = 0
$script:Exiting = $false
$script:HotKeyRegistered = $false
$script:MinimizedOnce = $false
$script:HotKeyId = 0x5255

# ------------------------------------------------------------------ tray ----
$tray = New-Object System.Windows.Forms.NotifyIcon
if ($form.Icon) {
    $tray.Icon = $form.Icon
} else {
    $tray.Icon = [System.Drawing.SystemIcons]::Application
}
$tray.Text = 'Amnezia RU Split'
$tray.Visible = $true

$trayMenu = New-Object System.Windows.Forms.ContextMenuStrip
$trayMenu.Font = New-Object System.Drawing.Font($mono, 9)
$trayOpen = $trayMenu.Items.Add('Открыть')
$trayStatusItem = $trayMenu.Items.Add('состояние: …')
$trayStatusItem.Enabled = $false
[void]$trayMenu.Items.Add('-')
$trayApply = $trayMenu.Items.Add('Включить разделение')
$trayDisable = $trayMenu.Items.Add('Отключить разделение')
[void]$trayMenu.Items.Add('-')
$trayExit = $trayMenu.Items.Add('Выход')
$tray.ContextMenuStrip = $trayMenu

function Add-Log {
    param(
        [Parameter(Mandatory)][string]$Text,
        [System.Drawing.Color]$Color = [System.Drawing.Color]::FromArgb(203, 213, 225),
        [switch]$Bold
    )
    $log.SelectionStart = $log.TextLength
    $log.SelectionLength = 0
    $log.SelectionColor = $c.dim
    $log.SelectionFont = New-Object System.Drawing.Font($mono, 9.5)
    $log.AppendText(('[{0:HH:mm:ss}] ' -f (Get-Date)))

    $log.SelectionColor = $Color
    if ($Bold) {
        $log.SelectionFont = New-Object System.Drawing.Font($mono, 9.5, [System.Drawing.FontStyle]::Bold)
    } else {
        $log.SelectionFont = New-Object System.Drawing.Font($mono, 9.5)
    }
    $log.AppendText("$Text`r`n")
    $log.SelectionColor = $c.text
    $log.SelectionFont = New-Object System.Drawing.Font($mono, 9.5)
    $log.ScrollToCaret()
}

function Update-ButtonFromSnapshot {
    if (-not $script:Snapshot) {
        $button.Text = 'ПРОВЕРКА…'
        $button.Enabled = $false
        $button.GradientStart = $c.teal
        $button.GradientEnd = $c.purple
        return
    }
    if ($script:Snapshot.VpnUp -and $script:Snapshot.Routes -gt 0) {
        $button.Text = 'ОТКЛЮЧИТЬ РАЗДЕЛЕНИЕ'
        $button.GradientStart = $c.purple
        $button.GradientEnd = $c.teal
    } else {
        $button.Text = 'ВКЛЮЧИТЬ РАЗДЕЛЕНИЕ'
        $button.GradientStart = $c.teal
        $button.GradientEnd = $c.purple
    }
    $button.Enabled = -not $script:Busy
}

function Update-StatusFromSnapshot {
    $s = $script:Snapshot
    if ($s.VpnUp) {
        $statusLabel.ForeColor = $c.tealDim
        $statusLabel.Text = ('vpn: {0} [{1}]     маршруты: {2}/{3}     wfp: {4}' -f `
            $s.VpnAlias, $s.VpnIndex, $s.Routes, $s.Cidrs, $s.Filters)
    } else {
        $statusLabel.ForeColor = $c.amber
        $statusLabel.Text = ('vpn: не подключён     маршруты: {0}/{1}     wfp: {2}' -f `
            $s.Routes, $s.Cidrs, $s.Filters)
    }

    $applied = $s.VpnUp -and $s.Routes -gt 0
    if ($trayStatusItem) {
        if ($s.VpnUp) {
            $trayStatusItem.Text = ('VPN: {0}  •  маршруты: {1}/{2}' -f $s.VpnAlias, $s.Routes, $s.Cidrs)
            $tray.Text = ('Amnezia RU Split — VPN {0}, {1}/{2}' -f $s.VpnAlias, $s.Routes, $s.Cidrs)
        } else {
            $trayStatusItem.Text = 'VPN не подключён'
            $tray.Text = 'Amnezia RU Split — VPN не подключён'
        }
        if ($tray.Text.Length -gt 63) { $tray.Text = $tray.Text.Substring(0, 63) }
        $trayApply.Enabled = -not $script:Busy -and -not $applied -and [bool]$s.VpnUp
        $trayDisable.Enabled = -not $script:Busy -and $applied
    }
}

function Show-MainWindow {
    if (-not $form.Visible) { $form.Show() }
    if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Minimized) {
        $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal
    }
    $form.Activate()
}

function Invoke-TrayAction {
    param([string]$Action)
    if ($script:Busy) {
        Add-Log 'операция уже выполняется' $c.amber
        return
    }
    if ($Action -eq 'apply' -and $script:Snapshot -and -not $script:Snapshot.VpnUp) {
        Add-Log 'сначала подключитесь к серверу в amneziavpn' $c.amber
        Show-MainWindow
        return
    }
    if ($Action -eq 'apply') { Add-Log 'включение разделения из трея' $c.lilac -Bold }
    else { Add-Log 'отключение разделения из трея' $c.lilac -Bold }
    Start-Worker -Action $Action
}

function Invoke-HotKeyToggle {
    if ($script:Busy) { return }
    $s = $script:Snapshot
    if (-not $s) {
        Start-Worker -Action 'status'
        return
    }
    if ($s.VpnUp -and $s.Routes -gt 0) {
        Invoke-TrayAction -Action 'cleanup'
    } else {
        Invoke-TrayAction -Action 'apply'
    }
}

function Exit-App {
    if ($script:Busy) {
        $answer = [System.Windows.Forms.MessageBox]::Show(
            'Операция выполняется. Прервать и выйти?',
            'Amnezia RU Split',
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Warning)
        if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        try { if ($script:Pipeline) { $script:Pipeline.Stop() } } catch { }
    }
    $script:Exiting = $true
    try {
        if ($script:HotKeyRegistered) {
            [void][HotKeyApi]::UnregisterHotKey($form.Handle, $script:HotKeyId)
        }
    } catch { }
    try { $timer.Stop() } catch { }
    try { $tray.Visible = $false; $tray.Dispose() } catch { }
    $form.Close()
    [System.Windows.Forms.Application]::Exit()
}

# --------------------------------------------------------------- worker -----
$workerScript = @'
Import-Module -Name $ModulePath -Force

function Push($object) {
    $Queue.Enqueue(($object | ConvertTo-Json -Compress))
}

$progress = {
    param($message)
    $Queue.Enqueue(([pscustomobject]@{ Kind = 'progress'; Text = [string]$message } | ConvertTo-Json -Compress))
}

try {
    if ($Action -eq 'apply') {
        $r = Invoke-RuSplitOnce -CidrFile $CidrFile -StateFile $StateFile -LogFile $LogFile -Progress $progress
        Push ([pscustomobject]@{
            Kind = 'result'; Action = 'apply'; Reason = [string]$r.Reason
            Routes = [int]$r.Routes; Filters = [int]$r.Filters; Gateway = [string]$r.Gateway
            AmneziaSynced = [bool]$r.AmneziaSynced; AmneziaCount = [int]$r.AmneziaCount
            AmneziaRunning = [bool]$r.AmneziaRunning
        })
    } elseif ($Action -eq 'cleanup') {
        $r = Invoke-RuSplitCleanup -StateFile $StateFile -LogFile $LogFile -Progress $progress -RestoreAmnezia
        Push ([pscustomobject]@{ Kind = 'result'; Action = 'cleanup'; Reason = 'cleanup'; Routes = 0; Filters = 0 })
    }

    $s = Get-RuSplitSnapshot -CidrFile $CidrFile -StateFile $StateFile
    $vpnUp = [bool]$s.Vpn
    $vpnAlias = ''
    $vpnIndex = -1
    if ($vpnUp) {
        $vpnAlias = [string]$s.Vpn.InterfaceAlias
        $vpnIndex = [int]$s.Vpn.InterfaceIndex
    }
    Push ([pscustomobject]@{
        Kind = 'status'
        VpnUp = $vpnUp
        VpnAlias = $vpnAlias
        VpnIndex = $vpnIndex
        Cidrs = [int]$s.Cidrs
        Routes = [int]$s.RoutesPresent
        Filters = [int]$s.Filters
        Marker = [bool]$s.Marker
        Target = [string]$s.TargetName
    })
    Push ([pscustomobject]@{ Kind = 'done'; Ok = $true })
} catch {
    Push ([pscustomobject]@{ Kind = 'done'; Ok = $false; Error = $_.Exception.Message })
}
'@

function Start-Worker {
    param([Parameter(Mandatory)][string]$Action)

    if ($script:Busy) { return }
    $script:Busy = $true
    $script:StartedAt = Get-Date
    if ($trayApply) { $trayApply.Enabled = $false; $trayDisable.Enabled = $false }
    $button.Enabled = $false
    $button.Text = 'ВЫПОЛНЯЕТСЯ…'
    $button.GradientStart = [System.Drawing.Color]::FromArgb(51, 65, 85)
    $button.GradientEnd = [System.Drawing.Color]::FromArgb(71, 85, 105)
    $statusLabel.Text = 'выполняется…'

    if ($Action -eq 'apply') { Add-Log 'включение разделения' $c.lilac -Bold }
    elseif ($Action -eq 'cleanup') { Add-Log 'отключение разделения' $c.lilac -Bold }
    else { Add-Log 'чтение состояния' $c.lilac -Bold }

    $runspace = [runspacefactory]::CreateRunspace()
    $runspace.ApartmentState = 'MTA'
    $runspace.ThreadOptions = 'ReuseThread'
    $runspace.Open()

    $null = $runspace.SessionStateProxy.SetVariable('Queue', $script:Queue)
    $null = $runspace.SessionStateProxy.SetVariable('ModulePath', $modulePath)
    $null = $runspace.SessionStateProxy.SetVariable('Action', $Action)
    $null = $runspace.SessionStateProxy.SetVariable('CidrFile', $cidrFile)
    $null = $runspace.SessionStateProxy.SetVariable('StateFile', $paths.StateFile)
    $null = $runspace.SessionStateProxy.SetVariable('LogFile', $paths.LogFile)

    $pipeline = [powershell]::Create()
    $pipeline.Runspace = $runspace
    [void]$pipeline.AddScript($workerScript)

    $script:Runspace = $runspace
    $script:Pipeline = $pipeline
    $script:Handle = $pipeline.BeginInvoke()
    $timer.Start()
}

function Complete-Worker {
    if ($script:Pipeline -and $script:Handle) {
        try { [void]$script:Pipeline.EndInvoke($script:Handle) } catch {
            Add-Log ('ошибка выполнения: ' + $_.Exception.Message) $c.red
        }
    }
    try { if ($script:Pipeline) { $script:Pipeline.Dispose() } } catch { }
    try {
        if ($script:Runspace) {
            $script:Runspace.Close()
            $script:Runspace.Dispose()
        }
    } catch { }

    $script:Pipeline = $null
    $script:Runspace = $null
    $script:Handle = $null
    $script:Busy = $false
    $script:StartedAt = $null
    $timer.Stop()
    $stripLabel.Text = 'готово'
    $stripLabel.ForeColor = $c.muted
    Update-ButtonFromSnapshot
}

# ---------------------------------------------------------------- timer -----
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 150
$timer.Add_Tick({
        $item = ''
        $done = $false
        $remaining = 0

        while ($remaining -lt 500 -and $script:Queue.TryDequeue([ref]$item)) {
            $remaining++
            $message = $null
            try { $message = $item | ConvertFrom-Json } catch { continue }
            switch ($message.Kind) {
                'progress' {
                    Add-Log $message.Text $c.lilac
                }
                'result' {
                    if ($message.Action -eq 'apply') {
                        switch ($message.Reason) {
                            'applied' {
                                Add-Log ('готово: маршрутов {0}, wfp-фильтров {1}, шлюз {2}' -f `
                                    $message.Routes, $message.Filters, $message.Gateway) $c.green -Bold
                                try {
                                    $tray.ShowBalloonTip(2500, 'Amnezia RU Split',
                                        'Разделение включено', [System.Windows.Forms.ToolTipIcon]::Info)
                                } catch { }
                                if ($message.AmneziaCount -gt 0) {
                                    if ($message.AmneziaSynced) {
                                        Add-Log ('в amneziavpn записано {0} адресов в раздельное туннелирование' -f $message.AmneziaCount) $c.teal
                                    }
                                    if ($message.AmneziaRunning) {
                                        Add-Log 'перезапустите amneziavpn, чтобы увидеть адреса в настройках раздельного туннелирования' $c.amber
                                    }
                                }
                            }
                            'vpn-down' {
                                Add-Log 'amneziavpn не подключён — подключитесь и нажмите кнопку снова' $c.amber
                            }
                            'no-gateway' {
                                Add-Log 'физический шлюз не найден — разделение не применено' $c.red
                            }
                            default {
                                Add-Log ('результат: ' + $message.Reason) $c.muted
                            }
                        }
                    } else {
                        Add-Log 'разделение отключено, маршруты и фильтры удалены' $c.green -Bold
                        try {
                            $tray.ShowBalloonTip(2500, 'Amnezia RU Split',
                                'Разделение отключено', [System.Windows.Forms.ToolTipIcon]::Info)
                        } catch { }
                    }
                }
                'status' {
                    $script:Snapshot = $message
                    Update-StatusFromSnapshot
                    Update-ButtonFromSnapshot
                }
                'done' {
                    $done = $true
                    if (-not $message.Ok) {
                        Add-Log ('ошибка: ' + $message.Error) $c.red
                    }
                }
            }
        }

        if ($script:Busy) {
            $script:Spinner = ($script:Spinner + 1) % 4
            $dots = '.' * $script:Spinner
            if ($script:StartedAt) {
                $stripLabel.ForeColor = $c.teal
                $stripLabel.Text = ('●  выполняется{0}  {1:N0} с' -f $dots, ((Get-Date) - $script:StartedAt).TotalSeconds)
            }
            if ($done) {
                Complete-Worker
            } elseif ($script:Handle -and $script:Handle.IsCompleted -and $script:Queue.IsEmpty) {
                Complete-Worker
            }
        }
    })

# --------------------------------------------------------------- actions ----
$button.Add_Click({
        if ($script:Busy) { return }
        $s = $script:Snapshot
        if (-not $s) {
            Start-Worker -Action 'status'
            return
        }

        if ($s.VpnUp -and $s.Routes -gt 0) {
            $answer = [System.Windows.Forms.MessageBox]::Show(
                'Отключить разделение и удалить маршруты, WFP-фильтры и DNS-настройку?',
                'Amnezia RU Split',
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Question)
            if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { return }
            Start-Worker -Action 'cleanup'
        } else {
            if (-not $s.VpnUp) {
                Add-Log 'сначала подключитесь к серверу в amneziavpn' $c.amber
                return
            }
            Start-Worker -Action 'apply'
        }
    })

$trayOpen.Add_Click({ Show-MainWindow })
$trayApply.Add_Click({ Invoke-TrayAction -Action 'apply' })
$trayDisable.Add_Click({ Invoke-TrayAction -Action 'cleanup' })
$trayExit.Add_Click({ Exit-App })
$tray.Add_DoubleClick({ Show-MainWindow })
$form.Add_HotKeyPressed({ Invoke-HotKeyToggle })

$form.Add_FormClosing({
        param($sender, $eventArgs)
        if ($script:Exiting) {
            $timer.Stop()
            return
        }
        # Closing the window keeps the app (and the hotkey) in the tray.
        $eventArgs.Cancel = $true
        $form.Hide()
        if (-not $script:MinimizedOnce) {
            try {
                $tray.ShowBalloonTip(3000, 'Amnezia RU Split',
                    'Окно свёрнуто в трей. Ctrl+Alt+R — включить/отключить разделение.',
                    [System.Windows.Forms.ToolTipIcon]::Info)
            } catch { }
            $script:MinimizedOnce = $true
        }
    })

$form.Add_Shown({
        # Re-apply the editor palette after the handle exists: some Windows
        # themes reset a read-only RichTextBox to the system window colour.
        $log.BackColor = $c.panel
        $log.ForeColor = $c.text
        Add-Log 'AMNEZIA RU SPLIT' $c.tealDim -Bold
        Add-Log ('модуль: ' + $modulePath) $c.dim
        Add-Log ('cidr:   ' + $cidrFile) $c.dim
        try {
            $script:HotKeyRegistered = [HotKeyApi]::RegisterHotKey(
                $form.Handle, $script:HotKeyId, 0x0003, 0x52)  # Ctrl+Alt+R
        } catch {
            $script:HotKeyRegistered = $false
        }
        if ($script:HotKeyRegistered) {
            Add-Log 'горячая клавиша: Ctrl+Alt+R' $c.dim
        } else {
            Add-Log 'не удалось занять Ctrl+Alt+R — используйте меню в трее' $c.amber
        }
        Start-Worker -Action 'status'
    })

[System.Windows.Forms.Application]::Run($form)
$form.Dispose()
