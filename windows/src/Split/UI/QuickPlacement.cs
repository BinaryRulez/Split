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
    // Positionnement rapide : une popup au centre de l'écran + une mini-popup « − % + » par zone
    // ------------------------------------------------------------------------------------------
    static class Quick
    {
        public static bool Visible;
        static bool pending, cancelled, pendingDismiss;
        static MainPopup main;
        static readonly List<SizePopup> sizes = new List<SizePopup>();

        public static ZoneMap Map { get { return main != null && !main.IsDisposed ? main.Map : null; } }

        /// <summary>Appelé à chaque touche (depuis l'écoute du clavier).</summary>
        public static void KeyState(int mask, bool otherKey)
        {
            if (otherKey) { cancelled = true; Dismiss(); return; }   // une autre touche : c'est un raccourci, pas le positionnement
            if (mask == 0) cancelled = false;
            Prefs p = Prefs.P;
            bool match = p.QuickSwap && mask == p.QuickMods && !cancelled;
            if (!match) { if (Visible) Dismiss(); return; }
            if (Visible || pending || !WM.Active) return;
            pending = true;
            // Petit délai : évite d'afficher la popup quand on tape juste un raccourci Ctrl + Alt + …
            Ui.Delay(300, delegate
            {
                pending = false;
                if (KeyHook.Mask == Prefs.P.QuickMods && !cancelled && Prefs.P.QuickSwap && WM.Active) Show();
            });
        }

        static void Show()
        {
            if (Win.IsFullScreen(Native.GetForegroundWindow()))
            {
                cancelled = true;
                Toast.Show(L.T("No quick placement in full screen", "Pas de positionnement rapide disponible en plein écran"), Ui.Orange);
                return;
            }
            Visible = true;
            Build();
        }

        public static void Dismiss()
        {
            if (DragCtl.Active) { pendingDismiss = true; return; }   // on termine d'abord le glisser en cours
            pendingDismiss = false;
            Visible = false;
            CloseAll();
        }

        static void CloseAll()
        {
            if (main != null && !main.IsDisposed) main.Close();
            main = null;
            foreach (SizePopup s in sizes) if (!s.IsDisposed) s.Close();
            sizes.Clear();
        }

        public static void Rebuild()
        {
            CloseAll();
            if (Visible) Build();
        }

        static void AfterDrop()
        {
            if (pendingDismiss)
            {
                pendingDismiss = false;
                if (KeyHook.Mask != Prefs.P.QuickMods) { Visible = false; CloseAll(); return; }
            }
            Rebuild();
        }

        static void Build()
        {
            List<Placed> items = WM.AliveSplit();
            if (!WM.Active || items.Count == 0) { Visible = false; return; }
            Rectangle area = WM.Area();
            float s = Native.ScaleAt(new Point(area.Left + area.Width / 2, area.Top + area.Height / 2));

            // 1) La popup principale, au centre de l'écran.
            main = new MainPopup(s, items, area, ChipList(items));
            main.Location = new Point(area.Left + (area.Width - main.Width) / 2, area.Top + (area.Height - main.Height) / 2);
            main.ShowFloating();
            List<Rectangle> placed = new List<Rectangle> { main.Bounds };

            // 2) Une mini-popup « − % + » au centre de chaque zone occupée.
            for (int i = 0; i < items.Count; i++)
            {
                if (!items[i].Docked || !Win.Alive(items[i].Hwnd)) continue;
                SizePopup sp = new SizePopup(s, i, items[i].Hwnd);
                sp.Location = Place(sp.Size, Win.Frame(items[i].Hwnd), placed, area);
                placed.Add(new Rectangle(sp.Location, sp.Size));
                sp.ShowFloating();
                sizes.Add(sp);
            }
        }

        /// <summary>Centre sur la fenêtre, décalé vers le bas s'il chevauche une popup déjà posée.</summary>
        static Point Place(Size size, Rectangle win, List<Rectangle> placed, Rectangle area)
        {
            Rectangle r = new Rectangle(win.Left + (win.Width - size.Width) / 2, win.Top + (win.Height - size.Height) / 2, size.Width, size.Height);
            for (int n = 0; n < 6; n++)
            {
                Rectangle hit = Rectangle.Empty;
                foreach (Rectangle p in placed) { Rectangle q = p; q.Inflate(6, 6); if (q.IntersectsWith(r)) { hit = p; break; } }
                if (hit.IsEmpty) break;
                r.Y = hit.Bottom + 10;
            }
            r.X = Math.Max(area.Left + 6, Math.Min(r.X, area.Right - r.Width - 6));
            r.Y = Math.Max(area.Top + 6, Math.Min(r.Y, area.Bottom - r.Height - 6));
            return r.Location;
        }

        /// <summary>Les fenêtres hors du split (détachées, autres, réduites), à glisser dans une zone.</summary>
        static List<WinRef> ChipList(List<Placed> items)
        {
            HashSet<IntPtr> docked = new HashSet<IntPtr>(items.Where(p => p.Docked).Select(p => p.Hwnd));
            return Win.AllWithMinimized().Where(w => !docked.Contains(w.Hwnd)).OrderBy(w => w.Minimized ? 1 : 0).Take(35).ToList();
        }

        public static void PickLayout(LayoutChoice c)
        {
            if (c.IsCurrent()) return;
            c.ApplyToPrefs();
            WM.ChangeLayoutQuick();
            Rebuild();
        }

        /// <summary>Pendant un glisser : la zone sous le curseur s'allume (sauf celle d'où l'on part).</summary>
        public static void Hover(Point? pt, int fromSlot)
        {
            ZoneMap m = Map;
            if (m == null) return;
            int s = pt.HasValue ? m.HitTest(pt.Value) : -1;
            m.SetHover(s == fromSlot ? -1 : s);
        }

        public static void Drop(DragSource src, Point pt)
        {
            ZoneMap m = Map;
            int slot = m != null ? m.HitTest(pt) : -1;
            if (src.Chip == null)
            {
                // Icône d'une zone : vers une autre zone = échange ; hors des zones = détachée.
                if (slot >= 0) { if (slot != src.Slot) WM.SwapPositions(src.Slot, slot); }
                else WM.DetachSlot(src.Slot);
                AfterDrop();
                return;
            }
            if (slot < 0) { AfterDrop(); return; }
            IntPtr h = src.Chip.Hwnd;
            if (!Win.Alive(h)) { AfterDrop(); return; }
            if (Win.IsMinimized(h))
            {
                // Réduite dans la barre des tâches : on la fait revenir, puis on la place.
                Win.Unminimize(h);
                WaitRestored(h, 0, delegate { WM.Dock(h, slot, true); AfterDrop(); });
            }
            else
            {
                WM.Dock(h, slot, false);
                AfterDrop();
            }
        }

        static void WaitRestored(IntPtr h, int tries, Action then)
        {
            if (!Win.IsMinimized(h) || tries >= 25) { Ui.Delay(150, then); return; }
            Ui.Delay(60, delegate { WaitRestored(h, tries + 1, then); });
        }

        /// <summary>Après un − / + : pourcentages, mini-écran et mini-popups suivent ; le curseur suit le bouton.</summary>
        public static void RefreshShares(SizePopup clicked)
        {
            ZoneMap m = Map;
            if (m != null) m.Invalidate();
            Point delta = Point.Empty;
            Rectangle oldClicked = Rectangle.Empty;
            foreach (SizePopup sp in sizes)
            {
                if (sp.IsDisposed || !Win.Alive(sp.Window)) continue;
                sp.Invalidate();
                Rectangle f = Win.Frame(sp.Window);
                Point loc = new Point(f.Left + (f.Width - sp.Width) / 2, f.Top + (f.Height - sp.Height) / 2);
                if (sp == clicked) { oldClicked = sp.Bounds; delta = new Point(loc.X - sp.Left, loc.Y - sp.Top); }
                sp.Location = loc;
            }
            if (!Prefs.P.CursorFollows || (delta.X == 0 && delta.Y == 0)) return;
            Point c = Cursor.Position;
            if (oldClicked.Contains(c)) Cursor.Position = new Point(c.X + delta.X, c.Y + delta.Y);
        }
    }

    // ------------------------------------------------------------------------------------------
    // Glisser-déposer des icônes
    // ------------------------------------------------------------------------------------------
    sealed class DragSource
    {
        public int Slot = -1;     // icône prise dans une zone
        public WinRef Chip;       // ou icône d'une fenêtre hors du split
        public Bitmap Icon;
        public float Scale = 1;
    }

    static class DragCtl
    {
        static DragSource src;
        static Point start;
        static bool started;
        static GhostForm ghost;

        public static bool Active { get { return src != null; } }
        public static DragSource Source { get { return src; } }

        public static void Begin(DragSource s)
        {
            src = s;
            start = Cursor.Position;
            started = false;
        }

        public static void Move()
        {
            if (src == null) return;
            Point p = Cursor.Position;
            if (!started)
            {
                if (Math.Abs(p.X - start.X) + Math.Abs(p.Y - start.Y) < 5) return;
                started = true;
                ghost = new GhostForm(src.Icon, src.Scale);
                ghost.ShowFloating();
            }
            ghost.Location = new Point(p.X - ghost.Width / 2, p.Y - ghost.Height / 2);
            Quick.Hover(p, src.Slot);
            if (Quick.Map != null) Quick.Map.SetDragging(src.Chip == null ? src.Slot : -1);
        }

        public static void End()
        {
            if (src == null) return;
            DragSource s = src;
            bool was = started;
            src = null;
            started = false;
            if (ghost != null) { ghost.Close(); ghost = null; }
            Quick.Hover(null, -1);
            if (Quick.Map != null) Quick.Map.SetDragging(-1);
            if (!was) return;
            Point pt = Cursor.Position;
            // Après la fin de l'événement souris : la popup va être reconstruite.
            Ui.Delay(1, delegate { Quick.Drop(s, pt); });
        }
    }

    sealed class GhostForm : HudForm
    {
        readonly Bitmap icon;
        public GhostForm(Bitmap icon, float scale) : base(scale, true)
        {
            this.icon = icon;
            BackColor = Color.Magenta;
            TransparencyKey = Color.Magenta;
            Size = new Size((int)(48 * S), (int)(48 * S));
        }
        protected override void OnPaint(PaintEventArgs e)
        {
            if (icon == null) return;
            e.Graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
            e.Graphics.DrawImage(icon, new Rectangle(0, 0, Width, Height));
        }
    }

    // ------------------------------------------------------------------------------------------
    // La popup principale
    // ------------------------------------------------------------------------------------------
    sealed class MainPopup : HudForm
    {
        public readonly ZoneMap Map;

        public MainPopup(float scale, List<Placed> items, Rectangle area, List<WinRef> chips) : base(scale, false)
        {
            int pad = (int)(16 * S), gapY = (int)(12 * S);
            TilesView tiles = new TilesView(S);
            int mapW = (int)(360 * S);
            int mapH = (int)Math.Max(140 * S, Math.Min(250 * S, mapW * (double)area.Height / Math.Max(1, area.Width)));
            Map = new ZoneMap(S, items, new Size(mapW, mapH));
            ChipsView chipsView = new ChipsView(S, chips);
            HintLabel hint1 = new HintLabel(S, chips.Count == 0 ? L.T("No other open window", "Aucune autre fenêtre ouverte") : "");
            HintLabel hint2 = new HintLabel(S, L.T("Drag an icon into a zone · outside the zones to detach it", "Glisse une icône dans une zone · hors des zones pour la détacher"));

            int w = Math.Max(Math.Max(mapW, tiles.Width), Math.Max(chipsView.Width, hint2.Width));
            int y = pad;
            Action<Control> add = delegate (Control c)
            {
                if (c.Height == 0) return;
                c.Location = new Point(pad + (w - c.Width) / 2, y);
                Controls.Add(c);
                y += c.Height + gapY;
            };
            add(tiles);
            add(Map);
            add(chipsView);
            add(hint1);
            add(hint2);
            ClientSize = new Size(w + 2 * pad, y - gapY + pad);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            using (Pen p = new Pen(Color.FromArgb(70, 255, 255, 255))) e.Graphics.DrawRectangle(p, 0, 0, Width - 1, Height - 1);
        }
    }

    sealed class HintLabel : Control
    {
        readonly float s;
        public HintLabel(float scale, string text)
        {
            s = scale;
            Text = text;
            Font = new Font("Segoe UI", 11f * s, GraphicsUnit.Pixel);
            ForeColor = Ui.Dim;
            Size = text.Length == 0 ? Size.Empty : TextRenderer.MeasureText(text, Font);
            SetStyle(ControlStyles.SupportsTransparentBackColor, true);
        }
        protected override void OnPaint(PaintEventArgs e)
        {
            TextRenderer.DrawText(e.Graphics, Text, Font, ClientRectangle, ForeColor, TextFormatFlags.HorizontalCenter);
        }
    }

    /// <summary>Les vignettes de disposition (changement à la volée).</summary>
    sealed class TilesView : Control
    {
        readonly float s;
        readonly Rectangle[] tiles;
        readonly ToolTip tip = new ToolTip();
        int hover = -1;

        public TilesView(float scale)
        {
            s = scale;
            DoubleBuffered = true;
            int tw = (int)(46 * s), th = (int)(30 * s), sp = (int)(10 * s);
            tiles = new Rectangle[LayoutChoice.All.Length];
            for (int i = 0; i < tiles.Length; i++) tiles[i] = new Rectangle(i * (tw + sp), 0, tw, th);
            Size = new Size(tiles.Length * (tw + sp) - sp, th);
            tip.ShowAlways = true;
        }

        int Hit(Point p) { for (int i = 0; i < tiles.Length; i++) if (tiles[i].Contains(p)) return i; return -1; }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            int h = Hit(e.Location);
            if (h != hover) { hover = h; Invalidate(); tip.SetToolTip(this, h >= 0 ? LayoutChoice.All[h].Title : ""); }
        }
        protected override void OnMouseLeave(EventArgs e) { hover = -1; Invalidate(); }
        protected override void OnMouseDown(MouseEventArgs e)
        {
            int h = Hit(e.Location);
            if (h >= 0) Quick.PickLayout(LayoutChoice.All[h]);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.Clear(Parent != null ? Parent.BackColor : Color.Black);
            for (int i = 0; i < tiles.Length; i++)
            {
                LayoutChoice c = LayoutChoice.All[i];
                bool cur = c.IsCurrent();
                RectangleF r = tiles[i];
                r.Inflate(-1, -1);
                Color edge = cur ? Ui.Accent : (hover == i ? Ui.Text : Color.FromArgb(110, 110, 118));
                using (GraphicsPath gp = Ui.RoundRect(r, 4 * s))
                using (SolidBrush bg = new SolidBrush(cur ? Color.FromArgb(60, Ui.Accent) : Color.FromArgb(hover == i ? 40 : 18, 255, 255, 255)))
                using (Pen pen = new Pen(edge, 1.2f * s))
                {
                    g.FillPath(bg, gp);
                    g.DrawPath(pen, gp);
                }
                float pad = 3 * s;
                foreach (RectangleF u in c.Panes)
                {
                    RectangleF pr = new RectangleF(r.X + pad + u.X * (r.Width - 2 * pad) + 1, r.Y + pad + u.Y * (r.Height - 2 * pad) + 1,
                                                   u.Width * (r.Width - 2 * pad) - 2, u.Height * (r.Height - 2 * pad) - 2);
                    using (SolidBrush pb = new SolidBrush(cur ? Ui.Accent : Color.FromArgb(150, 150, 158))) g.FillRectangle(pb, pr);
                }
            }
        }
    }

    /// <summary>Le mini-écran : chaque zone à sa place et à sa taille réelles, avec l'icône de l'app qui l'occupe.</summary>
    sealed class ZoneMap : Control
    {
        readonly float s;
        readonly List<Placed> items;
        int hover = -1, draggingFrom = -1;
        readonly Font small;

        public ZoneMap(float scale, List<Placed> items, Size size)
        {
            s = scale;
            this.items = items;
            Size = size;
            DoubleBuffered = true;
            small = new Font("Segoe UI", 11f * s, GraphicsUnit.Pixel);
        }

        Rectangle[] Zones()
        {
            RectangleF[] norm = Layouts.SlotRects(items.Count);
            int g = (int)Math.Max(2, 3 * s);
            Rectangle[] r = new Rectangle[norm.Length];
            for (int i = 0; i < norm.Length; i++)
            {
                int x = (int)Math.Round(norm[i].Left * Width), y = (int)Math.Round(norm[i].Top * Height);
                int rr = (int)Math.Round(norm[i].Right * Width), b = (int)Math.Round(norm[i].Bottom * Height);
                r[i] = Rectangle.FromLTRB(x + g, y + g, rr - g, b - g);
            }
            return r;
        }

        public int HitTest(Point screen)
        {
            if (IsDisposed) return -1;
            Point p = PointToClient(screen);
            Rectangle[] z = Zones();
            for (int i = 0; i < z.Length && i < items.Count; i++) if (z[i].Contains(p)) return i;
            return -1;
        }

        public void SetHover(int slot) { if (slot != hover) { hover = slot; Invalidate(); } }
        public void SetDragging(int slot) { if (slot != draggingFrom) { draggingFrom = slot; Invalidate(); } }

        protected override void OnMouseDown(MouseEventArgs e)
        {
            if (e.Button != MouseButtons.Left) return;
            Rectangle[] z = Zones();
            for (int i = 0; i < z.Length && i < items.Count; i++)
            {
                if (!z[i].Contains(e.Location) || !items[i].Docked) continue;
                DragSource d = new DragSource();
                d.Slot = i; d.Icon = Win.WindowIcon(items[i].Hwnd); d.Scale = s;
                DragCtl.Begin(d);
                Capture = true;   // la souris reste à nous même hors de la popup
                return;
            }
        }
        protected override void OnMouseMove(MouseEventArgs e) { DragCtl.Move(); }
        protected override void OnMouseUp(MouseEventArgs e) { DragCtl.End(); }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.Clear(Parent != null ? Parent.BackColor : Color.Black);
            Rectangle[] z = Zones();
            for (int i = 0; i < z.Length && i < items.Count; i++)
            {
                Placed it = items[i];
                RectangleF r = z[i];
                float rad = Math.Min(10 * s, Math.Min(r.Width, r.Height) / 4);
                using (GraphicsPath gp = Ui.RoundRect(r, rad))
                {
                    if (hover == i)
                    {
                        using (SolidBrush b = new SolidBrush(Color.FromArgb(90, Ui.Green))) g.FillPath(b, gp);
                        using (Pen p = new Pen(Ui.Green, 2 * s)) g.DrawPath(p, gp);
                    }
                    else if (!it.Docked)
                    {
                        using (SolidBrush b = new SolidBrush(Color.FromArgb(22, Ui.Orange))) g.FillPath(b, gp);
                        using (Pen p = new Pen(Color.FromArgb(220, Ui.Orange), 1.5f * s)) { p.DashStyle = DashStyle.Dash; g.DrawPath(p, gp); }
                    }
                    else
                    {
                        using (SolidBrush b = new SolidBrush(Color.FromArgb(26, 255, 255, 255))) g.FillPath(b, gp);
                    }
                }
                if (!it.Docked || !Win.Alive(it.Hwnd)) continue;
                // L'icône de l'app, et son nom s'il y a la place.
                float side = Math.Min(r.Width, r.Height);
                float d = Math.Max(14 * s, Math.Min(48 * s, side * 0.5f));
                bool name = r.Height > d + 26 * s && r.Width > 70 * s;
                float top = r.Y + (r.Height - d - (name ? 18 * s : 0)) / 2;
                Bitmap ic = Win.WindowIcon(it.Hwnd);
                if (draggingFrom == i)
                {
                    using (System.Drawing.Imaging.ImageAttributes ia = new System.Drawing.Imaging.ImageAttributes())
                    {
                        System.Drawing.Imaging.ColorMatrix cm = new System.Drawing.Imaging.ColorMatrix();
                        cm.Matrix33 = 0.3f;
                        ia.SetColorMatrix(cm);
                        g.DrawImage(ic, Rectangle.Round(new RectangleF(r.X + (r.Width - d) / 2, top, d, d)), 0, 0, ic.Width, ic.Height, GraphicsUnit.Pixel, ia);
                    }
                }
                else g.DrawImage(ic, new RectangleF(r.X + (r.Width - d) / 2, top, d, d));
                if (name)
                {
                    Rectangle tr = Rectangle.Round(new RectangleF(r.X + 4, top + d + 4 * s, r.Width - 8, 16 * s));
                    TextRenderer.DrawText(g, Win.AppName(Win.ExePath(it.Pid)), small, tr, Ui.Dim,
                                          TextFormatFlags.HorizontalCenter | TextFormatFlags.EndEllipsis);
                }
            }
        }
    }

    /// <summary>Les icônes des fenêtres hors du split, à glisser dans une zone.</summary>
    sealed class ChipsView : Control
    {
        readonly float s;
        readonly List<WinRef> chips;
        readonly Rectangle[] cells;
        readonly ToolTip tip = new ToolTip();
        int hover = -1;
        const int PerRow = 8;

        public ChipsView(float scale, List<WinRef> chips)
        {
            s = scale;
            this.chips = chips;
            DoubleBuffered = true;
            tip.ShowAlways = true;
            int c = (int)(38 * s), sp = (int)(6 * s);
            cells = new Rectangle[chips.Count];
            int rows = (chips.Count + PerRow - 1) / PerRow;
            int cols = Math.Min(PerRow, chips.Count);
            for (int i = 0; i < chips.Count; i++)
            {
                int row = i / PerRow, col = i % PerRow;
                int inRow = Math.Min(PerRow, chips.Count - row * PerRow);
                int offset = (cols - inRow) * (c + sp) / 2;   // dernière ligne centrée
                cells[i] = new Rectangle(offset + col * (c + sp), row * (c + sp), c, c);
            }
            Size = chips.Count == 0 ? Size.Empty : new Size(cols * (c + sp) - sp, rows * (c + sp) - sp);
        }

        int Hit(Point p) { for (int i = 0; i < cells.Length; i++) if (cells[i].Contains(p)) return i; return -1; }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            if (DragCtl.Active) { DragCtl.Move(); return; }
            int h = Hit(e.Location);
            if (h != hover)
            {
                hover = h;
                Invalidate();
                if (h >= 0)
                {
                    WinRef w = chips[h];
                    tip.SetToolTip(this, Win.AppName(w.Exe) + " — " + Ui.Short(Win.Title(w.Hwnd), 60) + (w.Minimized ? L.T(" (minimized)", " (réduite)") : ""));
                }
                else tip.SetToolTip(this, "");
            }
        }
        protected override void OnMouseLeave(EventArgs e) { hover = -1; Invalidate(); }
        protected override void OnMouseDown(MouseEventArgs e)
        {
            if (e.Button != MouseButtons.Left) return;
            int h = Hit(e.Location);
            if (h < 0) return;
            DragSource d = new DragSource();
            d.Chip = chips[h]; d.Icon = Win.WindowIcon(chips[h].Hwnd); d.Scale = s;
            DragCtl.Begin(d);
            Capture = true;   // la souris reste à nous même hors de la popup
        }
        protected override void OnMouseUp(MouseEventArgs e) { DragCtl.End(); }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.Clear(Parent != null ? Parent.BackColor : Color.Black);
            for (int i = 0; i < chips.Count; i++)
            {
                RectangleF r = cells[i];
                if (hover == i)
                    using (GraphicsPath gp = Ui.RoundRect(r, 6 * s))
                    using (SolidBrush b = new SolidBrush(Color.FromArgb(40, 255, 255, 255))) g.FillPath(b, gp);
                Bitmap ic = Win.WindowIcon(chips[i].Hwnd);
                RectangleF ir = new RectangleF(r.X + 4 * s, r.Y + 4 * s, r.Width - 8 * s, r.Height - 8 * s);
                if (chips[i].Minimized)
                {
                    using (System.Drawing.Imaging.ImageAttributes ia = new System.Drawing.Imaging.ImageAttributes())
                    {
                        System.Drawing.Imaging.ColorMatrix cm = new System.Drawing.Imaging.ColorMatrix();
                        cm.Matrix33 = 0.45f;   // réduite : plus pâle
                        ia.SetColorMatrix(cm);
                        g.DrawImage(ic, Rectangle.Round(ir), 0, 0, ic.Width, ic.Height, GraphicsUnit.Pixel, ia);
                    }
                }
                else g.DrawImage(ic, ir);
            }
        }
    }

    // ------------------------------------------------------------------------------------------
    // Mini-popup « − 50 % + » au centre d'une zone
    // ------------------------------------------------------------------------------------------
    sealed class SizePopup : HudForm
    {
        public readonly IntPtr Window;
        readonly int index;
        readonly Bitmap icon;
        Rectangle iconR, minusR, pctR, plusR;
        int pressed = 0, hover = 0;   // -1 = −, +1 = +
        readonly System.Windows.Forms.Timer repeat = new System.Windows.Forms.Timer();

        public SizePopup(float scale, int index, IntPtr window) : base(scale, false)
        {
            this.index = index;
            Window = window;
            icon = Win.WindowIcon(window);
            int pad = (int)(10 * S), h = (int)(28 * S), btn = (int)(28 * S), pctW = (int)(54 * S), ic = (int)(20 * S), sp = (int)(6 * S);
            int x = pad;
            iconR = new Rectangle(x, pad + (h - ic) / 2, ic, ic); x += ic + (int)(10 * S);
            minusR = new Rectangle(x, pad, btn, h); x += btn + sp;
            pctR = new Rectangle(x, pad, pctW, h); x += pctW + sp;
            plusR = new Rectangle(x, pad, btn, h); x += btn + pad;
            ClientSize = new Size(x, h + 2 * pad);
            repeat.Tick += delegate { Tick(); };
        }

        int Hit(Point p) { return minusR.Contains(p) ? -1 : (plusR.Contains(p) ? 1 : 0); }

        protected override void OnMouseMove(MouseEventArgs e) { int h = Hit(e.Location); if (h != hover) { hover = h; Invalidate(); } }
        protected override void OnMouseLeave(EventArgs e) { hover = 0; Invalidate(); }

        protected override void OnMouseDown(MouseEventArgs e)
        {
            if (e.Button != MouseButtons.Left) return;
            pressed = Hit(e.Location);
            if (pressed == 0) return;
            if (!Step()) { pressed = 0; return; }
            Capture = true;
            // Un clic = un pas ; rester appuyé = un pas répété au rythme réglé.
            repeat.Interval = 350;
            repeat.Start();
            Invalidate();
        }

        protected override void OnMouseUp(MouseEventArgs e) { StopRepeat(); }

        void StopRepeat() { repeat.Stop(); pressed = 0; Invalidate(); }

        void Tick()
        {
            if (pressed == 0 || (Control.MouseButtons & MouseButtons.Left) == 0 || IsDisposed) { StopRepeat(); return; }
            repeat.Interval = Math.Max(10, 1000 / Math.Max(1, Prefs.P.StepRate));
            if (!Step()) StopRepeat();
        }

        bool Step()
        {
            if (!WM.StepShare(index, pressed)) return false;
            Quick.RefreshShares(this);
            return true;
        }

        protected override void OnFormClosed(FormClosedEventArgs e)
        {
            repeat.Stop();
            repeat.Dispose();
            base.OnFormClosed(e);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            using (Pen border = new Pen(Color.FromArgb(70, 255, 255, 255))) g.DrawRectangle(border, 0, 0, Width - 1, Height - 1);
            if (icon != null) g.DrawImage(icon, iconR);
            DrawButton(g, minusR, "−", -1);
            DrawButton(g, plusR, "+", 1);
            double[] sh = Layouts.Shares(WM.Split.Count);
            string pct = index < sh.Length ? ((int)Math.Round(sh[index] * 100)) + " %" : "";
            using (Font f = new Font("Segoe UI Semibold", 15f * S, GraphicsUnit.Pixel))
                TextRenderer.DrawText(g, pct, f, pctR, Ui.Text, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);
        }

        void DrawButton(Graphics g, Rectangle r, string label, int which)
        {
            int a = pressed == which ? 90 : (hover == which ? 55 : 28);
            using (GraphicsPath gp = Ui.RoundRect(r, 7 * S))
            using (SolidBrush b = new SolidBrush(Color.FromArgb(a, 255, 255, 255))) g.FillPath(b, gp);
            using (Font f = new Font("Segoe UI Semibold", 17f * S, GraphicsUnit.Pixel))
                TextRenderer.DrawText(g, label, f, r, Ui.Text, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);
        }
    }
}
