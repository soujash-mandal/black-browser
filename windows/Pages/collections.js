// The saved links: folders and sites on the left, the cards of what is chosen on the right, and the player over both.
document.title = 'Collections';
let state, rows = [], cards = [], chosenCard = '', renaming = '', isFirst = true;
const looks = new Map(); // What was read from the videos themselves: their length, and a picture

const rowsView = el('.rows.scroll', { tabIndex: 0, role: 'listbox', 'aria-label': 'Folders and Sites' });
const hint = el('button.hint', { type: 'button', onclick: () => post('newFolder') }, 'Make a folder to group your pages');
const side = el('aside.side', {}, el('header', {}, el('span.grow', {}, 'Collections'), iconButton('new-folder', 'New Folder', () => post('newFolder'), 16)), hint, rowsView);
const grid = el('.cards.scroll', { tabIndex: 0, 'aria-label': 'Links' });
const main = el('main', {}, side, grid);
document.body.append(main);

const clock = (seconds) => {
  const all = Math.floor(seconds), two = (number) => String(number).padStart(2, '0');
  return all >= 3600 ? `${Math.floor(all / 3600)}:${two(Math.floor(all / 60) % 60)}:${two(all % 60)}` : `${Math.floor(all / 60)}:${two(all % 60)}`;
};

// ---- The list ----

function showRows() {
  const top = rowsView.scrollTop;
  const make = (site, inside, count, folder) => {
    const id = folder?.id ?? (inside ? inside + '/' : '') + site, name = folder?.name ?? site, isChosen = id === state.chosen;
    const view = el('.row' + (inside ? '.inside' : '') + (folder ? '.folder' : '') + (isChosen ? '.chosen' : ''), { title: name, role: 'option', 'aria-selected': String(isChosen), draggable: !folder });
    const dots = iconButton('more', 'More', () => post('rowMenu', { id, place: placeOf(dots) }), 16);
    dots.classList.add('dots');
    dots.tabIndex = -1;
    if (folder) {
      const fold = iconButton(folder.isOpen ? 'down' : 'forward', folder.isOpen ? 'Close Folder' : 'Open Folder', () => post('fold', { id, isOpen: !folder.isOpen }), 14);
      fold.classList.add('fold');
      fold.tabIndex = -1;
      view.append(fold, icon('folder'));
    } else view.append(siteIcon(site));
    view.append(el('span.name.grow.cut', {}, name), el('span.count.number', {}, String(count)), dots);
    view.addEventListener('mousedown', (event) => { if (event.button === 0 && !event.target.closest('button, input')) choose(id); });
    view.addEventListener('contextmenu', (event) => post('rowMenu', { id, place: placeAt(event), isLeft: true }));
    view.addEventListener('dragstart', (event) => { event.dataTransfer.setData('text/plain', id); event.dataTransfer.effectAllowed = 'copy'; dragged = id; });
    view.addEventListener('dragend', () => { dragged = ''; mark(); });
    return { id, folder, inside, view };
  };
  rows = [...state.folders.flatMap((folder) => [make('', '', folder.count, folder), ...(folder.isOpen ? folder.sites.map(({ site, count }) => make(site, folder.id, count)) : [])]), ...state.loose.map(({ site, count }) => make(site, '', count))];
  rowsView.replaceChildren(...rows.map(({ view }) => view));
  const first = rows.find(({ folder, inside }) => !folder && !inside); // Every page is below its site too, in folders or not
  if (first && state.folders.length) first.view.before(el('.heading', { role: 'presentation' }, 'All Sites'));
  rowsView.scrollTop = top;
  hint.hidden = state.folders.length > 0;
}

function choose(id) {
  if (id === state.chosen) return;
  post('choose', { id });
  chosenCard = '';
  grid.scrollTop = 0;
}

// Sites can be dragged onto a folder, and stay where they were too.
let dragged = '';
const folderUnder = (event) => { const row = rows.find(({ view }) => view.contains(event.target)); return row?.folder?.id ?? row?.inside ?? ''; };
const mark = (folder = '') => { for (const { id, view } of rows) view.classList.toggle('over', !!folder && id === folder); };
side.addEventListener('dragover', (event) => { const folder = dragged && folderUnder(event); mark(folder); if (!folder) return; event.preventDefault(); event.dataTransfer.dropEffect = 'copy'; });
side.addEventListener('dragleave', (event) => { if (!side.contains(event.relatedTarget)) mark(); });
side.addEventListener('drop', (event) => { if (!dragged) return; event.preventDefault(); post('add', { row: dragged, to: folderUnder(event) }); mark(); });

rowsView.addEventListener('keydown', (event) => {
  if (event.target !== rowsView || event.altKey || event.ctrlKey) return;
  const at = rows.findIndex(({ id }) => id === state.chosen), { folder } = rows[at] ?? {};
  if (event.key === 'ArrowDown' || event.key === 'ArrowUp') { const next = rows[at + (event.key === 'ArrowDown' ? 1 : -1)]; if (next) { choose(next.id); next.view.scrollIntoView({ block: 'nearest' }); } }
  else if (event.key === 'ArrowRight' && folder && !folder.isOpen) post('fold', { id: folder.id, isOpen: true });
  else if (event.key === 'ArrowLeft' && folder?.isOpen) post('fold', { id: folder.id, isOpen: false });
  else if (event.key === 'ArrowRight' || event.key === 'Enter') { grid.focus(); if (!chosenCard) chooseCard(cards[0]); }
  else if (event.key === 'F2' && folder) on.rename({ id: folder.id });
  else return;
  event.preventDefault();
});

// A folder's name can be typed in its place.
on.rename = ({ id }) => {
  const row = rows.find((row) => row.id === id);
  if (!row) return;
  renaming = id;
  row.view.scrollIntoView({ block: 'nearest' });
  row.view.draggable = false;
  const field = el('input.grow', { value: row.folder.name, maxLength: 100, spellcheck: 'false', 'aria-label': 'Name of the folder' });
  const end = (keeps) => {
    if (renaming !== id) return;
    renaming = '';
    if (keeps) post('rename', { id, name: field.value }); else post('keepName', { id });
    rowsView.focus();
  };
  field.addEventListener('blur', () => end(true));
  field.addEventListener('keydown', (event) => { event.stopPropagation(); if (event.key === 'Enter') end(true); else if (event.key === 'Escape') end(false); });
  row.view.querySelector('.name').replaceWith(field);
  row.view.querySelector('.dots').hidden = true;
  field.focus();
  field.select();
};

// ---- The cards ----

function showCards() {
  const top = grid.scrollTop, folder = state.folders.find(({ id }) => id === state.chosen);
  cards = [];
  const parts = state.sections.flatMap(({ site, items }) => [
    el('h1', {}, siteIcon(site, 20), el('span.cut', {}, site), el('span.count.number', {}, String(items.length))),
    el('.grid', {}, ...items.map((item) => makeCard(item))),
  ]);
  const how = 'Open a page there and click the plus in the address bar, or press Ctrl+D.';
  if (!cards.length) parts.push(el('.empty', {}, folder && !state.sections.length ? `“${folder.name}” is empty. When you save a page, tick this folder. For a page that is saved already, choose Folders in its menu.`
    : state.sections.length === 1 ? `Nothing saved from ${state.sections[0].site} yet. ${how}`
    : 'Your saved links will be here, sorted by site. To save a page, click the plus in the address bar, or press Ctrl+D.'));
  grid.replaceChildren(...parts);
  grid.scrollTop = top;
  showProgress();
}

function makeCard(item) {
  const { video } = item, about = item.about + (item.folders ? ' · ' + item.folders : '');
  const look = el('.look'), isLink = !video && !item.hasVideo;
  const dots = iconButton('more', 'More', () => post('itemMenu', { id: item.id, place: placeOf(dots) }), 16);
  dots.tabIndex = -1;
  look.append(video ? icon(video.isSound ? 'music' : 'video', 40, { weight: 1.5 }) : siteIcon(item.site, 32));
  const left = el('span.badge.left', { hidden: !(video ? item.kind : isLink || item.seconds) }, isLink ? icon('link', 12) : video ? item.kind : clock(item.seconds ?? 0));
  const right = el('span.badge.right', { hidden: true });
  const pill = !video && item.hasVideo ? el('button.pill', { type: 'button', tabIndex: -1, onclick: (event) => { event.stopPropagation(); post('download', { id: item.id, place: placeOf(pill) }); } }, icon('download', 13, { weight: 2.5 }), 'Download') : null;
  look.append(left, right, ...(pill ? [pill] : []));
  if (item.part) { const part = el('i'); part.style.width = item.part * 100 + '%'; look.append(el('.played', {}, part)); }
  const view = el('.card', { title: item.title + (item.folders ? '\nIn ' + item.folders : ''), role: 'group', 'aria-label': [item.title, item.kind, about].filter(Boolean).join(', '),
    onclick: (event) => { chooseCard(card, false); post('openItem', { id: item.id, asPage: event.ctrlKey }); },
    onauxclick: (event) => { if (event.button === 1) post('openItem', { id: item.id, asPage: true }); },
    oncontextmenu: (event) => { chooseCard(card, false); post('itemMenu', { id: item.id, place: placeAt(event), isLeft: true }); },
  }, look, el('.words', {}, el('.grow', {}, el('.title', {}, item.title), el('.about.cut', {}, about)), dots));
  view.classList.toggle('chosen', item.id === chosenCard);
  const card = { item, view, look, right, badges: [left, right, pill] };
  cards.push(card);
  if (item.pictures[0]) setPicture(look, '/picture/' + item.pictures[0]);
  if (video) { if (looks.has(video.url)) useLook(card, looks.get(video.url)); else { view.card = card; seen.observe(view); } }
  return view;
}

// A tall picture is whole, over a dark and blurred one of itself.
function setPicture(look, src) {
  const picture = el('img', { alt: '', draggable: false });
  picture.onload = () => {
    look.querySelectorAll(':scope > img').forEach((old) => old.remove());
    look.firstElementChild.style.visibility = 'hidden';
    const isTall = picture.naturalWidth / picture.naturalHeight < 1.3;
    look.classList.toggle('tall', isTall);
    look.firstElementChild.after(...(isTall ? [el('img.soft', { alt: '', draggable: false, src }), picture] : [picture]));
  };
  picture.src = src;
}

function useLook(card, { seconds, picture }) {
  if (seconds) { card.right.textContent = clock(seconds); card.right.hidden = false; }
  if (picture && !card.item.isGood) setPicture(card.look, picture);
}

// Reads the videos of the cards that can be seen, one at a time.
const waiting = [];
let isReading = false;
const seen = new IntersectionObserver((entries) => {
  for (const { target, isIntersecting } of entries) if (isIntersecting) { seen.unobserve(target); waiting.push(target.card); }
  read();
}, { root: grid, rootMargin: '200px' });

async function read() {
  if (isReading || player) return;
  isReading = true;
  for (let card; !player && (card = waiting.shift());) {
    const { video, needsFrame, id } = card.item;
    if (!card.view.isConnected) continue;
    let look = looks.get(video.url);
    if (!look) {
      look = await readVideo(video, !card.item.isGood || needsFrame);
      looks.set(video.url, look);
      if (look.picture && needsFrame) post('frame', { id, data: look.picture });
    }
    useLook(card, look);
  }
  isReading = false;
}

const until = (view, type, limit = 8000) => new Promise((done, fail) => {
  view.addEventListener(type, done, { once: true });
  view.addEventListener('error', fail, { once: true });
  setTimeout(fail, limit);
});

async function readVideo({ url, isSound }, needsPicture) {
  const video = el(isSound ? 'audio' : 'video', { preload: 'metadata', crossorigin: 'anonymous', muted: true });
  const look = { seconds: 0, picture: '' };
  try {
    const loaded = until(video, 'loadedmetadata');
    video.src = url;
    await loaded;
    look.seconds = Number.isFinite(video.duration) ? video.duration : 0;
    if (!isSound && needsPicture && video.videoWidth) {
      const canvas = document.createElement('canvas'), scale = Math.min(1, 800 / Math.max(video.videoWidth, video.videoHeight));
      [canvas.width, canvas.height] = [video.videoWidth * scale, video.videoHeight * scale];
      const context = canvas.getContext('2d', { willReadFrequently: true });
      for (const time of [Math.min(30, look.seconds / 5), look.seconds * .4, look.seconds * .7]) { // The very start is often black
        const there = until(video, 'seeked');
        video.currentTime = time;
        await there;
        context.drawImage(video, 0, 0, canvas.width, canvas.height);
        look.picture = canvas.toDataURL('image/jpeg', .8);
        if (context.getImageData(0, 0, canvas.width, canvas.height).data.some((value, index) => index % 4 < 3 && value > 24)) break;
      }
    }
  } catch {}
  video.removeAttribute('src');
  video.load();
  return look;
}

function showProgress() {
  for (const { item, look, badges } of cards) {
    const now = state.progress[item.id];
    let busy = look.querySelector('.busy');
    for (const badge of badges) if (badge) badge.style.visibility = now ? 'hidden' : '';
    if (!now) { busy?.remove(); continue; }
    if (!busy) look.append(busy = el('.busy', { onclick: (event) => event.stopPropagation() }, el('div', {}, el('span.number'), iconButton('close', 'Stop Download', () => post('stop', { id: item.id }), 14)), el('.line', {}, el('i'))));
    busy.querySelector('span').textContent = now.text;
    busy.querySelector('i').style.width = now.part * 100 + '%';
  }
}

function chooseCard(card, scrolls = true) {
  chosenCard = card?.item.id ?? '';
  for (const { item, view } of cards) view.classList.toggle('chosen', item.id === chosenCard);
  if (scrolls) card?.view.scrollIntoView({ block: 'nearest' });
}

grid.addEventListener('keydown', (event) => {
  if (event.target !== grid || event.altKey) return;
  const card = cards.find(({ item }) => item.id === chosenCard);
  if (event.key === 'Enter' || event.key === ' ') { if (card) post('openItem', { id: card.item.id, asPage: event.ctrlKey }); }
  else if (event.key === 'Delete' || event.key === 'Backspace') { if (card) { const at = cards.indexOf(card); post('delete', { id: card.item.id }); chooseCard(cards[at + 1] ?? cards[at - 1]); } }
  else if (event.key.startsWith('Arrow') && !event.ctrlKey) {
    if (!card) chooseCard(cards[0]);
    else if (event.key === 'ArrowLeft' || event.key === 'ArrowRight') chooseCard(cards[cards.indexOf(card) + (event.key === 'ArrowRight' ? 1 : -1)] ?? card);
    else { // The nearest one in the row above or below
      const box = card.view.getBoundingClientRect(), down = event.key === 'ArrowDown' ? 1 : -1;
      const others = cards.map((other) => ({ other, place: other.view.getBoundingClientRect() })).filter(({ place }) => (place.top - box.top) * down > 10);
      others.sort((a, b) => (a.place.top - b.place.top) * down || Math.abs(a.place.left - box.left) - Math.abs(b.place.left - box.left));
      chooseCard(others[0]?.other ?? card);
    }
  } else return;
  event.preventDefault();
});

// ---- From the app ----

let player = null;
on.collections = (data) => {
  state = data;
  if (renaming) return; // Not under someone's hands. It comes after
  showRows();
  showCards();
  if (isFirst) { isFirst = false; if (!player) (cards.length ? grid : rowsView).focus({ focusVisible: false }); }
};
on.progress = ({ items }) => { if (state) { state.progress = items; showProgress(); } };
on.play = ({ video }) => {
  player?.stop();
  main.hidden = true; // So the keyboard can't get to what is behind the player
  player = openPlayer(video);
  post('player', { isOpen: true });
};
on.cards = () => {
  if (!player) return;
  player.stop();
  player = null;
  main.hidden = false;
  post('player', { isOpen: false });
  grid.focus({ focusVisible: false });
  read();
};
addEventListener('DOMContentLoaded', () => post('ready'));
