using System;
using System.Diagnostics;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows.Forms;

// Edge 新版本检测 —— 仿 MyChrome 的做法：
//   本地版本从安装目录里读（App\.edge-version，没有就看 msedge.dll 的文件版本），
//   远端版本问微软 Edge Update 的接口（跟真正的 Edge 更新器同一个地址），
//   两者不一致就在托盘弹个气泡提醒。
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
            psi.WindowStyle = ProcessWindowStyle.Hidden;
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
            if (string.Equals(st.Notified, latest, StringComparison.OrdinalIgnoreCase)) return;

            Notify(work, root, latest, installed);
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

    static void Notify(string work, string root, string latest, string installed)
    {
        NotifyIcon icon = new NotifyIcon();
        try
        {
            icon.Icon = LoadIcon();
            icon.Text = "便携版 Edge";
            icon.Visible = true;
            icon.BalloonTipTitle = "Edge 有新版本 " + latest;
            icon.BalloonTipText = "当前 " + installed + "，点这个气泡到控制台更新（数据不受影响）。";
            icon.BalloonTipIcon = ToolTipIcon.Info;

            bool clicked = false;
            icon.BalloonTipClicked += delegate
            {
                clicked = true;
                try
                {
                    ProcessStartInfo psi = new ProcessStartInfo(Launcher.SelfExe, "-Gui");
                    psi.UseShellExecute = false;
                    psi.WorkingDirectory = Path.GetDirectoryName(Launcher.SelfExe);
                    Process.Start(psi);
                }
                catch { }
            };
            icon.ShowBalloonTip(15000);

            // 记下来，别同一个版本每次开机都弹
            State st = State.Load(work);
            st.Notified = latest;
            st.Save(work);

            // 气泡不点也要留它一会儿；点了或者 20 秒后自己退出
            for (int i = 0; i < 200 && !clicked; i++) System.Threading.Thread.Sleep(100);
        }
        catch { }
        finally
        {
            try { icon.Visible = false; icon.Dispose(); } catch { }
        }
    }

    static Icon LoadIcon()
    {
        try
        {
            return Icon.ExtractAssociatedIcon(Launcher.SelfExe);
        }
        catch { return SystemIcons.Application; }
    }

    // ---------------------------------------------------------------- 状态文件

    // PortableEdge\update.state：几行 key=value，读它就是一次文件读取
    class State
    {
        public DateTime LastCheck = DateTime.MinValue;
        public string Latest = "";
        public string Installed = "";
        public string Notified = "";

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