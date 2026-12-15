using System;
using System.Drawing;
using System.Linq;
using System.Net;
using System.Threading;
using System.Windows.Forms;

namespace SplitApp
{
    /// <summary>
    /// Entry point.
    ///   (no argument)   from anywhere but the install folder: install / update, then start
    ///                   from the install folder: run in the notification area
    ///   --install       install or update, then start the installed copy (--no-launch to skip, --quiet: no dialogs)
    ///   --register      run by the installer on the installed copy: autostart, Start menu, Installed apps
    ///   --uninstall     remove Split (--quiet: no dialogs)
    ///   --selftest      internal checks, exit code 0 when everything is fine (CI)
    /// </summary>
    internal static class Program
    {
        [STAThread]
        private static int Main(string[] args)
        {
            var a = args.Select(x => x.Trim().ToLowerInvariant()).ToArray();
            bool Has(string flag) => a.Contains(flag);
            var quiet = Has("--quiet");

            ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
            Prefs.P.Load();
            L.Apply(Prefs.P.Language);
            Native.EnableDpiAwareness();
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);

            try
            {
                if (Has("--selftest")) return SelfTest();
                if (Has("--uninstall")) return Installer.Uninstall(quiet);
                if (Has("--register")) return Installer.Register(quiet);
                if (Has("--install") || !AppInfo.IsRunningInstalled) return Installer.Install(quiet, !Has("--no-launch"));
                return RunTray(Has("--first-run"), Has("--updated"));
            }
            catch (Exception ex)
            {
                Log.Error("Fatal", ex);
                if (!quiet) MessageBox.Show(ex.ToString(), AppInfo.Name, MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 1;
            }
        }

        private static int RunTray(bool firstRun, bool updated)
        {
            using (var mutex = new Mutex(true, Instance.MutexName, out var createdNew))
            {
                if (!createdNew) return 0; // already running

                Application.ThreadException += (s, e) => Log.Error("UI", e.Exception);
                AppDomain.CurrentDomain.UnhandledException += (s, e) => Log.Write("Unhandled: " + e.ExceptionObject);
                SynchronizationContext.SetSynchronizationContext(new WindowsFormsSynchronizationContext());
                using (var app = new TrayApp(firstRun, updated))
                    Application.Run(app);
                mutex.ReleaseMutex();
            }
            return 0;
        }

        /// <summary>Checks run by CI on a Windows runner. Settings go to a scratch folder (SPLIT_SETTINGS_DIR).</summary>
        private static int SelfTest()
        {
            var errors = 0;
            void Check(bool ok, string what)
            {
                Console.WriteLine((ok ? "ok    " : "FAIL  ") + what);
                if (ok) return;
                errors++;
                Log.Write("SELFTEST FAILED: " + what);
            }

            Prefs.ReadOnly = true;
            Check(AppInfo.Version.Major >= 1, "assembly version is set from VERSION");
            using (var icon = AppIcon.Load(new Size(16, 16))) Check(icon.Width == 16, "16 px icon is embedded");

            // Layouts: every pane inside the area, panes don't overlap, the whole area is used.
            var area = new Rectangle(0, 0, 1920, 1040);
            foreach (var c in LayoutChoice.All)
            {
                c.ApplyToPrefs();
                var rects = Layouts.Rects(c.Count, area, 0);
                Check(rects.Length == c.Count, c.Title + ": " + c.Count + " panes");
                Check(rects.All(r => area.Contains(r)), c.Title + ": panes inside the screen");
                var overlap = false;
                for (var i = 0; i < rects.Length; i++)
                    for (var j = i + 1; j < rects.Length; j++)
                        overlap |= rects[i].IntersectsWith(rects[j]);
                Check(!overlap, c.Title + ": panes don't overlap");
                var used = rects.Sum(r => (long)r.Width * r.Height);
                Check(Math.Abs(used - (long)area.Width * area.Height) < area.Width * 4, c.Title + ": the whole screen is used");
            }

            // Templates survive a save / load round trip.
            var t = new Template { Name = "Test", Count = 3, Layout3 = "columns", Gap = 12, RatioA = 0.4, RatioB = 0.3 };
            t.Slots[0] = @"c:\apps\editor.exe#1234";
            var back = Template.Decode(t.Encode());
            Check(back != null && back.Name == "Test" && back.Count == 3 && back.Layout3 == "columns" && back.Gap == 12
                  && Math.Abs(back.RatioA - 0.4) < 1e-9 && back.Slots[0] == t.Slots[0], "template encode / decode");
            var sc = new SlotChoice(t.Slots[0]);
            Check(sc.App == @"c:\apps\editor.exe" && sc.Hwnd == new IntPtr(1234), "slot choice with a precise window");

            // Each virtual desktop keeps its own layout; a new desktop starts from a copy of the current one.
            var p = Prefs.P;
            p.PerDesktop = true; p.Desk = "a";
            p.Count = 3; p.Layout3 = "columns"; p.Gap = 4; p.Slots[1] = @"c:\apps\mail.exe"; p.RatioTable["3c"] = new[] { 0.5, 0.25 };
            p.SwitchDesk("b");
            Check(p.Count == 3 && p.Slots[1] == @"c:\apps\mail.exe", "new desktop starts from a copy of the layout");
            p.Count = 2; p.Gap = 16; p.Slots[1] = ""; p.RatioTable.Clear();
            p.SwitchDesk("a");
            Check(p.Count == 3 && p.Gap == 4 && p.Layout3 == "columns" && p.Slots[1] == @"c:\apps\mail.exe"
                  && Math.Abs(p.Ratios("3c")[0] - 0.5) < 1e-9, "desktop A gets its layout back");
            p.SwitchDesk("b");
            Check(p.Count == 2 && p.Gap == 16 && p.Slots[1] == "" && !p.RatioTable.ContainsKey("3c"), "desktop B gets its layout back");
            p.PerDesktop = false;
            p.SwitchDesk("a");
            Check(p.Count == 2 && p.Desk == "a", "one layout for all desktops when the option is off");
            Check(Desktops.Current() != null, "current virtual desktop can be read");

            // Update checksum list.
            const string sums = "0123abcd  Split.zip\nDEADBEEF  Split.exe\n";
            Check(Updater.ExpectedHash(sums, "Split.exe") == "deadbeef", "SHA256SUMS.txt parsing");
            Check(Updater.ExpectedHash(sums, "Other.exe") == null, "SHA256SUMS.txt: unknown file");

            // Both languages.
            L.Apply("fr"); var fr = L.FreeZones(2);
            L.Apply("en"); var en = L.FreeZones(2);
            Check(fr == "2 zones libres" && en == "2 free zones", "English and French texts");

            Console.WriteLine(errors == 0 ? "All self-tests passed." : errors + " self-test(s) failed.");
            return errors == 0 ? 0 : 4;
        }
    }
}
