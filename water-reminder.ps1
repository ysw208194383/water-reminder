# 喝水提醒：每 30 分钟在屏幕右下角弹出自绘提醒窗，并播放轻提示音
# 用法：双击 start-water-reminder.vbs（无窗口后台运行，托盘出现水滴图标）
# 预览：powershell -File water-reminder.ps1 -Preview

param(
    [double]$IntervalMinutes = 30,
    [switch]$Preview
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# 自绘弹窗基类：显示时不抢当前窗口焦点
Add-Type -ReferencedAssemblies 'System.Windows.Forms', 'System.Drawing' -TypeDefinition @'
using System.Windows.Forms;

public class ToastForm : Form
{
    protected override bool ShowWithoutActivation
    {
        get { return true; }
    }
}
'@

# 防止重复启动（已经在托盘里就不再开第二个）
$script:Mutex = New-Object System.Threading.Mutex($false, 'Local\WaterReminderEvery30Min')
if (-not $script:Mutex.WaitOne(0)) { exit 0 }

$script:AppDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$script:Launcher = Join-Path $script:AppDir 'start-water-reminder.vbs'
$script:StartupLnk = Join-Path ([Environment]::GetFolderPath('Startup')) '喝水提醒.lnk'
$script:RegPath = 'HKCU:\Software\WaterReminder'

$script:IntervalMinutes = $IntervalMinutes
$script:NextAt = (Get-Date).AddMinutes($IntervalMinutes)
$script:Cups = 0
$script:Today = (Get-Date).Date
$script:Toast = $null
$script:ToastTargetX = 0
$script:ToastShownAt = $null

# ---------- 托盘图标：现场画一个水滴，不依赖外部图片 ----------
$bmp = New-Object System.Drawing.Bitmap 32, 32
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$g.Clear([System.Drawing.Color]::Transparent)
$dropBrush = New-Object System.Drawing.SolidBrush -ArgumentList ([System.Drawing.Color]::FromArgb(255, 30, 144, 255))
$g.FillEllipse($dropBrush, 6, 11, 20, 19)
$g.FillPolygon($dropBrush, [System.Drawing.Point[]]@(
    (New-Object System.Drawing.Point 16, 2),
    (New-Object System.Drawing.Point 6, 17),
    (New-Object System.Drawing.Point 26, 17)
))
$shineBrush = New-Object System.Drawing.SolidBrush -ArgumentList ([System.Drawing.Color]::FromArgb(150, 255, 255, 255))
$g.FillEllipse($shineBrush, 10, 16, 6, 9)
$g.Dispose()
$script:Icon = [System.Drawing.Icon]::FromHandle($bmp.GetHicon())

$script:ni = New-Object System.Windows.Forms.NotifyIcon
$script:ni.Icon = $script:Icon
$script:ni.Text = '喝水提醒'
$script:ni.Visible = $true

# ---------- 提示音 ----------
$script:Player = $null
$notifyWav = Join-Path $env:WINDIR 'Media\Windows Notify System Generic.wav'
if (Test-Path -LiteralPath $notifyWav) {
    $script:Player = New-Object System.Media.SoundPlayer -ArgumentList $notifyWav
}
$script:PlaySound = {
    if ($script:Player) { $script:Player.Play() }
    else { [System.Media.SystemSounds]::Asterisk.Play() }
}

# ---------- 右下角弹窗 ----------
$slideTimer = New-Object System.Windows.Forms.Timer
$slideTimer.Interval = 12
$slideTimer.Add_Tick({
    if (-not $script:Toast -or $script:Toast.IsDisposed) { $slideTimer.Stop(); return }
    if ($script:Toast.Left -le $script:ToastTargetX) { $slideTimer.Stop(); return }
    $script:Toast.Left = [Math]::Max($script:ToastTargetX, $script:Toast.Left - 14)
})
$script:SlideTimer = $slideTimer

$autoCloseTimer = New-Object System.Windows.Forms.Timer
$autoCloseTimer.Interval = 1000
$autoCloseTimer.Add_Tick({
    if ($script:Toast -and -not $script:Toast.IsDisposed -and $script:ToastShownAt -and
        ((Get-Date) - $script:ToastShownAt).TotalSeconds -ge 25) {
        $script:Toast.Close()
    }
})
$script:ToastTimer = $autoCloseTimer

$script:ShowToast = {
    param([string]$Title, [string]$Text)

    if ($script:Toast -and -not $script:Toast.IsDisposed) { $script:Toast.Close() }

    $wa = [System.Windows.Forms.Screen]::FromPoint([System.Windows.Forms.Cursor]::Position).WorkingArea
    $w = 400
    $h = 160
    $targetX = $wa.Right - $w - 20
    $y = $wa.Bottom - $h - 20

    $f = New-Object ToastForm
    $f.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
    $f.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
    $f.ShowInTaskbar = $false
    $f.TopMost = $true
    $f.BackColor = [System.Drawing.Color]::White
    $f.Font = New-Object System.Drawing.Font 'Microsoft YaHei UI', 9
    $f.ClientSize = New-Object System.Drawing.Size $w, $h
    $f.Location = New-Object System.Drawing.Point ($targetX + 70), $y

    # 圆角
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $r = 14
    $path.AddArc(0, 0, $r, $r, 180, 90)
    $path.AddArc($w - $r - 1, 0, $r, $r, 270, 90)
    $path.AddArc($w - $r - 1, $h - $r - 1, $r, $r, 0, 90)
    $path.AddArc(0, $h - $r - 1, $r, $r, 90, 90)
    $path.CloseAllFigures()
    $f.Region = New-Object System.Drawing.Region -ArgumentList $path
    $script:ToastPath = $path
    $f.Add_Paint({
        param($sender, $e)
        $pen = New-Object System.Drawing.Pen -ArgumentList ([System.Drawing.Color]::FromArgb(255, 220, 228, 238)), 1.5
        $e.Graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $e.Graphics.DrawPath($pen, $script:ToastPath)
    })

    # 左侧蓝色竖条
    $bar = New-Object System.Windows.Forms.Panel
    $bar.BackColor = [System.Drawing.Color]::FromArgb(255, 30, 144, 255)
    $bar.Location = New-Object System.Drawing.Point 0, 0
    $bar.Size = New-Object System.Drawing.Size 6, $h

    # 标题
    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text = $Title
    $lblTitle.Font = New-Object System.Drawing.Font 'Microsoft YaHei UI', 13, ([System.Drawing.FontStyle]::Bold)
    $lblTitle.ForeColor = [System.Drawing.Color]::FromArgb(255, 24, 70, 120)
    $lblTitle.Location = New-Object System.Drawing.Point 28, 16
    $lblTitle.Size = New-Object System.Drawing.Size 320, 30
    $lblTitle.AutoSize = $false

    # 正文
    $lblMsg = New-Object System.Windows.Forms.Label
    $lblMsg.Text = $Text
    $lblMsg.Font = New-Object System.Drawing.Font 'Microsoft YaHei UI', 9
    $lblMsg.ForeColor = [System.Drawing.Color]::FromArgb(255, 90, 96, 104)
    $lblMsg.Location = New-Object System.Drawing.Point 28, 50
    $lblMsg.Size = New-Object System.Drawing.Size 344, 46
    $lblMsg.AutoSize = $false

    # 按钮：我喝了
    $btnDrink = New-Object System.Windows.Forms.Button
    $btnDrink.Text = '我喝了'
    $btnDrink.Font = New-Object System.Drawing.Font 'Microsoft YaHei UI', 9.5
    $btnDrink.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $btnDrink.FlatAppearance.BorderSize = 0
    $btnDrink.BackColor = [System.Drawing.Color]::FromArgb(255, 30, 144, 255)
    $btnDrink.ForeColor = [System.Drawing.Color]::White
    $btnDrink.Cursor = [System.Windows.Forms.Cursors]::Hand
    $btnDrink.Location = New-Object System.Drawing.Point 28, 108
    $btnDrink.Size = New-Object System.Drawing.Size 110, 36
    $btnDrink.Add_Click({
        $script:Cups++
        $script:NextAt = (Get-Date).AddMinutes($script:IntervalMinutes)
        $script:Toast.Close()
    })

    # 按钮：稍后再提醒
    $btnSnooze = New-Object System.Windows.Forms.Button
    $btnSnooze.Text = '稍后 5 分钟'
    $btnSnooze.Font = New-Object System.Drawing.Font 'Microsoft YaHei UI', 9.5
    $btnSnooze.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $btnSnooze.FlatAppearance.BorderSize = 0
    $btnSnooze.BackColor = [System.Drawing.Color]::FromArgb(255, 238, 243, 250)
    $btnSnooze.ForeColor = [System.Drawing.Color]::FromArgb(255, 30, 110, 200)
    $btnSnooze.Cursor = [System.Windows.Forms.Cursors]::Hand
    $btnSnooze.Location = New-Object System.Drawing.Point 150, 108
    $btnSnooze.Size = New-Object System.Drawing.Size 120, 36
    $btnSnooze.Add_Click({
        $script:NextAt = (Get-Date).AddMinutes(5)
        $script:Toast.Close()
    })

    # 关闭
    $btnClose = New-Object System.Windows.Forms.Label
    $btnClose.Text = '×'
    $btnClose.Font = New-Object System.Drawing.Font 'Segoe UI', 14
    $btnClose.ForeColor = [System.Drawing.Color]::FromArgb(255, 150, 155, 160)
    $btnClose.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $btnClose.Cursor = [System.Windows.Forms.Cursors]::Hand
    $btnClose.Location = New-Object System.Drawing.Point 366, 8
    $btnClose.Size = New-Object System.Drawing.Size 24, 24
    $btnClose.Add_Click({ $script:Toast.Close() })

    $null = $f.Controls.AddRange(@($bar, $lblTitle, $lblMsg, $btnDrink, $btnSnooze, $btnClose))

    $script:Toast = $f
    $script:ToastTargetX = $targetX
    $script:ToastShownAt = Get-Date
    $f.Show()
    $script:SlideTimer.Start()
    $script:ToastTimer.Stop()
    $script:ToastTimer.Start()
}

# ---------- 开机自启：在启动文件夹放一个指向启动器的快捷方式 ----------
$script:SetStartup = {
    param([bool]$Enable)

    try {
        if ($Enable) {
            $ws = New-Object -ComObject WScript.Shell
            $sc = $ws.CreateShortcut($script:StartupLnk)
            $sc.TargetPath = $script:Launcher
            $sc.WorkingDirectory = $script:AppDir
            $sc.Description = '喝水提醒'
            $sc.Save()
        }
        elseif (Test-Path -LiteralPath $script:StartupLnk) {
            Remove-Item -LiteralPath $script:StartupLnk -Force
        }

        # 记录用户的选择，避免关掉之后下次启动又被自动打开
        if (-not (Test-Path -LiteralPath $script:RegPath)) { $null = New-Item -Path $script:RegPath -Force }
        $null = New-ItemProperty -Path $script:RegPath -Name 'AutoStartChoice' -Value ([int]$Enable) -PropertyType DWord -Force
        return $true
    }
    catch {
        $script:ShowToast.Invoke('设置开机启动失败', $_.Exception.Message)
        return $false
    }
}

# ---------- 右键菜单 ----------
$menu = New-Object System.Windows.Forms.ContextMenuStrip

$script:miStatus = New-Object System.Windows.Forms.ToolStripMenuItem '下次提醒：--'
$script:miStatus.Enabled = $false
$script:miDrink = New-Object System.Windows.Forms.ToolStripMenuItem '我现在喝了（重新计时）'
$script:miPreview = New-Object System.Windows.Forms.ToolStripMenuItem '预览提醒弹窗'
$script:miSnooze = New-Object System.Windows.Forms.ToolStripMenuItem '5 分钟后再提醒'
$script:miDelay30 = New-Object System.Windows.Forms.ToolStripMenuItem '延后 30 分钟'
$script:miDelay60 = New-Object System.Windows.Forms.ToolStripMenuItem '延后 1 小时'
$script:miStats = New-Object System.Windows.Forms.ToolStripMenuItem '今日已喝：0 杯'
$script:miStats.Enabled = $false
$script:miAuto = New-Object System.Windows.Forms.ToolStripMenuItem '开机自动启动'
$script:miAuto.CheckOnClick = $true
$script:miExit = New-Object System.Windows.Forms.ToolStripMenuItem '退出'

$null = $menu.Items.Add($script:miStatus)
$null = $menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$null = $menu.Items.Add($script:miDrink)
$null = $menu.Items.Add($script:miPreview)
$null = $menu.Items.Add($script:miSnooze)
$null = $menu.Items.Add($script:miDelay30)
$null = $menu.Items.Add($script:miDelay60)
$null = $menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$null = $menu.Items.Add($script:miStats)
$null = $menu.Items.Add($script:miAuto)
$null = $menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$null = $menu.Items.Add($script:miExit)
$script:ni.ContextMenuStrip = $menu

# ---------- 退出 ----------
$script:Shutdown = {
    try { $script:timer.Stop() } catch { }
    try { $script:SlideTimer.Stop() } catch { }
    try { $script:ToastTimer.Stop() } catch { }
    try { if ($script:Toast -and -not $script:Toast.IsDisposed) { $script:Toast.Close() } } catch { }
    $script:ni.Visible = $false
    $script:ni.Dispose()
    try { $script:Mutex.ReleaseMutex() } catch { }
    $script:ctx.ExitThread()
}

# ---------- 菜单动作 ----------
$script:miDrink.Add_Click({
    $script:Cups++
    $script:NextAt = (Get-Date).AddMinutes($script:IntervalMinutes)
})

$script:miPreview.Add_Click({
    $script:ShowToast.Invoke('该喝水了', "这是提醒弹窗的预览效果。每 $([int]$script:IntervalMinutes) 分钟提醒一次，今日已喝 $($script:Cups) 杯。")
})

$script:miSnooze.Add_Click({ $script:NextAt = (Get-Date).AddMinutes(5) })
$script:miDelay30.Add_Click({ $script:NextAt = (Get-Date).AddMinutes(30) })
$script:miDelay60.Add_Click({ $script:NextAt = (Get-Date).AddMinutes(60) })

$script:miAuto.Add_Click({
    $enable = -not (Test-Path -LiteralPath $script:StartupLnk)
    if ($script:SetStartup.Invoke($enable)) {
        if ($enable) { $msg = '已开启，下次登录 Windows 会自动运行。' }
        else { $msg = '已关闭，下次登录 Windows 不再自动运行。' }
        $script:ShowToast.Invoke('开机自动启动', $msg)
    }
})

$script:miExit.Add_Click({ $script:Shutdown.Invoke() })

# 打开菜单时刷新动态文案
$menu.Add_Opening({
    $remain = ($script:NextAt - (Get-Date)).TotalMinutes
    $mins = [Math]::Max(0, [int][Math]::Ceiling($remain))
    $script:miStatus.Text = "下次提醒：$($script:NextAt.ToString('HH:mm'))（$mins 分钟后）"
    $script:miStats.Text = "今日已喝：$($script:Cups) 杯"
    $script:miAuto.Checked = Test-Path -LiteralPath $script:StartupLnk
})

# 双击托盘：看当前状态
$script:ni.Add_DoubleClick({
    $script:ShowToast.Invoke('喝水提醒', "下次提醒 $($script:NextAt.ToString('HH:mm'))，今日已喝 $($script:Cups) 杯。右键托盘图标可记录喝水、延后提醒或退出。")
})

# ---------- 主计时器 ----------
$script:timer = New-Object System.Windows.Forms.Timer
$script:timer.Interval = 1000
$script:timer.Add_Tick({
    $now = Get-Date
    if ($now.Date -ne $script:Today) {
        $script:Today = $now.Date
        $script:Cups = 0
    }

    if ($now -ge $script:NextAt) {
        $script:NextAt = $now.AddMinutes($script:IntervalMinutes)
        $script:PlaySound.Invoke()
        $script:ShowToast.Invoke('该喝水了', "已经 $([int]$script:IntervalMinutes) 分钟了，起来喝杯水吧。今日已喝 $($script:Cups) 杯。")
    }

    $mins = [Math]::Max(0, [int][Math]::Ceiling(($script:NextAt - $now).TotalMinutes))
    $script:ni.Text = "喝水提醒｜下次 $($script:NextAt.ToString('HH:mm'))（$mins 分钟后）｜今日 $($script:Cups) 杯"
})

# ---------- 启动 ----------
$script:ctx = New-Object System.Windows.Forms.ApplicationContext
$script:timer.Start()

# 首次运行默认开启开机自启；用户手动关闭过后不再自动打开
$script:AutoStartHint = ''
if (Test-Path -LiteralPath $script:StartupLnk) {
    $null = $script:SetStartup.Invoke($true)   # 刷新快捷方式目标，兼容程序目录被移动
}
else {
    $choice = $null
    if (Test-Path -LiteralPath $script:RegPath) {
        $choice = (Get-ItemProperty -Path $script:RegPath -Name 'AutoStartChoice' -ErrorAction SilentlyContinue).AutoStartChoice
    }
    if ($null -eq $choice -and $script:SetStartup.Invoke($true)) {
        $script:AutoStartHint = '已设为开机自启，可在右键菜单关闭。'
    }
}

if ($Preview) {
    $script:ShowToast.Invoke('该喝水了', "弹窗预览：每 $([int]$script:IntervalMinutes) 分钟提醒一次喝水，今日已喝 0 杯。")
    $previewTimer = New-Object System.Windows.Forms.Timer
    $previewTimer.Interval = 8000
    $previewTimer.Add_Tick({
        $previewTimer.Stop()
        $script:Shutdown.Invoke()
    })
    $previewTimer.Start()
    $script:PreviewTimer = $previewTimer
}
else {
    $startMsg = "每 $([int]$script:IntervalMinutes) 分钟在右下角提醒你喝一次水，第一次提醒在 $($script:NextAt.ToString('HH:mm'))。"
    if ($script:AutoStartHint) { $startMsg = $startMsg + $script:AutoStartHint }
    $script:ShowToast.Invoke('喝水提醒已启动', $startMsg)
}

[System.Windows.Forms.Application]::Run($script:ctx)
