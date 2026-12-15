using System;
using System.Collections.Generic;
using System.Diagnostics;
using Microsoft.Win32;

namespace SplitApp
{
    // ------------------------------------------------------------------------------------------
    // Bureaux virtuels de Windows (Win + Tab) : identifiant du bureau affiché.
    // Windows 11 l'écrit dans Explorer\VirtualDesktops, Windows 10 dans Explorer\SessionInfo\<session>\VirtualDesktops.
    // Tant qu'on n'a jamais créé de 2e bureau, la valeur n'existe pas : on renvoie "" (le bureau unique).
    // ------------------------------------------------------------------------------------------
    static class Desktops
    {
        const string Explorer = @"Software\Microsoft\Windows\CurrentVersion\Explorer";
        static DateTime lastRead = DateTime.MinValue;
        static string cached = "";

        public static string Current()
        {
            if ((DateTime.Now - lastRead).TotalMilliseconds < 350) return cached;
            lastRead = DateTime.Now;
            string id = Read(Explorer + @"\VirtualDesktops");
            if (id.Length == 0) id = Read(Explorer + @"\SessionInfo\" + Process.GetCurrentProcess().SessionId + @"\VirtualDesktops");
            cached = id;
            return id;
        }

        static string Read(string path)
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(path))
                {
                    byte[] b = k == null ? null : k.GetValue("CurrentVirtualDesktop") as byte[];
                    return b != null && b.Length == 16 ? new Guid(b).ToString("N") : "";
                }
            }
            catch (Exception) { return ""; }
        }

        /// <summary>Tous les bureaux, dans l'ordre de Win + Tab (vide tant qu'il n'y en a qu'un).</summary>
        public static string[] All()
        {
            List<string> ids = new List<string>();
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(Explorer + @"\VirtualDesktops"))
                {
                    byte[] all = k == null ? null : k.GetValue("VirtualDesktopIDs") as byte[];
                    for (int i = 0; all != null && i + 16 <= all.Length; i += 16)
                    {
                        byte[] g = new byte[16];
                        Array.Copy(all, i, g, 0, 16);
                        ids.Add(new Guid(g).ToString("N"));
                    }
                }
            }
            catch (Exception) { }
            return ids.ToArray();
        }

        /// <summary>Numéro du bureau (1, 2…) dans l'ordre de Win + Tab, ou 0 si inconnu.</summary>
        public static int Number(string id)
        {
            if (id.Length == 0) return 1;
            return Array.IndexOf(All(), id) + 1;
        }
    }
}
