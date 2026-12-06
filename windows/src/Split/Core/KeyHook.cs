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
    // Touches maintenues pour le positionnement rapide (écoute globale du clavier)
    // ------------------------------------------------------------------------------------------
    static class KeyHook
    {
        public const int CTRL = 1, ALT = 2, SHIFT = 4, WIN = 8;

        static Native.LowLevelProc proc;   // gardé en mémoire : sinon le ramasse-miettes le supprime
        static IntPtr hook = IntPtr.Zero;
        static SynchronizationContext ui;
        static bool lctrl, rctrl, lalt, lshift, rshift, lwin, rwin;

        /// <summary>Touches de modification enfoncées en ce moment (Alt droite = AltGr : ignorée).</summary>
        public static int Mask
        {
            get
            {
                int m = 0;
                if (lctrl || rctrl) m |= CTRL;
                if (lalt) m |= ALT;
                if (lshift || rshift) m |= SHIFT;
                if (lwin || rwin) m |= WIN;
                return m;
            }
        }

        public static string Label(int mods)
        {
            List<string> l = new List<string>();
            if ((mods & CTRL) != 0) l.Add("Ctrl");
            if ((mods & WIN) != 0) l.Add("Win");
            if ((mods & ALT) != 0) l.Add("Alt");
            if ((mods & SHIFT) != 0) l.Add(L.T("Shift", "Maj"));
            return string.Join(" + ", l.ToArray());
        }

        public static void Install()
        {
            if (hook != IntPtr.Zero) return;
            ui = SynchronizationContext.Current;
            proc = Callback;
            hook = Native.SetWindowsHookEx(13 /* WH_KEYBOARD_LL */, proc, Native.GetModuleHandle(null), 0);
        }

        public static void Uninstall()
        {
            if (hook != IntPtr.Zero) Native.UnhookWindowsHookEx(hook);
            hook = IntPtr.Zero;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct KBDLLHOOKSTRUCT { public uint vkCode, scanCode, flags, time; public IntPtr extra; }

        static IntPtr Callback(int code, IntPtr wParam, IntPtr lParam)
        {
            if (code >= 0)
            {
                KBDLLHOOKSTRUCT k = (KBDLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(KBDLLHOOKSTRUCT));
                bool injected = (k.flags & 0x10) != 0;
                int msg = wParam.ToInt32();
                bool down = msg == 0x100 || msg == 0x104;   // WM_KEYDOWN / WM_SYSKEYDOWN
                if (!injected)
                {
                    bool other = false;
                    switch (k.vkCode)
                    {
                        case 0xA2: lctrl = down; break;
                        case 0xA3: rctrl = down; break;
                        case 0xA4: lalt = down; break;
                        case 0xA5: break;                 // Alt droite (AltGr) : jamais une touche du raccourci
                        case 0xA0: lshift = down; break;
                        case 0xA1: rshift = down; break;
                        case 0x5B: lwin = down; break;
                        case 0x5C: rwin = down; break;
                        default: other = down; break;
                    }
                    int mask = Mask;
                    // On ne fait rien de lourd ici (Windows coupe les écoutes trop lentes) : on passe la main à l'interface.
                    if (ui != null) ui.Post(delegate { Quick.KeyState(mask, other); }, null);
                }
            }
            return Native.CallNextHookEx(hook, code, wParam, lParam);
        }
    }
}
