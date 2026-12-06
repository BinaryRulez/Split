using System;
using System.Diagnostics;
using System.IO;
using System.Threading;

namespace SplitApp
{
    /// <summary>Single-instance coordination between the tray app and the installer / updater.</summary>
    internal static class Instance
    {
        public const string MutexName = @"Local\Split.Tray";
        public const string ExitEventName = @"Local\Split.Exit";

        public static bool IsTrayRunning()
        {
            if (Mutex.TryOpenExisting(MutexName, out var m)) { m.Dispose(); return true; }
            return false;
        }

        /// <summary>Asks the running tray app to exit (without touching autostart), then kills leftovers.</summary>
        public static void StopRunning(TimeSpan timeout)
        {
            try
            {
                if (EventWaitHandle.TryOpenExisting(ExitEventName, out var ev))
                {
                    using (ev) ev.Set();
                    var sw = Stopwatch.StartNew();
                    while (IsTrayRunning() && sw.Elapsed < timeout) Thread.Sleep(200);
                }
                KillByPath(AppInfo.ExeName, AppInfo.InstalledExe);
            }
            catch (Exception ex) { Log.Error("Stop instance", ex); }
        }

        /// <summary>Kills the processes named like <paramref name="exeName"/>, optionally only those started from <paramref name="onlyPath"/>.</summary>
        public static void KillByPath(string exeName, string onlyPath)
        {
            var self = Process.GetCurrentProcess().Id;
            var wanted = onlyPath == null ? null : Path.GetFullPath(onlyPath);
            foreach (var p in Process.GetProcessesByName(Path.GetFileNameWithoutExtension(exeName)))
            {
                using (p)
                {
                    if (p.Id == self) continue;
                    try
                    {
                        if (wanted == null || string.Equals(Path.GetFullPath(p.MainModule.FileName), wanted, StringComparison.OrdinalIgnoreCase))
                        {
                            p.Kill();
                            p.WaitForExit(5000);
                        }
                    }
                    catch (Exception ex) { Log.Error("Kill " + exeName, ex); }
                }
            }
        }
    }
}
