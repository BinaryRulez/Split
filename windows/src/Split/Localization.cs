using System;
using System.Globalization;

namespace SplitApp
{
    /// <summary>
    /// English / French. Each text is written in both languages where it is used: L.T("English", "Français").
    /// The Windows display language is used unless the user picked one in the menu.
    /// </summary>
    internal static class L
    {
        /// <summary>Effective language: "en" or "fr".</summary>
        public static string Lang { get; private set; } = "en";

        public static bool Fr => Lang == "fr";

        /// <param name="setting">"auto", "en" or "fr".</param>
        public static void Apply(string setting)
        {
            if (setting == "fr" || setting == "en") Lang = setting;
            else Lang = string.Equals(CultureInfo.CurrentUICulture.TwoLetterISOLanguageName, "fr", StringComparison.OrdinalIgnoreCase) ? "fr" : "en";
        }

        public static string T(string en, string fr) => Fr ? fr : en;

        public static string F(string en, string fr, params object[] args) => string.Format(CultureInfo.CurrentCulture, T(en, fr), args);

        /// <summary>"1 free zone" / "2 free zones".</summary>
        public static string FreeZones(int n) =>
            n == 1 ? T("1 free zone", "1 zone libre") : F("{0} free zones", "{0} zones libres", n);
    }
}
