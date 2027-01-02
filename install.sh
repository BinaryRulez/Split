#!/bin/bash
# Installs or updates Split for macOS (no administrator rights needed):
#   curl -fsSL https://raw.githubusercontent.com/BinaryRulez/Split/main/install.sh | bash
# Uninstalls:
#   curl -fsSL https://raw.githubusercontent.com/BinaryRulez/Split/main/install.sh | bash -s -- --uninstall
#
# Split moves windows through the Accessibility API, and macOS ties that permission to the app's
# signature. So this script signs Split on your Mac with a local certificate, created once in your
# login keychain ("Split Local Code Signing"): every update is then the "same app" for macOS, which
# keeps the permission. On Windows, use install.ps1 instead (see the README).
set -euo pipefail

REPO="BinaryRulez/Split"
APP_NAME="Split"
BUNDLE_ID="com.binaryrulez.split"
APP_DIR="${HOME}/Applications/${APP_NAME}.app"
# The original single-file script installed /Applications/Split.app with this identifier.
LEGACY_APP="/Applications/${APP_NAME}.app"
LEGACY_BUNDLE_ID="com.herman.split"
SIGN_ID="Split Local Code Signing"

FR=0
case "$(defaults read -g AppleLanguages 2>/dev/null | tr -d ' \n"(' | cut -c1-2)" in fr) FR=1 ;; esac
t() { if [ "${FR}" = "1" ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }
say() { printf '▶︎ %s\n' "$*"; }
fail() { printf '❌ %s\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || fail "$(t "This script is for macOS. On Windows, use install.ps1." "Ce script est pour macOS. Sous Windows, utilise install.ps1.")"

stop_running() {
  if pgrep -x "${APP_NAME}" >/dev/null 2>&1; then
    pkill -x "${APP_NAME}" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
      pgrep -x "${APP_NAME}" >/dev/null 2>&1 || break
      sleep 0.25
    done
    pkill -9 -x "${APP_NAME}" 2>/dev/null || true
  fi
}

bundle_id_of() {
  /usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$1/Contents/Info.plist" 2>/dev/null || true
}

remove_legacy() {
  if [ -d "${LEGACY_APP}" ] && [ "$(bundle_id_of "${LEGACY_APP}")" = "${LEGACY_BUNDLE_ID}" ]; then
    say "$(t "Removing the original script version from /Applications…" "Suppression de l'ancienne version (script) de /Applications…")"
    rm -rf "${LEGACY_APP}" 2>/dev/null || echo "   $(t "Could not remove ${LEGACY_APP}: drag it to the Bin yourself." "Impossible de supprimer ${LEGACY_APP} : mets-le à la corbeille toi-même.")"
    tccutil reset Accessibility "${LEGACY_BUNDLE_ID}" >/dev/null 2>&1 || true
  fi
}

if [ "${1:-}" = "--uninstall" ]; then
  say "$(t "Uninstalling ${APP_NAME}…" "Désinstallation de ${APP_NAME}…")"
  if [ -x "${APP_DIR}/Contents/MacOS/${APP_NAME}" ]; then
    # Lets the app remove its login item, its settings and its permission
    "${APP_DIR}/Contents/MacOS/${APP_NAME}" --uninstall || true
  fi
  stop_running
  rm -rf "${APP_DIR}"
  remove_legacy
  defaults delete "${BUNDLE_ID}" >/dev/null 2>&1 || true
  echo "✅ $(t "${APP_NAME} has been uninstalled." "${APP_NAME} a été désinstallé.")"
  exit 0
fi

mac_release_base() {
  _zip="$1"
  _latest="https://github.com/${REPO}/releases/latest/download"
  if curl -fsI -o /dev/null "${_latest}/${_zip}" 2>/dev/null; then echo "${_latest}"; return 0; fi
  for _tag in $(curl -fsSL "https://github.com/${REPO}.git/info/refs?service=git-upload-pack" 2>/dev/null \
      | LC_ALL=C grep -ao 'refs/tags/v[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*' | sed 's#refs/tags/##' \
      | sort -u | sort -t. -k1.2,1nr -k2,2nr -k3,3nr | head -5); do
    if curl -fsI -o /dev/null "https://github.com/${REPO}/releases/download/${_tag}/${_zip}" 2>/dev/null; then
      echo "https://github.com/${REPO}/releases/download/${_tag}"; return 0
    fi
  done
  echo "${_latest}"
}

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT

if [ -n "${SPLIT_ZIP:-}" ]; then
  # Local archive instead of the latest release (used by the CI to test this script)
  cp "${SPLIT_ZIP}" "${TMP}/${APP_NAME}.zip"
else
  say "$(t "Looking for the latest version…" "Recherche de la dernière version…")"
  BASE="$(mac_release_base "${APP_NAME}.zip")"
  curl -fsSL "${BASE}/${APP_NAME}.zip" -o "${TMP}/${APP_NAME}.zip" || fail "$(t "Download failed" "Le téléchargement a échoué") (${BASE}/${APP_NAME}.zip)."
  if curl -fsSL "${BASE}/SHA256SUMS.txt" -o "${TMP}/SHA256SUMS.txt" 2>/dev/null; then
    grep " ${APP_NAME}.zip\$" "${TMP}/SHA256SUMS.txt" > "${TMP}/zip.sha256" || fail "$(t "SHA256SUMS.txt does not list ${APP_NAME}.zip." "SHA256SUMS.txt ne contient pas ${APP_NAME}.zip.")"
    (cd "${TMP}" && shasum -a 256 -c zip.sha256 >/dev/null) || fail "$(t "Checksum mismatch: the download is damaged." "Somme de contrôle incorrecte : le téléchargement est abîmé.")"
  fi
fi

ditto -x -k "${TMP}/${APP_NAME}.zip" "${TMP}/unpacked"
NEW_APP="${TMP}/unpacked/${APP_NAME}.app"
[ -d "${NEW_APP}" ] || fail "$(t "The archive does not contain ${APP_NAME}.app." "L'archive ne contient pas ${APP_NAME}.app.")"
NEW_VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${NEW_APP}/Contents/Info.plist")
xattr -dr com.apple.quarantine "${NEW_APP}" 2>/dev/null || true

OLD_VERSION=""
if [ -f "${APP_DIR}/Contents/Info.plist" ]; then
  OLD_VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${APP_DIR}/Contents/Info.plist" 2>/dev/null || echo "?")
fi

# --- Signature with a stable local certificate (keeps the Accessibility permission across updates) ---
has_identity() {
  security find-identity -p codesigning 2>/dev/null | grep -q "\"${SIGN_ID}\""
}
create_identity() {
  local T ok
  T="$(mktemp -d)"
  cat > "${T}/cfg" <<CFG
[req]
distinguished_name = dn
prompt = no
[dn]
CN = ${SIGN_ID}
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CFG
  # Apple's /usr/bin/openssl: its .p12 format is the one the keychain can import.
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
      -keyout "${T}/key.pem" -out "${T}/cert.pem" -config "${T}/cfg" -extensions ext >/dev/null 2>&1 &&
  /usr/bin/openssl pkcs12 -export -inkey "${T}/key.pem" -in "${T}/cert.pem" -name "${SIGN_ID}" \
      -out "${T}/id.p12" -passout pass:split >/dev/null 2>&1 &&
  security import "${T}/id.p12" -k "${HOME}/Library/Keychains/login.keychain-db" -P split \
      -T /usr/bin/codesign >/dev/null 2>&1
  ok=$?
  rm -rf "${T}"
  return ${ok}
}

SIGNED_STABLE=0
if [ "${SPLIT_SIGN:-}" != "adhoc" ]; then
  if ! has_identity; then
    say "$(t "Creating Split's signing certificate (only once)…" "Création du certificat de signature de Split (une seule fois)…")"
    create_identity || true
  fi
  if has_identity; then
    say "$(t "Signing…" "Signature…")"
    echo "   $(t "(if macOS asks to let “codesign” use the keychain, enter your login password and click “Always Allow”: it won't ask again)" "(si macOS demande l'accès au trousseau pour « codesign », entre ton mot de passe et clique sur « Toujours autoriser » : il ne le redemandera plus)")"
    if codesign --force --sign "${SIGN_ID}" "${NEW_APP}" >/dev/null 2>&1; then
      SIGNED_STABLE=1
    fi
  fi
fi
if [ "${SIGNED_STABLE}" != "1" ]; then
  [ "${SPLIT_SIGN:-}" = "adhoc" ] || echo "⚠︎ $(t "Stable signature not possible: ad-hoc signature (the permission will have to be given again after each update)." "Signature stable impossible : signature simple (l'autorisation devra être redonnée après chaque mise à jour).")"
  codesign --force --sign - "${NEW_APP}" >/dev/null 2>&1 || true
fi

# The current permission stays valid if the installed version was signed with the same certificate.
KEEP_PERMISSION=0
# (Output read into a variable: with `set -o pipefail`, `codesign | grep -q` can fail when grep stops early.)
if [ "${SIGNED_STABLE}" = "1" ] && [ -d "${APP_DIR}" ]; then
  OLD_SIGNATURE="$(codesign -dvv "${APP_DIR}" 2>&1 || true)"
  case "${OLD_SIGNATURE}" in *"Authority=${SIGN_ID}"*) KEEP_PERMISSION=1 ;; esac
fi

stop_running
remove_legacy
say "$(t "Installing into ~/Applications…" "Installation dans ~/Applications…")"
mkdir -p "${HOME}/Applications"
rm -rf "${APP_DIR}"
mv "${NEW_APP}" "${APP_DIR}"

# A different signature than before: macOS would keep the old Accessibility switch on but inactive.
# Reset it so that it can be given again cleanly. With the same certificate as before, leave it alone.
if [ "${KEEP_PERMISSION}" != "1" ]; then
  tccutil reset Accessibility "${BUNDLE_ID}" >/dev/null 2>&1 || true
fi

say "$(t "Starting ${APP_NAME}…" "Lancement de ${APP_NAME}…")"
open "${APP_DIR}"
echo ""
if [ -n "${OLD_VERSION}" ] && [ "${OLD_VERSION}" != "${NEW_VERSION}" ]; then
  echo "✅ $(t "${APP_NAME} updated: ${OLD_VERSION} → ${NEW_VERSION}. Your settings are kept." "${APP_NAME} mis à jour : ${OLD_VERSION} → ${NEW_VERSION}. Tes réglages sont conservés.")"
else
  echo "✅ $(t "${APP_NAME} ${NEW_VERSION} is installed: its icon is at the top right of the screen. ⌃⌥S splits your windows." "${APP_NAME} ${NEW_VERSION} est installé : son icône est en haut à droite de l'écran. ⌃⌥S range tes fenêtres.")"
fi
if [ "${KEEP_PERMISSION}" = "1" ]; then
  echo "🔓 $(t "The Accessibility permission is kept: nothing to do." "L'autorisation « Accessibilité » est conservée : rien à refaire.")"
elif [ "${SIGNED_STABLE}" = "1" ]; then
  echo "👉 $(t "macOS will ask for the Accessibility permission: click “Open System Settings” and turn Split on. This is the last time: next updates keep it." "macOS va te demander l'accès « Accessibilité » : clique sur « Ouvrir Réglages Système » et active Split. C'est la dernière fois : les prochaines mises à jour le garderont.")"
else
  echo "👉 $(t "macOS will ask for the Accessibility permission: click “Open System Settings” and turn Split on." "macOS va te demander l'accès « Accessibilité » : clique sur « Ouvrir Réglages Système » et active Split.")"
fi
