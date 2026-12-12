#requires -version 5.1
<#
    便携版 Edge 控制台（图形界面）
    参考 MyChrome 的布局：安装目录 + 通道/架构 + 标签页增强选项 + 进度条 + 日志。
    所有耗时操作（下载、解包、注入）都在后台 runspace 里跑，界面不卡。
#>
param(
    # 由 PortableEdge.exe -Gui -AutoUpdate 传进来：检测到新版本后直接把更新跑起来
    [switch]$AutoUpdate,
    # 老版本 exe 会把 -Gui 一起转过来，这里收下（不用）
    [switch]$Gui
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class PeDpi
{
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr v);
    [DllImport("shcore.dll")] static extern int SetProcessDpiAwareness(int v);
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [DllImport("shcore.dll")] static extern int GetProcessDpiAwareness(IntPtr proc, out int val);
    [DllImport("shcore.dll")] static extern int GetDpiForMonitor(IntPtr mon, int type, out uint x, out uint y);
    [DllImport("user32.dll")] static extern IntPtr MonitorFromPoint(int x, int y, int flags);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();

    public static bool Aware()
    {
        try { int a; GetProcessDpiAwareness(GetCurrentProcess(), out a); return a > 0; } catch { return false; }
    }

    public static int MonitorDpi()
    {
        try
        {
            IntPtr mon = MonitorFromPoint(0, 0, 1);
            uint dx, dy;
            if (GetDpiForMonitor(mon, 0, out dx, out dy) == 0 && dx > 0) return (int)dx;
        }
        catch { }
        return 96;
    }

    public static int Scale()
    {
        try { if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return 1; } catch { }
        try { if (SetProcessDpiAwareness(2) == 0) return 2; } catch { }
        try { if (SetProcessDPIAware()) return 3; } catch { }
        return 0;
    }
}
'@
[void][PeDpi]::Scale()
[System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)

# ---- 先探出这次运行的真实 DPI（进程已声明 DPI 感知，DeviceDpi 才准）
$script:S = 1.0
if ([PeDpi]::Aware()) {
    $d = [PeDpi]::MonitorDpi()
    # 交给 WinForms 自己按 DPI 缩放
}
$script:Fs = 9

# ---- Windows 11 风格的圆角卡片和圆角按钮（照升级气泡那套画的）

Add-Type -ReferencedAssemblies 'System.Windows.Forms', 'System.Drawing' -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

public class PeCard : GroupBox
{
    public Color Fill = Color.White;
    public Color LineColor = Color.FromArgb(229, 229, 229);
    public Color TitleColor = Color.FromArgb(90, 95, 100);
    public Font TitleFont = null;
    public int Radius = 10;

    public PeCard()
    {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        BackColor = Color.Transparent;
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.PixelOffsetMode = PixelOffsetMode.Half;
        g.Clear(Surface(Parent));
        RectangleF r = new RectangleF(1.5f, 1.5f, Width - 3f, Height - 3f);
        using (GraphicsPath path = RoundF(r, Radius))
        using (SolidBrush b = new SolidBrush(Fill))
        using (Pen pen = new Pen(LineColor))
        {
            g.FillPath(b, path);
            g.DrawPath(pen, path);
        }
        if (!string.IsNullOrEmpty(Text))
        {
            Font f = TitleFont != null ? TitleFont : Font;
            TextRenderer.DrawText(g, Text, f, new Point(14, 7), TitleColor,
                TextFormatFlags.NoPrefix | TextFormatFlags.NoPadding);
        }
    }

    // 逐级向上找真正有颜色的背景：卡片自己是透明 BackColor，直接取 Parent.BackColor 会拿到
    // Color.Transparent，GDI 清屏时按黑色算，于是卡片里的按钮边缘发黑、看着像老式方角按钮。
    public static Color Surface(Control c)
    {
        while (c != null)
        {
            PeCard pc = c as PeCard;
            if (pc != null) return pc.Fill;
            if (c.BackColor.A == 255) return c.BackColor;
            c = c.Parent;
        }
        return SystemColors.Control;
    }

    public static GraphicsPath RoundF(RectangleF r, float radius)
    {
        GraphicsPath path = new GraphicsPath();
        float d = radius * 2f;
        if (d > r.Width) d = r.Width;
        if (d > r.Height) d = r.Height;
        path.AddArc(r.X, r.Y, d, d, 180, 90);
        path.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        path.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        path.CloseFigure();
        return path;
    }

    public static GraphicsPath Round(Rectangle r, int radius)
    {
        GraphicsPath path = new GraphicsPath();
        int d = radius * 2;
        if (d > r.Width) d = r.Width;
        if (d > r.Height) d = r.Height;
        path.AddArc(r.X, r.Y, d, d, 180, 90);
        path.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        path.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        path.CloseFigure();
        return path;
    }
}

public class PePill : Button
{
    public bool Filled = false;
    public Color FillColor = Color.White;
    public Color LineColor = Color.FromArgb(200, 205, 212);
    public Color TextColor = Color.FromArgb(40, 44, 50);
    public int Radius = 4;
    bool hover, down;

    public PePill()
    {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.SupportsTransparentBackColor, true);
        FlatStyle = FlatStyle.Flat;
        FlatAppearance.BorderSize = 0;
        BackColor = Color.Transparent;
        Cursor = Cursors.Hand;
    }

    protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hover = false; down = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnMouseDown(MouseEventArgs e) { down = true; Invalidate(); base.OnMouseDown(e); }
    protected override void OnMouseUp(MouseEventArgs e) { down = false; Invalidate(); base.OnMouseUp(e); }
    protected override void OnEnabledChanged(EventArgs e) { Invalidate(); base.OnEnabledChanged(e); }

    protected override void OnPaint(PaintEventArgs e)
    {
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.PixelOffsetMode = PixelOffsetMode.Half;
        Color back = PeCard.Surface(Parent);
        g.Clear(back);

        Color face = FillColor;
        if (!Enabled) face = Blend(FillColor, back, 0.55f);
        else if (down) face = Blend(FillColor, Filled ? Color.Black : Color.Black, Filled ? 0.18f : 0.10f);
        else if (hover) face = Blend(FillColor, Filled ? Color.White : Color.Black, 0.06f);

        Rectangle r = new Rectangle(0, 0, Width, Height);
        RectangleF rf = new RectangleF(0, 0, Width, Height);
        // 描边用“外层填边框色 + 内层填面色”两刀画，避免 1px 抗锯齿被摊成两行半透明（那样看着发虚发灰）
        Color line = LineColor;
        if (Enabled && hover) line = Blend(line, Color.Black, 0.22f);
        if (!Enabled) line = Blend(line, back, 0.6f);
        using (GraphicsPath outer = PeCard.RoundF(rf, Radius))
        using (SolidBrush ob = new SolidBrush(Filled || !Enabled ? face : line))
            g.FillPath(ob, outer);
        if (!Filled)
        {
            RectangleF innerRf = new RectangleF(1f, 1f, Width - 2f, Height - 2f);
            using (GraphicsPath inner = PeCard.RoundF(innerRf, Math.Max(1f, Radius - 1f)))
            using (SolidBrush ib = new SolidBrush(face))
                g.FillPath(ib, inner);
        }

        Color tc = Enabled ? TextColor : Blend(TextColor, face, 0.55f);
        TextRenderer.DrawText(g, Text, Font, r, tc,
            TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
    }

    static Color Blend(Color a, Color b, float k)
    {
        return Color.FromArgb(
            (int)(a.R + (b.R - a.R) * k),
            (int)(a.G + (b.G - a.G) * k),
            (int)(a.B + (b.B - a.B) * k));
    }
}
'@

Add-Type -ReferencedAssemblies 'System.Windows.Forms', 'System.Drawing' -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

public class PeBar : Control
{
    public Color TrackColor = Color.FromArgb(229, 229, 229);
    public Color FillColor = Color.FromArgb(0, 103, 192);
    public int Radius = 3;
    int val;
    bool ind;
    int off;
    Timer tick;

    public PeBar()
    {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.SupportsTransparentBackColor, true);
        BackColor = Color.Transparent;
        tick = new Timer();
        tick.Interval = 25;
        tick.Tick += delegate { off += 7; if (off > Width + 80) off = -80; Invalidate(); };
    }

    public int Value
    {
        get { return val; }
        set { val = value; Invalidate(); }
    }

    public bool Indeterminate
    {
        get { return ind; }
        set { ind = value; tick.Enabled = value; if (value) off = -80; Invalidate(); }
    }

    static Color Surface(Control c)
    {
        while (c != null)
        {
            if (c.BackColor.A == 255) return c.BackColor;
            c = c.Parent;
        }
        return SystemColors.Control;
    }

    static GraphicsPath Round(RectangleF r, float radius)
    {
        GraphicsPath path = new GraphicsPath();
        float d = radius * 2f;
        if (d > r.Width) d = r.Width;
        if (d > r.Height) d = r.Height;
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
        g.PixelOffsetMode = PixelOffsetMode.Half;
        g.Clear(Surface(Parent));

        float h = 6f;
        float y = (Height - h) / 2f;
        RectangleF track = new RectangleF(0.5f, y, Width - 1f, h);
        using (GraphicsPath tp = Round(track, Radius))
        using (SolidBrush tb = new SolidBrush(TrackColor))
            g.FillPath(tb, tp);

        if (ind)
        {
            float seg = Math.Max(60f, Width * 0.22f);
            float x = off;
            if (x + seg > Width) seg = Width - x;
            if (seg > 4f && x < Width)
            {
                RectangleF segR = new RectangleF(x, y, seg, h);
                using (GraphicsPath sp = Round(segR, Radius))
                using (SolidBrush sb = new SolidBrush(FillColor))
                    g.FillPath(sb, sp);
            }
        }
        else if (val > 0)
        {
            float w = Width * Math.Min(100, Math.Max(0, val)) / 100f;
            if (w < 8f) w = 8f;
            RectangleF fillR = new RectangleF(0.5f, y, w - 1f, h);
            using (GraphicsPath fp = Round(fillR, Radius))
            using (SolidBrush fb = new SolidBrush(FillColor))
                g.FillPath(fb, fp);
        }
    }
}
'@

# ---- 配色：跟随系统浅色 / 深色
$script:Light = $true
try {
    $v = (Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction Stop).AppsUseLightTheme
    if ($v -eq 0) { $script:Light = $false }
} catch { }

function C([int]$r, [int]$g, [int]$b) { return [System.Drawing.Color]::FromArgb($r, $g, $b) }

if ($script:Light) {
    $script:C = @{
        Bg = C 243 243 243; Card = C 255 255 255; Line = C 232 232 232; Btn = C 205 205 205; BtnFill = C 251 251 251
        Text = C 26 26 26; Sub = C 92 96 102; Accent = C 0 103 192
        Ok = C 15 118 55; Warn = C 157 93 0; Err = C 196 43 28; Step = C 0 95 184; Info = C 70 74 80
    }
} else {
    $script:C = @{
        Bg = C 32 32 32; Card = C 43 43 43; Line = C 61 61 61; Btn = C 92 92 92; BtnFill = C 58 58 58
        Text = C 245 245 245; Sub = C 198 198 198; Accent = C 76 148 231
        Ok = C 106 200 130; Warn = C 226 176 92; Err = C 240 130 120; Step = C 124 178 245; Info = C 200 200 200
    }
}
$script:C.TitleFont = New-Object System.Drawing.Font('Microsoft YaHei UI', $script:Fs, [System.Drawing.FontStyle]::Bold)

$script:CorePath = Join-Path $PSScriptRoot 'core.ps1'
if (-not (Test-Path -LiteralPath $script:CorePath)) {
    [System.Windows.Forms.MessageBox]::Show('找不到 core.ps1，请把整个文件夹一起复制。', '便携版 Edge') | Out-Null
    exit 1
}

# ---------------------------------------------------------------- 界面

$form = New-Object System.Windows.Forms.Form
$form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::None
$form.Text = '便携版 Edge 控制台'
$form.StartPosition = 'CenterScreen'
$form.ClientSize = New-Object System.Drawing.Size(790, 706)
$form.MinimumSize = New-Object System.Drawing.Size(806, 745)
$form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', $script:Fs)
$form.BackColor = $script:C.Bg
$form.ForeColor = $script:C.Text

$fontBold = New-Object System.Drawing.Font('Microsoft YaHei UI', $script:Fs, [System.Drawing.FontStyle]::Bold)

function New-Group([string]$text, [int]$x, [int]$y, [int]$w, [int]$h) {
    $c = New-Object PeCard
    $c.Text = $text
    $c.Location = New-Object System.Drawing.Point($x, $y)
    $c.Size = New-Object System.Drawing.Size($w, $h)
    $c.Fill = $script:C.Card
    $c.LineColor = $script:C.Line
    $c.TitleColor = $script:C.Sub
    $c.TitleFont = $script:C.TitleFont
    $c.ForeColor = $script:C.Text
    return $c
}

function New-Label([string]$text, [int]$x, [int]$y, [int]$w = 100, [int]$h = 20) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $text
    $l.Location = New-Object System.Drawing.Point($x, $y)
    $l.Size = New-Object System.Drawing.Size($w, $h)
    $l.ForeColor = $script:C.Text
    $l.BackColor = [System.Drawing.Color]::Transparent
    return $l
}

function New-Button([string]$text, [int]$x, [int]$y, [int]$w, [int]$h, [bool]$primary = $false) {
    $b = New-Object PePill
    $b.Text = $text
    $b.Location = New-Object System.Drawing.Point($x, $y)
    $b.Size = New-Object System.Drawing.Size($w, $h)
    $b.Font = if ($primary) { $fontBold } else { New-Object System.Drawing.Font('Microsoft YaHei UI', $script:Fs) }
    if ($primary) {
        $b.Filled = $true
        $b.FillColor = $script:C.Accent
        $b.TextColor = [System.Drawing.Color]::White
    } else {
        $b.Filled = $false
        $b.FillColor = $script:C.BtnFill
        $b.LineColor = $script:C.Btn
        $b.TextColor = $script:C.Text
    }
    return $b
}

function New-Radio([string]$text, [int]$x, [int]$y, [int]$w = 74, [bool]$checked = $false) {
    $r = New-Object System.Windows.Forms.RadioButton
    $r.Text = $text
    $r.Location = New-Object System.Drawing.Point($x, $y)
    $r.Size = New-Object System.Drawing.Size($w, 21)
    $r.Checked = $checked
    $r.ForeColor = $script:C.Text
    $r.BackColor = [System.Drawing.Color]::Transparent
    return $r
}

# ---- 安装位置
$grpPath = New-Group '安装位置' 12 10 764 62
$grpPath.Anchor = 'Top,Left,Right'
$form.Controls.Add($grpPath)

$grpPath.Controls.Add((New-Label '目录' 14 26 40))
$txtRoot = New-Object System.Windows.Forms.TextBox
$txtRoot.Location = New-Object System.Drawing.Point(58, 23)
$txtRoot.Size = New-Object System.Drawing.Size(596, 25)
# 默认填上次部署的目录：先看 last-root.txt，再看注册表登记的，都没有才用工具自己的目录
# 脚本现在放在 <exe 目录>\PortableEdge 里，默认安装目录就用它的上一级
$toolDir = $PSScriptRoot
$toolParent = Split-Path -Parent $toolDir
$script:InitialRoot = if ($toolParent) { $toolParent } else { $toolDir }
try {
    $lr = Join-Path $toolDir 'last-root.txt'
    if (Test-Path -LiteralPath $lr) {
        $v = (Get-Content -LiteralPath $lr -Raw)
        if ($v) { $script:InitialRoot = $v.Trim() }
    }
} catch { }
if ($script:InitialRoot -eq $toolParent) {
    try {
        $cmd = (Get-ItemProperty -LiteralPath 'HKCU:\Software\Clients\StartMenuInternet\PortableEdge\shell\open\command' -ErrorAction Stop).'(default)'
        if ($cmd -match '"([^"]+?\\msedge\.exe)"') { $script:InitialRoot = Split-Path -Parent (Split-Path -Parent $Matches[1]) }
    } catch { }
}
$txtRoot.Text = $script:InitialRoot
$grpPath.Controls.Add($txtRoot)

$btnBrowse = New-Button '浏览…' 664 22 86 28
$grpPath.Controls.Add($btnBrowse)

# ---- Edge
$grpEdge = New-Group 'Microsoft Edge（便携版）' 12 80 764 112
$grpEdge.Anchor = 'Top,Left,Right'
$form.Controls.Add($grpEdge)

$grpEdge.Controls.Add((New-Label '通道' 14 22 40))
$rStable  = New-Radio '稳定版'   56 21 70 $true
$rBeta    = New-Radio '测试版'   128 21 70
$rDev     = New-Radio '开发版'   200 21 70
$rCanary  = New-Radio '金丝雀'   272 21 80
foreach ($r in @($rStable, $rBeta, $rDev, $rCanary)) { $grpEdge.Controls.Add($r) }

$grpEdge.Controls.Add((New-Label '架构' 14 50 40))
$rX64   = New-Radio 'x64'   56 49 62 $true
$rX86   = New-Radio 'x86'   118 49 62
$rArm64 = New-Radio 'arm64' 180 49 74
foreach ($r in @($rX64, $rX86, $rArm64)) { $grpEdge.Controls.Add($r) }

$chkForce = New-Object System.Windows.Forms.CheckBox
$chkForce.Text = '强制重新下载安装包'
$chkForce.Location = New-Object System.Drawing.Point(14, 78)
$chkForce.Size = New-Object System.Drawing.Size(180, 22)
$grpEdge.Controls.Add($chkForce)

$lblInstalled = New-Label '已安装：（未安装）' 200 79 264
$lblInstalled.Font = $fontBold
$grpEdge.Controls.Add($lblInstalled)

$btnEdge = New-Button '下载 / 更新 Edge' 588 69 164 32
$btnEdge.Anchor = 'Top,Right'
$grpEdge.Controls.Add($btnEdge)

# ---- Chrome++
$grpTabs = New-Group '标签页增强（Chrome++ / chrome_plus）' 12 200 764 132
$grpTabs.Anchor = 'Top,Left,Right'
$form.Controls.Add($grpTabs)

$grpTabs.Controls.Add((New-Label '地址栏回车' 14 22 84))
$rUrl1 = New-Radio '前台新标签页' 100 21 104 $true
$rUrl2 = New-Radio '后台新标签页' 208 21 104
$rUrl0 = New-Radio '不拦截'       316 21 74
foreach ($r in @($rUrl1, $rUrl2, $rUrl0)) { $grpTabs.Controls.Add($r) }

$grpTabs.Controls.Add((New-Label '书签点击' 14 50 84))
$rBm1 = New-Radio '前台新标签页' 100 49 104 $true
$rBm2 = New-Radio '后台新标签页' 208 49 104
$rBm0 = New-Radio '不拦截'       316 49 74
foreach ($r in @($rBm1, $rBm2, $rBm0)) { $grpTabs.Controls.Add($r) }

$chkNewTab = New-Object System.Windows.Forms.CheckBox
$chkNewTab.Text = '当前就在新标签页时，上面两项不生效'
$chkNewTab.Location = New-Object System.Drawing.Point(14, 76)
$chkNewTab.Size = New-Object System.Drawing.Size(320, 22)
$chkNewTab.Checked = $true
$grpTabs.Controls.Add($chkNewTab)

$grpTabs.Controls.Add((New-Label '额外视为新标签页的标题' 14 104 210))
$txtNames = New-Object System.Windows.Forms.TextBox
$txtNames.Location = New-Object System.Drawing.Point(232, 101)
$txtNames.Size = New-Object System.Drawing.Size(512, 25)
$txtNames.Text = '"about:blank","新标签页"'
$txtNames.Anchor = 'Top,Left,Right'
$grpTabs.Controls.Add($txtNames)

$btnChrome = New-Button '仅更新 Chrome++' 588 41 164 32
$btnChrome.Anchor = 'Top,Right'
$grpTabs.Controls.Add($btnChrome)

# ---- 操作按钮
$btnAll = New-Button '一键部署 / 更新' 12 348 186 34 $true
$form.Controls.Add($btnAll)

$btnDefault = New-Button '设为默认浏览器' 208 348 152 34
$form.Controls.Add($btnDefault)

$btnLaunch = New-Button '启动 Edge' 370 348 110 34
$form.Controls.Add($btnLaunch)

$btnFolder = New-Button '打开安装目录' 490 348 118 34
$form.Controls.Add($btnFolder)

$lnkUnreg = New-Object System.Windows.Forms.LinkLabel
$lnkUnreg.Text = '取消注册'
$lnkUnreg.Location = New-Object System.Drawing.Point(672, 356)
$lnkUnreg.Size = New-Object System.Drawing.Size(100, 20)
$lnkUnreg.LinkColor = $script:C.Accent
$form.Controls.Add($lnkUnreg)

# ---- 进度
$bar = New-Object PeBar
    $bar.TrackColor = $script:C.Line
    $bar.FillColor = $script:C.Accent
$bar.Location = New-Object System.Drawing.Point(12, 396)
$bar.Size = New-Object System.Drawing.Size(764, 12)
$bar.Anchor = 'Top,Left,Right'
$form.Controls.Add($bar)

$lblStatus = New-Label '就绪' 12 416 764 20
$lblStatus.ForeColor = $script:C.Sub
$lblStatus.Anchor = 'Top,Left,Right'
$form.Controls.Add($lblStatus)

# ---- 日志
$cardLog = New-Group '日志' 12 434 764 268
$cardLog.Anchor = 'Top,Bottom,Left,Right'
$form.Controls.Add($cardLog)

$rtb = New-Object System.Windows.Forms.RichTextBox
$rtb.Location = New-Object System.Drawing.Point(14, 26)
$rtb.Size = New-Object System.Drawing.Size(736, 228)
$rtb.Anchor = 'Top,Bottom,Left,Right'
$rtb.ReadOnly = $true
$rtb.BorderStyle = 'None'
$rtb.BackColor = $script:C.Card
$rtb.ForeColor = $script:C.Text
$rtb.Font = New-Object System.Drawing.Font('Consolas', $script:Fs)
$rtb.DetectUrls = $false
$cardLog.Controls.Add($rtb)

function Add-Log([string]$level, [string]$text) {
    $color = switch ($level) {
        'ok'   { $script:C.Ok }
        'warn' { $script:C.Warn }
        'err'  { $script:C.Err }
        'step' { $script:C.Step }
        default { $script:C.Info }
    }
    $prefix = switch ($level) {
        'ok' { '[OK] ' } 'warn' { '[!] ' } 'err' { '[x] ' } 'step' { '' } default { '    ' }
    }
    $rtb.SelectionStart = $rtb.TextLength
    $rtb.SelectionLength = 0
    $rtb.SelectionColor = $color
    $rtb.AppendText($prefix + $text + "`r`n")
    $rtb.SelectionColor = $rtb.ForeColor
    $rtb.ScrollToCaret()
    [System.Windows.Forms.Application]::DoEvents()
}

# ---------------------------------------------------------------- 设定值读取

function Get-SelectedChannel {
    if ($rBeta.Checked)   { return 'Beta' }
    if ($rDev.Checked)    { return 'Dev' }
    if ($rCanary.Checked) { return 'Canary' }
    return 'Stable'
}

function Get-SelectedArch {
    if ($rX86.Checked)   { return 'x86' }
    if ($rArm64.Checked) { return 'arm64' }
    return 'x64'
}

function Get-TriValue($r1, $r2) {
    if ($r1.Checked) { return 1 }
    if ($r2.Checked) { return 2 }
    return 0
}

function Update-InstalledInfo {
    try {
        $rootDir = $txtRoot.Text
        $verFile = Join-Path $rootDir 'App\.edge-version'
        $exe = Join-Path $rootDir 'App\msedge.exe'
        if ((Test-Path -LiteralPath $exe) -and (Test-Path -LiteralPath $verFile)) {
            $v = (Get-Content -LiteralPath $verFile -Raw).Trim()
            $lblInstalled.Text = "已安装：$v"
            $lblInstalled.ForeColor = $script:C.Ok

            $marker = Join-Path $rootDir 'App\.chromeplus'
            if (Test-Path -LiteralPath $marker) {
                $parts = ((Get-Content -LiteralPath $marker -Raw).Trim() -split '\|')
                $now = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash
                $arch = if ($parts.Count -ge 2 -and $parts[1]) { $parts[1] } else { 'x64' }
                $tag  = if ($parts.Count -ge 1) { $parts[0] } else { '' }
                $dll  = Join-Path $rootDir "App\version-$arch.dll"
                $off  = Join-Path $rootDir "App\version-$arch.dll.official-$tag"
                $suffix = ''
                if ($parts.Count -ge 4 -and $parts[3] -eq 'edge') {
                    $suffix = '｜DLL：自有补丁版'
                } elseif ((Test-Path -LiteralPath $dll) -and (Test-Path -LiteralPath $off) -and
                    ((Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash -ne
                     (Get-FileHash -LiteralPath $off -Algorithm SHA256).Hash)) {
                    $suffix = '｜DLL：自定义补丁版'
                }
                if ($parts.Count -ge 3 -and $parts[2] -ne $now) {
                    $lblInstalled.Text = "已安装：$v（需重新注入）"
                    $lblInstalled.ForeColor = $script:C.Warn
                }
                $lblInstalled.Text += $suffix
            }
        } else {
            $lblInstalled.Text = '已安装：（未安装）'
            $lblInstalled.ForeColor = $script:C.Sub
        }
    } catch { }
}

function Read-IniTabValues([string]$path) {
    $vals = @{}
    if (-not (Test-Path -LiteralPath $path)) { return $vals }
    $bytes = [IO.File]::ReadAllBytes($path)
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        $txt = [Text.Encoding]::Unicode.GetString($bytes)
    } elseif ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        $txt = [Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3)
    } else {
        $txt = [Text.Encoding]::UTF8.GetString($bytes)
    }
    $sec = ''
    foreach ($ln in ($txt -split "`r?`n")) {
        $m = [regex]::Match($ln, '^\s*\[([^\]]+)\]')
        if ($m.Success) { $sec = $m.Groups[1].Value.Trim().ToLower(); continue }
        if ($sec -ne 'tabs') { continue }
        $kv = [regex]::Match($ln, '^\s*([^;#=\s][^=]*?)\s*=\s*(.*)$')
        if ($kv.Success) { $vals[$kv.Groups[1].Value.Trim().ToLower()] = $kv.Groups[2].Value.Trim() }
    }
    return $vals
}

function Update-UiFromIni {
    # 目录里已有 chrome++.ini 就把里面的设置读回来，避免用界面默认值把它盖掉
    $ini = Join-Path $txtRoot.Text 'App\chrome++.ini'
    if (-not (Test-Path -LiteralPath $ini)) { return }
    $v = Read-IniTabValues $ini
    $notes = @()

    $u = "$($v['open_url_new_tab'])"
    if ($u -eq '0') { $rUrl0.Checked = $true; $notes += '回车=不拦截' }
    elseif ($u -eq '2') { $rUrl2.Checked = $true; $notes += '回车=后台新标签页' }
    elseif ($u -eq '1') { $rUrl1.Checked = $true; $notes += '回车=前台新标签页' }

    $b = "$($v['open_bookmark_new_tab'])"
    if ($b -eq '0') { $rBm0.Checked = $true; $notes += '书签=不拦截' }
    elseif ($b -eq '2') { $rBm2.Checked = $true; $notes += '书签=后台新标签页' }
    elseif ($b -eq '1') { $rBm1.Checked = $true; $notes += '书签=前台新标签页' }

    $n = "$($v['new_tab_disable'])"
    if ($n -eq '0') { $chkNewTab.Checked = $false; $notes += '新标签页也拦截' }
    elseif ($n -eq '1') { $chkNewTab.Checked = $true; $notes += '新标签页不拦截' }

    if ($v.ContainsKey('new_tab_disable_name')) { $txtNames.Text = $v['new_tab_disable_name'] }

    if ($notes.Count -gt 0) { Add-Log 'info' ("已读取现有配置：{0}" -f ($notes -join '，')) }
}
# ---------------------------------------------------------------- 后台任务

$ui = [hashtable]::Synchronized(@{
    Log    = New-Object System.Collections.Concurrent.ConcurrentQueue[string]
    Pct    = -1
    Status = ''
    Done   = $false
    Error  = ''
})
$script:Worker = $null
$script:OpenDefaults = $false

function Set-Busy([bool]$busy) {
    foreach ($b in @($btnAll, $btnEdge, $btnChrome, $btnDefault, $btnLaunch, $btnBrowse, $lnkUnreg)) {
        $b.Enabled = -not $busy
    }
    $form.Cursor = if ($busy) { [System.Windows.Forms.Cursors]::WaitCursor } else { [System.Windows.Forms.Cursors]::Default }
}

function Start-Work {
    param([string]$Action)

    if ($script:Worker) { return }

    $ui.Log = New-Object System.Collections.Concurrent.ConcurrentQueue[string]
    $ui.Pct = -1
    $ui.Status = ''
    $ui.Done = $false
    $ui.Error = ''

    $cfg = @{
        Action             = $Action
        Root               = $txtRoot.Text.Trim()
        Channel            = Get-SelectedChannel
        Arch               = Get-SelectedArch
        Force              = [bool]$chkForce.Checked
        OpenUrlNewTab      = (Get-TriValue $rUrl1 $rUrl2)
        OpenBookmarkNewTab = (Get-TriValue $rBm1 $rBm2)
        NewTabDisable      = if ($chkNewTab.Checked) { 1 } else { 0 }
        NewTabDisableName  = $txtNames.Text.Trim()
    }

    $corePath = $script:CorePath
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = 'STA'
    $rs.ThreadOptions = 'ReuseThread'
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('ui', $ui)
    $rs.SessionStateProxy.SetVariable('corePath', $corePath)
    $rs.SessionStateProxy.SetVariable('cfg', $cfg)

    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript({
        . $corePath
        $script:LogSink = { param($l, $m) $ui.Log.Enqueue("$l|$m") }
        $script:ProgressSink = {
            param($p, $s)
            $ui.Pct = $p
            if ($s) { $ui.Status = $s }
        }

        try {
            Set-EdgeContext -RootPath $cfg.Root

            switch ($cfg.Action) {
                'deploy' {
                    Invoke-Deploy -Channel $cfg.Channel -Arch $cfg.Arch -Force:([bool]$cfg.Force) `
                        -OpenUrlNewTab ([int]$cfg.OpenUrlNewTab) `
                        -OpenBookmarkNewTab ([int]$cfg.OpenBookmarkNewTab) `
                        -NewTabDisable ([int]$cfg.NewTabDisable) `
                        -NewTabDisableName $cfg.NewTabDisableName
                }
                'edge' {
                    Get-SevenZip | Out-Null
                    Write-Step '查询 Edge 官方最新版本'
                    $pkg = Resolve-EdgePackage -Channel $cfg.Channel -Arch $cfg.Arch
                    Install-Edge -Package $pkg -Force:([bool]$cfg.Force)
                    $st = Get-ChromePlusState
                    if ($st.Installed -and $st.Stale) {
                        Write-Warn2 'msedge.exe 已更换，Chrome++ 需要重新注入（点「仅更新 Chrome++」）'
                    }
                }
                'chrome' {
                    Get-SevenZip | Out-Null
                    Install-ChromePlus -Arch $cfg.Arch -OpenUrlNewTab ([int]$cfg.OpenUrlNewTab) `
                        -OpenBookmarkNewTab ([int]$cfg.OpenBookmarkNewTab) `
                        -NewTabDisable ([int]$cfg.NewTabDisable) `
                        -NewTabDisableName $cfg.NewTabDisableName
                }
                'register' {
                    Write-Step '注册为系统默认浏览器候选'
                    Register-DefaultBrowser
                }
                'unregister' {
                    Write-Step '取消注册'
                    Unregister-DefaultBrowser
                }
                'launch' {
                    Start-PortableEdge
                    Write-Ok '已启动'
                }
            }
        } catch {
            $ui.Error = $_.Exception.Message
        } finally {
            $ui.Pct = -1
            $ui.Done = $true
        }
    })

    $script:Worker = @{ PS = $ps; Handle = $ps.BeginInvoke(); Runspace = $rs }
    Set-Busy $true
    $lblStatus.Text = '正在工作…'
    $bar.Indeterminate = $true
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 120
$timer.Add_Tick({
    if (-not $script:Worker) { return }

    $line = $null
    while ($ui.Log.TryDequeue([ref]$line)) {
        $i = $line.IndexOf('|')
        if ($i -gt 0) { Add-Log $line.Substring(0, $i) $line.Substring($i + 1) }
        else { Add-Log 'info' $line }
    }

    if ($ui.Pct -ge 0) {
        $bar.Indeterminate = $false
        $bar.Value = [Math]::Min(100, [Math]::Max(0, [int]$ui.Pct))
    }
    if ($ui.Status) { $lblStatus.Text = $ui.Status }

    if ($ui.Done) {
        $bar.Indeterminate = $false
        $bar.Value = 0
        $lblStatus.Text = if ($ui.Error) { '出错了，看下面日志' } else { '完成' }
        if ($ui.Error) { Add-Log 'err' $ui.Error }
        try { $script:Worker.PS.EndInvoke($script:Worker.Handle) } catch { }
        $script:Worker.PS.Dispose()
        $script:Worker.Runspace.Dispose()
        $script:Worker = $null
        Set-Busy $false
        Update-InstalledInfo
        if ($script:OpenDefaults) {
            $script:OpenDefaults = $false
            if (-not $ui.Error) { Start-Process 'ms-settings:defaultapps' }
        }
    }
})
$timer.Start()

# ---------------------------------------------------------------- 事件

$btnBrowse.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = '选择便携版 Edge 的安装目录'
    $dlg.SelectedPath = $txtRoot.Text
    if ($dlg.ShowDialog() -eq 'OK') {
        $txtRoot.Text = $dlg.SelectedPath
        Update-InstalledInfo
    }
})

$btnAll.Add_Click({
    Add-Log 'step' '开始一键部署 / 更新'
    Start-Work 'deploy'
})
$btnEdge.Add_Click({
    Add-Log 'step' '开始更新 Edge 本体'
    Start-Work 'edge'
})
$btnChrome.Add_Click({
    Add-Log 'step' '开始更新 Chrome++ 与标签页设置'
    Start-Work 'chrome'
})
$btnDefault.Add_Click({
    if (-not (Test-Path -LiteralPath (Join-Path $txtRoot.Text 'App\msedge.exe'))) {
        Add-Log 'warn' '还没装 Edge，先点「一键部署 / 更新」'
        return
    }
    Add-Log 'step' '注册为默认浏览器候选'
    $script:OpenDefaults = $true
    Start-Work 'register'
})
$lnkUnreg.Add_Click({
    Start-Work 'unregister'
})
$btnLaunch.Add_Click({
    Start-Work 'launch'
})
$btnFolder.Add_Click({
    if (Test-Path -LiteralPath $txtRoot.Text) { Start-Process explorer.exe $txtRoot.Text }
})

$txtRoot.Add_TextChanged({
    Update-InstalledInfo
    Update-UiFromIni
})

# ---------------------------------------------------------------- 启动

$exeIcon = Join-Path $txtRoot.Text 'App\msedge.exe'
if (Test-Path -LiteralPath $exeIcon) {
    try { $form.Icon = [System.Drawing.Icon]::ExtractAssociatedIcon($exeIcon) } catch { }
}

Update-InstalledInfo
Update-UiFromIni
Add-Log 'info' '欢迎使用便携版 Edge 控制台'
if ($AutoUpdate) {
    Add-Log 'step' '从升级提示进来的，自动开始一键部署 / 更新'
    Start-Work 'deploy'
}
Add-Log 'info' '「一键部署 / 更新」= 下载最新版 Edge + 解包 + 注入 Chrome++ + 应用上面的标签页设置'
Add-Log 'info' 'Edge 升级后重跑一次会自动重新注入；「设为默认浏览器」写在当前用户注册表，不需要管理员'

# ---- 布局缩放：先记下设计尺寸，放大窗体后再按“设计尺寸 × 比例”逐个还原，规避锚点和 GroupBox 自动缩放打架
$script:S = 1.0
try {
    if ([PeDpi]::Aware()) {
        $ratio = [PeDpi]::MonitorDpi() / 96.0 * 0.8
        if ($ratio -gt 1.6) { $ratio = 1.6 }
        if ($ratio -lt 1.0) { $ratio = 1.0 }
        $script:S = $ratio
    }
} catch { }

if ($script:S -ne 1.0) {
    $script:Snap = @{}
    $script:AnchorList = New-Object System.Collections.ArrayList
    function Snap-Tree($parent) {
        foreach ($c in $parent.Controls) {
            $script:Snap[$c] = @($c.Location.X, $c.Location.Y, $c.Size.Width, $c.Size.Height)
            [void]$script:AnchorList.Add(@($c, $c.Anchor))
            $c.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left
            if ($c.Controls.Count -gt 0) { Snap-Tree $c }
        }
    }
    function Apply-Tree($parent) {
        foreach ($c in $parent.Controls) {
            $d = $script:Snap[$c]
            $c.Location = New-Object System.Drawing.Point([int][Math]::Round($d[0] * $script:S), [int][Math]::Round($d[1] * $script:S))
            $c.Size = New-Object System.Drawing.Size([int][Math]::Round($d[2] * $script:S), [int][Math]::Round($d[3] * $script:S))
            if ($c.Controls.Count -gt 0) { Apply-Tree $c }
        }
    }
    Snap-Tree $form
    $form.ClientSize = New-Object System.Drawing.Size([int][Math]::Round($form.ClientSize.Width * $script:S), [int][Math]::Round($form.ClientSize.Height * $script:S))
    $form.MinimumSize = New-Object System.Drawing.Size([int][Math]::Round($form.MinimumSize.Width * $script:S), [int][Math]::Round($form.MinimumSize.Height * $script:S))
    Apply-Tree $form
    foreach ($a in $script:AnchorList) { $a[0].Anchor = $a[1] }
}

[void]$form.ShowDialog()
