// Runs in every frame of every web page, before the page's own scripts. It finds the page's video, looks at clicks that may open a tab,
// hides what is left of ads, and describes the page for Copy for AI. MARK stands for a secret that only the app and this script know,
// so a page can't send the app a message of its own.
(() => {
  if (!/^(https?|about|blob|data):$/.test(location.protocol) || !window.chrome?.webview) return;
  const app = chrome.webview, postMessage = app.postMessage.bind(app), stringify = JSON.stringify;
  const isTop = window === top;
  const id = crypto.getRandomValues(new Uint32Array(2)).join('-'); // Tells the frames of a page apart
  const post = (kind, message = {}) => postMessage('MARK' + stringify({ __proto__: null, ...message, kind, id }));
  const heard = {}; // What to do when the app asks for it
  app.addEventListener('message', ({ data }) => { if (data && typeof data === 'object' && Object.hasOwn(heard, data.ask)) heard[data.ask](data); });

  // ---- Ads ----

  let styles;
  const hide = () => { if (styles && !document.adoptedStyleSheets.includes(styles)) document.adoptedStyleSheets = [...document.adoptedStyleSheets, styles]; };
  heard.hide = ({ css }) => {
    styles = new CSSStyleSheet();
    styles.replaceSync(css);
    hide();
  };
  post('hide', { page: location.href });

  // ---- Clicks ----
  // Looks at a click before the page can. Links that are invisible, or lie over the page, don't count.

  let before;
  const isEmpty = (link) => !link.innerText?.trim() && ![link, ...link.querySelectorAll('*')].some((el) =>
    el.matches('img, svg, svg *, video, canvas, input, button, object') || getComputedStyle(el).backgroundImage !== 'none');
  const isClear = (el) => {
    if (!el.checkVisibility({ visibilityProperty: true })) return false;
    let opacity = 1;
    for (let box = el; box; box = box.parentElement) opacity *= getComputedStyle(box).opacity;
    if (opacity < 0.1) return false;
    const box = el.getBoundingClientRect();
    const width = Math.min(box.right, innerWidth) - Math.max(box.left, 0), height = Math.min(box.bottom, innerHeight) - Math.max(box.top, 0);
    const part = Math.max(width, 0) * Math.max(height, 0) / (innerWidth * innerHeight);
    return part < 0.7 && !(isEmpty(el) && (part > 0.2 || el.parentElement === document.body));
  };
  const look = (event) => {
    if (!event.isTrusted) return; // A script, not the person
    const path = event.composedPath().filter((n) => n instanceof Element);
    const link = path.find((n) => n.matches('a[href], area[href]'));
    const button = path.find((n) => n.matches('button, input')), form = !link && button?.type !== 'button' && button?.form;
    let url = '';
    if (link) {
      url = new URL(link.getAttribute('href') ?? '', document.baseURI).href;
      // Changed to another site between pressing and letting go
      const old = before?.link === link && before.url !== url && new URL(before.url).host;
      const isSwapped = old && ![old, location.host].includes(new URL(url).host);
      if (event.type === 'pointerdown') before = { link, url };
      if (isSwapped || !(link.matches('area') || isClear(link))) url = '';
    } else if (form && isClear(button)) {
      url = new URL(button.getAttribute('formaction') ?? form.getAttribute('action') ?? '', document.baseURI).href;
    }
    post('press', { url, isForm: !!form });
  };
  const safely = (event) => { try { look(event); } catch { post('press', { url: '', isForm: false }); } };
  for (const type of ['pointerdown', 'click', 'auxclick', 'contextmenu', 'keydown']) addEventListener(type, safely, true);

  // ---- The address ----
  // A site can change its address without loading a page. Going back, and changing one address again and again, is no visit.

  if (isTop) window.navigation?.addEventListener('currententrychange', ({ navigationType }) => { if (navigationType) post('moved', { how: navigationType, url: location.href }); });

  // ---- Video ----

  const min = 0.25, max = 3;
  const keys = { Period: 'faster', Comma: 'slower', Digit0: 'normal', KeyP: 'float', KeyD: 'download' };
  const isFloating = (video) => document.pictureInPictureElement === video || video.getRootNode().pictureInPictureElement === video;
  let roots = []; // Players inside web components, as on Reddit
  let ticks = 0;
  let told = '{}';
  let chosen = null; // The speed for all videos of this page, once one was picked
  let loadedAt = 0;

  function findRoots(from = document) {
    const found = [];
    for (const { shadowRoot } of from.querySelectorAll('*')) if (shadowRoot) found.push(shadowRoot, ...findRoots(shadowRoot));
    return found;
  }

  function area(video) {
    const { width, height } = video.getBoundingClientRect();
    return width >= 200 && height >= 100 ? Math.round(width * height) : 0;
  }

  // Not one without anything to play, and not a silent clip that only decorates the page.
  function isReal(video) {
    if (isFloating(video)) return true;
    if (video.readyState === 0 && !video.currentSrc) return false;
    return area(video) > 0 && !(video.muted && video.loop && video.autoplay && !video.controls);
  }

  // The one that floats, then one that plays, then the largest.
  function findVideo() {
    return [document, ...roots].flatMap((root) => [...root.querySelectorAll('video')]).filter(isReal)
      .sort((a, b) => isFloating(b) - isFloating(a) || a.paused - b.paused || area(b) - area(a))[0];
  }

  // Where the page loaded its videos from, for sites that yt-dlp doesn't know. Lists are the ones that name the small parts of a stream.
  const address = () => location.href.split('#')[0];
  let here = address();
  let since = 0; // What was loaded before this belongs to an earlier address of the same page
  let loaded = [];
  let earlier = { src: '', loaded: [] };

  function checkAddress() {
    if (address() === here) return;
    here = address();
    since = performance.now() - 1000; // Some sites load the next video just before they change the address
    earlier = { src: findVideo()?.currentSrc, loaded };
    loaded = loaded.filter(({ time }) => time >= since);
  }

  function addLoaded(entries) {
    checkAddress();
    for (const { name, responseEnd: time } of entries) {
      const [, kind] = /^https?:[^?#]+\.(m3u8|mpd|mp4|m4v|mov|webm)(?:[?#]|$)/i.exec(name) ?? [];
      if (!kind || time < since || loaded.some(({ url }) => url === name)) continue;
      const list = /m3u8|mpd/i.test(kind);
      if (list || loaded.length < 100) loaded.push({ url: name, time, list });
    }
  }

  function tell(again) {
    const video = findVideo();
    const state = video ? { area: area(video), playing: !video.paused, speed: video.playbackRate, floating: isFloating(video) } : {};
    const now = stringify(state);
    if (now === told && !(video && again === true)) return; // Listeners pass their event here
    told = now;
    post('video', { ...state, page: address() });
  }

  function check() {
    hide();
    checkAddress();
    if (document.hidden && told !== '{}') return;
    const again = ticks++ % 3 === 0; // The app forgets a frame that it doesn't hear from
    if (again) {
      const known = new Set(roots);
      roots = findRoots();
      for (const root of roots) if (!known.has(root)) watch(root);
    }
    tell(again);
  }

  // Sites set the speed back when the next video starts.
  function keepSpeed({ target }) {
    if (!(target instanceof HTMLVideoElement)) return;
    if (chosen !== null) {
      loadedAt = Date.now();
      if (target.playbackRate !== chosen) target.playbackRate = chosen;
    }
    tell();
  }

  // A speed picked in the site's own player wins, but not the one set while a video loads.
  function onSpeed({ target }) {
    if (!(target instanceof HTMLVideoElement)) return;
    if (chosen !== null && target.playbackRate !== chosen) {
      if (target.readyState === 0 || Date.now() - loadedAt < 1000) target.playbackRate = chosen;
      else chosen = target.playbackRate;
    }
    tell();
  }

  const watched = new WeakSet();
  function watch(root) {
    if (watched.has(root)) return;
    watched.add(root);
    for (const type of ['emptied', 'loadeddata', 'playing']) root.addEventListener(type, keepSpeed, true);
    for (const type of ['pause', 'enterpictureinpicture', 'leavepictureinpicture']) root.addEventListener(type, () => tell(), true);
    root.addEventListener('ratechange', onSpeed, true);
  }

  heard.speed = ({ speed }) => {
    const video = findVideo();
    if (!video) return;
    chosen = Math.min(max, Math.max(min, speed));
    video.playbackRate = chosen;
    tell();
  };

  async function float() {
    const video = findVideo();
    try {
      if (!video) throw 0;
      if (isFloating(video)) return await document.exitPictureInPicture();
      video.disablePictureInPicture = false; // Some sites turn it off
      await video.requestPictureInPicture();
    } catch { post('float', { failed: true }); }
  }
  // The browser wants a click for this. So the app asks with an event, as if someone had clicked.
  addEventListener('FLOAT', ({ detail }) => { if (detail === id) float(); });

  heard.sources = ({ number }) => {
    const video = findVideo();
    addLoaded(performance.getEntriesByType('resource'));
    const src = video?.currentSrc ?? '';
    // Also when only the address changed, and the video went on.
    const found = !loaded.length && src && src === earlier.src ? earlier.loaded : loaded;
    const lists = found.filter(({ list }) => list);
    const urls = (lists.length ? lists : found).map(({ url }) => url);
    if (/^https?:/.test(src)) urls.unshift(src);
    post('answer', { number, value: { urls: video ? [...new Set(urls)].slice(0, 4) : [], page: address(), agent: navigator.userAgent } });
  };

  addEventListener('keydown', (event) => {
    const key = keys[event.code];
    const target = event.composedPath()[0];
    if (!key || !event.isTrusted || !event.altKey || event.ctrlKey || event.metaKey || (event.shiftKey && !/Period|Comma/.test(event.code))) return;
    if (event.repeat && !/faster|slower/.test(key)) return;
    if (target.isContentEditable || target.matches?.('input, textarea, select')) return;
    if (findVideo()) {
      event.preventDefault();
      event.stopImmediatePropagation();
      if (key === 'float') return void float(); // Right here, as it has to come from a key
    } else if (!document.querySelector('iframe') && isTop) return; // The video can be in another frame
    post('key', { key });
  }, true);

  addEventListener('pageshow', () => { check(); setTimeout(() => tell(true), 500); });
  document.addEventListener('visibilitychange', () => { told = ''; check(); });
  watch(document);
  new PerformanceObserver((list) => addLoaded(list.getEntries())).observe({ type: 'resource', buffered: true });
  setInterval(check, 1000);
  if (!isTop) return;

  // ---- Collections: what the page says about its video or itself ----

  // Some sites change the page without changing this, so then it doesn't count.
  heard.about = ({ number }) => {
    const read = (name) => document.querySelector(`meta[property="${name}"], meta[name="${name}"]`)?.content || '';
    const video = [...document.querySelectorAll('video')].sort((a, b) => b.clientWidth * b.clientHeight - a.clientWidth * a.clientHeight)[0];
    const own = read('og:url'), full = (link) => { try { return new URL(link, location.href).href; } catch { return ''; } };
    const isFresh = !own || new URL(full(own) || location.href).pathname === location.pathname;
    const images = [isFresh ? read('og:image') || read('twitter:image') : '', video?.poster || ''].filter(Boolean).map(full);
    const icons = [...document.querySelectorAll('link[rel~="icon" i], link[rel^="apple-touch-icon" i]')].map((link) => link.href);
    let frame = '', area = [];
    if (video?.readyState >= 2 && video.videoWidth) {
      try { // The picture itself. Not allowed when the video is from another site
        const canvas = document.createElement('canvas'), scale = Math.min(1, 800 / video.videoWidth);
        canvas.width = video.videoWidth * scale; canvas.height = video.videoHeight * scale;
        const context = canvas.getContext('2d');
        context.drawImage(video, 0, 0, canvas.width, canvas.height);
        if (context.getImageData(0, 0, canvas.width, canvas.height).data.some((value, index) => index % 4 < 3 && value > 24)) frame = canvas.toDataURL('image/jpeg', 0.85);
      } catch {}
      if (!frame) {
        const box = video.getBoundingClientRect(), { left, top, width, height, right, bottom } = box;
        const isInside = (one) => one === video || one && (({ left: l, top: t, right: r, bottom: b }) => l >= left - 2 && t >= top - 2 && r <= right + 2 && b <= bottom + 2)(one.getBoundingClientRect());
        const points = [[.5, .5], [.1, .1], [.9, .1], [.1, .9], [.9, .9]]; // Nothing of the page may lie over it
        if (width >= 200 && left >= 0 && top >= 0 && right <= innerWidth && bottom <= innerHeight && points.every(([x, y]) => isInside(document.elementFromPoint(left + x * width, top + y * height)))) {
          area = [left / innerWidth, top / innerHeight, width / innerWidth, height / innerHeight]; // As parts of the window
        }
      }
    }
    post('answer', { number, value: { images, icons, frame, area, seconds: Number.isFinite(video?.duration) ? video.duration : 0 } });
  };

  // ---- Copy for AI. The work is done by describe.js, which is the same as in the Mac app ----

  let describe, described;
  const require = () => ({ ipcRenderer: {
    on: (_name, run) => { describe = run; },
    send: (name, value) => { if (name === 'described') described = value; else post('clicked', value); },
  } });
  heard.describe = ({ number }) => { describe(); post('answer', { number, value: described }); };
  (() => {
    /* DESCRIBE */
  })();
})();
