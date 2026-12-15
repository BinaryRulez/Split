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
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Win32;

namespace SplitApp
{
    // ------------------------------------------------------------------------------------------
    // Raccourci global (Ctrl + Alt + S par défaut)
    // ------------------------------------------------------------------------------------------
    sealed class HotkeyWindow : NativeWindow
    {
        public Action Pressed;
        public HotkeyWindow() { CreateHandle(new CreateParams()); }
        protected override void WndProc(ref Message m)
        {
            if (m.Msg == Native.WM_HOTKEY && Pressed != null) Pressed();
            base.WndProc(ref m);
        }
    }

    // ------------------------------------------------------------------------------------------
    // L'icône dans la zone de notification et son menu
    // ------------------------------------------------------------------------------------------
    sealed class TrayApp : ApplicationContext
    {
        readonly NotifyIcon tray = new NotifyIcon();
        readonly ContextMenuStrip menu = new ContextMenuStrip();
        readonly HotkeyWindow hotkey = new HotkeyWindow();
        readonly System.Windows.Forms.Timer poll = new System.Windows.Forms.Timer();
        Icon currentIcon;
        readonly SynchronizationContext ui;
        readonly EventWaitHandle exitEvent;
        readonly RegisteredWaitHandle exitWait;
        bool updateChecking, exiting;

        static readonly uint[][] HotPresets = new uint[][]
        {
            new uint[] { Native.MOD_CONTROL | Native.MOD_ALT, (uint)Keys.S },
            new uint[] { Native.MOD_CONTROL | Native.MOD_ALT, (uint)Keys.Space },
            new uint[] { Native.MOD_CONTROL | Native.MOD_ALT, (uint)Keys.Enter },
            new uint[] { Native.MOD_CONTROL | Native.MOD_SHIFT, (uint)Keys.S },
            new uint[] { Native.MOD_WIN | Native.MOD_ALT, (uint)Keys.S }
        };
        static readonly int[] QuickPresets = new int[]
        {
            KeyHook.CTRL | KeyHook.ALT, KeyHook.CTRL | KeyHook.SHIFT, KeyHook.CTRL | KeyHook.WIN, KeyHook.ALT | KeyHook.WIN
        };
        static readonly int[] GapPresets = new int[] { 0, 4, 8, 12, 16, 24 };
        static readonly int[] RatePresets = new int[] { 5, 10, 15, 20, 30, 40, 60 };

        public TrayApp(bool firstRun, bool updated)
        {
            if (SynchronizationContext.Current == null)
                SynchronizationContext.SetSynchronizationContext(new WindowsFormsSynchronizationContext());
            ui = SynchronizationContext.Current;

            menu.ShowImageMargin = true;
            menu.ShowCheckMargin = true;
            menu.Opening += delegate { BuildMenu(); };
            tray.ContextMenuStrip = menu;
            tray.MouseClick += delegate (object s, MouseEventArgs e) { if (e.Button == MouseButtons.Left) WM.Toggle(null); };
            UpdateIcon();
            tray.Visible = true;
            WM.Changed += UpdateIcon;

            hotkey.Pressed = delegate { WM.Toggle(null); };
            RegisterHotkey(false);

            poll.Interval = 120;
            poll.Tick += delegate { WM.Poll(); };
            poll.Start();
            KeyHook.Install();

            // Signal from the installer or the uninstaller: exit now (update, uninstall).
            exitEvent = new EventWaitHandle(false, EventResetMode.AutoReset, Instance.ExitEventName);
            exitWait = ThreadPool.RegisterWaitForSingleObject(exitEvent, delegate { ui.Post(delegate { Quit(); }, null); }, null, Timeout.Infinite, true);

            if (Prefs.P.FirstRun || firstRun)
            {
                Prefs.P.Save();
                Ui.Delay(900, delegate { Toast.Show(L.F("Split is ready: {0} to split", "Split est prêt : {0} pour splitter", HotkeyLabel(Prefs.P.HotMods, Prefs.P.HotKey)), Ui.Green); });
            }
            else if (updated)
            {
                Ui.Delay(900, delegate { Toast.Show(L.F("Split updated to {0}", "Split est passé en version {0}", AppInfo.VersionText), Ui.Green); });
            }
        }

        // ---- Raccourci ----

        static string KeyName(uint vk)
        {
            switch ((Keys)vk)
            {
                case Keys.Space: return L.T("Space", "Espace");
                case Keys.Enter: return L.T("Enter", "Entrée");
                default: return ((Keys)vk).ToString();
            }
        }

        static string HotkeyLabel(uint mods, uint vk)
        {
            List<string> l = new List<string>();
            if ((mods & Native.MOD_CONTROL) != 0) l.Add("Ctrl");
            if ((mods & Native.MOD_WIN) != 0) l.Add("Win");
            if ((mods & Native.MOD_ALT) != 0) l.Add("Alt");
            if ((mods & Native.MOD_SHIFT) != 0) l.Add(L.T("Shift", "Maj"));
            l.Add(KeyName(vk));
            return string.Join(" + ", l.ToArray());
        }

        void RegisterHotkey(bool announce)
        {
            Native.UnregisterHotKey(hotkey.Handle, 1);
            Prefs p = Prefs.P;
            string label = HotkeyLabel(p.HotMods, p.HotKey);
            if (!Native.RegisterHotKey(hotkey.Handle, 1, p.HotMods | Native.MOD_NOREPEAT, p.HotKey))
                Toast.Show(L.F("{0} is already used by another app: pick another shortcut (right-click the icon)", "{0} est déjà pris par une autre app : choisis un autre raccourci (clic droit sur l'icône)", label), Ui.Orange);
            else if (announce)
                Toast.Show(L.T("Shortcut: ", "Raccourci : ") + label, Ui.Green);
        }

        // ---- Icône ----

        void UpdateIcon()
        {
            bool active = WM.Active;
            int free = active ? WM.FreeCount : 0;
            int size = Math.Max(16, SystemInformation.SmallIconSize.Width);
            Icon old = currentIcon;
            using (Bitmap bmp = new Bitmap(size, size))
            {
                using (Graphics g = Graphics.FromImage(bmp))
                {
                    g.SmoothingMode = SmoothingMode.AntiAlias;
                    g.Clear(Color.Transparent);
                    float u = size / 16f;
                    Color pane = active ? Ui.Accent : Color.FromArgb(128, 140, 160);
                    using (SolidBrush b = new SolidBrush(pane))
                    {
                        using (GraphicsPath l = Ui.RoundRect(new RectangleF(1 * u, 2 * u, 6.5f * u, 12 * u), 1.8f * u)) g.FillPath(b, l);
                        using (GraphicsPath r = Ui.RoundRect(new RectangleF(8.5f * u, 2 * u, 6.5f * u, 12 * u), 1.8f * u)) g.FillPath(b, r);
                    }
                    if (active)
                    {
                        RectangleF badge = new RectangleF(8.5f * u, 8.5f * u, 7 * u, 7 * u);
                        using (SolidBrush w = new SolidBrush(Color.White)) g.FillEllipse(w, badge);
                        badge.Inflate(-1.2f * u, -1.2f * u);
                        using (SolidBrush c = new SolidBrush(free > 0 ? Ui.Orange : Ui.Green)) g.FillEllipse(c, badge);
                    }
                }
                IntPtr h = bmp.GetHicon();
                currentIcon = (Icon)Icon.FromHandle(h).Clone();
                Native.DestroyIcon(h);
            }
            tray.Icon = currentIcon;
            if (old != null) old.Dispose();
            string tip = !active ? L.T("Split - click: split · right-click: settings", "Split - clic : splitter · clic droit : réglages")
                       : (free == 0 ? L.T("Split is on - click: put back as before", "Split est actif - clic : remettre comme avant")
                                    : L.T("Split is on - ", "Split est actif - ") + L.FreeZones(free));
            tray.Text = Ui.Short(tip, 63);
        }

        // ---- Menu ----

        static ToolStripMenuItem Item(string text, Action onClick, bool isChecked)
        {
            ToolStripMenuItem it = new ToolStripMenuItem(text);
            it.Checked = isChecked;
            if (onClick != null) it.Click += delegate { onClick(); };
            return it;
        }

        static ToolStripMenuItem Header(string text)
        {
            ToolStripMenuItem it = new ToolStripMenuItem(text);
            it.Enabled = false;
            return it;
        }

        void BuildMenu()
        {
            Prefs p = Prefs.P;
            ToolStripItemCollection m = menu.Items;
            m.Clear();
            string hk = HotkeyLabel(p.HotMods, p.HotKey);
            bool active = WM.Active;

            if (active)
            {
                int free = WM.FreeCount;
                ToolStripMenuItem st = Header(free == 0 ? L.T("●  Split is on", "●  Split est actif")
                    : L.T("●  Split is on — ", "●  Split est actif — ") + L.FreeZones(free));
                st.Enabled = true;
                st.ForeColor = free == 0 ? Color.FromArgb(30, 140, 60) : Color.FromArgb(200, 110, 0);
                st.Font = new Font(menu.Font, FontStyle.Bold);
                m.Add(st);
                if (free > 0 && p.QuickSwap) m.Add(Header(L.F("Hold {0} to fill the free zones", "Maintiens {0} pour remplir les zones libres", KeyHook.Label(p.QuickMods))));
            }
            ToolStripMenuItem toggle = Item(active ? L.T("Put back as before", "Remettre comme avant") : L.T("Split now", "Splitter maintenant"), delegate { WM.Toggle(null); }, false);
            toggle.ShortcutKeyDisplayString = hk;
            toggle.Font = new Font(menu.Font, FontStyle.Bold);
            m.Add(toggle);
            m.Add(new ToolStripSeparator());

            // Dispositions
            int deskNo = Desktops.All().Length > 1 ? Desktops.Number(WM.Desk) : 0;
            m.Add(Header(deskNo > 0 && p.PerDesktop ? L.F("Arrange — desktop {0}", "Organiser — bureau {0}", deskNo) : L.T("Arrange", "Organiser")));
            foreach (LayoutChoice c in LayoutChoice.All)
            {
                LayoutChoice cc = c;
                ToolStripMenuItem it = Item(c.Title, delegate
                {
                    cc.ApplyToPrefs();
                    if (WM.Active) { WM.ChangeLayoutQuick(); Quick.Rebuild(); }
                }, c.IsCurrent());
                it.Image = LayoutGlyph(c);
                m.Add(it);
            }
            m.Add(new ToolStripSeparator());
            m.Add(SlotsMenu());
            m.Add(RatioMenu());
            m.Add(GapMenu());
            m.Add(TemplatesMenu());
            m.Add(new ToolStripSeparator());
            m.Add(QuickMenu());
            m.Add(HotkeyMenu());
            m.Add(Item(L.T("Show notifications", "Afficher les notifications"), delegate { p.ShowToast = !p.ShowToast; p.Save(); }, p.ShowToast));
            m.Add(Item(L.T("One layout per virtual desktop", "Une disposition par bureau virtuel"), delegate { p.PerDesktop = !p.PerDesktop; p.Save(); }, p.PerDesktop));
            m.Add(Item(L.T("Start with Windows", "Lancer au démarrage de Windows"), delegate { Installer.SetAutostart(!Installer.Autostart); }, Installer.Autostart));
            m.Add(LanguageMenu());
            m.Add(new ToolStripSeparator());
            m.Add(Header(L.F("Split {0} for Windows", "Split {0} pour Windows", AppInfo.VersionText)));
            ToolStripMenuItem upd = Item(updateChecking ? L.T("Checking for updates…", "Recherche de mise à jour…") : L.T("Check for updates", "Rechercher une mise à jour"), CheckForUpdate, false);
            upd.Enabled = !updateChecking;
            m.Add(upd);
            m.Add(Item(L.T("Website (GitHub)", "Site web (GitHub)"), delegate { OpenUrl(AppInfo.RepoUrl); }, false));
            m.Add(Item(L.T("Uninstall Split…", "Désinstaller Split…"), Uninstall, false));
            m.Add(Item(L.T("Quit Split", "Quitter Split"), delegate { Quit(); }, false));
        }

        static Bitmap LayoutGlyph(LayoutChoice c)
        {
            Bitmap b = new Bitmap(22, 16);
            using (Graphics g = Graphics.FromImage(b))
            {
                g.Clear(Color.Transparent);
                using (Pen pen = new Pen(Color.FromArgb(90, 90, 100)))
                using (SolidBrush br = new SolidBrush(Color.FromArgb(120, 130, 150)))
                    foreach (RectangleF u in c.Panes)
                    {
                        RectangleF r = new RectangleF(1 + u.X * 20, 1 + u.Y * 14, u.Width * 20 - 1.5f, u.Height * 14 - 1.5f);
                        g.FillRectangle(br, r);
                    }
            }
            return b;
        }

        ToolStripMenuItem SlotsMenu()
        {
            Prefs p = Prefs.P;
            int n = WM.Active ? WM.Split.Count : p.Count;
            ToolStripMenuItem root = new ToolStripMenuItem(L.T("Window order", "Ordre des fenêtres"));
            string[] names = Layouts.PositionNames(n);
            List<WinRef> all = Win.AllWithMinimized();
            List<string> apps = new List<string>();
            foreach (WinRef w in all) if (!apps.Contains(w.Exe)) apps.Add(w.Exe);
            for (int i = 0; i < n && i < 4; i++)
            {
                int slot = i;
                string raw = p.Slots[i] ?? "";
                SlotChoice sc = new SlotChoice(raw);
                ToolStripMenuItem pos = new ToolStripMenuItem(names[Math.Min(i, names.Length - 1)] + "  —  " + SlotLabel(sc));
                pos.DropDownItems.Add(Item(L.T("Automatic (most recent window)", "Automatique (fenêtre la plus récente)"), delegate { SetSlot(slot, ""); }, raw.Length == 0));
                pos.DropDownItems.Add(new ToolStripSeparator());
                List<string> list = new List<string>(apps);
                if (sc.App.Length > 0 && !list.Contains(sc.App)) list.Add(sc.App);
                foreach (string exe in list)
                {
                    string app = exe;
                    List<WinRef> wins = all.Where(w => w.Exe == app).ToList();
                    bool detailed = wins.Count > 1 || (sc.App == app && sc.Hwnd != IntPtr.Zero);
                    ToolStripMenuItem ai = Item(Win.AppName(app) + (detailed ? L.T(" — most recent window", " — fenêtre la plus récente") : "") + (wins.Count == 0 ? L.T(" (closed)", " (fermée)") : ""),
                                                delegate { SetSlot(slot, app); }, raw == app);
                    ai.Image = Win.ExeIcon(app);
                    pos.DropDownItems.Add(ai);
                    if (!detailed) continue;
                    foreach (WinRef w in wins)
                    {
                        string code = SlotChoice.Encode(app, w.Hwnd);
                        ToolStripMenuItem wi = Item("      " + Ui.Short(Win.Title(w.Hwnd), 50) + (w.Minimized ? L.T(" (minimized)", " (réduite)") : ""),
                                                    delegate { SetSlot(slot, code); }, raw == code);
                        pos.DropDownItems.Add(wi);
                    }
                }
                root.DropDownItems.Add(pos);
            }
            root.DropDownItems.Add(new ToolStripSeparator());
            root.DropDownItems.Add(Item(L.T("Set all back to automatic", "Tout remettre en automatique"), delegate
            {
                for (int i = 0; i < 4; i++) p.Slots[i] = "";
                p.Save();
            }, false));
            return root;
        }

        static string SlotLabel(SlotChoice sc)
        {
            if (sc.App.Length == 0) return L.T("Automatic", "Automatique");
            string name = Win.AppName(sc.App);
            if (sc.Hwnd == IntPtr.Zero) return name;
            if (Win.Alive(sc.Hwnd)) return name + " — " + Ui.Short(Win.Title(sc.Hwnd), 30);
            return name + L.T(" (window closed)", " (fenêtre fermée)");
        }

        static void SetSlot(int i, string raw)
        {
            Prefs.P.Slots[i] = raw;
            Prefs.P.Save();
            if (WM.Active) WM.ReplaceSlot(i, raw);
        }

        ToolStripMenuItem RatioMenu()
        {
            Prefs p = Prefs.P;
            int n = WM.Active ? WM.Split.Count : p.Count;
            string kd = Layouts.Kind(n, p);
            double[] cur = p.Ratios(kd);
            ToolStripMenuItem root = new ToolStripMenuItem(L.T("Proportions  —  ", "Répartition  —  ") + Layouts.SharesLabel(Layouts.Shares(kd, cur[0], cur[1])));
            double[][] presets;
            if (Layouts.RatioPresets.TryGetValue(kd, out presets))
                foreach (double[] pr in presets)
                {
                    double[] v = pr;
                    bool on = Math.Abs(v[0] - cur[0]) < 0.01 && Math.Abs(v[1] - cur[1]) < 0.01;
                    root.DropDownItems.Add(Item(Layouts.SharesLabel(Layouts.Shares(kd, v[0], v[1])),
                                                delegate { p.SetRatios(kd, v[0], v[1]); WM.Relayout(); }, on));
                }
            root.DropDownItems.Add(new ToolStripSeparator());
            root.DropDownItems.Add(Item(L.T("Back to the default proportions", "Rétablir la répartition par défaut"), delegate { p.RatioTable.Remove(kd); p.Save(); WM.Relayout(); }, false));
            root.DropDownItems.Add(Item(L.T("Follow when I resize a window", "Suivre quand je redimensionne une fenêtre"), delegate { p.FollowResize = !p.FollowResize; p.Save(); }, p.FollowResize));
            ToolStripMenuItem rate = new ToolStripMenuItem(L.F("Speed of − / + when held: {0} %/s", "Vitesse de − / + maintenu : {0} %/s", p.StepRate));
            foreach (int r in RatePresets)
            {
                int rr = r;
                rate.DropDownItems.Add(Item(L.F("{0} per second   (1 % every {1} ms)", "{0} par seconde   (1 % toutes les {1} ms)", r, (int)Math.Round(1000.0 / r)),
                                            delegate { p.StepRate = rr; p.Save(); }, p.StepRate == r));
            }
            root.DropDownItems.Add(rate);
            return root;
        }

        ToolStripMenuItem GapMenu()
        {
            Prefs p = Prefs.P;
            ToolStripMenuItem root = new ToolStripMenuItem(L.T("Spacing  —  ", "Espacement  —  ") + p.Gap + " px");
            foreach (int g in GapPresets)
            {
                int gg = g;
                root.DropDownItems.Add(Item(g == 0 ? L.T("None", "Aucun") : g + " px", delegate { p.Gap = gg; p.Save(); WM.Relayout(); }, p.Gap == g));
            }
            return root;
        }

        ToolStripMenuItem TemplatesMenu()
        {
            Prefs p = Prefs.P;
            Template current = p.Templates.FirstOrDefault(t => t.Matches());
            ToolStripMenuItem root = new ToolStripMenuItem("Templates" + (current != null ? "  —  " + current.Name : ""));
            root.DropDownItems.Add(Item(L.T("Save the current setup…", "Enregistrer la configuration actuelle…"), SaveTemplate, false));
            root.DropDownItems.Add(new ToolStripSeparator());
            if (p.Templates.Count == 0)
            {
                root.DropDownItems.Add(Header(L.T("No saved template", "Aucun template enregistré")));
                return root;
            }
            root.DropDownItems.Add(Header(L.T("Load", "Charger")));
            foreach (Template t in p.Templates)
            {
                Template tt = t;
                ToolStripMenuItem it = Item(t.Name, delegate { LoadTemplate(tt); }, t == current);
                it.ShortcutKeyDisplayString = t.Summary();   // résumé en gris, à droite
                root.DropDownItems.Add(it);
            }
            root.DropDownItems.Add(new ToolStripSeparator());
            ToolStripMenuItem del = new ToolStripMenuItem(L.T("Delete", "Supprimer"));
            foreach (Template t in p.Templates)
            {
                Template tt = t;
                del.DropDownItems.Add(Item(t.Name, delegate { DeleteTemplate(tt); }, false));
            }
            root.DropDownItems.Add(del);
            return root;
        }

        void SaveTemplate()
        {
            Prefs p = Prefs.P;
            Template draft = Template.FromCurrent("");
            draft.Slots = WM.CurrentSlotChoices();   // les fenêtres réellement en place, pas « auto »
            Template match = p.Templates.FirstOrDefault(t => t.Matches());
            string name = Dialogs.Prompt(L.T("Save a template", "Enregistrer un template"),
                L.F("Current setup: {0}\nGive it a name to bring it back in one click.", "Configuration actuelle : {0}\nDonne-lui un nom pour la retrouver d'un clic.", draft.Summary()),
                match != null ? match.Name : "", L.T("Save", "Enregistrer"));
            if (string.IsNullOrEmpty(name)) return;
            draft.Name = name;
            int k = p.Templates.FindIndex(t => string.Equals(t.Name, name, StringComparison.OrdinalIgnoreCase));
            if (k >= 0)
            {
                if (!Dialogs.Ask(L.T("Replace the template", "Remplacer le template"), L.F("A template is already called “{0}”. Replace it with the current setup?", "Un template s'appelle déjà « {0} ». Le remplacer par la configuration actuelle ?", p.Templates[k].Name), L.T("Replace", "Remplacer"))) return;
                p.Templates[k] = draft;
            }
            else p.Templates.Add(draft);
            p.Slots = (string[])draft.Slots.Clone();
            p.Save();
            Toast.Show(L.T("Template saved", "Template enregistré"), Ui.Green);
        }

        static void LoadTemplate(Template t)
        {
            t.Apply();
            if (WM.Active) WM.Restore();   // d'abord comme avant, pour garder les vraies positions d'origine
            string message = L.F("“{0}” loaded", "« {0} » chargé", Ui.Short(t.Name, 24));
            Ui.Delay(300, delegate
            {
                WM.WhenSlotsReady(t.Slots, t.Count, DateTime.Now.AddSeconds(2.5), delegate { if (!WM.Active) WM.Toggle(message); });
            });
        }

        static void DeleteTemplate(Template t)
        {
            if (!Dialogs.Ask(L.T("Delete the template", "Supprimer le template"), L.F("Delete the template “{0}”? This cannot be undone.", "Supprimer le template « {0} » ? Cette action est définitive.", t.Name), L.T("Delete", "Supprimer"))) return;
            Prefs.P.Templates.Remove(t);
            Prefs.P.Save();
        }

        ToolStripMenuItem QuickMenu()
        {
            Prefs p = Prefs.P;
            ToolStripMenuItem root = new ToolStripMenuItem(L.T("Quick placement  —  ", "Positionnement rapide  —  ") + (p.QuickSwap ? L.T("hold ", "maintenir ") + KeyHook.Label(p.QuickMods) : L.T("off", "désactivé")));
            root.DropDownItems.Add(Item(L.T("Turn on quick placement", "Activer le positionnement rapide"), delegate { p.QuickSwap = !p.QuickSwap; p.Save(); Quick.Dismiss(); }, p.QuickSwap));
            root.DropDownItems.Add(new ToolStripSeparator());
            root.DropDownItems.Add(Header(L.T("Keys to hold", "Touches à maintenir")));
            foreach (int q in QuickPresets)
            {
                int qq = q;
                ToolStripMenuItem it = Item(KeyHook.Label(q) + (q == (KeyHook.CTRL | KeyHook.ALT) ? L.T("   (left Alt)", "   (Alt de gauche)") : ""),
                                            delegate { p.QuickMods = qq; p.Save(); Toast.Show(L.T("Quick placement: ", "Positionnement rapide : ") + KeyHook.Label(qq), Ui.Green); },
                                            p.QuickMods == q);
                it.Enabled = p.QuickSwap;
                root.DropDownItems.Add(it);
            }
            root.DropDownItems.Add(new ToolStripSeparator());
            ToolStripMenuItem cf = Item(L.T("The pointer follows the − / + buttons", "Le curseur suit les boutons − / +"), delegate { p.CursorFollows = !p.CursorFollows; p.Save(); }, p.CursorFollows);
            cf.Enabled = p.QuickSwap;
            root.DropDownItems.Add(cf);
            return root;
        }

        ToolStripMenuItem HotkeyMenu()
        {
            Prefs p = Prefs.P;
            ToolStripMenuItem root = new ToolStripMenuItem(L.T("Shortcut  —  ", "Raccourci  —  ") + HotkeyLabel(p.HotMods, p.HotKey));
            foreach (uint[] h in HotPresets)
            {
                uint[] hh = h;
                root.DropDownItems.Add(Item(HotkeyLabel(h[0], h[1]), delegate
                {
                    p.HotMods = hh[0]; p.HotKey = hh[1]; p.Save();
                    RegisterHotkey(true);
                }, p.HotMods == h[0] && p.HotKey == h[1]));
            }
            return root;
        }

        // ---- Langue, mises à jour, désinstallation ----

        ToolStripMenuItem LanguageMenu()
        {
            Prefs p = Prefs.P;
            ToolStripMenuItem root = new ToolStripMenuItem("Language / Langue");
            root.DropDownItems.Add(Item(L.T("Automatic (Windows language)", "Automatique (langue de Windows)"), delegate { SetLanguage("auto"); }, p.Language == "auto"));
            root.DropDownItems.Add(new ToolStripSeparator());
            root.DropDownItems.Add(Item("English", delegate { SetLanguage("en"); }, p.Language == "en"));
            root.DropDownItems.Add(Item("Français", delegate { SetLanguage("fr"); }, p.Language == "fr"));
            return root;
        }

        void SetLanguage(string lang)
        {
            Prefs.P.Language = lang;
            Prefs.P.Save();
            L.Apply(lang);
            UpdateIcon();
        }

        static void OpenUrl(string url)
        {
            try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); }
            catch (Exception ex) { Log.Error("Open " + url, ex); }
        }

        void CheckForUpdate()
        {
            if (updateChecking) return;
            updateChecking = true;
            Task.Run(delegate
            {
                Updater.ReleaseInfo r = null;
                Exception error = null;
                try { r = Updater.GetLatest(); }
                catch (Exception ex) { error = ex; Log.Error("Update check", ex); }
                ui.Post(delegate { OnLatest(r, error); }, null);
            });
        }

        void OnLatest(Updater.ReleaseInfo r, Exception error)
        {
            updateChecking = false;
            if (error != null)
            {
                MessageBox.Show(L.F("Could not check for updates: {0}", "Impossible de rechercher une mise à jour : {0}", error.Message), AppInfo.Name, MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            if (!Updater.IsNewer(r))
            {
                MessageBox.Show(L.F("You have the latest version ({0}).", "Tu as la dernière version ({0}).", AppInfo.VersionText), AppInfo.Name, MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            string text = L.F("Split {0} is available (you have {1}).\n\nInstall it now? Split restarts automatically; your settings and templates are kept.",
                              "Split {0} est disponible (tu as la {1}).\n\nL'installer maintenant ? Split redémarre tout seul, tes réglages et tes templates sont conservés.",
                              r.Version.ToString(3), AppInfo.VersionText);
            if (MessageBox.Show(text, L.T("Update available", "Mise à jour disponible"), MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            updateChecking = true;
            Task.Run(delegate
            {
                try { Updater.DownloadAndInstall(r); }   // the new version's installer then asks this one to exit
                catch (Exception ex)
                {
                    Log.Error("Update", ex);
                    ui.Post(delegate
                    {
                        updateChecking = false;
                        MessageBox.Show(L.F("Update failed: {0}", "La mise à jour a échoué : {0}", ex.Message), AppInfo.Name, MessageBoxButtons.OK, MessageBoxIcon.Error);
                    }, null);
                }
            });
        }

        void Uninstall()
        {
            // The installed exe does the work (confirmation, cleanup); it asks this instance to exit first.
            if (WM.Active) WM.Restore();
            try { Process.Start(new ProcessStartInfo(AppInfo.InstalledExe, "--uninstall") { UseShellExecute = false, WorkingDirectory = Path.GetTempPath() }); }
            catch (Exception ex) { Log.Error("Uninstall", ex); }
        }

        void Quit()
        {
            if (exiting) return;
            exiting = true;
            poll.Stop();
            KeyHook.Uninstall();
            Native.UnregisterHotKey(hotkey.Handle, 1);
            Quick.Dismiss();
            tray.Visible = false;
            tray.Dispose();
            if (exitWait != null) exitWait.Unregister(null);
            if (exitEvent != null) exitEvent.Dispose();
            ExitThread();
        }
    }
}
