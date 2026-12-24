#!/usr/bin/env bash
# Reverse setup-kiosk.sh: put GDM auto-login back the way it was.
#
#   sudo ./undo-kiosk.sh            # restore auto-login only
#   sudo ./undo-kiosk.sh --purge    # also delete the kiosk user and its data
#
# The installed app and the gnome-kiosk packages are left in place; remove them
# with: sudo apt remove openskylight gnome-kiosk gnome-kiosk-script-session
set -euo pipefail

GDM_CONF=/etc/gdm3/custom.conf
STATE=/etc/openskylight-kiosk.state

[ "$(id -u)" -eq 0 ] || { echo "error: run with sudo" >&2; exit 1; }
[ -f "$STATE" ] || { echo "error: $STATE not found; the kiosk was not set up by setup-kiosk.sh" >&2; exit 1; }

# shellcheck disable=SC1090
. "$STATE"

if [ -f "$GDM_CONF.before-openskylight-kiosk" ]; then
  cp -a "$GDM_CONF.before-openskylight-kiosk" "$GDM_CONF"
  rm -f "$GDM_CONF.before-openskylight-kiosk"
  echo "restored $GDM_CONF (auto-login user: ${PREV_AUTOLOGIN_USER:-none})"
else
  echo "warning: no saved copy of $GDM_CONF; edit AutomaticLogin there by hand" >&2
fi

if [ "${1:-}" = "--purge" ] && [ -n "${KIOSK_USER:-}" ] && id "$KIOSK_USER" >/dev/null 2>&1; then
  loginctl terminate-user "$KIOSK_USER" 2>/dev/null || true
  deluser --remove-home "$KIOSK_USER"
  rm -f "/var/lib/AccountsService/users/$KIOSK_USER"
  echo "removed user $KIOSK_USER and its data"
fi

rm -f "$STATE"
echo "Done. Reboot to return to the normal desktop login."
