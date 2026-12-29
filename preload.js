const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('browser', {
  action: (name, text) => ipcRenderer.send('action', name, text),
  onState: (fn) => ipcRenderer.on('state', (_e, state) => fn(state)),
  onFocus: (fn) => ipcRenderer.on('focus', () => fn()),
});
