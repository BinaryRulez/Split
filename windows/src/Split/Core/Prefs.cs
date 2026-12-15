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
    // Réglages (fichier texte dans %APPDATA%\Split\reglages.txt)
    // ------------------------------------------------------------------------------------------
    sealed class Template
    {
        public string Name = "";
        public int Count = 2;
        public string Layout2 = "columns";   // columns | rows
        public string Layout3 = "mainLeft";  // mainLeft | columns
        public int Gap = 8;
        public string[] Slots = new string[] { "", "", "", "" };
        public double RatioA = -1, RatioB = -1;   // -1 = répartition par défaut

        internal const char Sep = '\u001F';

        public string Encode()
        {
            List<string> f = new List<string>();
            f.Add(Name.Replace(Sep, ' ')); f.Add(Count.ToString(CultureInfo.InvariantCulture)); f.Add(Layout2); f.Add(Layout3);
            f.Add(Gap.ToString(CultureInfo.InvariantCulture)); f.Add(Ui.Inv(RatioA)); f.Add(Ui.Inv(RatioB));
            for (int i = 0; i < 4; i++) f.Add(Slots[i] ?? "");
            return string.Join(Sep.ToString(), f.ToArray());
        }

        public static Template Decode(string s)
        {
            string[] f = s.Split(Sep);
            if (f.Length < 11 || f[0].Trim().Length == 0) return null;
            Template t = new Template();
            t.Name = f[0];
            t.Count = Math.Max(2, Math.Min(4, Ui.ParseI(f[1], 2)));
            t.Layout2 = f[2] == "rows" ? "rows" : "columns";
            t.Layout3 = f[3] == "columns" ? "columns" : "mainLeft";
            t.Gap = Math.Max(0, Math.Min(64, Ui.ParseI(f[4], 8)));
            t.RatioA = Ui.ParseD(f[5], -1); t.RatioB = Ui.ParseD(f[6], -1);
            for (int i = 0; i < 4; i++) t.Slots[i] = f[7 + i];
            return t;
        }

        public static Template FromCurrent(string name)
        {
            Prefs p = Prefs.P;
            Template t = new Template();
            t.Name = name; t.Count = p.Count; t.Layout2 = p.Layout2; t.Layout3 = p.Layout3; t.Gap = p.Gap;
            t.Slots = (string[])p.Slots.Clone();
            double[] r = p.Ratios(Layouts.Kind(p.Count, p));
            t.RatioA = r[0]; t.RatioB = r[1];
            return t;
        }

        public void Apply()
        {
            Prefs p = Prefs.P;
            p.Count = Count; p.Layout2 = Layout2; p.Layout3 = Layout3; p.Gap = Gap;
            p.Slots = (string[])Slots.Clone();
            if (RatioA >= 0 && RatioB >= 0) p.SetRatios(Layouts.Kind(Count, p), RatioA, RatioB);
            p.Save();
        }

        public bool Matches()
        {
            Prefs p = Prefs.P;
            if (p.Count != Count || p.Gap != Gap) return false;
            if (Count == 2 && p.Layout2 != Layout2) return false;
            if (Count == 3 && p.Layout3 != Layout3) return false;
            for (int i = 0; i < Count; i++) if ((p.Slots[i] ?? "") != (Slots[i] ?? "")) return false;
            return true;
        }

        /// <summary>« 2 côte à côte · Firefox, auto »</summary>
        public string Summary()
        {
            string layout = L.F("{0} windows", "{0} fenêtres", Count);
            foreach (LayoutChoice c in LayoutChoice.All)
                if (c.Count == Count && (c.L2 == null || c.L2 == Layout2) && (c.L3 == null || c.L3 == Layout3)) { layout = c.Title; break; }
            List<string> apps = new List<string>();
            for (int i = 0; i < Count; i++)
            {
                SlotChoice s = new SlotChoice(Slots[i]);
                apps.Add(s.App.Length == 0 ? "auto" : Win.AppName(s.App));
            }
            return layout + " · " + string.Join(", ", apps.ToArray());
        }
    }

    sealed class Prefs
    {
        public static readonly Prefs P = new Prefs();

        public int Count = 2;
        public string Layout2 = "columns";
        public string Layout3 = "mainLeft";
        public int Gap = 8;
        public string[] Slots = new string[] { "", "", "", "" };
        public Dictionary<string, double[]> RatioTable = new Dictionary<string, double[]>();
        public bool FollowResize = true;
        public int StepRate = 5;
        public bool QuickSwap = true;
        public int QuickMods = KeyHook.CTRL | KeyHook.ALT;
        public bool CursorFollows = true;
        public uint HotMods = Native.MOD_CONTROL | Native.MOD_ALT;
        public uint HotKey = (uint)Keys.S;
        public bool ShowToast = true;
        public List<Template> Templates = new List<Template>();
        public bool FirstRun = true;
        public string Language = "auto";   // auto | en | fr
        /// <summary>Chaque bureau virtuel a sa propre disposition (nombre de fenêtres, apps, proportions, espacement).</summary>
        public bool PerDesktop = true;
        /// <summary>Disposition de chaque bureau virtuel (sauf celui affiché, dont la disposition est dans les champs ci-dessus).</summary>
        public readonly Dictionary<string, string> DeskLayouts = new Dictionary<string, string>();
        /// <summary>Bureau auquel appartient la disposition des champs ci-dessus.</summary>
        public string Desk = "";

        public static readonly Dictionary<string, double[]> DefaultRatios = new Dictionary<string, double[]>
        {
            { "2c", new double[] { 0.5, 0.5 } }, { "2r", new double[] { 0.5, 0.5 } },
            { "3c", new double[] { 1.0 / 3, 1.0 / 3 } }, { "3m", new double[] { 0.5, 0.5 } }, { "4g", new double[] { 0.5, 0.5 } }
        };

        public static string Folder
        {
            get { return AppInfo.SettingsDir; }
        }
        static string FilePath { get { return Path.Combine(Folder, "reglages.txt"); } }

        public double[] Ratios(string kind)
        {
            double[] v;
            if (!RatioTable.TryGetValue(kind, out v) && !DefaultRatios.TryGetValue(kind, out v)) v = new double[] { 0.5, 0.5 };
            return Layouts.Clamp(kind, v[0], v[1]);
        }

        public void SetRatios(string kind, double a, double b)
        {
            RatioTable[kind] = Layouts.Clamp(kind, a, b);
            Save();
        }

        /// <summary>La disposition actuelle, en une ligne (proportions de toutes les dispositions comprises).</summary>
        public string LayoutSnapshot()
        {
            StringBuilder sb = new StringBuilder(Template.FromCurrent("desk").Encode());
            foreach (KeyValuePair<string, double[]> kv in RatioTable)
                sb.Append(Template.Sep).Append(kv.Key).Append('=').Append(Ui.Inv(kv.Value[0])).Append(';').Append(Ui.Inv(kv.Value[1]));
            return sb.ToString();
        }

        void ApplySnapshot(string s)
        {
            Template t = Template.Decode(s);
            if (t == null) return;
            Count = t.Count; Layout2 = t.Layout2; Layout3 = t.Layout3; Gap = t.Gap;
            Slots = (string[])t.Slots.Clone();
            RatioTable.Clear();
            string[] f = s.Split(Template.Sep);
            for (int i = 11; i < f.Length; i++)
            {
                int eq = f[i].IndexOf('=');
                if (eq <= 0) continue;
                string[] ab = f[i].Substring(eq + 1).Split(';');
                if (ab.Length == 2) RatioTable[f[i].Substring(0, eq)] = new double[] { Ui.ParseD(ab[0], 0.5), Ui.ParseD(ab[1], 0.5) };
            }
        }

        /// <summary>On passe sur un autre bureau virtuel : on range la disposition du bureau quitté et on reprend
        /// celle du nouveau. Un bureau jamais vu démarre avec une copie de la disposition actuelle.</summary>
        public void SwitchDesk(string to)
        {
            if (to == Desk) return;
            if (PerDesktop)
            {
                DeskLayouts[Desk] = LayoutSnapshot();
                string s;
                if (DeskLayouts.TryGetValue(to, out s)) ApplySnapshot(s);
                DeskLayouts.Remove(to);
            }
            Desk = to;
            Save();
        }

        public void Load()
        {
            try
            {
                if (!File.Exists(FilePath)) return;
                FirstRun = false;
                foreach (string line in File.ReadAllLines(FilePath, Encoding.UTF8))
                {
                    int eq = line.IndexOf('=');
                    if (eq <= 0) continue;
                    string k = line.Substring(0, eq), v = line.Substring(eq + 1);
                    switch (k)
                    {
                        case "count": Count = Math.Max(2, Math.Min(4, Ui.ParseI(v, 2))); break;
                        case "layout2": Layout2 = v == "rows" ? "rows" : "columns"; break;
                        case "layout3": Layout3 = v == "columns" ? "columns" : "mainLeft"; break;
                        case "gap": Gap = Math.Max(0, Math.Min(64, Ui.ParseI(v, 8))); break;
                        case "slot0": Slots[0] = v; break;
                        case "slot1": Slots[1] = v; break;
                        case "slot2": Slots[2] = v; break;
                        case "slot3": Slots[3] = v; break;
                        case "followResize": FollowResize = v == "1"; break;
                        case "stepRate": StepRate = Math.Max(1, Math.Min(100, Ui.ParseI(v, 5))); break;
                        case "quickSwap": QuickSwap = v == "1"; break;
                        case "quickMods": QuickMods = Ui.ParseI(v, KeyHook.CTRL | KeyHook.ALT); break;
                        case "cursorFollows": CursorFollows = v == "1"; break;
                        case "hotMods": HotMods = (uint)Ui.ParseI(v, (int)(Native.MOD_CONTROL | Native.MOD_ALT)); break;
                        case "hotKey": HotKey = (uint)Ui.ParseI(v, (int)Keys.S); break;
                        case "showToast": ShowToast = v == "1"; break;
                        case "language": Language = v == "en" || v == "fr" ? v : "auto"; break;
                        case "perDesktop": PerDesktop = v != "0"; break;
                        case "desk": Desk = v; break;
                        case "template": Template t = Template.Decode(v); if (t != null) Templates.Add(t); break;
                        default:
                            if (k.StartsWith("desk.")) DeskLayouts[k.Substring(5)] = v;
                            else if (k.StartsWith("ratio."))
                            {
                                string[] ab = v.Split(';');
                                if (ab.Length == 2) RatioTable[k.Substring(6)] = new double[] { Ui.ParseD(ab[0], 0.5), Ui.ParseD(ab[1], 0.5) };
                            }
                            break;
                    }
                }
                if (QuickMods == 0) QuickMods = KeyHook.CTRL | KeyHook.ALT;
            }
            catch (Exception) { /* réglages illisibles : on garde les valeurs par défaut */ }
        }

        /// <summary>Auto-tests : on ne touche pas au fichier de réglages.</summary>
        public static bool ReadOnly;

        public void Save()
        {
            if (ReadOnly) return;
            try
            {
                Directory.CreateDirectory(Folder);
                List<string> l = new List<string>();
                l.Add("count=" + Count); l.Add("layout2=" + Layout2); l.Add("layout3=" + Layout3); l.Add("gap=" + Gap);
                for (int i = 0; i < 4; i++) l.Add("slot" + i + "=" + (Slots[i] ?? ""));
                l.Add("followResize=" + (FollowResize ? "1" : "0")); l.Add("stepRate=" + StepRate);
                l.Add("quickSwap=" + (QuickSwap ? "1" : "0")); l.Add("quickMods=" + QuickMods);
                l.Add("cursorFollows=" + (CursorFollows ? "1" : "0"));
                l.Add("hotMods=" + HotMods); l.Add("hotKey=" + HotKey); l.Add("showToast=" + (ShowToast ? "1" : "0")); l.Add("language=" + Language);
                foreach (KeyValuePair<string, double[]> kv in RatioTable)
                    l.Add("ratio." + kv.Key + "=" + Ui.Inv(kv.Value[0]) + ";" + Ui.Inv(kv.Value[1]));
                foreach (Template t in Templates) l.Add("template=" + t.Encode());
                l.Add("perDesktop=" + (PerDesktop ? "1" : "0")); l.Add("desk=" + Desk);
                foreach (KeyValuePair<string, string> kv in DeskLayouts) l.Add("desk." + kv.Key + "=" + kv.Value);
                File.WriteAllLines(FilePath, l.ToArray(), new UTF8Encoding(false));
            }
            catch (Exception) { }
        }
    }

    // ------------------------------------------------------------------------------------------
    // Réglage d'une position : "" = automatique, "c:\…\app.exe" = l'app, "c:\…\app.exe#123456" = une fenêtre précise
    // ------------------------------------------------------------------------------------------
    struct SlotChoice
    {
        public string App;
        public IntPtr Hwnd;

        public SlotChoice(string raw)
        {
            raw = raw ?? "";
            App = raw; Hwnd = IntPtr.Zero;
            int k = raw.LastIndexOf('#');
            long n;
            if (k > 0 && long.TryParse(raw.Substring(k + 1), NumberStyles.Integer, CultureInfo.InvariantCulture, out n))
            {
                App = raw.Substring(0, k);
                Hwnd = new IntPtr(n);
            }
        }

        public static string Encode(string app, IntPtr hwnd)
        {
            return app + "#" + hwnd.ToInt64().ToString(CultureInfo.InvariantCulture);
        }
    }

    // ------------------------------------------------------------------------------------------
    // Dispositions
    // ------------------------------------------------------------------------------------------
    sealed class LayoutChoice
    {
        public int Count;
        public string L2, L3;
        public string NameEn, NameFr;
        public string Title { get { return L.T(NameEn, NameFr); } }
        public RectangleF[] Panes;   // proportions, origine en haut à gauche

        public static readonly LayoutChoice[] All = new LayoutChoice[]
        {
            new LayoutChoice { Count = 2, L2 = "columns", NameEn = "2 side by side", NameFr = "2 côte à côte",
                Panes = new RectangleF[] { new RectangleF(0, 0, .5f, 1), new RectangleF(.5f, 0, .5f, 1) } },
            new LayoutChoice { Count = 3, L3 = "mainLeft", NameEn = "1 large + 2", NameFr = "1 grande + 2",
                Panes = new RectangleF[] { new RectangleF(0, 0, .5f, 1), new RectangleF(.5f, 0, .5f, .5f), new RectangleF(.5f, .5f, .5f, .5f) } },
            new LayoutChoice { Count = 4, NameEn = "2 × 2 grid", NameFr = "Grille 2 × 2",
                Panes = new RectangleF[] { new RectangleF(0, 0, .5f, .5f), new RectangleF(.5f, 0, .5f, .5f),
                                           new RectangleF(0, .5f, .5f, .5f), new RectangleF(.5f, .5f, .5f, .5f) } },
            new LayoutChoice { Count = 3, L3 = "columns", NameEn = "3 columns", NameFr = "3 colonnes",
                Panes = new RectangleF[] { new RectangleF(0, 0, 1f / 3, 1), new RectangleF(1f / 3, 0, 1f / 3, 1), new RectangleF(2f / 3, 0, 1f / 3, 1) } },
            new LayoutChoice { Count = 2, L2 = "rows", NameEn = "2 stacked", NameFr = "2 l'une sur l'autre",
                Panes = new RectangleF[] { new RectangleF(0, 0, 1, .5f), new RectangleF(0, .5f, 1, .5f) } }
        };

        public bool IsCurrent()
        {
            Prefs p = Prefs.P;
            return Count == p.Count && (L2 == null || L2 == p.Layout2) && (L3 == null || L3 == p.Layout3);
        }

        public void ApplyToPrefs()
        {
            Prefs p = Prefs.P;
            p.Count = Count;
            if (L2 != null) p.Layout2 = L2;
            if (L3 != null) p.Layout3 = L3;
            p.Save();
        }
    }

    static class Layouts
    {
        public static string Kind(int n, Prefs p)
        {
            switch (n)
            {
                case 2: return p.Layout2 == "rows" ? "2r" : "2c";
                case 3: return p.Layout3 == "columns" ? "3c" : "3m";
                case 4: return "4g";
                default: return "1";
            }
        }

        public static double[] Clamp(string kind, double a, double b)
        {
            const double m = 0.15;
            if (kind == "3c")
            {
                double ca = Math.Min(1 - 2 * m, Math.Max(m, a));
                double cb = Math.Max(m, Math.Min(b, 1 - m - ca));
                return new double[] { ca, cb };
            }
            return new double[] { Math.Min(1 - m, Math.Max(m, a)), Math.Min(1 - m, Math.Max(m, b)) };
        }

        /// <summary>Zones en proportions (origine en haut à gauche).</summary>
        public static RectangleF[] Norm(string kind, double a0, double b0)
        {
            float a = (float)a0, b = (float)b0;
            switch (kind)
            {
                case "2c": return new RectangleF[] { new RectangleF(0, 0, a, 1), new RectangleF(a, 0, 1 - a, 1) };
                case "2r": return new RectangleF[] { new RectangleF(0, 0, 1, a), new RectangleF(0, a, 1, 1 - a) };
                case "3c": return new RectangleF[] { new RectangleF(0, 0, a, 1), new RectangleF(a, 0, b, 1), new RectangleF(a + b, 0, 1 - a - b, 1) };
                case "3m": return new RectangleF[] { new RectangleF(0, 0, a, 1), new RectangleF(a, 0, 1 - a, b), new RectangleF(a, b, 1 - a, 1 - b) };
                case "4g": return new RectangleF[] { new RectangleF(0, 0, a, b), new RectangleF(a, 0, 1 - a, b),
                                                     new RectangleF(0, b, a, 1 - b), new RectangleF(a, b, 1 - a, 1 - b) };
                default: return new RectangleF[] { new RectangleF(0, 0, 1, 1) };
            }
        }

        public static double[] Shares(string kind, double a, double b)
        {
            switch (kind)
            {
                case "2c": case "2r": return new double[] { a, 1 - a };
                case "3c": return new double[] { a, b, 1 - a - b };
                case "3m": return new double[] { a, (1 - a) * b, (1 - a) * (1 - b) };
                case "4g": return new double[] { a * b, (1 - a) * b, a * (1 - b), (1 - a) * (1 - b) };
                default: return new double[] { 1 };
            }
        }

        public static double[] Shares(int n)
        {
            string k = Kind(n, Prefs.P);
            double[] r = Prefs.P.Ratios(k);
            return Shares(k, r[0], r[1]);
        }

        public static RectangleF[] SlotRects(int n)
        {
            string k = Kind(n, Prefs.P);
            double[] r = Prefs.P.Ratios(k);
            return Norm(k, r[0], r[1]);
        }

        public static string SharesLabel(double[] list)
        {
            return string.Join(" · ", list.Select(x => ((int)Math.Round(x * 100)).ToString()).ToArray()) + " %";
        }

        /// <summary>Rectangles à l'écran (pixels) pour n fenêtres dans `area`, avec l'espacement `gap`.</summary>
        public static Rectangle[] Rects(int n, Rectangle area, int gap)
        {
            if (n <= 1) { Rectangle r = area; r.Inflate(-gap, -gap); return new Rectangle[] { r }; }
            RectangleF[] norm = SlotRects(n);
            double g = gap;
            Rectangle[] outR = new Rectangle[norm.Length];
            for (int i = 0; i < norm.Length; i++)
            {
                RectangleF u = norm[i];
                double left = area.Left + u.Left * area.Width, right = area.Left + u.Right * area.Width;
                double top = area.Top + u.Top * area.Height, bottom = area.Top + u.Bottom * area.Height;
                left += u.Left < 0.001 ? g : g / 2;
                right -= u.Right > 0.999 ? g : g / 2;
                top += u.Top < 0.001 ? g : g / 2;
                bottom -= u.Bottom > 0.999 ? g : g / 2;
                outR[i] = Rectangle.FromLTRB((int)Math.Round(left), (int)Math.Round(top), (int)Math.Round(right), (int)Math.Round(bottom));
            }
            return outR;
        }

        /// <summary>Donne la part `s` de l'écran à la fenêtre `i` ; les autres se partagent le reste.</summary>
        public static void SetShare(int i, double s, int n)
        {
            Prefs p = Prefs.P;
            string kd = Kind(n, p);
            double[] r = p.Ratios(kd);
            double a = r[0], b = r[1];
            double[] sh = Shares(kd, a, b);
            if (i >= sh.Length) return;
            switch (kd)
            {
                case "2c": case "2r":
                    a = i == 0 ? s : 1 - s;
                    break;
                case "3c":
                    {
                        double[] v = (double[])sh.Clone();
                        double total = 0;
                        for (int j = 0; j < 3; j++) if (j != i) total += v[j];
                        for (int j = 0; j < 3; j++) if (j != i) v[j] = total > 0 ? (1 - s) * v[j] / total : (1 - s) / 2;
                        v[i] = s;
                        a = v[0]; b = v[1];
                        break;
                    }
                case "3m":
                    if (i == 0) a = s;
                    else { double q = s / Math.Max(0.01, 1 - a); b = i == 1 ? q : 1 - q; }
                    break;
                case "4g":
                    {
                        bool left = i == 0 || i == 2, top = i <= 1;
                        double c = left ? a : 1 - a, rr = top ? b : 1 - b;
                        double k = Math.Sqrt(s / Math.Max(0.0001, c * rr));
                        a = left ? c * k : 1 - c * k;
                        b = top ? rr * k : 1 - rr * k;
                        break;
                    }
                default: return;
            }
            p.SetRatios(kd, a, b);
        }

        public static string[] PositionNames(int n)
        {
            switch (Kind(n, Prefs.P))
            {
                case "2c": return L.Fr ? new string[] { "Gauche", "Droite" } : new string[] { "Left", "Right" };
                case "2r": return L.Fr ? new string[] { "Haut", "Bas" } : new string[] { "Top", "Bottom" };
                case "3c": return L.Fr ? new string[] { "Gauche", "Milieu", "Droite" } : new string[] { "Left", "Middle", "Right" };
                case "3m": return L.Fr ? new string[] { "Grande (gauche)", "Haut droite", "Bas droite" } : new string[] { "Large (left)", "Top right", "Bottom right" };
                case "4g": return L.Fr ? new string[] { "Haut gauche", "Haut droite", "Bas gauche", "Bas droite" } : new string[] { "Top left", "Top right", "Bottom left", "Bottom right" };
                default: return new string[] { L.T("Full screen", "Plein écran") };
            }
        }

        public static readonly Dictionary<string, double[][]> RatioPresets = new Dictionary<string, double[][]>
        {
            { "2c", new double[][] { new[] { .5, .5 }, new[] { .6, .5 }, new[] { .7, .5 }, new[] { .4, .5 }, new[] { .3, .5 } } },
            { "2r", new double[][] { new[] { .5, .5 }, new[] { .6, .5 }, new[] { .7, .5 }, new[] { .4, .5 }, new[] { .3, .5 } } },
            { "3c", new double[][] { new[] { 1.0 / 3, 1.0 / 3 }, new[] { .5, .25 }, new[] { .25, .5 }, new[] { .25, .25 } } },
            { "3m", new double[][] { new[] { .5, .5 }, new[] { .6, .5 }, new[] { .7, .5 }, new[] { .4, .5 } } },
            { "4g", new double[][] { new[] { .5, .5 }, new[] { .6, .5 }, new[] { .6, .6 }, new[] { .4, .5 } } }
        };
    }
}
