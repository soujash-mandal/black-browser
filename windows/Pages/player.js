// One saved video with its controls over it. They go away while it plays and the mouse rests.
const speeds = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.25, 2.5, 2.75, 3];
let chosenSpeed = 1; // Stays for the next videos

function slider(label, { move, end, step }) {
  const line = el('i'), view = el('.slider', { tabIndex: 0, role: 'slider', 'aria-label': label, 'aria-valuemin': '0', 'aria-valuemax': '100' }, line);
  const part = (x) => { const { left, width } = view.getBoundingClientRect(); return Math.min(1, Math.max(0, (x - left - 7) / Math.max(1, width - 14))); };
  view.addEventListener('pointerdown', (event) => { if (event.button !== 0) return; view.setPointerCapture(event.pointerId); view.isDragging = true; move(part(event.clientX)); });
  view.addEventListener('pointermove', (event) => { if (view.isDragging) move(part(event.clientX)); });
  for (const type of ['pointerup', 'pointercancel']) view.addEventListener(type, () => { view.isDragging = false; end(); });
  view.partAt = part;
  view.step = step;
  view.show = (value, text) => { line.style.setProperty('--part', value); view.setAttribute('aria-valuenow', Math.round(value * 100)); view.setAttribute('aria-valuetext', text); };
  return view;
}

function openPlayer({ name, url, title, site, quality, isSound, seconds, volume }) {
  const video = el('video', { crossorigin: 'anonymous', preload: 'auto' });
  const message = el('.message', { hidden: true });
  const time = el('span.number');
  const preview = el('.preview', { hidden: true }, el('canvas'), el('span'));
  let isStopped = false, hasFailed = false, savedAt = 0, goal = null, rest, click, mouse = null, pictures = null;

  const length = () => Number.isFinite(video.duration) ? video.duration : 0;
  const now = () => goal ?? video.currentTime;
  const save = () => { savedAt = now(); if (length()) post('place', { name, seconds: now(), length: length() }); };
  const play = () => video.play().catch((error) => { if (error.name === 'NotAllowedError' && !isStopped) setTimeout(() => video.play().catch(() => {}), 300); });
  const toggle = () => { if (!video.paused) return video.pause(); if (length() && now() >= length() - .05) seek(0); play(); };
  const leave = () => { if (document.fullscreenElement) document.exitFullscreen(); else on.cards(); };
  const full = () => { if (isSound) return; if (document.fullscreenElement) document.exitFullscreen(); else view.requestFullscreen().catch(() => {}); };

  // The video follows as fast as it can, and always ends at the last place that was asked for.
  function seek(to) {
    if (!length()) return;
    goal = Math.min(length(), Math.max(0, to));
    if (!video.seeking) video.currentTime = goal;
    showTime();
  }
  video.addEventListener('seeked', () => { if (goal !== null && Math.abs(video.currentTime - goal) > .05) video.currentTime = goal; else goal = null; showTime(); });

  function setVolume(to) { video.volume = Math.min(1, Math.max(0, to)); video.muted = false; post('volume', { volume: video.volume }); }
  function setSpeed(to) { chosenSpeed = Math.min(speeds.at(-1), Math.max(speeds[0], to)); video.defaultPlaybackRate = video.playbackRate = chosenSpeed; showState(); }
  async function float() {
    if (isSound) return;
    if (document.pictureInPictureElement) return document.exitPictureInPicture();
    if (document.fullscreenElement) await document.exitFullscreen();
    video.requestPictureInPicture().catch(() => {});
  }

  // ---- The controls ----

  const button = (symbol, label, run, size = 18) => {
    const view = iconButton(symbol, label, (event) => { if (event.detail) root.focus(); run(); wake(); }, size); // After a click, the keys go to the video again and not to the button
    view.set = (symbol, label, filled) => { view.title = label; view.setAttribute('aria-label', label); view.replaceChildren(icon(symbol, size, { filled })); };
    return view;
  };
  const back = button('back', 'Back (Esc)', leave, 20);
  const playButton = button('pause', 'Pause (Space)', toggle);
  const less = button('normal', 'Back 10 Seconds (J)', () => seek(now() - 10), 20), more = button('normal', 'Forward 10 Seconds (L)', () => seek(now() + 10), 20);
  less.classList.add('ten');
  more.classList.add('ten', 'more');
  const sound = button('sound', 'Mute (M)', () => { video.muted = !video.muted; });
  const speed = el('button.speed', { type: 'button', title: 'Speed', onclick: () => chooseSpeed() });
  const floats = button('float', 'Float on Top (Alt+P)', float), whole = button('full', 'Full Screen (F)', full);
  const line = slider('Position', { move: (part) => { seek(part * length()); showPreview(part); wake(); }, end: () => { showPreview(null); wake(); }, step: (by) => seek(now() + by * 5) });
  const loud = slider('Volume', { move: setVolume, end: () => wake(), step: (by) => setVolume((video.muted ? 0 : video.volume) + by * .1) });
  loud.hidden = true;
  floats.hidden = whole.hidden = isSound;
  const list = el('.speeds', { hidden: true, role: 'menu' });
  const low = el('.low-part', {}, line, el('.buttons', {}, playButton, less, more, sound, loud, time, el('span.grow'), speed, floats, whole));
  const over = el('.over', {}, el('.shade'), el('.shade.low'), el('.top', {}, back, el('.grow', {}, el('b.cut', {}, title), el('small.cut', {}, [site, quality].filter(Boolean).join(' · ')))), low, preview, list);
  const view = el('.player', { tabIndex: -1, 'aria-label': title }, video, isSound ? el('.music', {}, icon('music', 96, { weight: 1.5 })) : '', message, over), root = view;

  function chooseSpeed() {
    if (!list.hidden) return closeSpeeds();
    list.replaceChildren(...speeds.toReversed().map((one) => el('button', { type: 'button', role: 'menuitemradio', 'aria-checked': String(one === chosenSpeed), onclick: () => { setSpeed(one); closeSpeeds(); } }, icon('check', 14), one + '×')));
    list.hidden = false;
    const box = speed.getBoundingClientRect();
    list.style.right = Math.max(8, innerWidth - (box.left + box.right) / 2 - list.offsetWidth / 2) + 'px';
    list.querySelector('[aria-checked=true]')?.focus();
  }
  function closeSpeeds() { list.hidden = true; view.focus(); wake(); }

  function showState() {
    const isMuted = video.muted || video.volume === 0;
    playButton.set(video.paused ? 'play' : 'pause', video.paused ? 'Play (Space)' : 'Pause (Space)', true);
    sound.set(isMuted ? 'muted' : 'sound', video.muted ? 'Unmute (M)' : 'Mute (M)');
    const isFull = !!document.fullscreenElement;
    whole.set(isFull ? 'leave-full' : 'full', isFull ? 'Leave Full Screen (F)' : 'Full Screen (F)');
    loud.show(isMuted ? 0 : video.volume, Math.round((isMuted ? 0 : video.volume) * 100) + '%');
    speed.textContent = chosenSpeed + '×';
    speed.setAttribute('aria-label', 'Speed ' + speed.textContent);
    showTime();
  }

  function showTime() {
    const all = length(), at = now(), text = clock(at), whole = clock(Math.round(all));
    line.show(all ? at / all : 0, `${text} of ${whole}`);
    time.textContent = innerWidth < 420 || !all ? text : `${text} / ${whole}`;
    if (Math.abs(at - savedAt) > 5 && goal === null && video.readyState > 2) save(); // The app may end at any time
  }

  // ---- Small pictures over the line, to show where a jump goes ----

  function showPreview(part) {
    if (part === null || !length()) { preview.hidden = true; pictures?.want(null); return; }
    const [canvas, label] = preview.children, at = part * length(), image = pictures?.want(at), ratio = pictures?.ratio;
    label.textContent = clock(at);
    const scale = innerWidth < 600 ? .8 : 1, height = ratio ? Math.round(Math.min(ratio < 1 ? 150 : 112, 200 / ratio) * scale) : 0;
    canvas.hidden = !ratio || innerHeight < height + 190 || !image && pictures.hasAny;
    if (!canvas.hidden) {
      [canvas.width, canvas.height] = [height * ratio * 2, height * 2];
      canvas.style.width = height * ratio + 'px';
      canvas.style.height = height + 'px';
      if (image) canvas.getContext('2d').drawImage(image, 0, 0, canvas.width, canvas.height);
    }
    preview.hidden = false;
    const middle = 20 + part * (innerWidth - 40), wide = preview.offsetWidth;
    preview.style.left = Math.round(Math.min(innerWidth - 20 - wide, Math.max(20, middle - wide / 2))) + 'px';
  }

  // ---- Showing and hiding ----

  const isOver = (point) => point && (point.y > line.getBoundingClientRect().top || back.contains(document.elementFromPoint(point.x, point.y)));
  function wake() {
    view.classList.remove('resting');
    clearTimeout(rest);
    rest = setTimeout(() => {
      const isUsed = !list.hidden || line.isDragging || loud.isDragging || isOver(mouse) || over.contains(document.activeElement);
      if (video.paused || isUsed || isSound || !message.hidden) return;
      view.classList.add('resting');
      loud.hidden = true;
    }, 2500);
  }
  view.addEventListener('pointermove', (event) => {
    if (mouse && mouse.x === event.clientX && mouse.y === event.clientY) return;
    mouse = { x: event.clientX, y: event.clientY };
    wake();
    if (line.isDragging || loud.isDragging) return;
    showPreview(line.contains(event.target) ? line.partAt(event.clientX) : null);
    const inside = (one) => { const box = one.getBoundingClientRect(); return !one.hidden && mouse.x > box.left - 4 && mouse.x < box.right + 4 && mouse.y > box.top - 4 && mouse.y < box.bottom + 4; };
    loud.hidden = !(inside(sound) || inside(loud));
  });
  view.addEventListener('pointerleave', () => { mouse = null; wake(); if (!line.isDragging) showPreview(null); });

  // The first click waits a moment, so a double-click doesn't pause the video on its way.
  view.addEventListener('click', (event) => {
    if (event.target.closest('button, .slider, .speeds') || hasFailed) return;
    if (!list.hidden) return closeSpeeds();
    view.focus();
    if (event.detail === 2) { if (!click) toggle(); clearTimeout(click); click = null; full(); } // A slow one is undone
    else if (event.detail === 1) click = setTimeout(() => { click = null; toggle(); wake(); }, 200);
  });
  view.addEventListener('contextmenu', (event) => { if (!document.fullscreenElement) post('playerMenu', { name, place: placeAt(event) }); });

  view.addEventListener('keydown', (event) => {
    if (event.ctrlKey || event.metaKey) return;
    const { key, code, repeat, target } = event, by = { ArrowLeft: -1, ArrowRight: 1, ArrowDown: -1, ArrowUp: 1 }[key];
    if (key === 'Escape') { if (list.hidden) leave(); else closeSpeeds(); return event.preventDefault(); }
    if (key === 'Tab' || hasFailed) return wake();
    if (!list.hidden) { if (by && !/Left|Right/.test(key)) { const all = [...list.children]; all[all.indexOf(document.activeElement) - by]?.focus(); event.preventDefault(); } return; }
    if ((key === ' ' || key === 'Enter') && target.closest('button')) return; // That button's own
    const letter = key.toLowerCase();
    if (event.altKey) { // The same as for the videos of pages
      if (code === 'Period') setSpeed(chosenSpeed + .25); else if (code === 'Comma') setSpeed(chosenSpeed - .25); else if (code === 'Digit0') setSpeed(1);
      else if (code === 'KeyP') { if (!repeat) float(); } else return;
    } else if (by && target.step) target.step(by);
    else if (key === 'ArrowLeft' || key === 'ArrowRight') seek(now() + by * 5);
    else if (by) { loud.hidden = false; setVolume(Math.round(((video.muted ? 0 : video.volume) + by * .1) * 10) / 10); }
    else if (/^\d$/.test(key)) seek(key / 10 * length());
    else if (letter === 'j' || letter === 'l') seek(now() + (letter === 'j' ? -10 : 10));
    else if (letter === 'm') { if (!repeat) video.muted = !video.muted; }
    else if (letter === 'f') { if (!repeat) full(); }
    else if (letter === 'k' || key === ' ') { if (!repeat) toggle(); }
    else return;
    event.preventDefault();
    wake();
  });

  // ---- The video ----

  function fail() {
    if (isStopped) return;
    hasFailed = true;
    low.hidden = true;
    video.hidden = true;
    message.textContent = 'This PC can’t play this format here. Download the video again in the quality marked “Best for Windows”, or open the file in another app.';
    message.hidden = false;
    wake();
  }
  video.addEventListener('error', fail);
  video.addEventListener('loadedmetadata', () => {
    if (!isSound && !video.videoWidth) { video.pause(); return fail(); } // Else only the sound would play
    if (!isSound) pictures = makePictures(url, length(), () => { if (!preview.hidden && mouse) showPreview(line.partAt(mouse.x)); });
    if (seconds) video.currentTime = seconds;
    showState();
  });
  for (const type of ['play', 'pause', 'volumechange', 'ended']) video.addEventListener(type, showState);
  video.addEventListener('pause', () => { if (!isStopped) { save(); wake(); } });
  video.addEventListener('timeupdate', showTime);
  video.addEventListener('enterpictureinpicture', () => { message.textContent = 'This video floats on top.'; message.hidden = false; wake(); });
  video.addEventListener('leavepictureinpicture', () => { message.hidden = true; wake(); if (!video.paused && !isStopped) post('front'); });
  const onFull = () => { showState(); wake(); };
  document.addEventListener('fullscreenchange', onFull);

  document.body.append(view);
  video.volume = volume;
  video.defaultPlaybackRate = video.playbackRate = chosenSpeed;
  video.src = url;
  showState();
  view.focus();
  play();
  wake();

  return { stop() {
    save();
    isStopped = true;
    pictures?.stop();
    clearTimeout(rest);
    clearTimeout(click);
    document.removeEventListener('fullscreenchange', onFull);
    if (document.fullscreenElement) document.exitFullscreen();
    if (document.pictureInPictureElement) document.exitPictureInPicture();
    video.pause();
    video.removeAttribute('src');
    video.load();
    view.remove();
  } };
}

// Only in memory, and only while the video is open. First a few over the whole video, then those between, and always the one under the mouse first.
function makePictures(url, length, onNew) {
  const video = el('video', { crossorigin: 'anonymous', preload: 'metadata', muted: true }), all = [], count = Math.min(80, Math.max(1, Math.floor(length)));
  const order = [], added = new Set();
  for (let step = 64; step >= 1; step /= 2) for (let index = 0; index < count; index += step) if (!added.has(index)) { added.add(index); order.push((index + .5) * length / count); }
  let wanted = null, isStopped = false, isMaking = false, missing = null;
  const nearest = (at) => all.reduce((best, one) => !best || Math.abs(one.at - at) < Math.abs(best.at - at) ? one : best, null);
  const isNear = (at) => { const near = nearest(at); return near && Math.abs(near.at - at) < .25; };
  const made = { ratio: 0, get hasAny() { return all.length > 0; },
    want(at) { wanted = at === null ? null : Math.min(Math.max(0, length - .1), at); if (wanted === null) return; run(); return nearest(wanted)?.image; },
    stop() { isStopped = true; video.removeAttribute('src'); video.load(); } };

  async function run() {
    if (isMaking || isStopped || !made.ratio) return;
    isMaking = true;
    while (!isStopped) {
      const isAsked = wanted !== null && wanted !== missing && !isNear(wanted), at = isAsked ? wanted : order.shift();
      if (at === undefined) break;
      const start = performance.now();
      try {
        const there = until(video, 'seeked');
        video.currentTime = at;
        await there;
        const image = document.createElement('canvas'), height = Math.min(300, 400 / made.ratio);
        [image.width, image.height] = [height * made.ratio, height];
        image.getContext('2d').drawImage(video, 0, 0, image.width, image.height);
        all.push({ at, image });
        if (all.length > 160) all.splice(count, 1);
      } catch { if (isAsked) missing = at; }
      if (isStopped) break;
      onNew();
      if (!isAsked) await new Promise((done) => setTimeout(done, Math.max(40, (performance.now() - start) * 2))); // It rests longer than it works, so the video stays smooth
    }
    isMaking = false;
  }
  video.addEventListener('loadedmetadata', () => { made.ratio = video.videoWidth / video.videoHeight; onNew(); setTimeout(run, 1000); }); // The video starts first
  video.src = url;
  return made;
}
