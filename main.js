const { app, BaseWindow, WebContentsView, Menu, ipcMain, session } = require('electron');
const path = require('node:path');

const HOME = 'https://duckduckgo.com/';
const BAR_HEIGHT = 48;

// Turn whatever was typed into a web address, or a search if it isn't one.
function toURL(text) {
  text = text.trim();
  if (/^https?:\/\//i.test(text)) return text;
  if (/^(localhost|\d{1,3}(\.\d{1,3}){3})(:\d+)?([/?#]|$)/i.test(text)) return 'http://' + text;
  if (/^[^\s/?#]+\.[^\s/?#.]{2,}([/?#]\S*)?$/.test(text)) return 'https://' + text;
  return HOME + '?q=' + encodeURIComponent(text);
}

function start() {
  // Electron grants camera, location, etc. to every site unless told otherwise.
  session.defaultSession.setPermissionRequestHandler((_wc, permission, done) => done(permission === 'fullscreen'));
  session.defaultSession.setPermissionCheckHandler(() => false);

  const win = new BaseWindow({ width: 1200, height: 800, minWidth: 400, minHeight: 300, title: 'Black Browser', backgroundColor: '#000000' });
  const bar = new WebContentsView({ webPreferences: { preload: path.join(__dirname, 'preload.js') } });
  const view = new WebContentsView(); // The web page. It gets no access to the app or the computer.
  win.contentView.addChildView(bar);
  win.contentView.addChildView(view);

  const page = view.webContents;
  const history = page.navigationHistory;
  let fullscreen = false;
  let error = '';

  // The bar fills the window behind the page, so it can show an error when the page is hidden.
  const layout = () => {
    const { width, height } = win.getContentBounds();
    const top = fullscreen ? 0 : BAR_HEIGHT;
    bar.setBounds({ x: 0, y: 0, width, height });
    view.setBounds({ x: 0, y: top, width, height: Math.max(0, height - top) });
  };
  const update = (url = page.getURL()) => {
    view.setVisible(!error);
    win.setTitle(page.getTitle() || 'Black Browser');
    bar.webContents.send('state', { url, error, back: history.canGoBack(), forward: history.canGoForward() });
  };

  const actions = {
    go: (text) => {
      if (!String(text).trim()) return;
      page.loadURL(toURL(String(text))).catch(() => {}); // did-fail-load reports it
      page.focus();
    },
    back: () => history.goBack(),
    forward: () => history.goForward(),
    reload: () => page.reload(),
    focus: () => { bar.webContents.focus(); bar.webContents.send('focus'); },
  };
  ipcMain.on('action', (event, name, text) => {
    if (event.sender === bar.webContents && Object.hasOwn(actions, name)) actions[name](text);
  });

  win.on('resize', layout);
  page.on('enter-html-full-screen', () => { fullscreen = true; layout(); });
  page.on('leave-html-full-screen', () => { fullscreen = false; layout(); });
  page.on('did-start-navigation', (details) => { if (details.isMainFrame && !details.isSameDocument) error = ''; });
  page.on('did-navigate', () => update());
  page.on('did-navigate-in-page', () => update());
  page.on('page-title-updated', () => update());
  page.on('did-fail-load', (_e, code, description, url, isMainFrame) => {
    if (!isMainFrame || code === -3) return; // -3: replaced by another navigation, or a download
    error = `Can't open this page (${description})`;
    update(url);
  });
  // There are no tabs, so links that want a new window open here.
  page.setWindowOpenHandler(({ url }) => {
    if (/^https?:/i.test(url)) actions.go(url);
    return { action: 'deny' };
  });

  Menu.setApplicationMenu(Menu.buildFromTemplate([
    ...(process.platform === 'darwin' ? [{ role: 'appMenu' }] : []),
    { role: 'editMenu' },
    { label: 'Go', submenu: [
      { label: 'Address Bar', accelerator: 'CmdOrCtrl+L', click: actions.focus },
      { label: 'Reload', accelerator: 'CmdOrCtrl+R', click: actions.reload },
      { label: 'Back', accelerator: 'CmdOrCtrl+[', click: actions.back },
      { label: 'Forward', accelerator: 'CmdOrCtrl+]', click: actions.forward },
    ] },
    { role: 'windowMenu' },
  ]));

  layout();
  bar.webContents.loadFile('bar.html').then(() => actions.go(HOME));
}

app.whenReady().then(start);
app.on('window-all-closed', () => app.quit());
