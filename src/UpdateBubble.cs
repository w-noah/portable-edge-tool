using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using Microsoft.Win32;

// 托盘气泡式的升级提示：自己画一个小窗，贴在任务栏右上方。
//
// 为什么不用系统气泡（NotifyIcon.ShowBalloonTip）：
//   Win10/11 会把老式气泡转成 toast，正文能显示，但**没有按钮**，而且
//   BalloonTipClicked 这种"点了"的事件经常收不到，点了就是没反应。
// 也不用真 toast（Windows.UI.Notifications）：
//   未打包的桌面程序要发带按钮的 toast，得先有带 AUMID 的开始菜单快捷方式，
//   按钮的点击还要靠 COM 激活器（INotificationActivationCallback）或协议激活，
//   要往注册表里写一堆东西，换个 Windows 版本行为还不一样。
//
// 外观照 Windows 11 的通知卡片做：白底圆角、细边框、投影、左上图标，
// 底部三个圆角按钮，跟随系统深色模式，不抢焦点（WS_EX_NOACTIVATE）、不进 Alt+Tab。
static class UpdateBubble
{
    public static DialogResult Show(string latest, string installed)
    {
        InitDpi();
        BubbleForm f = new BubbleForm(latest, installed, ScaleFactor());
        Application.Run(f);
        return f.Result;
    }

    // 宿主 powershell.exe 是 DPI 不感知的，129% 缩放时窗口会被系统整体拉伸，
    // 贴右下角的坐标也跟着放大，卡片会顶出屏幕外。这里先把自己声明成
    // 每显示器 DPI 感知，再按真实 DPI 缩放尺寸，位置才准。
    static void InitDpi()
    {
        try { if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return; } catch { } // PER_MONITOR_AWARE_V2
        try { if (SetProcessDpiAwareness(2) == 0) return; } catch { }                  // PER_MONITOR_AWARE
        try { SetProcessDPIAware(); } catch { }
    }

    // 用屏幕 DC 的 LOGPIXELSX 拿真实 DPI：DPI 不感知的进程这里恒为 96，
    // 正好和"被系统整体拉伸"的坐标系一致，不会二次放大。
    static float ScaleFactor()
    {
        try
        {
            IntPtr dc = GetDC(IntPtr.Zero);
            int dpi = GetDeviceCaps(dc, 88); // LOGPIXELSX
            ReleaseDC(IntPtr.Zero, dc);
            if (dpi >= 96 && dpi <= 480) return dpi / 96f;
        }
        catch { }
        return 1f;
    }

    // 系统是不是深色模式
    static bool IsDark()
    {
        try
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(
                @"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))
            {
                if (k != null)
                {
                    object v = k.GetValue("AppsUseLightTheme");
                    if (v is int) return (int)v == 0;
                }
            }
        }
        catch { }
        return false;
    }

    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr ctx);
    [DllImport("shcore.dll")] static extern int SetProcessDpiAwareness(int v);
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr h, IntPtr dc);
    [DllImport("gdi32.dll")] static extern int GetDeviceCaps(IntPtr dc, int index);

    class BubbleForm : Form
    {
        public DialogResult Result = DialogResult.Cancel;

        readonly Timer timer = new Timer();
        readonly bool dark = IsDark();
        readonly float s;

        readonly Color Card, Line, TitleColor, SubColor, Accent;

        int S(int v) { return (int)Math.Round(v * s); }

        public BubbleForm(string latest, string installed, float scale)
        {
            s = scale;
            if (dark)
            {
                Card = Color.FromArgb(44, 44, 44);
                Line = Color.FromArgb(74, 74, 74);
                TitleColor = Color.FromArgb(245, 245, 245);
                SubColor = Color.FromArgb(198, 198, 198);
                Accent = Color.FromArgb(76, 148, 231);
            }
            else
            {
                Card = Color.FromArgb(251, 251, 251);
                Line = Color.FromArgb(226, 226, 226);
                TitleColor = Color.FromArgb(26, 26, 26);
                SubColor = Color.FromArgb(90, 90, 90);
                Accent = Color.FromArgb(0, 103, 192);
            }

            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.Manual;
            ShowInTaskbar = false;
            TopMost = true;
            BackColor = Card;
            DoubleBuffered = true;
            ClientSize = new Size(S(404), S(178));
            Text = "便携版 Edge";

            Rectangle wa = Screen.PrimaryScreen.WorkingArea;
            Location = new Point(wa.Right - Width - S(20), wa.Bottom - Height - S(14));

            Paint += delegate(object s2, PaintEventArgs e) { PaintCard(e.Graphics); };

            PictureBox icon = new PictureBox();
            icon.Location = new Point(S(20), S(20));
            icon.Size = new Size(S(26), S(26));
            icon.SizeMode = PictureBoxSizeMode.Zoom;
            icon.BackColor = Color.Transparent;
            try { icon.Image = Icon.ExtractAssociatedIcon(Launcher.SelfExe).ToBitmap(); } catch { }
            Controls.Add(icon);

            Label title = new Label();
            title.Text = "Microsoft Edge 有新版本";
            title.Font = new Font("Microsoft YaHei UI", 10.5f, FontStyle.Bold);
            title.ForeColor = TitleColor;
            title.BackColor = Color.Transparent;
            title.AutoSize = false;
            title.Location = new Point(S(58), S(18));
            title.Size = new Size(S(330), S(24));
            Controls.Add(title);

            Label body = new Label();
            body.Text = "最新版本  " + latest + "\r\n当前版本  " + installed + "\r\n更新会保留 Data 与 chrome++.ini 设置";
            body.Font = new Font("Microsoft YaHei UI", 9f);
            body.ForeColor = SubColor;
            body.BackColor = Color.Transparent;
            body.AutoSize = false;
            body.Location = new Point(S(58), S(44));
            body.Size = new Size(S(330), S(62));
            Controls.Add(body);

            RoundedButton btnYes = new RoundedButton("立即更新", Accent, Color.White, Color.Transparent, true, dark);
            btnYes.Location = new Point(S(266), S(124));
            btnYes.Size = new Size(S(118), S(32));
            btnYes.Click += delegate { Finish(DialogResult.Yes); };
            Controls.Add(btnYes);

            RoundedButton btnSkip = new RoundedButton("跳过这个版本", Card, TitleColor, Line, false, dark);
            btnSkip.Location = new Point(S(146), S(124));
            btnSkip.Size = new Size(S(112), S(32));
            btnSkip.Click += delegate { Finish(DialogResult.No); };
            Controls.Add(btnSkip);

            RoundedButton btnLater = new RoundedButton("下次再说", Card, TitleColor, Line, false, dark);
            btnLater.Location = new Point(S(20), S(124));
            btnLater.Size = new Size(S(88), S(32));
            btnLater.Click += delegate { Finish(DialogResult.Cancel); };
            Controls.Add(btnLater);

            timer.Interval = 30000;
            timer.Tick += delegate { Finish(DialogResult.Cancel); };
            timer.Start();
        }

        void PaintCard(Graphics g)
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            Rectangle r = new Rectangle(0, 0, Width - 1, Height - 1);
            using (GraphicsPath path = Round(r, S(12)))
            using (SolidBrush b = new SolidBrush(Card))
            using (Pen p = new Pen(Line))
            {
                g.FillPath(b, path);
                g.DrawPath(p, path);
            }
        }

        internal static GraphicsPath Round(Rectangle r, int radius)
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

        void Finish(DialogResult r)
        {
            Result = r;
            timer.Stop();
            Close();
        }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            try { Region = new Region(Round(new Rectangle(0, 0, Width, Height), S(12))); } catch { }
        }

        protected override void OnShown(EventArgs e)
        {
            base.OnShown(e);
            try { BringWindowToTop(Handle); } catch { }
        }

        [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);

        // 不抢焦点：不激活窗口，也不进 Alt+Tab
        protected override CreateParams CreateParams
        {
            get
            {
                CreateParams cp = base.CreateParams;
                cp.ExStyle |= 0x08000000; // WS_EX_NOACTIVATE
                cp.ExStyle |= 0x00000080; // WS_EX_TOOLWINDOW
                cp.ClassStyle |= 0x00020000; // CS_DROPSHADOW，给个投影
                return cp;
            }
        }

        protected override bool ShowWithoutActivation
        {
            get { return true; }
        }
    }

    // 圆角按钮（WinForms 自带按钮是直角的，这里自己画）
    class RoundedButton : Button
    {
        readonly Color Face, TextColor, LineColor;
        readonly bool filled, dark;
        bool hover, down;

        public RoundedButton(string text, Color face, Color textColor, Color line, bool filled, bool dark)
        {
            Text = text;
            Face = face;
            TextColor = textColor;
            LineColor = line;
            this.filled = filled;
            this.dark = dark;
            FlatStyle = FlatStyle.Flat;
            FlatAppearance.BorderSize = 0;
            BackColor = Color.Transparent;
            ForeColor = textColor;
            Font = new Font("Microsoft YaHei UI", 9f);
            Cursor = Cursors.Hand;
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                     ControlStyles.OptimizedDoubleBuffer | ControlStyles.SupportsTransparentBackColor, true);
        }

        protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { hover = false; down = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnMouseDown(MouseEventArgs e) { down = true; Invalidate(); base.OnMouseDown(e); }
        protected override void OnMouseUp(MouseEventArgs e) { down = false; Invalidate(); base.OnMouseUp(e); }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.Clear(Parent != null ? Parent.BackColor : Color.White);

            Color face = Face;
            if (filled)
            {
                if (down) face = Blend(Face, Color.Black, 0.18f);
                else if (hover) face = Blend(Face, Color.White, 0.12f);
            }
            else
            {
                if (down) face = dark ? Color.FromArgb(60, 60, 60) : Color.FromArgb(232, 232, 232);
                else if (hover) face = dark ? Color.FromArgb(52, 52, 52) : Color.FromArgb(243, 243, 243);
            }

            Rectangle r = new Rectangle(0, 0, Width - 1, Height - 1);
            int radius = Math.Max(6, Height / 4);
            using (GraphicsPath path = BubbleForm.Round(r, radius))
            using (SolidBrush b = new SolidBrush(face))
            {
                g.FillPath(b, path);
                if (!filled)
                {
                    using (Pen p = new Pen(LineColor)) g.DrawPath(p, path);
                }
            }

            TextRenderer.DrawText(g, Text, Font, r, filled ? Color.White : TextColor,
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
}