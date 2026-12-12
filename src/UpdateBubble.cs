using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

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
// 所以这里自己画：无边框、置顶、不抢焦点（WS_EX_NOACTIVATE）、不进 Alt+Tab，
// 里面三个按钮直接点，30 秒没人理就等于"下次再说"。
static class UpdateBubble
{
    public static DialogResult Show(string latest, string installed)
    {
        BubbleForm f = new BubbleForm(latest, installed);
        Application.Run(f);
        return f.Result;
    }

    class BubbleForm : Form
    {
        public DialogResult Result = DialogResult.Cancel;

        readonly Timer timer = new Timer();
        readonly Color Border = Color.FromArgb(208, 213, 221);
        readonly Color Primary = Color.FromArgb(0, 103, 192);
        readonly Color TextMain = Color.FromArgb(32, 36, 42);
        readonly Color TextSub = Color.FromArgb(96, 102, 112);

        public BubbleForm(string latest, string installed)
        {
            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.Manual;
            ShowInTaskbar = false;
            TopMost = true;
            BackColor = Color.White;
            DoubleBuffered = true;
            ClientSize = new Size(392, 170);
            Text = "便携版 Edge";

            // 右下角，避开任务栏
            Rectangle wa = Screen.PrimaryScreen.WorkingArea;
            Location = new Point(wa.Right - Width - 16, wa.Bottom - Height - 12);

            // 圆角
            try
            {
                GraphicsPath path = new GraphicsPath();
                int r = 10;
                path.AddArc(0, 0, r * 2, r * 2, 180, 90);
                path.AddArc(Width - r * 2, 0, r * 2, r * 2, 270, 90);
                path.AddArc(Width - r * 2, Height - r * 2, r * 2, r * 2, 0, 90);
                path.AddArc(0, Height - r * 2, r * 2, r * 2, 90, 90);
                path.CloseFigure();
                Region = new Region(path);
            }
            catch { }

            // 图标
            PictureBox icon = new PictureBox();
            icon.Location = new Point(16, 16);
            icon.Size = new Size(32, 32);
            icon.SizeMode = PictureBoxSizeMode.Zoom;
            try { icon.Image = Icon.ExtractAssociatedIcon(Launcher.SelfExe).ToBitmap(); } catch { }
            Controls.Add(icon);

            Label title = new Label();
            title.Text = "Microsoft Edge 有新版本";
            title.Font = new Font("Microsoft YaHei UI", 10f, FontStyle.Bold);
            title.ForeColor = TextMain;
            title.AutoSize = false;
            title.Location = new Point(60, 14);
            title.Size = new Size(320, 22);
            Controls.Add(title);

            Label body = new Label();
            body.Text = "最新版本  " + latest + "\r\n当前版本  " + installed;
            body.Font = new Font("Microsoft YaHei UI", 9f);
            body.ForeColor = TextSub;
            body.AutoSize = false;
            body.Location = new Point(60, 40);
            body.Size = new Size(320, 40);
            Controls.Add(body);

            Label hint = new Label();
            hint.Text = "更新会保留你的 Data 和 chrome++.ini 设置";
            hint.Font = new Font("Microsoft YaHei UI", 8.5f);
            hint.ForeColor = Color.FromArgb(140, 146, 156);
            hint.AutoSize = false;
            hint.Location = new Point(60, 84);
            hint.Size = new Size(320, 18);
            Controls.Add(hint);

            Button btnYes = MakeButton("立即更新", 232, 120, 144, 32, true);
            btnYes.Click += delegate { Finish(DialogResult.Yes); };
            Controls.Add(btnYes);

            Button btnSkip = MakeButton("跳过这个版本", 112, 120, 112, 32, false);
            btnSkip.Click += delegate { Finish(DialogResult.No); };
            Controls.Add(btnSkip);

            Button btnLater = MakeButton("下次再说", 16, 120, 88, 32, false);
            btnLater.Click += delegate { Finish(DialogResult.Cancel); };
            Controls.Add(btnLater);

            timer.Interval = 30000;
            timer.Tick += delegate { Finish(DialogResult.Cancel); };
            timer.Start();
        }

        Button MakeButton(string text, int x, int y, int w, int h, bool primary)
        {
            Button b = new Button();
            b.Text = text;
            b.Location = new Point(x, y);
            b.Size = new Size(w, h);
            b.FlatStyle = FlatStyle.Flat;
            b.FlatAppearance.BorderSize = 1;
            b.Font = new Font("Microsoft YaHei UI", 9f);
            b.Cursor = Cursors.Hand;
            b.UseVisualStyleBackColor = false;
            if (primary)
            {
                b.BackColor = Primary;
                b.ForeColor = Color.White;
                b.FlatAppearance.BorderColor = Color.FromArgb(0, 90, 170);
            }
            else
            {
                b.BackColor = Color.White;
                b.ForeColor = TextMain;
                b.FlatAppearance.BorderColor = Border;
            }
            return b;
        }

        void Finish(DialogResult r)
        {
            Result = r;
            timer.Stop();
            Close();
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            using (Pen p = new Pen(Border))
            {
                Rectangle r = new Rectangle(0, 0, Width - 1, Height - 1);
                try
                {
                    GraphicsPath path = new GraphicsPath();
                    int rad = 10;
                    path.AddArc(r.X, r.Y, rad * 2, rad * 2, 180, 90);
                    path.AddArc(r.Right - rad * 2, r.Y, rad * 2, rad * 2, 270, 90);
                    path.AddArc(r.Right - rad * 2, r.Bottom - rad * 2, rad * 2, rad * 2, 0, 90);
                    path.AddArc(r.X, r.Bottom - rad * 2, rad * 2, rad * 2, 90, 90);
                    path.CloseFigure();
                    e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
                    e.Graphics.DrawPath(p, path);
                }
                catch { e.Graphics.DrawRectangle(p, r); }
            }
        }

        // 不抢焦点：不激活窗口，也不进 Alt+Tab
        protected override CreateParams CreateParams
        {
            get
            {
                CreateParams cp = base.CreateParams;
                cp.ExStyle |= 0x08000000; // WS_EX_NOACTIVATE
                cp.ExStyle |= 0x00000080; // WS_EX_TOOLWINDOW
                return cp;
            }
        }

        protected override bool ShowWithoutActivation
        {
            get { return true; }
        }
    }
}