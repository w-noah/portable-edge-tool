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
// 运行时就地释放到 %LOCALAPPDATA%\PortableEdgeTool 再调用，因此整个工具只有一个 exe。
// 本程序是 Windows 子系统程序，自身不创建控制台，双击不会闪黑框。
static class Launcher
{
    const string AppName = "PortableEdgeTool";
    const string Version = "1.3.2";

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
                // 换了新版本 exe 时，顺手把内嵌脚本刷到同一个版本，
                // 免得用户只点浏览器入口、从不开界面，脚本一直是旧的。
                if (ScriptsStale()) TryRefreshScripts();

                int rc = BrowserEntry.Launch(root, args);
                if (rc == 0) return;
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
            work = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), AppName);
            Directory.CreateDirectory(work);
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
        for (int i = 0; i < args.Length; i++)
        {
            sb.Append(' ');
            sb.Append(args[i].IndexOf(' ') >= 0 ? "\"" + args[i] + "\"" : args[i]);
        }

        ProcessStartInfo psi = new ProcessStartInfo("powershell.exe", sb.ToString());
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
            string f = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                AppName, "last-root.txt");
            if (!File.Exists(f)) return null;
            string v = File.ReadAllText(f).Trim();
            return v.Length > 0 ? v : null;
        }
        catch { return null; }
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

    // %LOCALAPPDATA%\PortableEdgeTool 里的脚本版本跟本 exe 不一致（或版本号文件缺失）
    static bool ScriptsStale()
    {
        try
        {
            string work = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), AppName);
            if (!Directory.Exists(work)) return false;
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
            string work = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), AppName);
            ExtractResources(work);
        }
        catch { }
    }

    static void ExtractResources(string work)
    {
        string[] names = { "core.ps1", "EdgePortable.ps1", "EdgePortable-GUI.ps1" };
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