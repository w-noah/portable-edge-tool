using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32;

// 浏览器入口 + 任务栏整理
//
// 参考 MyChrome(MyBrowser.exe) 的做法：系统里所有入口（快捷方式、.url、协议关联、
// 默认浏览器）都指到本 exe，由本 exe 再去拉起 App\msedge.exe。这样"入口"只有一个，
// 不会出现"有的地方开系统 Edge、有的地方开便携版"的分裂。
//
// 顺带做两件 MyChrome 也做的事：
//   1. 读窗口真实的 AppUserModelID，给它在 HKCU\Software\Classes\AppUserModelId 下写一个
//      固定显示名（默认 "Microsoft Edge"），任务栏/跳转列表就不会一会儿 Edge
//      一会儿 "Microsoft Edge Internal"。
//   2. 把任务栏上指向 msedge.exe 的固定项改指向本 exe，并写上同一个 AUMID，
//      窗口才会和固定项合成一个按钮。
static class BrowserEntry
{
    public const string OwnAumid = "PortableEdge.Browser";

    // ------------------------------------------------------------ 启动

    public static int Launch(string root, string[] args)
    {
        string msedge = Launcher.AppExe(root);
        if (msedge == null) return -1;
        string appDir = Path.GetDirectoryName(msedge);
        string dataDir = Path.Combine(root, "Data");
        string cacheDir = Path.Combine(root, "Cache");

        bool cold = !IsRunning(appDir);

        StringBuilder sb = new StringBuilder();
        sb.Append("--user-data-dir=\"").Append(dataDir).Append("\" ");
        sb.Append("--disk-cache-dir=\"").Append(cacheDir).Append("\" ");
        sb.Append("--profile-directory=Default --no-first-run --no-default-browser-check");
        // 关掉 Edge 的渲染进程 AppContainer 沙箱：它不允许加载注入的 Chrome++（1.21.0 起注入名 lz32.dll，旧版 version-<arch>.dll），
        // 否则渲染进程起不来，页面直接报 STATUS_ACCESS_DENIED（换过数据目录的 profile 更容易触发）
        sb.Append(" --disable-features=WinSboxNoFakeGdiInit,RendererAppContainer");
        foreach (string a in args)
        {
            if (a == null) continue;
            sb.Append(' ');
            sb.Append(a.Length > 0 && a.IndexOf(' ') < 0 ? a : "\"" + a.Replace("\"", "") + "\"");
        }

        System.Diagnostics.ProcessStartInfo psi =
            new System.Diagnostics.ProcessStartInfo(msedge, sb.ToString());
        psi.UseShellExecute = false;
        psi.WorkingDirectory = appDir;

        System.Diagnostics.Process p;
        try { p = System.Diagnostics.Process.Start(psi); }
        catch { return -2; }

        // 只有冷启动（这次才真正开了个新会话）才去整理任务栏，热启动时窗口已经归位
        if (cold)
        {
            try { Taskbar.Fix(root, appDir); } catch { }
        }
        return 0;
    }

    static bool IsRunning(string appDir)
    {
        try
        {
            foreach (System.Diagnostics.Process p in System.Diagnostics.Process.GetProcessesByName("msedge"))
            {
                try
                {
                    string path = p.MainModule.FileName;
                    if (path != null && path.StartsWith(appDir, StringComparison.OrdinalIgnoreCase)) return true;
                }
                catch { }
            }
        }
        catch { }
        return false;
    }
}

// ------------------------------------------------------------ 任务栏

static class Taskbar
{
    delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")]
    static extern bool EnumWindows(EnumProc cb, IntPtr lParam);
    [DllImport("user32.dll")]
    static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")]
    static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int GetWindowTextLength(IntPtr hWnd);
    [DllImport("shell32.dll")]
    static extern int SHGetPropertyStoreForWindow(IntPtr hwnd, ref Guid iid, out IPropertyStore store);

    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    struct PropertyKey
    {
        public Guid fmtid;
        public uint pid;
        public PropertyKey(Guid g, uint p) { fmtid = g; pid = p; }
    }

    [StructLayout(LayoutKind.Explicit, Size = 24)]
    struct PropVariant
    {
        [FieldOffset(0)] public ushort vt;
        [FieldOffset(8)] public IntPtr ptr;
    }

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99")]
    interface IPropertyStore
    {
        uint GetCount();
        void GetAt(uint iProp, out PropertyKey pkey);
        void GetValue(ref PropertyKey key, out PropVariant pv);
        void SetValue(ref PropertyKey key, IntPtr pv);
        void Commit();
    }

    [DllImport("ole32.dll")]
    static extern int PropVariantClear(ref PropVariant pv);

    static readonly PropertyKey PKEY_AUMID =
        new PropertyKey(new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"), 5);

    public static void Fix(string root, string appDir)
    {
        string displayName = ReadIni(root, "Taskbar", "DisplayName");
        if (string.IsNullOrEmpty(displayName)) displayName = "Microsoft Edge";

        // Chrome++ 会给窗口设一个自带哈希的 AUMID（ChromePlusNext.xxxx），系统里没登记显示名，
        // 任务栏就会退回 Edge 内部的品牌串（"Microsoft Edge Internal"）。这里给它登记名字。
        string aumid = WaitForAumid(appDir, 15000);
        if (string.IsNullOrEmpty(aumid)) aumid = BrowserEntry.OwnAumid;

        string icon = Path.Combine(root, "Assets", "edge.ico");
        if (!File.Exists(icon)) icon = Launcher.SelfExe;

        RegisterAumid(aumid, displayName, icon);
        if (aumid != BrowserEntry.OwnAumid) RegisterAumid(BrowserEntry.OwnAumid, displayName, icon);
        RetargetPinned(root, aumid);
    }

    // 等到一个带 AUMID 的主窗口为止（启动瞬间那个窗口往往还没有 AUMID）。
    // 注意 Edge 会重新拉起自己，我们启动的那个 pid 未必是窗口的 pid，所以按安装目录认进程。
    static string WaitForAumid(string appDir, int timeoutMs)
    {
        int waited = 0;
        while (waited < timeoutMs)
        {
            string found = null;
            EnumWindows(delegate(IntPtr h, IntPtr l)
            {
                uint wp;
                GetWindowThreadProcessId(h, out wp);
                if (!IsWindowVisible(h) || GetWindowTextLength(h) <= 0) return true;
                string path = ProcessPath((int)wp);
                if (path == null || !path.StartsWith(appDir, StringComparison.OrdinalIgnoreCase)) return true;
                string id = GetAumid(h);
                if (!string.IsNullOrEmpty(id)) { found = id; return false; }
                return true;
            }, IntPtr.Zero);

            if (!string.IsNullOrEmpty(found)) return found;
            System.Threading.Thread.Sleep(400);
            waited += 400;
        }
        return null;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool QueryFullProcessImageName(IntPtr h, uint flags, StringBuilder name, ref uint size);

    static string ProcessPath(int pid)
    {
        IntPtr h = OpenProcess(0x1000, false, pid);
        if (h == IntPtr.Zero) return null;
        try
        {
            StringBuilder sb = new StringBuilder(1024);
            uint size = 1024;
            if (!QueryFullProcessImageName(h, 0, sb, ref size)) return null;
            return sb.ToString();
        }
        finally { CloseHandle(h); }
    }

    static string GetAumid(IntPtr hwnd)
    {
        try
        {
            Guid iid = new Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99");
            IPropertyStore store;
            if (SHGetPropertyStoreForWindow(hwnd, ref iid, out store) != 0 || store == null) return null;
            PropertyKey key = PKEY_AUMID;
            PropVariant pv;
            store.GetValue(ref key, out pv);
            if (pv.vt != 31 || pv.ptr == IntPtr.Zero) { try { PropVariantClear(ref pv); } catch { } return null; }
            string s = Marshal.PtrToStringUni(pv.ptr);
            PropVariantClear(ref pv);
            return string.IsNullOrEmpty(s) ? null : s;
        }
        catch { return null; }
    }

    // 给这个 AUMID 一个固定显示名：任务栏按钮、跳转列表标题都用它
    public static void RegisterAumid(string aumid, string displayName, string iconPath)
    {
        try
        {
            using (RegistryKey k = Registry.CurrentUser.CreateSubKey(@"Software\Classes\AppUserModelId\" + aumid))
            {
                if (k == null) return;
                k.SetValue("DisplayName", displayName, RegistryValueKind.String);
                if (!string.IsNullOrEmpty(iconPath))
                    k.SetValue("IconUri", iconPath, RegistryValueKind.String);
            }
        }
        catch { }
    }

    static void RetargetPinned(string root, string aumid)
    {
        string pinned = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
            @"Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar");
        if (!Directory.Exists(pinned)) return;

        string launcher = Launcher.SelfExe;

        // 只有"本 exe 就在安装目录里"时才有资格改固定项。
        // 否则用户从下载目录、U 盘、临时文件夹跑一个副本，会把固定项改成那个副本的路径，
        // 副本一删任务栏图标就废了（之前确实踩过）。
        if (!UnderRoot(launcher, root)) return;

        foreach (string lnk in Directory.GetFiles(pinned, "*.lnk"))
        {
            try
            {
                string target = ReadTarget(lnk);
                if (string.IsNullOrEmpty(target)) continue;
                if (!UnderRoot(target, root)) continue;

                // 目标已经指向入口、AUMID 也对，才什么都不用做。
                // 只比路径是不够的：Explorer 重启后固定项会重建，AUMID 可能丢，
                // 丢了就跟运行中的窗口对不上，任务栏会多出一个按钮。
                bool sameTarget = string.Equals(target, launcher, StringComparison.OrdinalIgnoreCase);
                bool sameAumid = string.Equals(Shortcut.ReadAumid(lnk), aumid, StringComparison.OrdinalIgnoreCase);
                if (sameTarget && sameAumid) continue;

                Shortcut.Write(lnk, launcher, "", root, launcher + ",0", aumid);
            }
            catch { }
        }
    }

    static bool UnderRoot(string path, string root)
    {
        try
        {
            string p = Path.GetFullPath(path).TrimEnd('\\');
            string r = Path.GetFullPath(root).TrimEnd('\\');
            return p.StartsWith(r + "\\", StringComparison.OrdinalIgnoreCase);
        }
        catch { return false; }
    }

    static string ReadTarget(string lnk)
    {
        try
        {
            Type t = Type.GetTypeFromProgID("WScript.Shell");
            object shell = Activator.CreateInstance(t);
            object sc = t.InvokeMember("CreateShortcut", System.Reflection.BindingFlags.InvokeMethod,
                null, shell, new object[] { lnk });
            object tp = sc.GetType().InvokeMember("TargetPath", System.Reflection.BindingFlags.GetProperty,
                null, sc, null);
            return tp as string;
        }
        catch { return null; }
    }

    static string ReadIni(string root, string section, string key)
    {
        try
        {
            string f = Path.Combine(root, "portableedge.ini");
            if (!File.Exists(f)) return null;
            foreach (string raw in File.ReadAllLines(f, Encoding.Default))
            {
                string line = raw.Trim();
                if (line.StartsWith("[") || line.IndexOf('=') < 0) continue;
                string k = line.Substring(0, line.IndexOf('=')).Trim();
                string v = line.Substring(line.IndexOf('=') + 1).Trim();
                if (string.Equals(k, key, StringComparison.OrdinalIgnoreCase)) return v;
            }
        }
        catch { }
        return null;
    }
}

// ------------------------------------------------------------ .lnk 写盘（含 AUMID）

static class Shortcut
{
    [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
    class CShellLink { }

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("000214F9-0000-0000-C000-000000000046")]
    interface IShellLinkW
    {
        void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszFile, int cch, IntPtr pfd, uint fFlags);
        void GetIDList(out IntPtr ppidl);
        void SetIDList(IntPtr pidl);
        void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszName, int cch);
        void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszDir, int cch);
        void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string pszDir);
        void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszArgs, int cch);
        void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string pszArgs);
        void GetHotkey(out short pwHotkey);
        void SetHotkey(short wHotkey);
        void GetShowCmd(out int piShowCmd);
        void SetShowCmd(int iShowCmd);
        void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszIconPath, int cch, out int piIcon);
        void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string pszIconPath, int iIcon);
        void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string pszPathRel, uint dwReserved);
        void Resolve(IntPtr hwnd, uint fFlags);
        void SetPath([MarshalAs(UnmanagedType.LPWStr)] string pszFile);
    }

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("0000010b-0000-0000-C000-000000000046")]
    interface IPersistFile
    {
        void GetClassID(out Guid pClassID);
        [PreserveSig] int IsDirty();
        void Load([MarshalAs(UnmanagedType.LPWStr)] string pszFileName, uint dwMode);
        void Save([MarshalAs(UnmanagedType.LPWStr)] string pszFileName, [MarshalAs(UnmanagedType.Bool)] bool fRemember);
        void SaveCompleted([MarshalAs(UnmanagedType.LPWStr)] string pszFileName);
        void GetCurFile([MarshalAs(UnmanagedType.LPWStr)] out string ppszFileName);
    }

    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    struct PropertyKey
    {
        public Guid fmtid;
        public uint pid;
    }

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99")]
    interface IPropertyStore
    {
        uint GetCount();
        void GetAt(uint iProp, out PropertyKey pkey);
        void GetValue(ref PropertyKey key, IntPtr pv);
        void SetValue(ref PropertyKey key, IntPtr pv);
        void Commit();
    }

    static readonly PropertyKey PKEY_AUMID =
        new PropertyKey { fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"), pid = 5 };

    [DllImport("ole32.dll")]
    static extern int PropVariantClear(IntPtr pvar);

    // 读固定项上现有的 AUMID；没有就返回空串
    public static string ReadAumid(string lnkPath)
    {
        IntPtr mem = IntPtr.Zero;
        object o = null;
        try
        {
            o = new CShellLink();
            ((IPersistFile)o).Load(lnkPath, 0);
            IPropertyStore store = o as IPropertyStore;
            if (store == null) return "";

            mem = Marshal.AllocCoTaskMem(32);
            for (int i = 0; i < 32; i++) Marshal.WriteByte(mem, i, 0);

            PropertyKey key = PKEY_AUMID;
            store.GetValue(ref key, mem);

            if (Marshal.ReadInt16(mem, 0) != 31) return "";   // VT_LPWSTR
            IntPtr str = Marshal.ReadIntPtr(mem, 8);
            string v = str == IntPtr.Zero ? "" : Marshal.PtrToStringUni(str);
            return v ?? "";
        }
        catch { return ""; }
        finally
        {
            if (mem != IntPtr.Zero)
            {
                try { PropVariantClear(mem); } catch { }
                Marshal.FreeCoTaskMem(mem);
            }
            if (o != null) try { Marshal.ReleaseComObject(o); } catch { }
        }
    }

    public static bool Write(string lnkPath, string target, string arguments,
                             string workingDir, string iconLocation, string aumid)
    {
        try
        {
            object o = new CShellLink();
            IShellLinkW link = (IShellLinkW)o;
            link.SetPath(target);
            link.SetArguments(arguments ?? "");
            if (!string.IsNullOrEmpty(workingDir)) link.SetWorkingDirectory(workingDir);
            if (!string.IsNullOrEmpty(iconLocation))
            {
                int comma = iconLocation.LastIndexOf(',');
                int idx = 0;
                string ico = iconLocation;
                if (comma > 0 && int.TryParse(iconLocation.Substring(comma + 1), out idx))
                    ico = iconLocation.Substring(0, comma);
                link.SetIconLocation(ico, idx);
            }

            if (!string.IsNullOrEmpty(aumid))
            {
                IPropertyStore store = o as IPropertyStore;
                if (store != null)
                {
                    IntPtr mem = Marshal.AllocCoTaskMem(24);
                    for (int i = 0; i < 24; i++) Marshal.WriteByte(mem, i, 0);
                    Marshal.WriteInt16(mem, 0, 31); // VT_LPWSTR
                    Marshal.WriteIntPtr(mem, 8, Marshal.StringToCoTaskMemUni(aumid));
                    PropertyKey key = PKEY_AUMID;
                    store.SetValue(ref key, mem);
                    store.Commit();
                }
            }

            ((IPersistFile)o).Save(lnkPath, true);
            Marshal.ReleaseComObject(o);
            return true;
        }
        catch { return false; }
    }
}