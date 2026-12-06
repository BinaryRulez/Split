using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace SplitApp
{
    /// <summary>
    /// Per-user installation (no admin rights): copies the exe to %LOCALAPPDATA%\Programs\Split and registers
    /// autostart (HKCU Run), an "Installed apps" entry (HKCU Uninstall) and a Start menu shortcut.
    /// Those registrations are written by the installed copy itself (--register), never by a file sitting in
    /// Downloads or %TEMP%: antivirus heuristics rightly find the latter suspicious.
    /// </summary>
    internal static class Installer
    {
        private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
        private const string UninstallKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\" + AppInfo.Name;

        public static string ShortcutPath => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs), AppInfo.Name + ".lnk");

        private static string Description => L.T("Split - windows side by side in one click", "Split - fenêtres côte à côte d'un clic");

        // ------------------------------------------------------------------ install / update
        public static int Install(bool quiet, bool launch)
        {
            try
            {
                var previous = InstalledVersion();
                Log.Write("Install " + AppInfo.VersionText + " from " + AppInfo.ExePath + " (installed: " + (previous?.ToString(3) ?? "none") + ")");
                Directory.CreateDirectory(AppInfo.InstallDir);
                Instance.StopRunning(TimeSpan.FromSeconds(10));
                if (!AppInfo.IsRunningInstalled) CopyWithRetry(AppInfo.ExePath, AppInfo.InstalledExe);
                TryDelete(AppInfo.InstalledExe + ".old");

                var code = RunInstalled("--register" + (quiet ? " --quiet" : ""), true);
                if (code != 0) return code;

                if (launch) RunInstalled(previous == null ? "--first-run" : "--updated", false);
                return 0;
            }
            catch (Exception ex)
            {
                Log.Error("Install", ex);
                if (!quiet) MessageBox.Show(L.F("Installation failed: {0}", "L'installation a échoué : {0}", ex.Message), AppInfo.Name, MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 1;
            }
        }

        /// <summary>"--register", run by the installed copy right after it was copied.</summary>
        public static int Register(bool quiet)
        {
            if (!AppInfo.IsRunningInstalled) return Install(quiet, false);
            try
            {
                CleanTemporaryFiles();
                SetAutostart(true);
                RegisterUninstallEntry();
                CreateShortcut();
                Log.Write("Registered " + AppInfo.VersionText);
                return 0;
            }
            catch (Exception ex)
            {
                Log.Error("Register", ex);
                if (!quiet) MessageBox.Show(L.F("Installation failed: {0}", "L'installation a échoué : {0}", ex.Message), AppInfo.Name, MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 1;
            }
        }

        private static int RunInstalled(string arguments, bool wait)
        {
            using (var p = Process.Start(new ProcessStartInfo(AppInfo.InstalledExe, arguments) { UseShellExecute = false, WorkingDirectory = AppInfo.InstallDir }))
            {
                if (!wait) return 0;
                p.WaitForExit();
                return p.ExitCode;
            }
        }

        private static void CopyWithRetry(string src, string dest)
        {
            for (var i = 0; i < 20; i++)
            {
                try { File.Copy(src, dest, true); return; }
                catch (IOException) { Thread.Sleep(250); }
                catch (UnauthorizedAccessException) { Thread.Sleep(250); }
            }
            // Still locked: a running exe can be renamed but not overwritten.
            TryDelete(dest + ".old");
            File.Move(dest, dest + ".old");
            File.Copy(src, dest, true);
        }

        public static Version InstalledVersion()
        {
            try
            {
                if (!File.Exists(AppInfo.InstalledExe)) return null;
                var info = FileVersionInfo.GetVersionInfo(AppInfo.InstalledExe);
                return new Version(info.FileMajorPart, info.FileMinorPart, Math.Max(0, info.FileBuildPart));
            }
            catch { return null; }
        }

        /// <summary>Removes downloaded updates and uninstalled copies left in %TEMP% by previous runs.</summary>
        private static void CleanTemporaryFiles()
        {
            var temp = Path.GetTempPath();
            try { foreach (var f in Directory.GetFiles(temp, AppInfo.Name + "-uninstalled-*.exe")) TryDelete(f); } catch { }
            try { var d = Path.Combine(temp, AppInfo.Name + "-update"); if (Directory.Exists(d)) Directory.Delete(d, true); } catch { }
        }

        // ------------------------------------------------------------------ autostart
        public static bool Autostart
        {
            get
            {
                try { using (var k = Registry.CurrentUser.OpenSubKey(RunKey)) return k?.GetValue(AppInfo.Name) != null; }
                catch { return false; }
            }
        }

        public static void SetAutostart(bool enabled)
        {
            try
            {
                using (var k = Registry.CurrentUser.CreateSubKey(RunKey))
                {
                    if (enabled) k.SetValue(AppInfo.Name, "\"" + AppInfo.InstalledExe + "\" --autostart");
                    else if (k.GetValue(AppInfo.Name) != null) k.DeleteValue(AppInfo.Name, false);
                }
            }
            catch (Exception ex) { Log.Error("Autostart", ex); }
        }

        // ------------------------------------------------------------------ "Installed apps" entry
        private static void RegisterUninstallEntry()
        {
            var exe = AppInfo.InstalledExe;
            using (var k = Registry.CurrentUser.CreateSubKey(UninstallKey))
            {
                k.SetValue("DisplayName", AppInfo.Name);
                k.SetValue("DisplayVersion", AppInfo.VersionText);
                k.SetValue("Publisher", AppInfo.Publisher);
                k.SetValue("Comments", Description);
                k.SetValue("DisplayIcon", exe + ",0");
                k.SetValue("InstallLocation", AppInfo.InstallDir);
                k.SetValue("UninstallString", "\"" + exe + "\" --uninstall");
                k.SetValue("QuietUninstallString", "\"" + exe + "\" --uninstall --quiet");
                k.SetValue("URLInfoAbout", AppInfo.RepoUrl);
                k.SetValue("HelpLink", AppInfo.RepoUrl + "#readme");
                k.SetValue("URLUpdateInfo", AppInfo.RepoUrl + "/releases");
                k.SetValue("InstallDate", DateTime.Now.ToString("yyyyMMdd", CultureInfo.InvariantCulture));
                k.SetValue("NoModify", 1, RegistryValueKind.DWord);
                k.SetValue("NoRepair", 1, RegistryValueKind.DWord);
                try { k.SetValue("EstimatedSize", (int)Math.Max(1, new FileInfo(exe).Length / 1024), RegistryValueKind.DWord); } catch { }
            }
        }

        // ------------------------------------------------------------------ Start menu shortcut (WScript.Shell, late bound)
        private static void CreateShortcut()
        {
            object shell = null, link = null;
            try
            {
                var t = Type.GetTypeFromProgID("WScript.Shell");
                shell = Activator.CreateInstance(t);
                link = t.InvokeMember("CreateShortcut", BindingFlags.InvokeMethod, null, shell, new object[] { ShortcutPath });
                var lt = link.GetType();
                lt.InvokeMember("TargetPath", BindingFlags.SetProperty, null, link, new object[] { AppInfo.InstalledExe });
                lt.InvokeMember("WorkingDirectory", BindingFlags.SetProperty, null, link, new object[] { AppInfo.InstallDir });
                lt.InvokeMember("IconLocation", BindingFlags.SetProperty, null, link, new object[] { AppInfo.InstalledExe + ",0" });
                lt.InvokeMember("Description", BindingFlags.SetProperty, null, link, new object[] { Description });
                lt.InvokeMember("Save", BindingFlags.InvokeMethod, null, link, null);
            }
            catch (Exception ex) { Log.Error("Shortcut", ex); }
            finally
            {
                if (link != null && Marshal.IsComObject(link)) Marshal.ReleaseComObject(link);
                if (shell != null && Marshal.IsComObject(shell)) Marshal.ReleaseComObject(shell);
            }
        }

        // ------------------------------------------------------------------ uninstall
        public static int Uninstall(bool quiet)
        {
            if (!quiet && MessageBox.Show(
                    L.T("Uninstall Split?\n\nIts settings and templates are removed too.", "Désinstaller Split ?\n\nSes réglages et ses templates seront supprimés aussi."),
                    L.T("Uninstall Split", "Désinstaller Split"), MessageBoxButtons.OKCancel, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) != DialogResult.OK)
                return 2;
            try
            {
                Log.Write("Uninstall");
                Instance.StopRunning(TimeSpan.FromSeconds(10));
                SetAutostart(false);
                try { Registry.CurrentUser.DeleteSubKeyTree(UninstallKey, false); } catch (Exception ex) { Log.Error("Uninstall key", ex); }
                TryDelete(ShortcutPath);
                TryDeleteDir(AppInfo.SettingsDir);
                if (!quiet) MessageBox.Show(L.T("Split has been uninstalled.", "Split a été désinstallé."), AppInfo.Name, MessageBoxButtons.OK, MessageBoxIcon.Information);
                RemoveInstallDir();   // last: when run from the install folder, this process exits right after
                return 0;
            }
            catch (Exception ex)
            {
                Log.Error("Uninstall", ex);
                if (!quiet) MessageBox.Show(ex.Message, AppInfo.Name, MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 1;
            }
        }

        private static void RemoveInstallDir()
        {
            var dir = AppInfo.InstallDir;
            if (!Directory.Exists(dir)) return;
            if (AppInfo.IsRunningInstalled)
            {
                // A running exe cannot delete itself, but it can be moved: it goes to %TEMP% (cleaned by Windows,
                // or by the next install), then the now-empty folder is removed.
                var parked = Path.Combine(Path.GetTempPath(), AppInfo.Name + "-uninstalled-" + Guid.NewGuid().ToString("N") + ".exe");
                try { File.Move(AppInfo.ExePath, parked); } catch (Exception ex) { Log.Error("Park exe", ex); }
            }
            TryDeleteDir(dir);
        }

        // ------------------------------------------------------------------ helpers
        private static void TryDelete(string path)
        {
            try { if (File.Exists(path)) File.Delete(path); } catch (Exception ex) { Log.Error("Delete " + path, ex); }
        }

        private static void TryDeleteDir(string path)
        {
            try { if (Directory.Exists(path)) Directory.Delete(path, true); } catch (Exception ex) { Log.Error("Delete " + path, ex); }
        }
    }
}
