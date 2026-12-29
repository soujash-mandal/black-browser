const { app, BaseWindow, WebContentsView, Menu, clipboard, ipcMain, session } = require('electron');
const path = require('node:path');

const BAR_HEIGHT = 84; // Tabs (36) and address bar (48), as in bar.html

// Add the https:// that people leave out. Local servers rarely have https, so they get http://.
function toURL(text) {
  text = text.trim();
  if (/^https?:\/\//i.test(text)) return text;
  const local = /^(localhost|\d{1,3}(\.\d{1,3}){3})(:\d+)?([/?#]|$)/i.test(text);
  return (local ? 'http://' : 'https://') + text;
}

// Describe a tab as plain text, so it can be pasted into an AI chat instead of a screenshot.
async function describe(tab) {
  const intro = "This is what I'm looking at in my web browser, described as text.";
  if (tab.error) return `${intro}\n\nAddress: ${tab.url.split(/[?#]/)[0]}\n${tab.error}`;
  const info = await new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('The page did not answer')), 3000);
    tab.page.ipc.removeAllListeners('described');
    tab.page.ipc.once('described', (_e, result) => { clearTimeout(timer); resolve(result); });
    tab.page.send('describe');
  });
  const { title, url, scroll, selected, screen } = info;
  return [
    `${intro} Links are in [brackets].`,
    '',
    `Page: ${title || 'Untitled'}`,
    `Address: ${url}`,
    scroll !== null && `Scrolled: ${scroll}% of the way down`,
    tab.clicked && `Last click: ${tab.clicked.what}${tab.clicked.url === url ? '' : ` (on ${tab.clicked.url})`}`,
    selected ? `Selected text: "${selected}"` : null,
    '',
    'On screen:',
    screen || '(no text)',
  ].filter((line) => typeof line === 'string').join('\n');
}

const windows = new Map(); // Each open window to the actions its bar and the menu can use
const focused = () => windows.get(BaseWindow.getFocusedWindow());

function openWindow() {
  // Place it a little below and to the right of the current window, so both can be seen.
  const from = BaseWindow.getFocusedWindow()?.getBounds();
  const place = from && { x: from.x + 30, y: from.y + 30 };
  const win = new BaseWindow({ ...place, width: 1200, height: 800, minWidth: 400, minHeight: 300, title: 'Black Browser', backgroundColor: '#000000' });
  const bar = new WebContentsView({ webPreferences: { preload: path.join(__dirname, 'preload.js') } });
  win.contentView.addChildView(bar);

  const tabs = []; // Each is { id, view, page, url, error, fullscreen, clicked }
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
    // The web page. It gets no access to the app or the computer; describe.js runs out of its reach.
    const view = new WebContentsView({ webPreferences: { preload: path.join(__dirname, 'describe.js') } });
    const page = view.webContents;
    const tab = { id: nextId++, view, page, url: '', error: '', fullscreen: false, clicked: null };
    view.setVisible(false); // Nothing to show until an address is opened
    win.contentView.addChildView(view);
    tabs.push(tab);

    const navigated = () => { tab.url = page.getURL(); update(); };
    page.on('enter-html-full-screen', () => { tab.fullscreen = true; layout(); });
    page.on('leave-html-full-screen', () => { tab.fullscreen = false; layout(); });
    page.on('did-start-navigation', (details) => { if (details.isMainFrame && !details.isSameDocument) tab.error = ''; });
    page.ipc.on('clicked', (_e, click) => { tab.clicked = click; });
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

  const find = (id) => tabs.find((tab) => tab.id === id);

  const actions = {
    go: (text) => {
      if (!String(text).trim()) return;
      active.clicked = null; // It has nothing to do with the new address
      load(active, toURL(String(text)));
      active.page.focus();
    },
    back: () => active.page.navigationHistory.goBack(),
    forward: () => active.page.navigationHistory.goForward(),
    reload: () => active.page.reload(),
    newTab: () => selectTab(newTab()),
    selectTab: (id) => { if (find(id)) selectTab(find(id)); },
    closeTab: (id = active.id) => { if (find(id)) closeTab(find(id)); },
    stepTab: (by) => selectTab(tabs[(tabs.indexOf(active) + by + tabs.length) % tabs.length]),
    focusAddress,
    copy: async () => {
      if (!active.url) return;
      let result = "Couldn't copy";
      try {
        const text = await describe(active);
        await clipboard.writeText(text);
        result = `Copied, about ${Math.ceil(text.length / 40) * 10} tokens`; // About 4 characters each
      } catch {} // The page is stuck or was closed
      if (!win.isDestroyed()) bar.webContents.send('copied', result);
    },
  };
  windows.set(win, { bar: bar.webContents, actions });

  win.on('resize', layout);
  win.on('closed', () => {
    windows.delete(win);
    // Pages outlive their window, and could keep playing sound, unless they are closed too.
    for (const { page } of tabs) if (!page.isDestroyed()) page.close();
    bar.webContents.close();
  });

  layout();
  bar.webContents.loadFile('bar.html').then(actions.newTab);
}

function start() {
  // Electron grants camera, location, etc. to every site unless told otherwise.
  session.defaultSession.setPermissionRequestHandler((_wc, permission, done) => done(permission === 'fullscreen'));
  session.defaultSession.setPermissionCheckHandler(() => false);

  ipcMain.on('action', (event, name, value) => {
    for (const { bar, actions } of windows.values()) {
      if (event.sender === bar && Object.hasOwn(actions, name)) actions[name](value);
    }
  });

  const mac = process.platform === 'darwin';
  const item = (label, accelerator, name, value) => ({ label, accelerator, click: () => focused()?.actions[name](value) });
  Menu.setApplicationMenu(Menu.buildFromTemplate([
    ...(mac ? [{ role: 'appMenu' }] : []),
    { label: 'File', submenu: [
      { label: 'New Window', accelerator: 'CmdOrCtrl+N', click: openWindow },
      item('New Tab', 'CmdOrCtrl+T', 'newTab'),
      item('Close Tab', 'CmdOrCtrl+W', 'closeTab'),
      item('Copy Page for AI', 'CmdOrCtrl+Shift+C', 'copy'),
      item('Next Tab', 'Ctrl+Tab', 'stepTab', 1),
      item('Previous Tab', 'Ctrl+Shift+Tab', 'stepTab', -1),
    ] },
    { role: 'editMenu' },
    { label: 'Go', submenu: [
      item('Address Bar', 'CmdOrCtrl+L', 'focusAddress'),
      item('Reload', 'CmdOrCtrl+R', 'reload'),
      item('Back', 'CmdOrCtrl+[', 'back'),
      item('Forward', 'CmdOrCtrl+]', 'forward'),
    ] },
    ...(mac ? [{ role: 'windowMenu' }] : []), // Elsewhere this menu would take Ctrl+W to close the window
  ]));

  openWindow();
}

app.whenReady().then(start);
app.on('window-all-closed', () => app.quit());
