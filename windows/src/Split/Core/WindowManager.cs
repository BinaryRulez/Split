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
    // Le split en cours
    // ------------------------------------------------------------------------------------------
    sealed class Placed
    {
        public IntPtr Hwnd;
        public int Pid;
        public Rectangle Original;   // position avant le split
        public Rectangle Applied;    // position obtenue dans le split
        /// <summary>Fenêtre « détachée » (déplacée, réduite, agrandie…) : sa zone reste libre, Split ne la bouge plus.</summary>
        public bool Detached;
        /// <summary>Zone vide, sans fenêtre (toujours libre).</summary>
        public bool Empty;
        public bool WasMaximized;    // à ré-agrandir au « remettre comme avant »
        public bool WasMinimized;    // à re-réduire au « remettre comme avant »

        public static Placed EmptySlot()
        {
            Placed p = new Placed();
            p.Detached = true; p.Empty = true;
            return p;
        }

        public bool Docked { get { return !Detached && !Empty; } }
    }

    static class WM
    {
        public static List<Placed> Split = new List<Placed>();
        static readonly List<Placed> swappedOut = new List<Placed>();
        /// <summary>Fenêtres du dernier split, par position : le split suivant les reprend en priorité.</summary>
        static IntPtr[] remembered = new IntPtr[0];
        public static event Action Changed;

        static DateTime lastArrange = DateTime.MinValue;
        static int dragging = -1, stableTicks;
        static double[] dragStart;
        static string dragKind;
        static int generation;

        public static bool Active { get { return Split.Count > 0; } }

        // ---- Bureaux virtuels : chaque bureau a son propre split (actif ou non) ----

        sealed class DeskState
        {
            public List<Placed> Split = new List<Placed>();
            public List<Placed> SwappedOut = new List<Placed>();
            public IntPtr[] Remembered = new IntPtr[0];
        }
        static readonly Dictionary<string, DeskState> desks = new Dictionary<string, DeskState>();
        static string desk;
        /// <summary>Quelques fenêtres visibles sur le bureau actuel (pour reconnaître le bureau unique quand il reçoit un identifiant).</summary>
        static IntPtr[] seen = new IntPtr[0];
        static DateTime seenAt = DateTime.MinValue;

        /// <summary>Bureau virtuel affiché : "" tant qu'il n'y en a qu'un.</summary>
        public static string Desk { get { return desk ?? ""; } }

        /// <summary>Appelé en continu : si on a changé de bureau virtuel, on range le split du bureau quitté
        /// (ses fenêtres restent où elles sont) et on reprend celui du bureau affiché.</summary>
        static void CheckDesk()
        {
            string now = Desktops.Current();
            if (desk == null)
            {
                desk = now;
                Prefs.P.SwitchDesk(now);   // au démarrage : la disposition du bureau affiché
                return;
            }
            if (now == desk)
            {
                if (desk.Length == 0 && (DateTime.Now - seenAt).TotalSeconds > 1)
                {
                    seenAt = DateTime.Now;
                    seen = Win.Ordered().Take(8).Select(w => w.Hwnd).ToArray();
                }
                return;
            }
            if (desk.Length == 0 && !desks.ContainsKey(now))
            {
                // On vient de créer un 2e bureau : Windows donne enfin un identifiant au bureau unique.
                // Si ses fenêtres sont toujours visibles, on n'a pas bougé : c'est le même bureau.
                IntPtr[] alive = seen.Where(Win.Alive).ToArray();
                bool stayed = alive.Length == 0 || alive.Count(h => !Win.IsCloaked(h)) * 2 >= alive.Length;
                if (stayed)
                {
                    desk = now;
                    Prefs.P.Desk = now;
                    Prefs.P.Save();
                    return;
                }
                // On est passé sur le nouveau bureau : l'autre identifiant est celui du bureau quitté.
                string[] ids = Desktops.All();
                if (ids.Length == 2 && Array.IndexOf(ids, now) >= 0)
                {
                    desk = ids[0] == now ? ids[1] : ids[0];
                    Prefs.P.Desk = desk;
                }
            }
            if (Quick.Visible) Quick.Dismiss();
            DeskState old = new DeskState();
            old.Split = Split; old.SwappedOut = new List<Placed>(swappedOut); old.Remembered = remembered;
            desks[desk] = old;
            DeskState next;
            if (!desks.TryGetValue(now, out next)) next = new DeskState();
            desks.Remove(now);
            Split = next.Split;
            swappedOut.Clear(); swappedOut.AddRange(next.SwappedOut);
            remembered = next.Remembered;
            dragging = -1;
            generation++;
            lastArrange = DateTime.Now;   // le temps que Windows finisse d'afficher le bureau
            desk = now;
            Prefs.P.SwitchDesk(now);
            OnChange();
        }

        public static void OnChange() { if (Changed != null) Changed(); }

        public static int FreeCount { get { return Split.Where(p => p.Detached).Count(); } }

        /// <summary>Fenêtres fermées entre-temps : leur zone devient vide (les zones restent).</summary>
        public static List<Placed> AliveSplit()
        {
            for (int i = 0; i < Split.Count; i++)
                if (!Split[i].Empty && !Win.Alive(Split[i].Hwnd)) Split[i] = Placed.EmptySlot();
            return Split;
        }

        /// <summary>Écran de travail du split (sans la barre des tâches, sauf si elle se masque).</summary>
        public static Rectangle Area()
        {
            foreach (Placed p in Split) if (p.Docked && Win.Alive(p.Hwnd)) return Win.WorkArea(Win.Frame(p.Hwnd));
            foreach (Placed p in Split) if (!p.Empty && Win.Alive(p.Hwnd)) return Win.WorkArea(p.Applied.IsEmpty ? Win.Frame(p.Hwnd) : p.Applied);
            IntPtr fg = Native.GetForegroundWindow();
            if (Win.Alive(fg)) return Win.WorkArea(Win.Frame(fg));
            return Screen.PrimaryScreen.WorkingArea;
        }

        // ---- Activer / désactiver ----

        public static void Toggle(string message)
        {
            if (Active)
            {
                Restore();
                Toast.Show(L.T("Windows put back as before", "Fenêtres remises comme avant"), Ui.Accent);
            }
            else if (DoSplit())
            {
                if (Split.All(p => p.Empty))
                    Toast.Show(L.F("Zones ready: hold {0} to drag your windows into them", "Zones prêtes : maintiens {0} pour y glisser tes fenêtres", KeyHook.Label(Prefs.P.QuickMods)), Ui.Orange);
                else
                    Toast.Show(message ?? L.T("Split on", "Split activé"), Ui.Green);
            }
            OnChange();
        }

        static bool DoSplit()
        {
            Prefs p = Prefs.P;
            int count = p.Count;
            // Fenêtres à l'écran d'abord (de la plus récente à la plus ancienne), puis celles réduites.
            List<WinRef> pool = Win.AllWithMinimized().OrderBy(w => w.Minimized ? 1 : 0).ToList();
            WinRef[] assigned = new WinRef[count];
            SlotChoice[] choices = new SlotChoice[count];
            for (int i = 0; i < count; i++) choices[i] = new SlotChoice(p.Slots[i]);
            Func<Func<WinRef, bool>, bool, WinRef> take = delegate (Func<WinRef, bool> match, bool allowMinimized)
            {
                int idx = pool.FindIndex(w => (allowMinimized || !w.Minimized) && match(w));
                if (idx < 0) return null;
                WinRef found = pool[idx];
                pool.RemoveAt(idx);
                return found;
            };

            // 1) Positions réservées à une fenêtre précise (même réduite).
            for (int i = 0; i < count; i++)
            {
                if (choices[i].Hwnd == IntPtr.Zero) continue;
                int k = i;
                assigned[i] = take(w => w.Hwnd == choices[k].Hwnd && w.Exe == choices[k].App, true);
            }
            // 2) Positions réservées à une app : sa fenêtre la plus récente (une réduite s'il n'y en a pas à l'écran).
            for (int i = 0; i < count; i++)
            {
                if (assigned[i] != null || choices[i].App.Length == 0) continue;
                int k = i;
                assigned[i] = take(w => w.Exe == choices[k].App, true);
            }
            // 3) Positions automatiques : on retrouve d'abord les fenêtres du split précédent, à la même place,
            //    même si d'autres fenêtres sont passées devant ou si elles ont été réduites entre-temps.
            for (int i = 0; i < count && i < remembered.Length; i++)
            {
                if (assigned[i] != null || choices[i].App.Length > 0 || remembered[i] == IntPtr.Zero) continue;
                IntPtr h = remembered[i];
                assigned[i] = take(w => w.Hwnd == h, true);
            }
            // 4) Le reste : les fenêtres à l'écran, de la plus récente à la plus ancienne.
            for (int i = 0; i < count; i++)
                if (assigned[i] == null) assigned[i] = take(w => true, false);

            // Les fenêtres réduites choisies reviennent à l'écran (et retourneront dans la barre des tâches au « remettre comme avant »).
            foreach (WinRef w in assigned)
            {
                if (w == null || !w.Minimized) continue;
                Win.Unminimize(w.Hwnd);
                w.Bounds = Win.Frame(w.Hwnd);
            }

            // Toujours la disposition choisie : les zones sans fenêtre restent vides (orange).
            WinRef first = assigned.FirstOrDefault(w => w != null);
            IntPtr fg = Native.GetForegroundWindow();
            Rectangle area = first != null ? Win.WorkArea(first.Bounds)
                           : (Win.Alive(fg) ? Win.WorkArea(Win.Frame(fg)) : Screen.PrimaryScreen.WorkingArea);
            Rectangle[] rects = Layouts.Rects(count, area, p.Gap);
            List<Placed> placed = new List<Placed>();
            List<KeyValuePair<IntPtr, Rectangle>> targets = new List<KeyValuePair<IntPtr, Rectangle>>();
            for (int i = 0; i < count; i++)
            {
                WinRef w = assigned[i];
                if (w == null || i >= rects.Length) { placed.Add(Placed.EmptySlot()); continue; }
                Placed pl = new Placed();
                pl.Hwnd = w.Hwnd; pl.Pid = w.Pid;
                pl.WasMaximized = Win.IsMaximized(w.Hwnd);
                pl.WasMinimized = w.Minimized;
                pl.Original = Win.Frame(w.Hwnd);
                Win.SetFrame(w.Hwnd, rects[i]);
                pl.Applied = Win.Frame(w.Hwnd);
                placed.Add(pl);
                targets.Add(new KeyValuePair<IntPtr, Rectangle>(w.Hwnd, rects[i]));
            }
            Split = placed;
            swappedOut.Clear();
            dragging = -1;
            lastArrange = DateTime.Now;
            // Fenêtre n°1 au premier plan.
            for (int i = placed.Count - 1; i >= 0; i--) if (placed[i].Docked) Win.Raise(placed[i].Hwnd);
            if (first != null) Win.Activate(first.Hwnd);
            Settle(targets);
            return true;
        }

        static void RestoreOne(Placed p)
        {
            if (p.Empty || !Win.Alive(p.Hwnd)) return;
            Win.SetFrame(p.Hwnd, p.Original);
            if (p.WasMaximized) Win.Maximize(p.Hwnd);
            if (p.WasMinimized) Win.Minimize(p.Hwnd);   // une fenêtre agrandie puis réduite retrouve les deux états
        }

        /// <summary>Remet les fenêtres du split comme avant (les fenêtres détachées restent où tu les as mises).</summary>
        public static void Restore()
        {
            generation++;
            dragging = -1;
            // Retenues pour le prochain split : ses positions automatiques reprendront ces fenêtres.
            if (Split.Any(p => p.Docked)) remembered = Split.Select(p => p.Docked ? p.Hwnd : IntPtr.Zero).ToArray();
            foreach (Placed p in Split) if (p.Docked) RestoreOne(p);
            foreach (Placed p in swappedOut) if (!Split.Any(q => q.Docked && q.Hwnd == p.Hwnd)) RestoreOne(p);
            Placed f = Split.FirstOrDefault(p => p.Docked && Win.Alive(p.Hwnd) && !p.WasMinimized);
            if (f != null) Win.Activate(f.Hwnd);
            Split = new List<Placed>();
            swappedOut.Clear();
            OnChange();
        }

        // ---- Placer ----

        public static void Arrange(List<Placed> items, bool raise)
        {
            if (items.Count == 0) { Split = items; return; }
            Split = items;
            Rectangle[] rects = Layouts.Rects(items.Count, Area(), Prefs.P.Gap);
            List<KeyValuePair<IntPtr, Rectangle>> targets = new List<KeyValuePair<IntPtr, Rectangle>>();
            for (int i = 0; i < items.Count && i < rects.Length; i++)
            {
                Placed p = items[i];
                if (!p.Docked || !Win.Alive(p.Hwnd)) continue;   // zone libre : on n'y touche pas
                Win.SetFrame(p.Hwnd, rects[i]);
                p.Applied = Win.Frame(p.Hwnd);
                targets.Add(new KeyValuePair<IntPtr, Rectangle>(p.Hwnd, rects[i]));
            }
            lastArrange = DateTime.Now;
            Settle(targets);
            if (raise) BringToFront();
        }

        /// <summary>Toutes les fenêtres placées au premier plan, la n°1 tout devant.</summary>
        public static void BringToFront()
        {
            Placed first = null;
            for (int i = Split.Count - 1; i >= 0; i--)
                if (Split[i].Docked && Win.Alive(Split[i].Hwnd)) { Win.Raise(Split[i].Hwnd); first = Split[i]; }
            if (first != null) Win.Activate(first.Hwnd);
        }

        /// <summary>Certaines apps se recalent toutes seules juste après : on corrige, puis on note la position obtenue.</summary>
        static void Settle(List<KeyValuePair<IntPtr, Rectangle>> targets)
        {
            int gen = ++generation;
            Ui.Delay(200, delegate
            {
                if (gen != generation) return;
                foreach (KeyValuePair<IntPtr, Rectangle> t in targets)
                {
                    if (!Win.Alive(t.Key) || Win.IsMinimized(t.Key)) continue;
                    Rectangle cur = Win.Frame(t.Key);
                    if (Math.Abs(cur.X - t.Value.X) > 2 || Math.Abs(cur.Y - t.Value.Y) > 2 ||
                        Math.Abs(cur.Width - t.Value.Width) > 2 || Math.Abs(cur.Height - t.Value.Height) > 2)
                        Win.SetFrame(t.Key, t.Value);
                }
            });
            Ui.Delay(600, delegate
            {
                if (gen != generation) return;
                foreach (Placed p in Split) if (p.Docked && Win.Alive(p.Hwnd) && !Win.IsMinimized(p.Hwnd)) p.Applied = Win.Frame(p.Hwnd);
                lastArrange = DateTime.Now;
            });
        }

        public static void Relayout()
        {
            if (!Active) return;
            Arrange(AliveSplit(), false);
            OnChange();
        }

        // ---- Détacher / rattacher ----

        static void Detach(List<int> ks)
        {
            foreach (int k in ks) if (k < Split.Count) Split[k].Detached = true;
            dragging = -1;
            Toast.Show(ks.Count > 1 ? L.T("Windows detached", "Fenêtres détachées") : L.T("Window detached", "Fenêtre détachée"), Ui.Orange);
            OnChange();
        }

        /// <summary>Positionnement rapide : icône d'une zone lâchée hors des zones.</summary>
        public static void DetachSlot(int i)
        {
            if (i < 0 || i >= Split.Count || !Split[i].Docked) return;
            Detach(new List<int> { i });
        }

        static void Reattach(int k)
        {
            if (k >= Split.Count) return;
            Split[k].Detached = false;
            IntPtr h = Split[k].Hwnd;
            Arrange(AliveSplit(), false);
            Win.Raise(h);
            Toast.Show(L.T("Window back in place", "Fenêtre rattachée"), Ui.Green);
            OnChange();
        }

        /// <summary>Une fenêtre détachée revenue pile dans sa zone (ex. : de nouveau « Restaurer » après « Agrandir »).</summary>
        static int ReturnedWindow()
        {
            Rectangle[] rects = Layouts.Rects(Split.Count, Area(), Prefs.P.Gap);
            for (int k = 0; k < Split.Count && k < rects.Length; k++)
            {
                Placed p = Split[k];
                if (!p.Detached || p.Empty || !Win.Alive(p.Hwnd) || Win.IsMinimized(p.Hwnd) || Win.IsMaximized(p.Hwnd)) continue;
                Rectangle c = Win.Frame(p.Hwnd), r = rects[k];
                if (Math.Abs(c.X - r.X) <= 12 && Math.Abs(c.Y - r.Y) <= 12 &&
                    Math.Abs(c.Width - r.Width) <= 12 && Math.Abs(c.Height - r.Height) <= 12) return k;
            }
            return -1;
        }

        // ---- Positionnement rapide ----

        static void SwapPrefSlots(int a, int b)
        {
            Prefs p = Prefs.P;
            if (Split.Count != p.Count || a > 3 || b > 3) return;
            string t = p.Slots[a]; p.Slots[a] = p.Slots[b]; p.Slots[b] = t;
            p.Save();
        }

        /// <summary>Deux zones échangent leurs fenêtres (une zone libre devient celle d'où l'on part).</summary>
        public static void SwapPositions(int a, int b)
        {
            List<Placed> cur = AliveSplit();
            if (a == b || a < 0 || b < 0 || a >= cur.Count || b >= cur.Count) return;
            Placed t = cur[a]; cur[a] = cur[b]; cur[b] = t;
            SwapPrefSlots(a, b);
            Arrange(cur, false);
            OnChange();
        }

        /// <summary>
        /// Place la fenêtre `h` dans la zone `slot`.
        /// Deux fenêtres déjà placées : elles échangent. Sinon la fenêtre prend la zone, et celle qui l'occupait
        /// reste derrière, hors du split (elle reviendra à sa place d'origine au « remettre comme avant »).
        /// </summary>
        public static void Dock(IntPtr h, int slot, bool wasMinimized)
        {
            List<Placed> cur = AliveSplit();
            if (slot < 0 || slot >= cur.Count || !Win.Alive(h)) return;
            Placed occupant = cur[slot];
            int j = cur.FindIndex(p => !p.Empty && p.Hwnd == h);
            if (j >= 0)
            {
                Placed moving = cur[j];
                bool wasPlaced = !moving.Detached;
                moving.Detached = false;
                if (j != slot)
                {
                    cur[j] = occupant;
                    cur[slot] = moving;
                    if (wasPlaced || occupant.Detached) SwapPrefSlots(j, slot);
                    else
                    {
                        // Fenêtre détachée posée sur une fenêtre placée : pas d'échange, l'ancienne reste derrière.
                        occupant.Detached = true;
                        if (!swappedOut.Contains(occupant)) swappedOut.Add(occupant);
                    }
                }
            }
            else
            {
                Placed n = new Placed();
                n.Hwnd = h; n.Pid = Win.Pid(h);
                n.WasMaximized = Win.IsMaximized(h);
                n.WasMinimized = wasMinimized;
                n.Original = Win.Frame(h);
                cur[slot] = n;
                if (occupant.Docked) swappedOut.Add(occupant);   // reste derrière, sans bouger
            }
            Arrange(cur, false);
            Win.Raise(h);
            Win.Activate(h);
            OnChange();
        }

        /// <summary>Changement de disposition à la volée (zones vides si pas assez de fenêtres).</summary>
        public static void ChangeLayoutQuick()
        {
            if (!Active) return;
            List<Placed> cur = AliveSplit();
            int target = Prefs.P.Count;
            if (target > cur.Count)
            {
                foreach (WinRef w in Win.Ordered())
                {
                    if (cur.Count >= target) break;
                    if (cur.Any(p => !p.Empty && p.Hwnd == w.Hwnd)) continue;
                    Placed n = new Placed();
                    n.Hwnd = w.Hwnd; n.Pid = w.Pid; n.Original = w.Bounds; n.WasMaximized = Win.IsMaximized(w.Hwnd);
                    cur.Add(n);
                }
                while (cur.Count < target) cur.Add(Placed.EmptySlot());
            }
            else if (target < cur.Count)
            {
                int drop = cur.Count - target;
                for (int k = cur.Count - 1; k >= 0 && drop > 0; k--)
                    if (cur[k].Detached) { cur.RemoveAt(k); drop--; }
                while (drop > 0 && cur.Count > 0)
                {
                    Placed last = cur[cur.Count - 1];
                    cur.RemoveAt(cur.Count - 1);
                    if (last.Docked) RestoreOne(last);
                    drop--;
                }
            }
            Arrange(cur, false);
            BringToFront();
            OnChange();
        }

        /// <summary>Menu « Ordre des fenêtres » pendant un split : met la fenêtre choisie à la position `i`.</summary>
        public static void ReplaceSlot(int i, string raw)
        {
            if (!Active || i >= Split.Count) return;
            SlotChoice c = new SlotChoice(raw);
            if (c.App.Length == 0) return;   // « automatique » : rien à bouger maintenant
            IntPtr h = IntPtr.Zero;
            if (c.Hwnd != IntPtr.Zero && Win.Alive(c.Hwnd) && Win.ExePath(Win.Pid(c.Hwnd)) == c.App) h = c.Hwnd;
            if (h == IntPtr.Zero) { WinRef w = Win.Ordered().FirstOrDefault(x => x.Exe == c.App); if (w != null) h = w.Hwnd; }
            if (h == IntPtr.Zero) { WinRef w = Win.AllWithMinimized().FirstOrDefault(x => x.Exe == c.App); if (w != null) h = w.Hwnd; }
            if (h == IntPtr.Zero) { Toast.Show(L.T("No open window for this app", "Aucune fenêtre ouverte pour cette app"), Ui.Orange); return; }
            bool wasMin = Win.IsMinimized(h);
            if (wasMin)
            {
                Win.Unminimize(h);
                IntPtr hh = h;
                int slot = i;
                Ui.Delay(300, delegate { Dock(hh, slot, true); });
            }
            else Dock(h, i, false);
        }

        /// <summary>Pour un template : chaque position désigne la fenêtre qui y est (au lieu de « automatique »).</summary>
        public static string[] CurrentSlotChoices()
        {
            Prefs p = Prefs.P;
            string[] slots = (string[])p.Slots.Clone();
            if (!Active || Split.Count != p.Count) return slots;
            for (int i = 0; i < Split.Count && i < 4; i++)
                if (Split[i].Docked && Win.Alive(Split[i].Hwnd))
                    slots[i] = SlotChoice.Encode(Win.ExePath(Split[i].Pid), Split[i].Hwnd);
            return slots;
        }

        /// <summary>Attend que les fenêtres voulues soient à l'écran (ex. : sorties de la barre des tâches), 2,5 s max.</summary>
        public static void WhenSlotsReady(string[] slots, int count, DateTime limit, Action done)
        {
            List<WinRef> pool = Win.Ordered();
            bool ready = true;
            for (int i = 0; i < count && i < slots.Length; i++)
            {
                SlotChoice c = new SlotChoice(slots[i]);
                if (c.App.Length == 0) continue;
                if (c.Hwnd != IntPtr.Zero && Win.Alive(c.Hwnd)) { if (!pool.Any(w => w.Hwnd == c.Hwnd)) ready = false; continue; }
                if (!pool.Any(w => w.Exe == c.App) && Win.AllWithMinimized().Any(w => w.Exe == c.App)) ready = false;
            }
            if (ready || DateTime.Now >= limit) { done(); return; }
            Ui.Delay(100, delegate { WhenSlotsReady(slots, count, limit, done); });
        }

        // ---- Surveillance : redimensionnement suivi, fenêtre déplacée / réduite / agrandie = détachée ----

        public static void Poll()
        {
            CheckDesk();
            if (Split.Count == 0) { dragging = -1; return; }
            AliveSplit();
            if (dragging < 0 && (DateTime.Now - lastArrange).TotalMilliseconds < 1000) return;
            bool mouse = Native.LeftButtonDown();
            if (dragging < 0 && !mouse)
            {
                int back = ReturnedWindow();
                if (back >= 0) { Reattach(back); return; }
            }
            bool follow = Prefs.P.FollowResize && Split.Count >= 2;
            int changed = -1;
            Rectangle changedR = Rectangle.Empty;
            List<int> moved = new List<int>(), maxed = new List<int>();
            for (int k = 0; k < Split.Count; k++)
            {
                Placed it = Split[k];
                if (!it.Docked) continue;
                if (Win.IsMinimized(it.Hwnd)) { if (dragging < 0) moved.Add(k); continue; }   // réduite : détachée
                Rectangle cur = Win.Frame(it.Hwnd);
                bool sized = Math.Abs(cur.Width - it.Applied.Width) > 6 || Math.Abs(cur.Height - it.Applied.Height) > 6;
                bool shifted = Math.Abs(cur.X - it.Applied.X) > 12 || Math.Abs(cur.Y - it.Applied.Y) > 12;
                if ((sized || shifted) && (Win.IsMaximized(it.Hwnd) || Win.LooksMaximized(it.Hwnd, cur))) { maxed.Add(k); continue; }
                if (sized && follow && changed < 0 && (dragging < 0 || dragging == k)) { changed = k; changedR = cur; }
                else if (dragging < 0 && (sized || shifted)) moved.Add(k);
            }
            if (maxed.Count > 0)
            {
                // Agrandie : détachée, et si les autres avaient commencé à suivre, on annule.
                double[] undo = dragStart;
                string kind = dragKind;
                dragStart = null;
                dragging = -1;
                Detach(maxed);
                if (undo != null) { Prefs.P.SetRatios(kind, undo[0], undo[1]); Arrange(AliveSplit(), false); OnChange(); }
                return;
            }
            if (changed >= 0)
            {
                if (dragging < 0)
                {
                    dragKind = Layouts.Kind(Split.Count, Prefs.P);
                    dragStart = (double[])Prefs.P.Ratios(dragKind).Clone();
                }
                if (FollowResize(changed, changedR)) { dragging = changed; stableTicks = 0; return; }
                if (dragging < 0) moved.Add(changed);
            }
            if (moved.Count > 0) { Detach(moved); return; }
            if (dragging < 0) return;
            if (mouse) { stableTicks = 0; return; }   // bord encore tenu à la souris
            if (++stableTicks >= 2) { dragging = -1; FinishResize(); }
        }

        /// <summary>La fenêtre `k` vient d'être redimensionnée : on recalcule la répartition et on cale les autres.</summary>
        static bool FollowResize(int k, Rectangle cur)
        {
            Rectangle ap = Split[k].Applied;
            bool L = Math.Abs(cur.Left - ap.Left) > 3, R = Math.Abs(cur.Right - ap.Right) > 3;
            bool T = Math.Abs(cur.Top - ap.Top) > 3, B = Math.Abs(cur.Bottom - ap.Bottom) > 3;
            if (L && R && T && B) return false;   // tous les bords ont bougé : déplacée, pas redimensionnée

            Prefs p = Prefs.P;
            int n = Split.Count;
            string kd = Layouts.Kind(n, p);
            Rectangle f = Area();
            double hg = p.Gap / 2.0;
            Func<double, double> xn = x => (x - f.Left) / f.Width;
            Func<double, double> yn = y => (y - f.Top) / f.Height;
            double rightEdge = xn(cur.Right + hg), leftEdge = xn(cur.Left - hg);
            double bottomEdge = yn(cur.Bottom + hg), topEdge = yn(cur.Top - hg);
            double[] r = p.Ratios(kd);
            double a = r[0], b = r[1];
            switch (kd)
            {
                case "2c":
                    if (k == 0 && R) a = rightEdge;
                    if (k == 1 && L) a = leftEdge;
                    break;
                case "2r":
                    if (k == 0 && B) a = bottomEdge;
                    if (k == 1 && T) a = topEdge;
                    break;
                case "3c":
                    {
                        double d2 = a + b;
                        if ((k == 0 && R) || (k == 1 && L)) { a = k == 0 ? rightEdge : leftEdge; b = d2 - a; }
                        if ((k == 1 && R) || (k == 2 && L)) b = (k == 1 ? rightEdge : leftEdge) - a;
                        break;
                    }
                case "3m":
                    if (k == 0 && R) a = rightEdge;
                    if (k != 0 && L) a = leftEdge;
                    if (k == 1 && B) b = bottomEdge;
                    if (k == 2 && T) b = topEdge;
                    break;
                case "4g":
                    if ((k == 0 || k == 2) && R) a = rightEdge;
                    if ((k == 1 || k == 3) && L) a = leftEdge;
                    if ((k == 0 || k == 1) && B) b = bottomEdge;
                    if ((k == 2 || k == 3) && T) b = topEdge;
                    break;
                default: return false;
            }
            p.SetRatios(kd, a, b);
            Rectangle[] rects = Layouts.Rects(n, f, p.Gap);
            for (int j = 0; j < n && j < rects.Length; j++)
            {
                Placed it = Split[j];
                if (!it.Docked) continue;
                if (j == k) { it.Applied = cur; continue; }
                Win.SetFrame(it.Hwnd, rects[j]);
                it.Applied = Win.Frame(it.Hwnd);
            }
            return true;
        }

        static void FinishResize()
        {
            dragStart = null;
            Arrange(AliveSplit(), false);
            OnChange();
            Toast.Show(Layouts.SharesLabel(Layouts.Shares(Split.Count)), Ui.Accent);
        }

        /// <summary>−/+ 1 % sur la fenêtre `i`. false si on est déjà à la limite.</summary>
        public static bool StepShare(int i, int dir)
        {
            int n = Split.Count;
            double[] before = Layouts.Shares(n);
            if (i >= before.Length) return false;
            double cur = Math.Round(before[i] * 100) / 100;
            Layouts.SetShare(i, cur + dir * 0.01, n);
            double[] after = Layouts.Shares(n);
            if (Math.Abs(after[i] - before[i]) <= 0.004) { System.Media.SystemSounds.Beep.Play(); return false; }
            Relayout();
            return true;
        }
    }
}
