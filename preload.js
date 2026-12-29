const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('browser', {
  action: (name, text) => ipcRenderer.send('action', name, text),
  onState: (fn) => ipcRenderer.on('state', (_e, state) => fn(state)),
  onCopied: (fn) => ipcRenderer.on('copied', (_e, result) => fn(result)),
  onFocus: (fn) => ipcRenderer.on('focus', () => fn()),
});
