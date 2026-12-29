const { app, BaseWindow, WebContentsView, Menu, ipcMain, session } = require('electron');
const path = require('node:path');

const BAR_HEIGHT = 84; // Tabs (36) and address bar (48), as in bar.html

// Add the https:// that people leave out. Local servers rarely have https, so they get http://.
function toURL(text) {
  text = text.trim();
  if (/^https?:\/\//i.test(text)) return text;
  const local = /^(localhost|\d{1,3}(\.\d{1,3}){3})(:\d+)?([/?#]|$)/i.test(text);
  return (local ? 'http://' : 'https://') + text;
}

function start() {
  // Electron grants camera, location, etc. to every site unless told otherwise.
  session.defaultSession.setPermissionRequestHandler((_wc, permission, done) => done(permission === 'fullscreen'));
  session.defaultSession.setPermissionCheckHandler(() => false);

  const win = new BaseWindow({ width: 1200, height: 800, minWidth: 400, minHeight: 300, title: 'Black Browser', backgroundColor: '#000000' });
  const bar = new WebContentsView({ webPreferences: { preload: path.join(__dirname, 'preload.js') } });
  win.contentView.addChildView(bar);

  const tabs = []; // Each is { id, view, page, url, error, fullscreen }
  let active;
  let nextId = 1;

  // The bar fills the window behind the page, so it can show an error when the page is hidden.
  const layout = () => {
    const { width, height } = win.getContentBounds();
    const top = active?.fullscreen ? 0 : BAR_HEIGHT;
    bar.setBounds({ x: 0, y: 0, width, height });
    active?.view.setBounds({ x: 0, y: top, width, height: Math.max(0, height - top) });
  };
  const titleOf = (tab) => (tab.url && tab.page.getTitle()) || tab.url || 'New Tab';
  const update = () => {
    if (!active || win.isDestroyed()) return;
    for (const tab of tabs) tab.view.setVisible(tab === active && tab.url !== '' && !tab.error);
    win.setTitle(titleOf(active));
    const history = active.page.navigationHistory;
    bar.webContents.send('state', {
      tabs: tabs.map((tab) => ({ id: tab.id, title: titleOf(tab) })),
      active: active.id,
      url: active.url,
      error: active.error,
      back: history.canGoBack(),
      forward: history.canGoForward(),
    });
  };

  const focusAddress = () => { bar.webContents.focus(); bar.webContents.send('focus'); };
  const load = (tab, url) => tab.page.loadURL(url).catch(() => {}); // did-fail-load reports it

  const selectTab = (tab) => {
    active = tab;
    layout();
    update();
    if (tab.url) tab.page.focus();
    else focusAddress();
  };

  const closeTab = (tab) => {
    const index = tabs.indexOf(tab);
    if (index === -1 || win.isDestroyed()) return;
    tabs.splice(index, 1);
    win.contentView.removeChildView(tab.view);
    if (!tab.page.isDestroyed()) tab.page.close();
    if (!tabs.length) win.close();
    else if (tab === active) selectTab(tabs[Math.min(index, tabs.length - 1)]);
    else update();
  };

  const newTab = () => {
    const view = new WebContentsView(); // The web page. It gets no access to the app or the computer.
    const page = view.webContents;
    const tab = { id: nextId++, view, page, url: '', error: '', fullscreen: false };
    view.setVisible(false); // Nothing to show until an address is opened
    win.contentView.addChildView(view);
    tabs.push(tab);

    const navigated = () => { tab.url = page.getURL(); update(); };
    page.on('enter-html-full-screen', () => { tab.fullscreen = true; layout(); });
    page.on('leave-html-full-screen', () => { tab.fullscreen = false; layout(); });
    page.on('did-start-navigation', (details) => { if (details.isMainFrame && !details.isSameDocument) tab.error = ''; });
    page.on('did-navigate', navigated);
    page.on('did-navigate-in-page', navigated);
    page.on('page-title-updated', update);
    page.on('did-fail-load', (_e, code, description, url, isMainFrame) => {
      if (!isMainFrame || code === -3) return; // -3: replaced by another navigation, or a download
      tab.error = `Can't open this page (${description})`;
      tab.url = url;
      update();
    });
    page.on('destroyed', () => closeTab(tab)); // The page closed itself
    // Links that want a new window open in a new tab.
    page.setWindowOpenHandler(({ url, disposition }) => {
      if (/^https?:/i.test(url)) {
        const opened = newTab();
        opened.url = url;
        load(opened, url);
        if (disposition === 'background-tab') update();
        else selectTab(opened);
      }
      return { action: 'deny' };
    });
    return tab;
  };

  const step = (by) => selectTab(tabs[(tabs.indexOf(active) + by + tabs.length) % tabs.length]);
  const find = (id) => tabs.find((tab) => tab.id === id);

  const actions = {
    go: (text) => {
      if (!String(text).trim()) return;
      load(active, toURL(String(text)));
      active.page.focus();
    },
    back: () => active.page.navigationHistory.goBack(),
    forward: () => active.page.navigationHistory.goForward(),
    reload: () => active.page.reload(),
    newTab: () => selectTab(newTab()),
    selectTab: (id) => { if (find(id)) selectTab(find(id)); },
    closeTab: (id) => { if (find(id)) closeTab(find(id)); },
  };
  ipcMain.on('action', (event, name, value) => {
    if (event.sender === bar.webContents && Object.hasOwn(actions, name)) actions[name](value);
  });

  win.on('resize', layout);

  const mac = process.platform === 'darwin';
  Menu.setApplicationMenu(Menu.buildFromTemplate([
    ...(mac ? [{ role: 'appMenu' }] : []),
    { label: 'Tab', submenu: [
      { label: 'New Tab', accelerator: 'CmdOrCtrl+T', click: () => actions.newTab() },
      { label: 'Close Tab', accelerator: 'CmdOrCtrl+W', click: () => closeTab(active) },
      { label: 'Next Tab', accelerator: 'Ctrl+Tab', click: () => step(1) },
      { label: 'Previous Tab', accelerator: 'Ctrl+Shift+Tab', click: () => step(-1) },
    ] },
    { role: 'editMenu' },
    { label: 'Go', submenu: [
      { label: 'Address Bar', accelerator: 'CmdOrCtrl+L', click: focusAddress },
      { label: 'Reload', accelerator: 'CmdOrCtrl+R', click: () => actions.reload() },
      { label: 'Back', accelerator: 'CmdOrCtrl+[', click: () => actions.back() },
      { label: 'Forward', accelerator: 'CmdOrCtrl+]', click: () => actions.forward() },
    ] },
    ...(mac ? [{ role: 'windowMenu' }] : []), // Elsewhere this menu would take Ctrl+W to close the window
  ]));

  layout();
  bar.webContents.loadFile('bar.html').then(actions.newTab);
}

app.whenReady().then(start);
app.on('window-all-closed', () => app.quit());
