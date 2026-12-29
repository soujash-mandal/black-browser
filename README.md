# Black Browser

The simplest possible web browser: one window, an address bar, and back, forward and reload.
It uses [Electron](https://www.electronjs.org/), so pages are drawn by Chromium, the engine behind Chrome.

## Run

You need [Node.js](https://nodejs.org/) 22.12 or newer.

```sh
git clone https://github.com/soujash-mandal/black-browser.git
cd black-browser
npm install
npm start
```

It starts empty. Type a web address, such as `example.com`, and press Enter. There is no search engine and no home page.

| Shortcut (Ctrl on Windows and Linux) | Action |
| --- | --- |
| Cmd+L | Address bar |
| Cmd+R | Reload |
| Cmd+[ and Cmd+] | Back and forward |

There are no tabs, bookmarks or saved history. Links that ask for a new window open in the same one.
Sites can't use the camera, microphone, location or notifications.

## Files

- `main.js`: the window, navigation and menu
- `bar.html`, `bar.js`: the address bar
- `preload.js`: the link between the two
