/// <reference types="electron-vite/node" />
import { BrowserWindow, Menu, shell } from 'electron'
import { join } from 'path'
import { isCloseAllowed } from './kiosk/exit'
// bundled next to the main script so the window carries the app icon on Linux
// (taskbar / dock / alt-tab) even when no .desktop entry matches, e.g. in dev
import appIcon from '../../resources/icon.png?asset'

export function createMainWindow(): BrowserWindow {
  const isDev = !!process.env['ELECTRON_RENDERER_URL']
  // Dev runs windowed by default; production runs kiosk fullscreen.
  // Override with --kiosk (force kiosk in dev) or --windowed (force windowed in prod).
  const windowed = process.argv.includes('--windowed') || (isDev && !process.argv.includes('--kiosk'))

  const win = new BrowserWindow({
    width: 1280,
    height: 800,
    show: false,
    fullscreen: !windowed,
    kiosk: !windowed,
    autoHideMenuBar: true,
    icon: appIcon,
    backgroundColor: '#F7F3EC',
    webPreferences: {
      preload: join(__dirname, '../preload/index.js'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true
    }
  })

  if (!windowed) {
    // Locked kiosk: no application menu means no Ctrl+Q / Ctrl+W / reload /
    // devtools accelerators, and close requests (Alt+F4, the compositor) are
    // ignored unless the app itself is quitting — see kiosk/exit.ts
    Menu.setApplicationMenu(null)
    win.on('close', (event) => {
      if (!isCloseAllowed()) event.preventDefault()
    })
  }

  win.once('ready-to-show', () => win.show())
  // Pinch-zoom on a touchscreen must not scale the kiosk UI
  win.webContents.setVisualZoomLevelLimits(1, 1)
  // Any external link goes to the system browser, never inside the kiosk
  // (a locked kiosk opens nothing — a browser window would be a way out)
  win.webContents.setWindowOpenHandler(({ url }) => {
    if (windowed) void shell.openExternal(url)
    return { action: 'deny' }
  })

  if (isDev) {
    void win.loadURL(process.env['ELECTRON_RENDERER_URL']!)
  } else {
    void win.loadFile(join(__dirname, '../renderer/index.html'))
  }
  return win
}
