#!/usr/bin/env bash
# Turn this computer into a locked OpenSkyLight kiosk (Ubuntu + GDM).
#
#   sudo ./setup-kiosk.sh /path/to/openskylight_<version>_amd64.deb
#
# What it does:
#   1. installs the .deb and the gnome-kiosk script session (a bare compositor,
#      no desktop, no shell, no shortcuts to escape to)
#   2. creates a password-less "kiosk" user that can only be entered by auto-login
#   3. copies your OpenSkyLight data (family, chores, PIN) to that user
#   4. makes the kiosk user's session run only OpenSkyLight, relaunching it if
#      it ever exits for any reason other than the PIN-gated Exit in Settings
#   5. switches GDM auto-login from your account to the kiosk user
#
# After a reboot the machine comes up straight into OpenSkyLight. The only way
# out is Settings -> General -> Exit OpenSkyLight (parental PIN), which ends the
# session and lands on the login screen, where your own account needs its
# password. undo-kiosk.sh reverses step 5.
set -euo pipefail

KIOSK_USER="${KIOSK_USER:-kiosk}"
GDM_CONF=/etc/gdm3/custom.conf
STATE=/etc/openskylight-kiosk.state

die() { echo "error: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "run with sudo"
OWNER="${SUDO_USER:-}"
[ -n "$OWNER" ] && [ "$OWNER" != root ] || die "run with sudo from your own account, not as root directly"
DEB="${1:-}"
[ -f "$DEB" ] || die "usage: sudo $0 /path/to/openskylight_<version>_amd64.deb"
[ -f "$GDM_CONF" ] || die "$GDM_CONF not found; this script only supports GDM"

OWNER_HOME="$(getent passwd "$OWNER" | cut -d: -f6)"
OWNER_DB="$OWNER_HOME/.config/openskylight/openskylight.db"

# --- safety checks: don't lock the machine in a way its owner can't undo -----
case "$(passwd -S "$OWNER" | awk '{print $2}')" in
  P) ;;
  *) die "account '$OWNER' has no usable password. Set one first (passwd), or you could not log back in to your desktop." ;;
esac

if [ -f "$OWNER_DB" ]; then
  has_pin="$(python3 -I -c '
import sqlite3, sys
con = sqlite3.connect("file:" + sys.argv[1] + "?mode=ro", uri=True)
print(1 if con.execute("select 1 from settings where key = ?", ("auth.pinHash",)).fetchone() else 0)
' "$OWNER_DB")"
  [ "$has_pin" = 1 ] || die "no parental PIN is set in OpenSkyLight. Set one in Settings -> General first; without it the kiosk has no exit."
else
  die "no OpenSkyLight data at $OWNER_DB. Run the app once and set a parental PIN first."
fi

# --- 1. packages -------------------------------------------------------------
export DEBIAN_FRONTEND=noninteractive
# wait (up to 30 min) instead of failing if the automatic updater holds the lock
APT="apt-get -o DPkg::Lock::Timeout=1800"
$APT update
$APT install -y gnome-kiosk gnome-kiosk-script-session
$APT install -y "$(realpath "$DEB")"
command -v openskylight >/dev/null || die "openskylight was not installed"

# Prefer the X11 session: upstream is tested on X11 and panel power-off during
# the sleep schedule uses xset. Fall back to Wayland if that is all there is.
SESSION=""
for dir in /usr/share/xsessions /usr/share/wayland-sessions; do
  for f in "$dir"/gnome-kiosk-script*.desktop; do
    [ -e "$f" ] || continue
    SESSION="$(basename "$f" .desktop)"
    break 2
  done
done
[ -n "$SESSION" ] || die "gnome-kiosk-script session file not found after install"
echo "using session: $SESSION"

# --- 2. kiosk user -----------------------------------------------------------
if ! id "$KIOSK_USER" >/dev/null 2>&1; then
  adduser --disabled-password --gecos "OpenSkyLight Kiosk" "$KIOSK_USER"
fi
KIOSK_HOME="$(getent passwd "$KIOSK_USER" | cut -d: -f6)"

# --- 3. data -----------------------------------------------------------------
KIOSK_DATA="$KIOSK_HOME/.config/openskylight"
if [ -f "$KIOSK_DATA/openskylight.db" ]; then
  echo "kiosk user already has OpenSkyLight data; leaving it untouched"
else
  install -d -o "$KIOSK_USER" -g "$KIOSK_USER" -m 700 "$KIOSK_HOME/.config" "$KIOSK_DATA"
  # sqlite's online backup gives a consistent copy even if the app is running
  python3 -I -c '
import sqlite3, sys
src = sqlite3.connect("file:" + sys.argv[1] + "?mode=ro", uri=True)
dst = sqlite3.connect(sys.argv[2])
src.backup(dst)
' "$OWNER_DB" "$KIOSK_DATA/openskylight.db"
  chown "$KIOSK_USER:$KIOSK_USER" "$KIOSK_DATA/openskylight.db"
  chmod 600 "$KIOSK_DATA/openskylight.db"
  echo "copied OpenSkyLight data to $KIOSK_DATA"
fi

# --- 4. session script -------------------------------------------------------
install -d -o "$KIOSK_USER" -g "$KIOSK_USER" "$KIOSK_HOME/.local" "$KIOSK_HOME/.local/bin"
cat > "$KIOSK_HOME/.local/bin/gnome-kiosk-script" <<'EOF'
#!/bin/sh
# Runs as the whole kiosk session. OpenSkyLight is relaunched whenever it
# exits, unless it left the PIN-exit marker (Settings -> General -> Exit).
marker="${XDG_RUNTIME_DIR:-/tmp}/openskylight-pin-exit"
rm -f "$marker"
while true; do
  /usr/bin/openskylight
  if [ -f "$marker" ]; then
    rm -f "$marker"
    break
  fi
  sleep 2
done
# deliberate exit: end the session and return to the login screen
gnome-session-quit --logout --no-prompt --force 2>/dev/null \
  || loginctl terminate-session "${XDG_SESSION_ID:-}" 2>/dev/null \
  || true
EOF
chown "$KIOSK_USER:$KIOSK_USER" "$KIOSK_HOME/.local/bin/gnome-kiosk-script"
chmod 755 "$KIOSK_HOME/.local/bin/gnome-kiosk-script"

install -d /var/lib/AccountsService/users
cat > "/var/lib/AccountsService/users/$KIOSK_USER" <<EOF
[User]
Session=$SESSION
XSession=$SESSION
SystemAccount=false
EOF

# --- 5. auto-login -----------------------------------------------------------
if [ ! -f "$STATE" ]; then
  cp -a "$GDM_CONF" "$GDM_CONF.before-openskylight-kiosk"
  prev="$(sed -n 's/^[[:space:]]*AutomaticLogin[[:space:]]*=[[:space:]]*//p' "$GDM_CONF" | head -1)"
  prev_enabled="$(sed -n 's/^[[:space:]]*AutomaticLoginEnable[[:space:]]*=[[:space:]]*//p' "$GDM_CONF" | head -1)"
  printf 'PREV_AUTOLOGIN_USER=%s\nPREV_AUTOLOGIN_ENABLE=%s\nKIOSK_USER=%s\n' "$prev" "$prev_enabled" "$KIOSK_USER" > "$STATE"
fi

python3 -I - "$GDM_CONF" "$KIOSK_USER" <<'EOF'
import re, sys
path, user = sys.argv[1], sys.argv[2]
lines = open(path).read().splitlines()
# drop any existing (active) auto-login keys, then add ours under [daemon]
lines = [l for l in lines if not re.match(r"\s*AutomaticLogin(Enable)?\s*=", l)]
out, done = [], False
for l in lines:
    out.append(l)
    if l.strip() == "[daemon]" and not done:
        out += ["AutomaticLoginEnable=true", f"AutomaticLogin={user}"]
        done = True
if not done:
    out += ["[daemon]", "AutomaticLoginEnable=true", f"AutomaticLogin={user}"]
open(path, "w").write("\n".join(out) + "\n")
EOF

cat <<EOF

Done. Reboot to start the kiosk:  sudo reboot

  - Exit:  Settings -> General -> Exit OpenSkyLight (needs the parental PIN),
           then log in as '$OWNER' with your account password.
  - Undo:  sudo $(dirname "$(realpath "$0")")/undo-kiosk.sh
EOF
