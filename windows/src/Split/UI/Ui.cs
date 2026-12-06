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
    static class Ui
    {
        /// <summary>Exécute `a` sur le fil de l'interface dans `ms` millisecondes.</summary>
        public static void Delay(int ms, Action a)
        {
            System.Windows.Forms.Timer t = new System.Windows.Forms.Timer();
            t.Interval = Math.Max(1, ms);
            t.Tick += delegate { t.Stop(); t.Dispose(); a(); };
            t.Start();
        }

        public static string Short(string s, int max)
        {
            if (s == null) return "";
            return s.Length <= max ? s : s.Substring(0, max - 1) + "…";
        }

        public static GraphicsPath RoundRect(RectangleF r, float radius)
        {
            GraphicsPath p = new GraphicsPath();
            float d = Math.Max(0.1f, Math.Min(radius * 2, Math.Min(r.Width, r.Height)));
            p.AddArc(r.X, r.Y, d, d, 180, 90);
            p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            p.CloseFigure();
            return p;
        }

        public static string Inv(double v) { return v.ToString("0.#####", CultureInfo.InvariantCulture); }
        public static double ParseD(string s, double def)
        {
            double v;
            return double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture, out v) ? v : def;
        }
        public static int ParseI(string s, int def)
        {
            int v;
            return int.TryParse(s, NumberStyles.Integer, CultureInfo.InvariantCulture, out v) ? v : def;
        }

        public static readonly Color Panel = Color.FromArgb(242, 34, 34, 38);
        public static readonly Color Text = Color.FromArgb(240, 240, 240);
        public static readonly Color Dim = Color.FromArgb(160, 160, 165);
        public static readonly Color Accent = Color.FromArgb(64, 140, 255);
        public static readonly Color Green = Color.FromArgb(52, 199, 89);
        public static readonly Color Orange = Color.FromArgb(255, 159, 10);
    }
}
