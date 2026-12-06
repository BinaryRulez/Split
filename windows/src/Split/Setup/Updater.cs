using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Security.Cryptography;
using System.Web.Script.Serialization;

namespace SplitApp
{
    /// <summary>Checks GitHub Releases for a newer Split.exe, downloads it, verifies its SHA-256 and installs it.</summary>
    internal static class Updater
    {
        public sealed class ReleaseInfo
        {
            public Version Version;
            public string Tag;
            public string ExeUrl;
            public string ShaUrl;
        }

        private static WebClient NewClient()
        {
            ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
            var wc = new WebClient();
            wc.Headers[HttpRequestHeader.UserAgent] = AppInfo.Name + "/" + AppInfo.VersionText;
            wc.Headers[HttpRequestHeader.Accept] = "application/vnd.github+json";
            return wc;
        }

        public static ReleaseInfo GetLatest()
        {
            using (var wc = NewClient())
            {
                var json = wc.DownloadString(AppInfo.LatestReleaseApi);
                var d = (Dictionary<string, object>)new JavaScriptSerializer().DeserializeObject(json);
                var tag = d.TryGetValue("tag_name", out var t) ? t as string ?? "" : "";
                if (!Version.TryParse(tag.TrimStart('v', 'V'), out var version)) throw new InvalidDataException("Unexpected release tag: " + tag);

                var info = new ReleaseInfo { Version = version, Tag = tag };
                if (d.TryGetValue("assets", out var assets) && assets is IEnumerable list)
                {
                    foreach (var a in list.OfType<Dictionary<string, object>>())
                    {
                        var name = a.TryGetValue("name", out var n) ? n as string : null;
                        var url = a.TryGetValue("browser_download_url", out var u) ? u as string : null;
                        if (string.Equals(name, AppInfo.ExeName, StringComparison.OrdinalIgnoreCase)) info.ExeUrl = url;
                        else if (string.Equals(name, "SHA256SUMS.txt", StringComparison.OrdinalIgnoreCase)) info.ShaUrl = url;
                    }
                }
                if (info.ExeUrl == null) throw new InvalidDataException("Release " + tag + " has no " + AppInfo.ExeName);
                return info;
            }
        }

        public static bool IsNewer(ReleaseInfo r) =>
            r != null && r.Version > new Version(AppInfo.Version.Major, AppInfo.Version.Minor, Math.Max(0, AppInfo.Version.Build));

        /// <summary>Downloads and verifies the new exe, then starts it in install mode (it stops this instance and restarts).</summary>
        public static void DownloadAndInstall(ReleaseInfo r)
        {
            var dir = Path.Combine(Path.GetTempPath(), "Split-update");
            Directory.CreateDirectory(dir);
            var exe = Path.Combine(dir, "Split-" + r.Version.ToString(3) + ".exe");
            using (var wc = NewClient())
            {
                wc.Headers[HttpRequestHeader.Accept] = "application/octet-stream";
                wc.DownloadFile(r.ExeUrl, exe);
                if (r.ShaUrl != null)
                {
                    var expected = ExpectedHash(wc.DownloadString(r.ShaUrl), AppInfo.ExeName);
                    if (expected == null || expected != Sha256(exe))
                    {
                        File.Delete(exe);
                        throw new InvalidDataException("SHA-256 mismatch for the downloaded file");
                    }
                }
            }
            Process.Start(new ProcessStartInfo(exe, "--install") { UseShellExecute = false, WorkingDirectory = dir });
        }

        /// <summary>The hash of <paramref name="file"/> in a "hash  name" list (sha256sum / shasum format).</summary>
        public static string ExpectedHash(string sums, string file)
        {
            foreach (var line in sums.Split('\n'))
            {
                var parts = line.Trim().Split(new[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
                if (parts.Length == 2 && string.Equals(parts[1].TrimStart('*'), file, StringComparison.OrdinalIgnoreCase))
                    return parts[0].ToLowerInvariant();
            }
            return null;
        }

        public static string Sha256(string path)
        {
            using (var sha = SHA256.Create())
            using (var f = File.OpenRead(path))
                return BitConverter.ToString(sha.ComputeHash(f)).Replace("-", "").ToLowerInvariant();
        }
    }
}
