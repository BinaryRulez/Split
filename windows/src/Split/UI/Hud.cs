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
    // Fenêtres flottantes de Split : toujours devant, sans voler le clavier à l'app en cours
    // ------------------------------------------------------------------------------------------
    class HudForm : Form
    {
        protected readonly float S;   // échelle de l'écran (1 = 100 %)
        readonly bool clickThrough;

        public HudForm(float scale, bool clickThrough)
        {
            S = scale;
            this.clickThrough = clickThrough;
            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            TopMost = true;
            StartPosition = FormStartPosition.Manual;
            AutoScaleMode = AutoScaleMode.None;
            BackColor = Color.FromArgb(34, 34, 38);
            ForeColor = Ui.Text;
            DoubleBuffered = true;
            Font = new Font("Segoe UI", 12f * S, GraphicsUnit.Pixel);
        }

        protected override bool ShowWithoutActivation { get { return true; } }

        protected override CreateParams CreateParams
        {
            get
            {
                CreateParams cp = base.CreateParams;
                cp.ExStyle |= Native.WS_EX_TOOLWINDOW | Native.WS_EX_NOACTIVATE | Native.WS_EX_TOPMOST;
                if (clickThrough) cp.ExStyle |= Native.WS_EX_TRANSPARENT | Native.WS_EX_LAYERED;
                return cp;
            }
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == Native.WM_MOUSEACTIVATE) { m.Result = new IntPtr(Native.MA_NOACTIVATE); return; }
            base.WndProc(ref m);
        }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            try
            {
                int round = 2;   // coins arrondis (Windows 11)
                Native.DwmSetWindowAttribute(Handle, Native.DWMWA_WINDOW_CORNER_PREFERENCE, ref round, 4);
            }
            catch (Exception) { }
        }

        /// <summary>Affiche sans activer, au-dessus de tout.</summary>
        public void ShowFloating()
        {
            Show();
            Native.SetWindowPos(Handle, new IntPtr(-1) /* HWND_TOPMOST */, 0, 0, 0, 0,
                                Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOACTIVATE);
        }
    }

    // ------------------------------------------------------------------------------------------
    // Petit message en bas de l'écran
    // ------------------------------------------------------------------------------------------
    sealed class Toast : HudForm
    {
        static Toast current;
        readonly string text;
        readonly Color color;
        readonly System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer();
        int ticks;

        Toast(string text, Color color, float scale) : base(scale, true)
        {
            this.text = text;
            this.color = color;
            Opacity = 0;
            Size textSize = TextRenderer.MeasureText(text, Font);
            Width = (int)Math.Max(230 * S, Math.Min(640 * S, textSize.Width + 64 * S));
            Height = (int)(52 * S);
            timer.Interval = 30;
            timer.Tick += delegate
            {
                ticks++;
                // Jamais tout à fait 1 : la fenêtre reste « transparente » aux clics de bout en bout.
                if (ticks <= 5) Opacity = Math.Min(0.97, ticks / 5.0);
                else if (ticks > 45) { Opacity = Math.Max(0, 0.97 - (ticks - 45) / 8.0); if (ticks >= 53) { timer.Stop(); Close(); } }
            };
        }

        public static void Show(string text, Color color)
        {
            if (!Prefs.P.ShowToast) return;
            if (current != null && !current.IsDisposed) current.Close();
            Rectangle wa = Screen.FromPoint(Cursor.Position).WorkingArea;
            Toast t = new Toast(text, color, Native.ScaleAt(new Point(wa.Left + wa.Width / 2, wa.Bottom - 10)));
            t.Location = new Point(wa.Left + (wa.Width - t.Width) / 2, wa.Bottom - t.Height - (int)(70 * t.S));
            current = t;
            t.ShowFloating();
            t.timer.Start();
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            float d = 12 * S;
            using (SolidBrush b = new SolidBrush(color)) g.FillEllipse(b, 20 * S, (Height - d) / 2f, d, d);
            Rectangle tr = new Rectangle((int)(44 * S), 0, Width - (int)(52 * S), Height);
            TextRenderer.DrawText(g, text, Font, tr, Ui.Text, TextFormatFlags.VerticalCenter | TextFormatFlags.Left | TextFormatFlags.EndEllipsis);
        }

        protected override void OnFormClosed(FormClosedEventArgs e)
        {
            timer.Stop();
            timer.Dispose();
            if (current == this) current = null;
            base.OnFormClosed(e);
        }
    }

    // ------------------------------------------------------------------------------------------
    // Boîtes de dialogue (toujours au premier plan)
    // ------------------------------------------------------------------------------------------
    static class Dialogs
    {
        static Form MakeForm(string title, out FlowLayoutPanel buttons)
        {
            Form f = new Form();
            f.Text = title;
            f.FormBorderStyle = FormBorderStyle.FixedDialog;
            f.MaximizeBox = false; f.MinimizeBox = false;
            f.StartPosition = FormStartPosition.CenterScreen;
            f.TopMost = true;
            f.ShowInTaskbar = true;
            f.AutoScaleMode = AutoScaleMode.Dpi;
            f.Font = new Font("Segoe UI", 9f);
            f.AutoSize = true;
            f.AutoSizeMode = AutoSizeMode.GrowAndShrink;
            f.Padding = new Padding(14);
            buttons = new FlowLayoutPanel();
            buttons.FlowDirection = FlowDirection.RightToLeft;
            buttons.AutoSize = true;
            buttons.Dock = DockStyle.Fill;
            buttons.Margin = new Padding(0, 12, 0, 0);
            f.Shown += delegate { Win.Activate(f.Handle); f.Activate(); };
            return f;
        }

        /// <summary>Demande un texte. null = annulé.</summary>
        public static string Prompt(string title, string message, string initial, string okLabel)
        {
            FlowLayoutPanel buttons;
            using (Form f = MakeForm(title, out buttons))
            {
                TableLayoutPanel t = new TableLayoutPanel();
                t.AutoSize = true; t.ColumnCount = 1; t.Dock = DockStyle.Fill;
                Label l = new Label(); l.Text = message; l.AutoSize = true; l.MaximumSize = new Size(420, 0);
                TextBox box = new TextBox(); box.Text = initial ?? ""; box.Width = 360; box.Margin = new Padding(0, 10, 0, 0);
                Button ok = new Button(); ok.Text = okLabel; ok.DialogResult = DialogResult.OK; ok.AutoSize = true;
                Button cancel = new Button(); cancel.Text = L.T("Cancel", "Annuler"); cancel.DialogResult = DialogResult.Cancel; cancel.AutoSize = true;
                buttons.Controls.Add(ok); buttons.Controls.Add(cancel);
                t.Controls.Add(l); t.Controls.Add(box); t.Controls.Add(buttons);
                f.Controls.Add(t);
                f.AcceptButton = ok; f.CancelButton = cancel;
                f.Shown += delegate { box.Focus(); box.SelectAll(); };
                return f.ShowDialog() == DialogResult.OK ? box.Text.Trim() : null;
            }
        }

        /// <summary>Demande une confirmation.</summary>
        public static bool Ask(string title, string message, string okLabel)
        {
            FlowLayoutPanel buttons;
            using (Form f = MakeForm(title, out buttons))
            {
                TableLayoutPanel t = new TableLayoutPanel();
                t.AutoSize = true; t.ColumnCount = 1; t.Dock = DockStyle.Fill;
                Label l = new Label(); l.Text = message; l.AutoSize = true; l.MaximumSize = new Size(420, 0);
                Button ok = new Button(); ok.Text = okLabel; ok.DialogResult = DialogResult.OK; ok.AutoSize = true;
                Button cancel = new Button(); cancel.Text = L.T("Cancel", "Annuler"); cancel.DialogResult = DialogResult.Cancel; cancel.AutoSize = true;
                buttons.Controls.Add(ok); buttons.Controls.Add(cancel);
                t.Controls.Add(l); t.Controls.Add(buttons);
                f.Controls.Add(t);
                f.AcceptButton = ok; f.CancelButton = cancel;
                return f.ShowDialog() == DialogResult.OK;
            }
        }
    }
}
