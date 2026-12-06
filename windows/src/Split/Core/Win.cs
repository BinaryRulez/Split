using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace SplitApp
{
    // ------------------------------------------------------------------------------------------
    // Fenêtres des autres apps
    // ------------------------------------------------------------------------------------------
    sealed class WinRef
    {
        public IntPtr Hwnd;
        public int Pid;
        public string Exe;        // chemin de l'exe, en minuscules (identifie l'app)
        public Rectangle Bounds;  // cadre visible
        public bool Minimized;
    }

    static class Win
    {
        static readonly int MyPid = Process.GetCurrentProcess().Id;
        static readonly Dictionary<int, string> exeCache = new Dictionary<int, string>();
        static readonly Dictionary<string, string> nameCache = new Dictionary<string, string>();
        static readonly Dictionary<string, Bitmap> exeIconCache = new Dictionary<string, Bitmap>();
        static readonly Dictionary<IntPtr, Bitmap> winIconCache = new Dictionary<IntPtr, Bitmap>();

        static readonly HashSet<string> ShellClasses = new HashSet<string>
        {
            "Progman", "WorkerW", "Shell_TrayWnd", "Shell_SecondaryTrayWnd", "Windows.UI.Core.CoreWindow",
            "NotifyIconOverflowWindow", "TopLevelWindowForOverflowXamlIsland", "XamlExplorerHostIslandWindow"
        };

        public static bool Alive(IntPtr h) { return h != IntPtr.Zero && Native.IsWindow(h); }
        public static bool IsMinimized(IntPtr h) { return Native.IsIconic(h); }
        public static bool IsMaximized(IntPtr h) { return Native.IsZoomed(h); }

        public static string ClassName(IntPtr h)
        {
            StringBuilder sb = new StringBuilder(256);
            Native.GetClassName(h, sb, sb.Capacity);
            return sb.ToString();
        }

        public static string Title(IntPtr h)
        {
            int n = Native.GetWindowTextLength(h);
            if (n <= 0) return "";
            StringBuilder sb = new StringBuilder(n + 1);
            Native.GetWindowText(h, sb, sb.Capacity);
            return sb.ToString();
        }

        public static int Pid(IntPtr h)
        {
            uint pid;
            Native.GetWindowThreadProcessId(h, out pid);
            return (int)pid;
        }

        public static bool IsCloaked(IntPtr h)
        {
            int v;
            return Native.DwmGetWindowAttribute(h, Native.DWMWA_CLOAKED, out v, 4) == 0 && v != 0;
        }

        public static string ExePath(int pid)
        {
            string s;
            if (exeCache.TryGetValue(pid, out s)) return s;
            s = "";
            IntPtr hp = Native.OpenProcess(0x1000 /* QUERY_LIMITED_INFORMATION */, false, (uint)pid);
            if (hp != IntPtr.Zero)
            {
                StringBuilder sb = new StringBuilder(1024);
                int size = sb.Capacity;
                if (Native.QueryFullProcessImageName(hp, 0, sb, ref size)) s = sb.ToString().ToLowerInvariant();
                Native.CloseHandle(hp);
            }
            if (s.Length == 0) s = "pid:" + pid;
            exeCache[pid] = s;
            return s;
        }

        /// <summary>Nom lisible de l'app (« Firefox », « Explorateur Windows »…).</summary>
        public static string AppName(string exe)
        {
            if (string.IsNullOrEmpty(exe)) return "App";
            string s;
            if (nameCache.TryGetValue(exe, out s)) return s;
            s = Path.GetFileNameWithoutExtension(exe);
            try
            {
                if (File.Exists(exe))
                {
                    FileVersionInfo v = FileVersionInfo.GetVersionInfo(exe);
                    if (!string.IsNullOrEmpty(v.FileDescription) && v.FileDescription.Trim().Length > 1) s = v.FileDescription.Trim();
                    else if (!string.IsNullOrEmpty(v.ProductName)) s = v.ProductName.Trim();
                }
            }
            catch (Exception) { }
            if (s.Length > 0) s = char.ToUpper(s[0]) + s.Substring(1);
            nameCache[exe] = s;
            return s;
        }

        /// <summary>Une vraie fenêtre d'app (pas une bulle, un menu, la barre des tâches, une fenêtre d'un autre bureau…).</summary>
        public static bool IsAppWindow(IntPtr h, bool allowMinimized)
        {
            if (!Native.IsWindowVisible(h)) return false;
            bool min = Native.IsIconic(h);
            if (min && !allowMinimized) return false;
            int st = Native.GetWindowLong(h, Native.GWL_STYLE), ex = Native.GetWindowLong(h, Native.GWL_EXSTYLE);
            if ((st & Native.WS_CHILD) != 0) return false;
            if ((ex & Native.WS_EX_TOOLWINDOW) != 0 || (ex & Native.WS_EX_NOACTIVATE) != 0) return false;
            if (Native.GetWindow(h, Native.GW_OWNER) != IntPtr.Zero && (ex & Native.WS_EX_APPWINDOW) == 0) return false;
            if (Native.GetWindowTextLength(h) == 0) return false;
            if (IsCloaked(h)) return false;   // autre bureau virtuel, app UWP en veille…
            if (ShellClasses.Contains(ClassName(h))) return false;
            if (Pid(h) == MyPid) return false;
            if (!min)
            {
                Rectangle r = Frame(h);
                if (r.Width < 120 || r.Height < 90) return false;
            }
            return true;
        }

        static List<WinRef> Enum(bool withMinimized)
        {
            List<WinRef> list = new List<WinRef>();
            Native.EnumWindows(delegate (IntPtr h, IntPtr l)
            {
                if (IsAppWindow(h, withMinimized))
                {
                    WinRef w = new WinRef();
                    w.Hwnd = h; w.Pid = Pid(h); w.Exe = ExePath(w.Pid); w.Minimized = Native.IsIconic(h);
                    w.Bounds = w.Minimized ? Rectangle.Empty : Frame(h);
                    list.Add(w);
                }
                return true;
            }, IntPtr.Zero);
            return list;
        }

        /// <summary>Fenêtres à l'écran, de la plus récente (devant) à la plus ancienne.</summary>
        public static List<WinRef> Ordered() { return Enum(false); }

        /// <summary>Toutes les fenêtres du bureau actuel, réduites comprises.</summary>
        public static List<WinRef> AllWithMinimized() { return Enum(true); }

        /// <summary>Cadre visible de la fenêtre (sans les bordures invisibles de Windows 10 / 11).</summary>
        public static Rectangle Frame(IntPtr h)
        {
            Native.RECT r;
            if (Native.DwmGetWindowAttribute(h, Native.DWMWA_EXTENDED_FRAME_BOUNDS, out r, Marshal.SizeOf(typeof(Native.RECT))) == 0)
                return r.ToRectangle();
            Native.GetWindowRect(h, out r);
            return r.ToRectangle();
        }

        /// <summary>Place la fenêtre pour que sa partie visible occupe exactement `target`.</summary>
        public static void SetFrame(IntPtr h, Rectangle target)
        {
            if (!Alive(h)) return;
            if (Native.IsIconic(h) || Native.IsZoomed(h)) Native.ShowWindow(h, Native.SW_RESTORE);
            Native.RECT wr;
            Native.GetWindowRect(h, out wr);
            Rectangle vis = Frame(h);
            int l = Math.Max(0, vis.Left - wr.Left), t = Math.Max(0, vis.Top - wr.Top);
            int r = Math.Max(0, wr.Right - vis.Right), b = Math.Max(0, wr.Bottom - vis.Bottom);
            Native.SetWindowPos(h, IntPtr.Zero, target.X - l, target.Y - t, target.Width + l + r, target.Height + t + b,
                                Native.SWP_NOZORDER | Native.SWP_NOACTIVATE | Native.SWP_NOOWNERZORDER);
        }

        /// <summary>Passe la fenêtre devant les autres, sans l'activer.</summary>
        public static void Raise(IntPtr h)
        {
            if (!Alive(h)) return;
            Native.SetWindowPos(h, IntPtr.Zero /* HWND_TOP */, 0, 0, 0, 0, Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);
        }

        /// <summary>Met la fenêtre au premier plan et lui donne le clavier.</summary>
        public static void Activate(IntPtr h)
        {
            if (!Alive(h)) return;
            if (Native.IsIconic(h)) Native.ShowWindow(h, Native.SW_RESTORE);
            IntPtr fg = Native.GetForegroundWindow();
            uint dummy;
            uint fgThread = Native.GetWindowThreadProcessId(fg, out dummy);
            uint me = Native.GetCurrentThreadId();
            bool attached = fgThread != 0 && fgThread != me && Native.AttachThreadInput(me, fgThread, true);
            Native.BringWindowToTop(h);
            Native.SetForegroundWindow(h);
            if (attached) Native.AttachThreadInput(me, fgThread, false);
        }

        public static void Minimize(IntPtr h) { if (Alive(h)) Native.ShowWindow(h, Native.SW_SHOWMINNOACTIVE); }
        public static void Maximize(IntPtr h) { if (Alive(h)) Native.ShowWindow(h, Native.SW_MAXIMIZE); }
        public static void Unminimize(IntPtr h) { if (Alive(h) && Native.IsIconic(h)) Native.ShowWindow(h, Native.SW_RESTORE); }

        /// <summary>Plein écran (vidéo, jeu, F11…) : la fenêtre couvre tout son écran, barre des tâches comprise.</summary>
        public static bool IsFullScreen(IntPtr h)
        {
            if (!Alive(h) || Native.IsZoomed(h) || Native.IsIconic(h)) return false;
            string cls = ClassName(h);
            if (ShellClasses.Contains(cls)) return false;
            Rectangle r = Frame(h);
            Rectangle m = Screen.FromRectangle(r).Bounds;
            return r.Left <= m.Left && r.Top <= m.Top && r.Right >= m.Right && r.Bottom >= m.Bottom;
        }

        /// <summary>Fenêtre agrandie (bouton « Agrandir », double-clic sur la barre de titre) ou qui remplit tout l'écran.</summary>
        public static bool LooksMaximized(IntPtr h, Rectangle cur)
        {
            if (Native.IsZoomed(h)) return true;
            Rectangle wa = Screen.FromRectangle(cur).WorkingArea, b = Screen.FromRectangle(cur).Bounds;
            return (cur.Width >= wa.Width - 4 && cur.Height >= wa.Height - 4) || (cur.Width >= b.Width - 4 && cur.Height >= b.Height - 4);
        }

        public static Rectangle WorkArea(Rectangle near)
        {
            return Screen.FromRectangle(near).WorkingArea;
        }

        // ---- Icônes ----

        public static Bitmap ExeIcon(string exe)
        {
            Bitmap b;
            if (exe == null) exe = "";
            if (exeIconCache.TryGetValue(exe, out b)) return b;
            b = null;
            try
            {
                if (File.Exists(exe))
                    using (Icon ic = Icon.ExtractAssociatedIcon(exe)) if (ic != null) b = ic.ToBitmap();
            }
            catch (Exception) { }
            if (b == null) b = SystemIcons.Application.ToBitmap();
            exeIconCache[exe] = b;
            return b;
        }

        /// <summary>Icône de la fenêtre (celle de sa barre de titre), sinon celle de son app.</summary>
        public static Bitmap WindowIcon(IntPtr h)
        {
            Bitmap b;
            if (winIconCache.TryGetValue(h, out b)) return b;
            b = null;
            try
            {
                IntPtr hi = IntPtr.Zero, res;
                if (Native.SendMessageTimeout(h, 0x7F /* WM_GETICON */, new IntPtr(1) /* ICON_BIG */, IntPtr.Zero, 0x2, 100, out res) != IntPtr.Zero)
                    hi = res;
                if (hi == IntPtr.Zero) hi = Native.ClassIcon(h);
                if (hi != IntPtr.Zero)
                    using (Icon ic = Icon.FromHandle(hi)) b = new Bitmap(ic.ToBitmap());
            }
            catch (Exception) { b = null; }
            if (b == null || b.Width < 24) b = ExeIcon(ExePath(Pid(h)));   // petite icône floue : on prend celle de l'exe
            if (winIconCache.Count > 200) winIconCache.Clear();
            winIconCache[h] = b;
            return b;
        }
    }
}
