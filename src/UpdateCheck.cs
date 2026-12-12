using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows.Forms;

// Edge 新版本检测 —— 仿 MyChrome 的做法：
//   本地版本从安装目录里读（App\.edge-version，没有就看 msedge.dll 的文件版本），
//   远端版本问微软 Edge Update 的接口（跟真正的 Edge 更新器同一个地址），
//   两者不一致就弹一个跟 MyChrome 一样的选项框：立即更新 / 跳过这个版本 / 下次再说。
//
// 关键点：这些活儿一律不在启动路径上做。
//   浏览器照常由 Launcher 立刻拉起，Launcher 自己马上退出；
//   只有"上次检查距今超过间隔"时，才另外起一个隐藏的本 exe 进程（-checkupdate）去查，
//   所以双击到浏览器出来这段时间里，多出来的开销只是一次几十字节的小文件读取。
static class UpdateCheck
{
    const string ApiBase = "https://msedge.api.cdp.microsoft.com";
    const string EdgeUa  = "Microsoft Edge Update/1.3.183.29;winhttp";

    // 默认 24 小时查一次；portableedge.ini 的 [Update] 段可以改
    const int DefaultIntervalHours = 24;

    // ---------------------------------------------------------------- 对外

    // Launcher 在拉起浏览器之后调用：绝大多数情况只读一个小文件就返回
    public static void MaybeSchedule(string root)
    {
        try
        {
            if (string.IsNullOrEmpty(root)) return;
            string work = Launcher.WorkDirPeek();
            if (work == null) return;

            State st = State.Load(work);
            int hours = ReadInterval(work);
            if (hours < 0) return;   // ini 里写了负数 = 关掉检测

            if (st.LastCheck != DateTime.MinValue &&
                (DateTime.Now - st.LastCheck).TotalHours < hours)
                return;

            // 先记下"这次尝试"，避免短时间内连点图标起一串检查进程
            st.LastCheck = DateTime.Now;
            st.Save(work);

            ProcessStartInfo psi = new ProcessStartInfo(Launcher.SelfExe,
                "-checkupdate \"" + root + "\"");
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            // 这里不能用 Hidden：带着 SW_HIDE 起来的话，后面那个提示框会一开始就是隐藏的
            psi.WindowStyle = ProcessWindowStyle.Normal;
            Process.Start(psi);
        }
        catch { }
    }

    // 隐藏子进程的入口：查一次，写状态，有新版本就弹气泡
    public static void Run(string root)
    {
        try
        {
            string work = Launcher.WorkDirPeek();
            if (work == null) return;

            string installed = InstalledVersion(root);
            string latest = FetchLatest();
            if (string.IsNullOrEmpty(latest)) { Log(work, "查不到最新版本，跳过"); return; }

            State st = State.Load(work);
            st.LastCheck = DateTime.Now;
            st.Latest = latest;
            st.Installed = installed;
            st.Save(work);

            Log(work, "installed=" + installed + " latest=" + latest);

            if (string.IsNullOrEmpty(installed)) return;
            if (Compare(latest, installed) <= 0) return;
            if (string.Equals(st.Skipped, latest, StringComparison.OrdinalIgnoreCase))
            {
                Log(work, "用户跳过过 " + latest + "，不再提示");
                return;
            }

            Prompt(work, root, latest, installed);
        }
        catch (Exception ex) { }
    }

    // ---------------------------------------------------------------- 版本

    // 已装版本：优先 .edge-version（部署时写的），没有再读 msedge.dll 的文件版本
    public static string InstalledVersion(string root)
    {
        try
        {
            foreach (string app in new string[] { "APP", "App", "app" })
            {
                string dir = Path.Combine(root, app);
                string f = Path.Combine(dir, ".edge-version");
                if (File.Exists(f))
                {
                    string v = File.ReadAllText(f).Trim();
                    if (v.Length > 0) return v;
                }
                string dll = Path.Combine(dir, "msedge.dll");
                if (File.Exists(dll))
                {
                    FileVersionInfo fv = FileVersionInfo.GetVersionInfo(dll);
                    if (!string.IsNullOrEmpty(fv.FileVersion)) return fv.FileVersion.Split(' ')[0];
                }
                string exe = Path.Combine(dir, "msedge.exe");
                if (File.Exists(exe))
                {
                    FileVersionInfo fv = FileVersionInfo.GetVersionInfo(exe);
                    if (!string.IsNullOrEmpty(fv.FileVersion)) return fv.FileVersion.Split(' ')[0];
                }
            }
        }
        catch { }
        return "";
    }

    static string FetchLatest()
    {
        // 跟 core.ps1 里下包时用的是同一个接口、同一份 targetingAttributes
        string body = "{\"targetingAttributes\":{\"AppAp\":\"\",\"AppCohort\":\"\",\"AppLang\":\"de-de\"," +
                      "\"AppRollout\":\"1.0\",\"AppVersion\":\"\",\"IsMachine\":\"0\",\"OsArch\":\"x64\"," +
                      "\"OsPlatform\":\"win\",\"OsVersion\":\"\",\"Updater\":\"MicrosoftEdgeUpdate\"," +
                      "\"UpdaterVersion\":\"1.3.183.29\"}}";
        string url = ApiBase + "/api/v1.1/contents/Browser/namespaces/Default/names/msedge-stable-win-x64/versions/latest?action=select";

        for (int attempt = 1; attempt <= 2; attempt++)
        {
            try
            {
                ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
                HttpWebRequest req = (HttpWebRequest)WebRequest.Create(url);
                req.Method = "POST";
                req.UserAgent = EdgeUa;
                req.ContentType = "application/json";
                req.Timeout = 4000;
                req.ReadWriteTimeout = 4000;
                req.Proxy = WebRequest.DefaultWebProxy;

                byte[] data = Encoding.UTF8.GetBytes(body);
                req.ContentLength = data.Length;
                using (Stream s = req.GetRequestStream()) s.Write(data, 0, data.Length);
                using (WebResponse resp = req.GetResponse())
                using (StreamReader r = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                {
                    string json = r.ReadToEnd();
                    Match m = Regex.Match(json, "\"Version\"\\s*:\\s*\"([0-9]+(?:\\.[0-9]+)+)\"");
                    if (m.Success) return m.Groups[1].Value;
                }
            }
            catch { }
        }
        return null;
    }

    // 逐段按数字比，1.2.10 > 1.2.9；缺失的段当 0
    public static int Compare(string a, string b)
    {
        string[] x = (a ?? "").Split('.');
        string[] y = (b ?? "").Split('.');
        int n = Math.Max(x.Length, y.Length);
        for (int i = 0; i < n; i++)
        {
            int xi = 0, yi = 0;
            if (i < x.Length) int.TryParse(x[i], NumberStyles.Integer, CultureInfo.InvariantCulture, out xi);
            if (i < y.Length) int.TryParse(y[i], NumberStyles.Integer, CultureInfo.InvariantCulture, out yi);
            if (xi != yi) return xi > yi ? 1 : -1;
        }
        return 0;
    }

    // ---------------------------------------------------------------- 提示

    // 提示框照 MyChrome 的做法（它那边是 MsgBox(64+3)），只是换成自绘气泡：
    //   是   = 立即更新，打开控制台并直接开始一键部署 / 更新
    //   否   = 跳过这个版本，以后不再问（换下一个版本还会问）
    //   取消 = 这次先不动，下次检查到再问
    static void Prompt(string work, string root, string latest, string installed)
    {
        // 先发系统通知：外观就是最早那版气泡（Windows 自己的通知），
        // 但里面带「立即更新 / 跳过这个版本 / 下次再说」三个按钮，
        // 点了之后由 --toast 分支（HandleToast）接着干活，所以这里发完就返回。
        int rc = TryToast(work, latest, installed);
        if (rc == 0)
        {
            State stT = State.Load(work);
            stT.Latest = latest;
            stT.Installed = installed;
            stT.Notified = latest;
            stT.Save(work);
            Log(work, "已发出系统通知（立即更新 / 跳过这个版本 / 下次再说）");
            return;
        }
        Log(work, "系统通知发不出去（退出码 " + rc + "），改用自绘气泡");

        string msg =
            "便携版 Edge 有新版本可以更新，现在下载吗？" + Environment.NewLine + Environment.NewLine +
            "最新版本：\t" + latest + Environment.NewLine +
            "你的版本：\t" + installed + Environment.NewLine + Environment.NewLine +
            "是：立即更新" + Environment.NewLine +
            "否：跳过这个版本（以后不再提示它）" + Environment.NewLine +
            "取消：下次再说";

        DialogResult r;
        try
        {
            // 自绘的托盘气泡：右下角，三个按钮直接点，不抢焦点
            r = UpdateBubble.Show(latest, installed);
        }
        catch
        {
            // 万一画不出来，退回普通对话框，别把提示吞了
            try { r = MessageBox.Show(msg, "便携版 Edge", MessageBoxButtons.YesNoCancel, MessageBoxIcon.Information); }
            catch { return; }
        }

        State st = State.Load(work);

        if (r == DialogResult.Yes)
        {
            st.Notified = latest;
            st.Skipped = "";
            st.Save(work);
            Log(work, "用户选择了立即更新 " + latest);
            StartConsole(true);
            return;
        }

        if (r == DialogResult.No)
        {
            st.Skipped = latest;
            st.Save(work);
            Log(work, "用户跳过 " + latest);
            return;
        }

        Log(work, "用户这次不更新（下次再提示）");
    }

    // 发一条系统通知，返回 toast.ps1 的退出码：0 = 已发出，2 = 通知被系统关掉，其它 = 失败
    static int TryToast(string work, string latest, string installed)
    {
        try
        {
            Launcher.EnsureScripts();
            string ps1 = Path.Combine(work, "toast.ps1");
            if (!File.Exists(ps1)) return -1;

            string args = "-NoProfile -ExecutionPolicy Bypass -File \"" + ps1 + "\"" +
                          " -Aumid " + Launcher.ToastAumid +
                          " -Exe \"" + Launcher.SelfExe + "\"" +
                          " -Latest \"" + latest + "\"" +
                          " -Installed \"" + installed + "\"";
            ProcessStartInfo psi = new ProcessStartInfo(Launcher.PowerShellExe, args);
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.WindowStyle = ProcessWindowStyle.Hidden;
            psi.WorkingDirectory = work;

            using (Process p = Process.Start(psi))
            {
                if (!p.WaitForExit(15000)) { try { p.Kill(); } catch { } return -3; }
                return p.ExitCode;
            }
        }
        catch { return -2; }
    }

    // 通知里的按钮被点了：系统按协议把 portableedge:update?action=... 传进来。
    //   是   = 立即更新（开控制台并直接开始下载替换）
    //   否   = 跳过这个版本（只跳这一个，下个版本还会问）
    //   取消 = 下次再说，什么都不记
    //   open = 点了通知正文，打开界面
    public static void HandleToast(string uri)
    {
        try
        {
            string action = "later";
            if (!string.IsNullOrEmpty(uri))
            {
                int q = uri.IndexOf("action=", StringComparison.OrdinalIgnoreCase);
                if (q >= 0)
                {
                    action = uri.Substring(q + 7).Trim().ToLowerInvariant();
                    int amp = action.IndexOf('&');
                    if (amp >= 0) action = action.Substring(0, amp);
                    int slash = action.IndexOf('/');
                    if (slash >= 0) action = action.Substring(0, slash);
                }
            }

            string work = Launcher.WorkDirPeek();
            State st = work != null ? State.Load(work) : new State();

            if (action == "yes")
            {
                st.Skipped = "";
                st.Notified = st.Latest;
                if (work != null) st.Save(work);
                Log(work, "通知里点了「立即更新」 " + st.Latest);
                StartConsole(true);
                return;
            }
            if (action == "no")
            {
                st.Skipped = st.Latest;
                if (work != null) st.Save(work);
                Log(work, "通知里点了「跳过这个版本」 " + st.Latest);
                return;
            }
            if (action == "open")
            {
                Log(work, "点了通知正文，打开界面");
                StartConsole(false);
                return;
            }
            Log(work, "通知里点了「下次再说」");
        }
        catch { }
    }

    // 打开控制台；autoUpdate = 直接开始一键部署 / 更新
    static void StartConsole(bool autoUpdate)
    {
        try
        {
            ProcessStartInfo psi = new ProcessStartInfo(Launcher.SelfExe,
                autoUpdate ? "-Gui -AutoUpdate" : "-Gui");
            psi.UseShellExecute = false;
            psi.WorkingDirectory = Path.GetDirectoryName(Launcher.SelfExe);
            Process.Start(psi);
        }
        catch { }
    }

    // ---------------------------------------------------------------- 状态文件

    // PortableEdge\update.state：几行 key=value，读它就是一次文件读取
    class State
    {
        public DateTime LastCheck = DateTime.MinValue;
        public string Latest = "";
        public string Installed = "";
        public string Notified = "";
        public string Skipped = "";

        static string PathOf(string work) { return Path.Combine(work, "update.state"); }

        public static State Load(string work)
        {
            State s = new State();
            try
            {
                string f = PathOf(work);
                if (!File.Exists(f)) return s;
                foreach (string line in File.ReadAllLines(f))
                {
                    int i = line.IndexOf('=');
                    if (i <= 0) continue;
                    string k = line.Substring(0, i).Trim().ToLowerInvariant();
                    string v = line.Substring(i + 1).Trim();
                    if (k == "lastcheck") { DateTime t; if (DateTime.TryParse(v, out t)) s.LastCheck = t; }
                    else if (k == "latest") s.Latest = v;
                    else if (k == "installed") s.Installed = v;
                    else if (k == "notified") s.Notified = v;
                    else if (k == "skipped") s.Skipped = v;
                }
            }
            catch { }
            return s;
        }

        public void Save(string work)
        {
            try
            {
                StringBuilder sb = new StringBuilder();
                sb.AppendLine("lastcheck=" + (LastCheck == DateTime.MinValue ? "" : LastCheck.ToString("yyyy-MM-dd HH:mm:ss")));
                sb.AppendLine("latest=" + (Latest ?? ""));
                sb.AppendLine("installed=" + (Installed ?? ""));
                sb.AppendLine("notified=" + (Notified ?? ""));
                sb.AppendLine("skipped=" + (Skipped ?? ""));
                File.WriteAllText(PathOf(work), sb.ToString(), new UTF8Encoding(false));
            }
            catch { }
        }
    }

    // portableedge.ini 的 [Update] CheckIntervalHours=N；0 = 每次启动都查，负数 = 不查
    static int ReadInterval(string work)
    {
        try
        {
            string exeDir = Path.GetDirectoryName(Launcher.SelfExe);
            string ini = Path.Combine(exeDir, "portableedge.ini");
            if (!File.Exists(ini)) return DefaultIntervalHours;

            bool inSection = false;
            foreach (string raw in File.ReadAllLines(ini, Encoding.UTF8))
            {
                string line = raw.Trim();
                if (line.Length == 0 || line.StartsWith(";") || line.StartsWith("#")) continue;
                if (line.StartsWith("["))
                {
                    inSection = line.Equals("[Update]", StringComparison.OrdinalIgnoreCase);
                    continue;
                }
                if (!inSection) continue;
                int i = line.IndexOf('=');
                if (i <= 0) continue;
                if (!line.Substring(0, i).Trim().Equals("CheckIntervalHours", StringComparison.OrdinalIgnoreCase)) continue;
                int n;
                if (int.TryParse(line.Substring(i + 1).Trim(), out n)) return n;
            }
        }
        catch { }
        return DefaultIntervalHours;
    }

    static void Log(string work, string text)
    {
        if (string.IsNullOrEmpty(work)) return;
        try
        {
            string f = Path.Combine(work, "update.log");
            File.AppendAllText(f, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + text + Environment.NewLine, new UTF8Encoding(false));
            FileInfo fi = new FileInfo(f);
            if (fi.Length > 32 * 1024) File.WriteAllText(f, "", new UTF8Encoding(false));
        }
        catch { }
    }
}