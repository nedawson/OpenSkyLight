import { app } from 'electron'
import { writeFileSync } from 'node:fs'
import { join } from 'node:path'

/**
 * PIN-gated exit for locked-down kiosk sessions.
 *
 * In kiosk mode the window refuses to close (Alt+F4, compositor close) unless
 * the app itself is quitting. A parent can leave through Settings → General →
 * "Exit OpenSkyLight", which sits behind the parental PIN. That path drops a
 * marker file so a supervising session script can tell a deliberate exit from
 * a crash and stop relaunching.
 */
let closeAllowed = false

export function pinExitMarkerPath(): string {
  return join(process.env['XDG_RUNTIME_DIR'] ?? app.getPath('temp'), 'openskylight-pin-exit')
}

/** True once the app has decided to quit (PIN exit, OS shutdown signal, updater). */
export function isCloseAllowed(): boolean {
  return closeAllowed
}

export function allowClose(): void {
  closeAllowed = true
}

export function exitByPin(): void {
  try {
    writeFileSync(pinExitMarkerPath(), new Date().toISOString())
  } catch (err) {
    console.error('[kiosk] could not write exit marker:', err)
  }
  closeAllowed = true
  // let the IPC reply reach the renderer before the window goes away
  setTimeout(() => app.quit(), 150)
}
