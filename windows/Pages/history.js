// Every visited page, by day.
document.title = 'History';
const step = 300;
let count = step, number = 0, total = 0, visits = [], chosen = '';

const search = el('input', { type: 'text', placeholder: 'Search history', 'aria-label': 'Search history', spellcheck: 'false' });
const list = el('.scroll', { tabIndex: -1, role: 'list', 'aria-label': 'History' });
document.body.append(el('main', {}, el('header', {}, search, el('button.text', { type: 'button', onclick: () => post('clearHistory') }, 'Clear History…')), list));

const ask = () => post('history', { text: search.value, count, number: ++number });
const open = ({ url }, event) => post('open', { url, newTab: event.ctrlKey || event.button === 1 });

function choose(url, scrolls = true) {
  chosen = url;
  for (const row of list.querySelectorAll('.visit')) {
    const isChosen = row.visit.url === url;
    row.classList.toggle('chosen', isChosen);
    if (isChosen && scrolls) row.scrollIntoView({ block: 'nearest' });
  }
}

on.changed = ask;
on.history = (data) => {
  if (data.number !== number) return; // For what was typed before
  ({ visits, total } = data);
  const top = list.scrollTop, rows = [];
  let day;
  for (const visit of visits) {
    if (visit.day !== day) rows.push(el('.day', {}, day = visit.day));
    const row = el('.visit', { title: visit.url, role: 'listitem', onclick: (event) => open(visit, event), onauxclick: (event) => { if (event.button === 1) open(visit, event); } },
      el('span.time.number', {}, visit.time), siteIcon(visit.site), el('span.title.cut', {}, visit.title || visit.address), el('span.address.cut', {}, visit.title ? visit.address : ''),
      iconButton('close', 'Remove from history', () => post('forget', { url: visit.url }), 14));
    row.visit = visit;
    rows.push(row);
  }
  list.replaceChildren(...rows);
  if (!visits.length) list.append(el('.empty', {}, search.value ? 'No pages found.' : 'Pages you visit will be listed here.'));
  list.scrollTop = top;
  if (chosen) choose(chosen, false);
};

list.addEventListener('scroll', () => {
  if (count >= total || list.scrollTop + 2 * list.clientHeight < list.scrollHeight || visits.length < count) return;
  count += step;
  ask();
});
list.addEventListener('mousedown', (event) => { if (event.button === 1) event.preventDefault(); });

function clear() { search.value = ''; count = step; list.scrollTop = 0; ask(); }
search.addEventListener('input', () => { count = step; list.scrollTop = 0; ask(); });
search.addEventListener('keydown', (event) => {
  if (event.key === 'Escape') clear();
  else if (event.key === 'ArrowDown' && visits.length) { list.focus(); choose(visits[0].url); } else return;
  event.preventDefault();
});
list.addEventListener('keydown', (event) => {
  const at = visits.findIndex(({ url }) => url === chosen), visit = visits[at];
  if (event.key === 'ArrowDown') choose(visits[Math.min(visits.length - 1, at + 1)]?.url);
  else if (event.key === 'ArrowUp') { if (at <= 0) { search.focus(); choose(''); } else choose(visits[at - 1].url); }
  else if (event.key === 'Enter' && visit) open(visit, event);
  else if ((event.key === 'Delete' || event.key === 'Backspace') && visit) { choose((visits[at + 1] ?? visits[at - 1])?.url ?? ''); post('forget', { url: visit.url }); }
  else if (event.key === 'Escape') { clear(); search.focus(); } else return;
  event.preventDefault();
});
post('ready');
ask();
search.focus();
window.addEventListener('focus', () => { if (document.activeElement === document.body) search.focus(); });
