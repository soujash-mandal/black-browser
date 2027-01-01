# Simple Browser for Windows

The same browser as in [`mac`](../mac), for Windows 10 and 11 (64-bit). It is a native app in C# that uses Microsoft Edge WebView2, the web engine that is part of Windows.

```powershell
winget install Microsoft.DotNet.SDK.10
windows\build.ps1
& "windows\build\Simple Browser.exe"
```

The app is one file and needs no setup. Windows may warn about an unknown publisher the first time, as the file is not signed: choose **More info**, then **Run anyway**.

If the app is open while you build, it offers the new version in the menu with three dots.

Words typed in the address bar go to DuckDuckGo, or to Google, Bing or Brave Search if you choose one in Settings. An empty tab shows your own shortcuts, up to 12. Click **Add Shortcut** to add a site, drag one to move it, and use its three dots to edit or remove it. The house in the top bar brings you back there from any page.

## Shortcuts

| Shortcut | Action |
| --- | --- |
| Ctrl+T, Ctrl+N | New tab, new window |
| Ctrl+click or middle click | Open a link, or the video of a card, in a new tab behind this one |
| Ctrl+Shift+click | The same, and go to the new tab |
| Drag a tab | Move it to another place in the row |
| Ctrl+W | Close the tab |
| Ctrl+Tab and Ctrl+Shift+Tab | Next and previous tab |
| Ctrl+1 to Ctrl+8 | Go to that tab, Ctrl+9 to the last one |
| Ctrl+Shift+H | Home |
| Ctrl+L | Address bar |
| Ctrl+Enter in the address bar | Open or search in a new tab |
| Ctrl+R | Reload |
| Alt+Left and Alt+Right | Back and forward |
| Ctrl+H | History |
| Ctrl+J | Collections |
| Ctrl+D | Save the page to Collections and choose its folders |
| Ctrl+Shift+D | Bookmark the page, or remove its bookmark |
| Ctrl+, | Settings |
| Ctrl+Plus, Ctrl+Minus and Ctrl+0 | Make the page larger, smaller or its actual size |
| Ctrl+Shift+C | Copy the page for an AI chat |
| F11 | Full screen |
| Alt+> and Alt+< | Video faster or slower |
| Alt+0 | Normal speed |
| Alt+P | Float the video on top, or put it back |
| Alt+D | Show the qualities to download |

## Bookmarks

The star at the right of the address keeps a page in the bar below it, and a second click removes it. Drag a bookmark to put it somewhere else, Ctrl+click it for a new tab, and right-click it to rename or remove it. Those that don't fit are behind the arrows at the end.

## What differs from the Mac app

- Saving videos needs yt-dlp and ffmpeg: `winget install yt-dlp.yt-dlp; winget install Gyan.FFmpeg`
- Downloads are in `Videos\Simple Browser`. Everything else the app keeps is in `%LOCALAPPDATA%\Simple Browser`. Deleted videos go to the Recycle Bin.
- After an update, tabs open again, but without the pages to go back to.

## The code

`Core` has what needs no window: addresses, history, collections, the lists against ads. `App` has the windows and tabs. `Pages` has the app's own pages (history, collections, settings and the player). `Scripts/page.js` runs in web pages. `describe.js` and `youtube.js` come from `mac`, so both apps describe pages and block ads in the same way.
The symbols are from [Lucide](https://lucide.dev), see `Pages/licence.txt`.
`Test/Test.cs` uses the app by itself, with real keys and clicks. GitHub runs it on a real Windows after each push, see `.github/workflows/windows.yml`.
