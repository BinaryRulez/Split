using System.Drawing;
using System.Reflection;
using System.Windows.Forms;

namespace SplitApp
{
    /// <summary>The Split icon, embedded in the exe (drawn by tools/make-icon.py).</summary>
    internal static class AppIcon
    {
        /// <summary>Loads the frame that best fits the notification area at the current DPI.</summary>
        public static Icon Load() => Load(SystemInformation.SmallIconSize);

        public static Icon Load(Size size)
        {
            using (var s = Assembly.GetExecutingAssembly().GetManifestResourceStream("Split.app.ico"))
                return new Icon(s, size);
        }
    }
}
