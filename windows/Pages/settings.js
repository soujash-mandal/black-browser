// What can be set for the whole app. Each change counts at once, and the page follows those made in the menus.
document.title = 'Settings';
const main = el('main.scroll');
document.body.append(main);
let shown = '';

const button = (text, run, label, disabled) => el('button.text', { type: 'button', onclick: run, 'aria-label': label, disabled }, text);
const row = (title, about, control) => el('.row', {}, el('.grow', {}, el('.cut', { title }, title), about && el('small', {}, about)), control);
const group = (title, rows, note) => el('section', { 'aria-label': title }, el('h2', {}, title), el('.box', {}, ...rows), note && el('p', {}, note));

function themes({ themes, theme }) {
  const pick = (id) => post('theme', { id });
  const at = themes.findIndex(({ id }) => id === theme);
  return el('.segments', { role: 'radiogroup', 'aria-label': 'Theme', tabIndex: 0, onkeydown: (event) => {
    const by = { ArrowLeft: -1, ArrowRight: 1 }[event.key];
    if (!by) return;
    event.preventDefault();
    pick(themes[Math.min(themes.length - 1, Math.max(0, at + by))].id);
  } }, ...themes.map(({ id, title }) => el('button', { type: 'button', role: 'radio', tabIndex: -1, 'aria-checked': String(id === theme), onclick: () => pick(id) }, title)));
}

// Each search engine has its logo, in the list too where the engine can show that.
function searchEngines({ engines, engine }) {
  const logo = (id) => el('img', { src: `/${id}.png`, alt: '', width: 16, height: 16 });
  return el('label.pick', {}, logo(engine), el('select', { 'aria-label': 'Search engine', onchange: (event) => post('engine', { id: event.target.value }) },
    ...engines.map(({ id, title }) => el('option', { value: id, selected: id === engine }, logo(id), title))), icon('down', 14));
}

on.settings = (data) => {
  const now = JSON.stringify(data);
  if (now === shown) return;
  shown = now;
  const all = () => [...main.querySelectorAll('button:not([tabindex="-1"]), [tabindex="0"], select')];
  const at = all().indexOf(document.activeElement), top = main.scrollTop;
  const { sites, folder, version, update, hasToWait } = data;
  main.replaceChildren(
    group('Appearance', [row('Theme', '', themes(data))]),
    group('Search', [row('Search engine', 'Words you type in the address bar go to it when you press Enter.', searchEngines(data))]),
    group('Ads', sites.length ? sites.map((site) => row(site, 'Ads are shown here', button('Block Ads', () => post('blockAds', { site }), 'Block ads on ' + site))) : [row('Ads are blocked on every site.')],
      'To show ads on a site, open it and turn off Block Ads on This Site in the menu.' + (sites.length ? ' Pages that are open change when you reload them.' : '')),
    group('Downloads', [row('Downloads folder', folder + ', in a folder for each site', button('Show in File Explorer', () => post('downloads'), 'Show downloads in File Explorer'))]),
    group('Privacy', [row('History', 'Clearing it also forgets where you stopped each video. Your collections and videos stay, and so do cookies, so you stay signed in.', button('Clear History…', () => post('clearHistory')))]),
    group('About', [row('Simple Browser', `Version ${version}${update ? '' : ' (Up to Date)'}`, update && button(`Update to ${update}${hasToWait ? ' After the Download' : ''}`, () => post('update'), undefined, hasToWait))]));
  main.scrollTop = top;
  if (at >= 0) all()[Math.min(at, all().length - 1)]?.focus(); // The one that took its place
};

post('ready');
setInterval(() => { if (!document.hidden) post('settings'); }, 3000); // Nothing tells when a new version is there
