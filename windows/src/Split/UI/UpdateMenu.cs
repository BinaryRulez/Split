// This file is identical in every BinaryRulez notification-area app, so that updates work the same way everywhere.
// Copy any change to the other repositories.
using System;
using System.Drawing;
using System.Net;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace BinaryRulez
{
    /// <summary>A version newer than the running one, and how to install it.</summary>
    internal sealed class AppUpdate
    {
        public AppUpdate(Version version, Action install)
        {
            Version = version;
            Install = install;
        }

        public Version Version { get; }
        /// <summary>Downloads the new version and starts it. Runs on a background thread.</summary>
        public Action Install { get; }
    }

    /// <summary>
    /// The update entries of the menu and their notifications. When an update is found, a click on the notification
    /// installs it, and "Install update" stays in the menu for later. If the update has been withdrawn in the
    /// meantime, a message says so and the entry goes away.
    /// Every notification of the app goes through <see cref="Notify"/>: a click then always belongs to the one on screen.
    /// </summary>
    internal sealed class UpdateMenu : IDisposable
    {
        private static readonly TimeSpan InstallerTime = TimeSpan.FromSeconds(30);

        private readonly NotifyIcon _tray;
        private readonly string _app;
        private readonly Version _current;
        private readonly Func<AppUpdate> _find;
        private readonly Func<bool> _french;
        private ToolStripMenuItem _installItem, _searchItem;
        private Font _bold;
        private Version _announced;
        private Action _onClick;
        private bool _searching;

        /// <param name="find">Asks for the latest version, on a background thread. Null when there is nothing newer.</param>
        public UpdateMenu(NotifyIcon tray, string app, Version current, Func<AppUpdate> find, Func<bool> french)
        {
            _tray = tray;
            _app = app;
            _current = current;
            _find = find;
            _french = french;
            _tray.BalloonTipClicked += (s, e) => ClickNotification();
        }

        /// <summary>The newer version offered in the menu, or null.</summary>
        public Version Available { get; private set; }
        public bool Installing { get; private set; }
        internal string LastNotification { get; private set; }

        /// <summary>Added to the menu texts when "update" alone would be ambiguous, such as " of this app".</summary>
        public Func<string> Subject { get; set; } = () => "";
        /// <summary>Why the update cannot be installed right now, or null.</summary>
        public Func<string> Obstacle { get; set; } = () => null;
        /// <summary>False while an update found by an automatic check must not be announced. The menu shows it anyway.</summary>
        public Func<bool> CanAnnounce { get; set; } = () => true;
        public Func<Exception, string> Reason { get; set; } = ex => ex.GetBaseException().Message;
        public Action<string, Exception> LogError { get; set; } = (what, ex) => { };

        /// <summary><see cref="Available"/> has changed.</summary>
        public event Action Changed;
        /// <summary>The new version has been started. Most apps have nothing to do: its installer closes them.</summary>
        public event Action Started;

        // ---- Menu ----

        /// <summary>Adds the entries to a menu. To be called again each time the menu is rebuilt.</summary>
        public void AddTo(ToolStripItemCollection items)
        {
            _installItem = new ToolStripMenuItem("", null, (s, e) => Install());
            _searchItem = new ToolStripMenuItem("", null, async (s, e) => await Search(true));
            if (_bold == null) _bold = new Font(_installItem.Font, FontStyle.Bold);
            _installItem.Font = _bold;
            items.Add(_installItem);
            items.Add(_searchItem);
            RefreshTexts();
        }

        /// <summary>To be called after a change of language.</summary>
        public void RefreshTexts()
        {
            if (_installItem == null || _installItem.IsDisposed || _searchItem.IsDisposed) return;
            _installItem.Available = Available != null;
            _installItem.Enabled = !Installing;
            _installItem.Text = Available == null ? "" : T("Installer la mise à jour ", "Install update ") + Show(Available) + Subject();
            _searchItem.Enabled = !Installing && !_searching;
            _searchItem.Text = T("Rechercher une mise à jour", "Check for updates") + Subject();
        }

        // ---- Notifications ----

        /// <param name="onClick">What a click on the notification does. Null: nothing.</param>
        public void Notify(string title, string text, ToolTipIcon icon = ToolTipIcon.Info, Action onClick = null)
        {
            _onClick = onClick;
            LastNotification = title + "\n" + text;
            _tray.ShowBalloonTip(8000, title, text, icon);
        }

        internal void ClickNotification()
        {
            var action = _onClick;
            _onClick = null;
            action?.Invoke();
        }

        // ---- Search and install ----

        /// <param name="asked">False for an automatic check: only a new update is announced, once.</param>
        /// <returns>True when the latest version is known.</returns>
        public async Task<bool> Search(bool asked)
        {
            if (_searching || Installing) return false;
            _searching = true;
            RefreshTexts();
            try
            {
                var found = await Task.Run(_find);
                var before = Available;
                SetAvailable(found?.Version);
                if (found != null)
                {
                    if (asked || found.Version != _announced && CanAnnounce())
                    {
                        _announced = found.Version;
                        Notify(_app + " " + Show(found.Version) + T(" est disponible", " is available"),
                            T("Cliquez ici pour l'installer. Pour plus tard : clic droit sur l'icône.", "Click here to install it. For later: right-click the icon."),
                            ToolTipIcon.Info, Install);
                    }
                }
                else if (asked)
                {
                    if (before != null) NotifyWithdrawn(before);
                    else Notify(_app, T("C'est déjà la dernière version (", "This is already the latest version (") + Show(_current) + ").");
                }
                return true;
            }
            catch (Exception ex)
            {
                LogError("Update check", ex);
                var before = Available;
                if (before != null && IsNotFound(ex))
                {
                    SetAvailable(null);
                    if (asked) NotifyWithdrawn(before);
                }
                else if (asked) Notify(_app, T("Impossible de rechercher une mise à jour : ", "Could not check for updates: ") + Reason(ex), ToolTipIcon.Warning);
                return false;
            }
            finally
            {
                _searching = false;
                RefreshTexts();
            }
        }

        public async void Install()
        {
            var offered = Available;
            if (offered == null || Installing) return;
            string obstacle = Obstacle();
            if (obstacle != null)
            {
                Notify(_app, obstacle, ToolTipIcon.Warning);
                return;
            }
            Installing = true;
            RefreshTexts();
            try
            {
                Notify(_app + " " + Show(offered), T("Téléchargement de la mise à jour…", "Downloading the update…"));
                // Looked up again: it may have been withdrawn, or replaced by a newer one.
                var update = await Task.Run(_find);
                SetAvailable(update?.Version);
                if (update == null) NotifyWithdrawn(offered);
                else
                {
                    await Task.Run(update.Install);
                    Started?.Invoke();
                    await Task.Delay(InstallerTime); // the new version is about to close this one
                }
            }
            catch (Exception ex)
            {
                LogError("Update", ex);
                if (IsNotFound(ex))
                {
                    SetAvailable(null);
                    NotifyWithdrawn(offered);
                }
                else Notify(_app, T("La mise à jour a échoué : ", "The update failed: ") + Reason(ex), ToolTipIcon.Error);
            }
            finally
            {
                Installing = false;
                RefreshTexts();
            }
        }

        public void Dispose() => _bold?.Dispose();

        private void SetAvailable(Version version)
        {
            if (version == Available) return;
            Available = version;
            RefreshTexts();
            Changed?.Invoke();
        }

        private void NotifyWithdrawn(Version version) =>
            Notify(_app, T("La mise à jour " + Show(version) + " n'existe plus.", "Update " + Show(version) + " no longer exists."), ToolTipIcon.Warning);

        /// <summary>"404 Not Found": the release or its file is gone.</summary>
        private static bool IsNotFound(Exception ex)
        {
            for (; ex != null; ex = ex.InnerException)
            {
                if (ex is WebException web && web.Response is HttpWebResponse response) return response.StatusCode == HttpStatusCode.NotFound;
                // HttpClient only gives the code in the text.
                if (ex.GetType().Name == "HttpRequestException" && Regex.IsMatch(ex.Message, @"\b404\b")) return true;
            }
            return false;
        }

        private string T(string french, string english) => _french() ? french : english;

        private static string Show(Version version) => version.ToString(version.Build < 0 ? 2 : 3);
    }
}
