# Simple Browser

A small web browser for the Mac: windows with tabs, an address bar, history, and back, forward and reload.
It is a native Mac app, written in Swift. Pages are drawn by WebKit, the engine behind Safari.

## Build and open

You need macOS 14 or newer and Apple's command line tools (`xcode-select --install`).

```sh
git clone https://github.com/soujash-mandal/simple-browser.git
cd simple-browser
mac/build.sh
open "mac/build/Simple Browser.app"
```

It starts empty. Type a web address, such as `example.com`, and press Return. There is no search engine and no home page.

| Shortcut | Action |
| --- | --- |
| Cmd+N | New window |
| Cmd+T | New tab |
| Cmd+W | Close tab |
| Ctrl+Tab and Ctrl+Shift+Tab | Next and previous tab |
| Cmd+L | Address bar |
| Cmd+Return in the address bar | Open in a new tab |
| Cmd+R | Reload |
| Cmd+[ and Cmd+] | Back and forward |
| Cmd+Y | History |
| Cmd+Shift+C | Copy the page for an AI chat |
| Ctrl+Cmd+F | Full screen |

## History and suggestions

The address bar suggests pages you have visited. Suggestions come only from your own history, and what you type is not sent anywhere until you open a page.
The last 10,000 pages are kept in one file on your Mac, `~/Library/Application Support/Simple Browser/history.json`.
You can remove single pages on the history page, or everything with **Clear History**. Cookies stay, so you stay signed in to sites.

## Copy for AI

**Copy for AI** puts a short text description of the current tab on the clipboard, to paste into any AI chat instead of a screenshot.
It has the page's title and address, the last thing you clicked, any text you selected, and what is on screen.

Text typed into fields is left out, as are sign-in tokens in addresses. Anything else on the page is included, so check it before you share it.
Pictures are described only by their labels, and the contents of embedded pages (iframes) are not included.

## Limits

- There are no bookmarks, and tabs are not kept when you quit.
- Closing the last window quits the app and stops any downloads.
- Links that ask for a new window open in a new tab.
- Sites can't use the camera, microphone or location.
- The app is not signed by a registered developer, so build it yourself rather than passing the app on.
