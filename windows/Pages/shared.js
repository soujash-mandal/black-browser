// What all of the app's own pages use.
const app = window.chrome.webview;
const post = (what, message = {}) => app.postMessage({ do: what, ...message });
const on = {}; // What to do when the app shows something
app.addEventListener('message', ({ data }) => on[data.show]?.(data));

// el('button.small', { title: 'Close' }, 'Text', child, ...)
function el(name, about = {}, ...children) {
  const [tag, ...classes] = name.split('.');
  const view = document.createElement(tag || 'div');
  if (classes.length) view.className = classes.join(' ');
  for (const [key, value] of Object.entries(about)) {
    if (value === undefined || value === null || value === false) continue;
    if (key.startsWith('on')) view.addEventListener(key.slice(2), value);
    else if (key in view && typeof value !== 'string') view[key] = value;
    else view.setAttribute(key, value === true ? '' : value);
  }
  view.append(...children.filter((child) => child !== null && child !== undefined && child !== false));
  return view;
}

function icon(name, size = 16, { filled = false, weight = 2 } = {}) {
  const make = (tag, about) => { const view = document.createElementNS('http://www.w3.org/2000/svg', tag); for (const key in about) view.setAttribute(key, about[key]); return view; };
  const view = make('svg', { viewBox: '0 0 24 24', width: size, height: size, fill: filled ? 'currentColor' : 'none', stroke: 'currentColor', 'stroke-width': weight, 'stroke-linecap': 'round', 'stroke-linejoin': 'round', 'aria-hidden': 'true' });
  view.append(make('path', { d: icons[name] }));
  return view;
}

// A small button with one symbol.
const iconButton = (name, label, run, size) => el('button.icon', { title: label, 'aria-label': label, type: 'button', onclick: (event) => { event.stopPropagation(); run(event); } }, icon(name, size));

// A site's icon, or a globe. The app never asks a site for one here.
function siteIcon(site, size = 16) {
  const holder = el('span.site-icon');
  holder.style.width = holder.style.height = size + 'px';
  const picture = el('img', { src: '/icon/' + encodeURIComponent(site), alt: '', width: size, height: size, draggable: false });
  picture.onerror = () => picture.replaceWith(icon('globe', size));
  holder.append(picture);
  return holder;
}

// Where the app opens a menu or panel: under this.
function placeOf(view) {
  const { left, top, width, height } = view.getBoundingClientRect();
  return [left, top, width, height];
}
const placeAt = ({ clientX, clientY }) => [clientX, clientY, 0, 0];

document.addEventListener('contextmenu', (event) => { if (!event.target.closest('input')) event.preventDefault(); });
