using System;
using System.IO;
using System.Text;

namespace SplitApp
{
    /// <summary>Tiny error log next to the exe, capped at 256 KB. Only problems are written: nothing in normal operation.</summary>
    internal static class Log
    {
        private const long MaxBytes = 256 * 1024;
        private static readonly object Gate = new object();

        public static void Error(string where, Exception ex) => Write(where + ": " + ex);

        public static void Write(string message)
        {
            try
            {
                lock (Gate)
                {
                    var path = AppInfo.LogFile;
                    Directory.CreateDirectory(Path.GetDirectoryName(path));
                    if (File.Exists(path) && new FileInfo(path).Length > MaxBytes) File.Delete(path);
                    File.AppendAllText(path, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + message + Environment.NewLine, Encoding.UTF8);
                }
            }
            catch
            {
                // Logging must never break the app.
            }
        }
    }
}
