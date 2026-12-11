using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;
using System.Windows.Forms;

// 便携 Edge 控制台 —— 单文件版
// core.ps1 / EdgePortable.ps1 / EdgePortable-GUI.ps1 都作为内嵌资源编进本程序，
// 运行时就地释放到 %LOCALAPPDATA%\PortableEdgeTool 再调用，因此整个工具只有一个 exe。
// 本程序是 Windows 子系统程序，自身不创建控制台，双击不会闪黑框。
static class Launcher
{
    const string AppName = "PortableEdgeTool";
    const string Version = "1.1.1";

    [STAThread]
    static void Main(string[] args)
    {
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
            MessageBox.Show("释放脚本失败：" + ex.Message, "便携 Edge 控制台",
                MessageBoxButtons.OK, MessageBoxIcon.Error);
            return;
        }

        bool cli = args.Length > 0;
        string script = Path.Combine(work, cli ? "EdgePortable.ps1" : "EdgePortable-GUI.ps1");

        StringBuilder sb = new StringBuilder();
        sb.Append("-NoProfile -ExecutionPolicy Bypass ");
        if (!cli) sb.Append("-WindowStyle Hidden ");
        sb.Append("-File \"").Append(script).Append('"');
        for (int i = 0; i < args.Length; i++)
        {
            sb.Append(' ');
            sb.Append(args[i].IndexOf(' ') >= 0 ? "\"" + args[i] + "\"" : args[i]);
        }

        ProcessStartInfo psi = new ProcessStartInfo("powershell.exe", sb.ToString());
        psi.UseShellExecute = false;
        // 图形界面隐藏窗口；走命令行参数时保留控制台好看输出
        psi.CreateNoWindow = !cli;
        psi.WindowStyle = cli ? ProcessWindowStyle.Normal : ProcessWindowStyle.Hidden;
        psi.WorkingDirectory = work;

        try { Process.Start(psi); }
        catch (Exception ex)
        {
            MessageBox.Show("启动失败：" + ex.Message, "便携 Edge 控制台",
                MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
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