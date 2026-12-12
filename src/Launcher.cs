using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;
using System.Windows.Forms;

// 便携 Edge —— 单文件版，同时充当"浏览器入口"
//
// 参考 MyChrome(MyBrowser.exe) 的结构：系统里所有入口都指向本 exe，
// 由本 exe 拉起 App\msedge.exe，所以不会再出现"不同地方开出来的不是同一个浏览器"。
//
//   PortableEdge.exe                 打开浏览器（或第一次运行时打开界面）
//   PortableEdge.exe <网址/文件>     用便携版 Edge 打开，注册为默认浏览器后系统就调这个
//   PortableEdge.exe -Gui            打开图形界面
//   PortableEdge.exe -ChromePlusOnly 等  转给命令行脚本
//
// core.ps1 / EdgePortable.ps1 / EdgePortable-GUI.ps1 作为内嵌资源编进本程序，
// 运行时就地释放到 exe 同级的 PortableEdge 文件夹再调用，因此整个工具只有一个 exe。
// （那个文件夹不可写时才退回 %LOCALAPPDATA%\PortableEdgeTool，装进 Program Files 也不会坏。）
// 本程序是 Windows 子系统程序，自身不创建控制台，双击不会闪黑框。
static class Launcher
{
    const string AppName = "PortableEdgeTool";   // 旧版本放脚本的目录名，现在只用于迁移
    const string WorkFolderName = "PortableEdge"; // 脚本目录：跟 exe 同级
    const string Version = "1.9.4";

    // 这些是本工具自己的开关；第一个参数命中就按"管理命令"处理，其余一律当浏览器参数
    static readonly string[] ToolSwitches = {
        "-channel", "-arch", "-root", "-edgeonly", "-chromeplusonly", "-force",
        "-replacechromeplusdll", "-edgepatchrepo", "-openurlnewtab", "-openbookmarknewtab",
        "-newtabdisable", "-newtabdisablename", "-ghmirror", "-register", "-unregister",
        "-launch", "-help", "-h", "-?", "-gui", "-set", "--gui", "--settings"
    };

    public static string SelfExe
    {
        get { return Application.ExecutablePath; }
    }

    // 通知（toast）用的身份：需要开始菜单里有个带这个 AUMID 的快捷方式
    public const string ToastAumid = "WNoah.PortableEdge";

    // 通知里点按钮会走协议激活：portableedge:update?action=yes|no|later|open
    const string ToastProtocol = "portableedge";

    // 用绝对路径找 powershell：PATH 被裁过（比如从精简过的环境里启动）时
    // 直接写 "powershell.exe" 会找不到文件，界面和更新就都起不来。
    public static string PowerShellExe
    {
        get
        {
            try
            {
                string p = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows),
                    "System32", "WindowsPowerShell", "v1.0", "powershell.exe");
                if (File.Exists(p)) return p;
            }
            catch { }
            return "powershell.exe";
        }
    }

    // 安装目录里的浏览器可执行文件；App/APP 大小写都可能（Windows 不区分，Linux 备份不区分不了）
    public static string AppExe(string root)
    {
        if (string.IsNullOrEmpty(root)) return null;
        foreach (string sub in new string[] { "APP", "App", "app" })
        {
            string p = Path.Combine(root, sub, "msedge.exe");
            if (File.Exists(p)) return p;
        }
        return null;
    }

    [STAThread]
    static void Main(string[] args)
    {
        string exeDir = Path.GetDirectoryName(Application.ExecutablePath);

        string first = args.Length > 0 ? (args[0] ?? "").ToLowerInvariant() : "";

        // 通知里的按钮被点了：系统按协议把 portableedge:update?action=... 丢回来
        if (first == "--toast")
        {
            UpdateCheck.HandleToast(args.Length > 1 ? args[1] : "");
            return;
        }

        // 新版本检测的隐藏子进程：查完就自己退出，不碰浏览器、不碰界面
        if (first == "-checkupdate")
        {
            UpdateCheck.Run(args.Length > 1 ? args[1] : "");
            return;
        }
        bool gui = first == "-gui" || first == "--gui" || first == "-set" || first == "--settings";
        bool cli = !gui && args.Length > 0 && Array.IndexOf(ToolSwitches, first) >= 0;

        if (!gui && !cli)
        {
            string root = ResolveRoot(exeDir);
            if (root == null)
            {
                // 还没装 Edge：直接开界面，让用户先部署
                gui = true;
            }
            else
            {
                // 通知的按钮要靠协议激活才能回到本程序，注册一次就够了（值不对才写）
                EnsureProtocol();

                // 换了新版本 exe 时，顺手把内嵌脚本刷到同一个版本，
                // 免得用户只点浏览器入口、从不开界面，脚本一直是旧的。
                if (ScriptsStale()) TryRefreshScripts();

                int rc = BrowserEntry.Launch(root, args);
                if (rc == 0)
                {
                    // 浏览器已经起来了，这里的动作只读一个小文件；到点了才起隐藏子进程去查
                    UpdateCheck.MaybeSchedule(root);
                    return;
                }
                if (rc == -1) { gui = true; } // 目录里没有 msedge.exe，退回界面
                else
                {
                    MessageBox.Show("启动 Edge 失败，可能是安装目录被移动或浏览器文件缺失。\n请打开界面重新部署。",
                        "便携版 Edge", MessageBoxButtons.OK, MessageBoxIcon.Error);
                    return;
                }
            }
        }

        string work;
        try
        {
            work = WorkDir();
            if (work == null) throw new Exception("exe 同级目录与 %LOCALAPPDATA% 都写不进去");
            ExtractResources(work);
        }
        catch (Exception ex)
        {
            MessageBox.Show("释放脚本失败：" + ex.Message, "便携版 Edge",
                MessageBoxButtons.OK, MessageBoxIcon.Error);
            return;
        }

        string script = Path.Combine(work, gui ? "EdgePortable-GUI.ps1" : "EdgePortable.ps1");

        StringBuilder sb = new StringBuilder();
        sb.Append("-NoProfile -ExecutionPolicy Bypass ");
        if (gui) sb.Append("-WindowStyle Hidden ");
        sb.Append("-File \"").Append(script).Append('"');
        // 界面脚本自己就是界面，-Gui 这个开关不用往里传
        // （传了会变成它不认识的命名参数，PowerShell 直接报参数绑定失败）
        for (int i = gui ? 1 : 0; i < args.Length; i++)
        {
            sb.Append(' ');
            sb.Append(args[i].IndexOf(' ') >= 0 ? "\"" + args[i] + "\"" : args[i]);
        }

        ProcessStartInfo psi = new ProcessStartInfo(PowerShellExe, sb.ToString());
        psi.UseShellExecute = false;
        // 图形界面隐藏窗口；走命令行参数时保留控制台好看输出
        psi.CreateNoWindow = gui;
        psi.WindowStyle = cli ? ProcessWindowStyle.Normal : ProcessWindowStyle.Hidden;
        psi.WorkingDirectory = work;

        try { Process.Start(psi); }
        catch (Exception ex)
        {
            MessageBox.Show("启动失败：" + ex.Message, "便携版 Edge",
                MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
    }

    // ---------------------------------------------------------------- 安装目录

    static string ResolveRoot(string exeDir)
    {
        string[] candidates = new string[] {
            exeDir,
            ReadLastRoot(),
            ReadRegisteredRoot()
        };
        foreach (string c in candidates)
        {
            if (string.IsNullOrEmpty(c)) continue;
            if (AppExe(c) != null) return c;
        }
        return null;
    }

    static string ReadLastRoot()
    {
        try
        {
            string work = WorkDir();
            foreach (string f in new string[] {
                work == null ? null : Path.Combine(work, "last-root.txt"),
                Path.Combine(LegacyWorkDir(), "last-root.txt") })
            {
                if (string.IsNullOrEmpty(f) || !File.Exists(f)) continue;
                string v = File.ReadAllText(f).Trim();
                if (v.Length > 0) return v;
            }
        }
        catch { }
        return null;
    }

    // ---------------------------------------------------------------- 脚本目录

    static string workDir;

    // 只打听到脚本目录在哪，不创建、不试写 —— 给启动路径上的轻量判断用
    public static string WorkDirPeek()
    {
        try
        {
            string dir = Path.Combine(Path.GetDirectoryName(SelfExe), WorkFolderName);
            if (Directory.Exists(dir)) return dir;
        }
        catch { }
        try
        {
            string legacy = LegacyWorkDir();
            if (Directory.Exists(legacy)) return legacy;
        }
        catch { }
        return null;
    }

    static string LegacyWorkDir()
    {
        return Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), AppName);
    }

    // 优先 exe 同级的 PortableEdge 文件夹（用户一眼能找到）；
    // 那儿不可写（比如装在 Program Files 下、没有管理员权限）才退回 %LOCALAPPDATA%，保证一定能跑。
    static string WorkDir()
    {
        if (workDir != null) return workDir;
        try
        {
            string dir = Path.Combine(Path.GetDirectoryName(SelfExe), WorkFolderName);
            Directory.CreateDirectory(dir);
            string probe = Path.Combine(dir, ".writable");
            File.WriteAllText(probe, "ok");
            File.Delete(probe);
            workDir = dir;
        }
        catch { }
        if (workDir == null)
        {
            try
            {
                string dir = LegacyWorkDir();
                Directory.CreateDirectory(dir);
                workDir = dir;
            }
            catch { }
        }
        if (workDir != null) MigrateLastRoot(workDir);
        return workDir;
    }

    // 老版本把 last-root.txt 放在 %LOCALAPPDATA%\PortableEdgeTool，换到新目录时搬过来，
    // 免得升级后忘了上次装在哪、又往别处装一份
    static void MigrateLastRoot(string dir)
    {
        try
        {
            string target = Path.Combine(dir, "last-root.txt");
            if (File.Exists(target)) return;
            string legacy = Path.Combine(LegacyWorkDir(), "last-root.txt");
            if (!File.Exists(legacy)) return;
            string v = File.ReadAllText(legacy);
            if (string.IsNullOrWhiteSpace(v)) return;
            File.WriteAllText(target, v);
        }
        catch { }
    }

    static string ReadRegisteredRoot()
    {
        try
        {
            using (Microsoft.Win32.RegistryKey k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(
                @"Software\Clients\StartMenuInternet\PortableEdge\shell\open\command"))
            {
                if (k == null) return null;
                string cmd = k.GetValue(null) as string;
                if (string.IsNullOrEmpty(cmd)) return null;
                int a = cmd.IndexOf('"');
                int b = cmd.IndexOf('"', a + 1);
                string exe;
                if (a >= 0 && b > a) exe = cmd.Substring(a + 1, b - a - 1);
                else exe = cmd.Split(' ')[0];
                string dir = Path.GetDirectoryName(exe);
                if (string.IsNullOrEmpty(dir)) return null;
                // 注册的是本 exe（在根目录）→ 根目录就是它；注册的是 msedge.exe（旧版）→ 往上两级
                if (Path.GetFileName(exe).ToLowerInvariant() == "msedge.exe") dir = Path.GetDirectoryName(dir);
                return dir;
            }
        }
        catch { return null; }
    }

    // 脚本目录里的版本号跟本 exe 不一致（或版本号文件缺失）
    static bool ScriptsStale()
    {
        try
        {
            string work = WorkDir();
            if (work == null || !Directory.Exists(work)) return false;
            string vf = Path.Combine(work, "version.txt");
            if (!File.Exists(vf)) return true;
            return File.ReadAllText(vf).Trim() != Version;
        }
        catch { return false; }
    }

    // 刷新失败不影响启动，静默处理
    static void TryRefreshScripts()
    {
        try
        {
            string work = WorkDir();
            if (work != null) ExtractResources(work);
        }
        catch { }
    }

    // 通知按钮的回调协议：HKCU 下登记，不需要管理员
    static void EnsureProtocol()
    {
        try
        {
            string cmd = "\"" + SelfExe + "\" --toast \"%1\"";
            string baseKey = @"Software\Classes\" + ToastProtocol;
            bool ok = false;
            using (Microsoft.Win32.RegistryKey k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(
                baseKey + @"\shell\open\command"))
            {
                if (k != null && (k.GetValue(null) as string) == cmd) ok = true;
            }
            if (ok) return;
            using (Microsoft.Win32.RegistryKey k = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(baseKey))
            {
                k.SetValue(null, "URL:Portable Edge Update");
                k.SetValue("URL Protocol", "");
            }
            using (Microsoft.Win32.RegistryKey k = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(
                baseKey + @"\shell\open\command"))
            {
                k.SetValue(null, cmd);
            }
        }
        catch { }
    }

    // 把内嵌脚本刷到磁盘（通知脚本单独用得到，所以公开）
    public static void EnsureScripts()
    {
        try
        {
            string work = WorkDir();
            if (work != null) ExtractResources(work);
        }
        catch { }
    }

    static void ExtractResources(string work)
    {
        string[] names = { "core.ps1", "EdgePortable.ps1", "EdgePortable-GUI.ps1", "toast.ps1" };
        Assembly asm = Assembly.GetExecutingAssembly();

        foreach (string name in names)
        {
            using (Stream s = asm.GetManifestResourceStream(name))
            {
                if (s == null) continue;
                using (MemoryStream ms = new MemoryStream())
                {
                    s.CopyTo(ms);
                    byte[] data = ms.ToArray();
                    string target = Path.Combine(work, name);
                    if (File.Exists(target) && SameFile(target, data)) continue;
                    File.WriteAllBytes(target, data);
                }
            }
        }
        File.WriteAllText(Path.Combine(work, "version.txt"), Version);
    }

    static bool SameFile(string path, byte[] data)
    {
        try
        {
            FileInfo fi = new FileInfo(path);
            if (fi.Length != data.Length) return false;
            byte[] cur = File.ReadAllBytes(path);
            for (int i = 0; i < cur.Length; i++) if (cur[i] != data[i]) return false;
            return true;
        }
        catch { return false; }
    }
}