# Black Browser

The simplest possible web browser: windows with tabs, an address bar, and back, forward and reload.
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
| Cmd+N | New window |
| Cmd+T | New tab |
| Cmd+W | Close tab |
| Ctrl+Tab and Ctrl+Shift+Tab | Next and previous tab |
| Cmd+Shift+C | Copy the page for an AI chat |
| Cmd+L | Address bar |
| Cmd+R | Reload |
| Cmd+[ and Cmd+] | Back and forward |

## Copy for AI

**Copy for AI** puts a short text description of the current tab on the clipboard, to paste into any AI chat instead of a screenshot.
It has the page's title and address, the last thing you clicked, any text you selected, and what is on screen.

Text typed into fields is left out, as are sign-in tokens in addresses. Anything else on the page is included, so check it before you share it.
Pictures are described only by their labels, and the contents of embedded pages (iframes) are not included.

## Limits

There are no bookmarks or saved history, and tabs are not kept when you quit. Links that ask for a new window open in a new tab.
Sites can't use the camera, microphone, location or notifications.

## Files

- `main.js`: the windows, navigation and menu
- `bar.html`, `bar.js`: the tabs and address bar
- `preload.js`: the link between the two
- `describe.js`: the text for Copy for AI
