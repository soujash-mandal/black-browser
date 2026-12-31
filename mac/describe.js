// Runs beside each web page, out of the page's reach. It describes what is on screen as short plain
// text for an AI chat, and remembers the last click. It never reads what was typed into a field.
const { ipcRenderer } = require('electron');

const MAX_LENGTH = 6000; // Characters, roughly 1,500 tokens
const BUTTON = 'button, summary, input[type=button], input[type=submit], input[type=reset], input[type=image], [role=button], [role=tab], [role=menuitem], [role=switch], [role=option]';
const FIELD = 'input, select, textarea, [contenteditable=""], [contenteditable=true], [contenteditable=plaintext-only], [role=textbox], [role=combobox], [role=searchbox]';
const HEADING = 'h1, h2, h3, h4, h5, h6, [role=heading]';
const CONTENT = `img, svg, video, canvas, iframe, object, embed, [aria-label], ${BUTTON}, ${FIELD}`; // Worth describing even without text
const SECRET = /token|secret|passw|pwd|jwt|credential|session|signature|api.?key|(^|[_-])(key|code|auth|sig|sid|state|nonce|ticket|otp|email)$/i;

const tidy = (text, max = 120) => {
  text = (text || '').replace(/\s+/g, ' ').trim();
  return text.length > max ? text.slice(0, max - 1) + '…' : text;
};

// Addresses can carry sign-in tokens, so hide those.
function cleanURL(href) {
  let url;
  try { url = new URL(href, location.href); } catch { return ''; }
  if (!/^https?:$/.test(url.protocol)) return url.protocol;
  const hide = (part) => part.replace(/([^?#&=]+)=([^&]*)/g, (all, key, value) => (SECRET.test(key) || value.length > 80 ? `${key}=…` : all));
  const path = url.pathname.replace(/\w{24,}/g, (part) => (/\d/.test(part) ? '…' : part)); // Private links often have a long random part
  return tidy(url.origin + path + hide(url.search) + hide(url.hash), 300);
}

function nameOf(el) {
  // A field inside this element could hold typed text, so only its label is used.
  const text = el.querySelector(FIELD) ? '' : el.innerText;
  return tidy(text || el.getAttribute('aria-label') || el.title || el.alt || el.querySelector('img[alt]:not([alt=""])')?.alt || el.querySelector('[aria-label]')?.getAttribute('aria-label') || el.querySelector('svg title')?.textContent);
}

function labelOf(field) {
  const label = field.labels?.[0];
  const by = document.getElementById(field.getAttribute('aria-labelledby')?.split(' ')[0]);
  const text = label ? [...label.childNodes].filter((n) => n !== field && !n.querySelector?.(FIELD)).map((n) => n.textContent).join(' ') : '';
  return tidy(text || field.getAttribute('aria-label') || by?.textContent || field.getAttribute('placeholder') || field.getAttribute('name'));
}

function describeField(field) {
  if (field.matches(BUTTON)) return describeButton(field); // Such as a checkbox that opens a menu
  const label = labelOf(field);
  const named = (kind) => (label ? `${kind} "${label}"` : kind);
  const type = field.tagName === 'INPUT' ? field.type : '';
  if (type === 'checkbox' || type === 'radio') return `${named(type)}: ${field.checked ? 'on' : 'off'}`;
  if (field.tagName === 'SELECT') return named('dropdown');
  if (type === 'range' || type === 'color' || type === 'file') return named(type);
  const filled = 'value' in field ? field.value !== '' : field.innerText.trim() !== '';
  return `${named(type === 'password' ? 'password field' : 'field')}: ${filled ? 'filled in' : 'empty'}`;
}

function describeButton(button) {
  const name = nameOf(button) || (/^(submit|reset|button)$/.test(button.type) && button.tagName === 'INPUT' ? tidy(button.value) || button.type : '') || (button.labels ? labelOf(button) : '');
  const is = (attribute) => button.getAttribute(attribute) === 'true';
  const states = [
    (button.disabled || is('aria-disabled')) && 'disabled',
    (is('aria-selected') || is('aria-pressed') || is('aria-checked')) && 'selected',
    (is('aria-expanded') || button.checked) && 'open',
  ].filter(Boolean);
  return ['button' + (name ? ` "${name}"` : ' without a label'), ...states].join(', ');
}

// ---- Last click ----

let clicked; // The element, to mark it in the description

function headingNear(el) {
  for (let box = el.parentElement; box && box !== document.documentElement; box = box.parentElement) {
    const before = [...box.querySelectorAll(HEADING)].filter((h) => !h.contains(el) && h.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING);
    if (before.length) return tidy(before.at(-1).innerText, 80);
  }
  return '';
}

addEventListener('click', (event) => {
  if (!event.isTrusted) return; // A script, not the person
  const target = event.composedPath().find((n) => n instanceof Element);
  if (!target) return;
  const field = target.closest(FIELD);
  const button = target.closest(BUTTON);
  const link = target.closest('a[href]');
  clicked = button || field || link || target;
  let what;
  if (button) what = describeButton(button);
  else if (field) what = describeField(field).replace(/: [^:"]*$/, '');
  else if (link) what = `link "${nameOf(link)}" to ${cleanURL(link.href)}`;
  else what = /^(HTML|BODY)$/.test(target.tagName) ? 'an empty area' : target.tagName === 'IMG' ? `image "${tidy(target.alt)}"` : nameOf(target) ? `text "${nameOf(target)}"` : 'an area without text';
  const heading = headingNear(clicked);
  ipcRenderer.send('clicked', { what: what + (heading ? `, under the heading "${heading}"` : ''), url: cleanURL(location.href) });
}, true);

// ---- What is on screen ----

const parentOf = (node) => node.assignedSlot || node.parentNode || node.host;

function overlap(a, b) {
  const box = { left: Math.max(a.left, b.left), top: Math.max(a.top, b.top), right: Math.min(a.right, b.right), bottom: Math.min(a.bottom, b.bottom) };
  return box.right - box.left > 2 && box.bottom - box.top > 2 ? box : null;
}

// Whether something solid, such as a pop-up or a sticky header, is drawn over this spot.
function covered(el, box) {
  const root = el.getRootNode();
  let hit = (root.elementFromPoint ? root : document).elementFromPoint((box.left + box.right) / 2, (box.top + box.bottom) / 2);
  if (!hit || hit === el || el.contains(hit)) return false;
  const family = new Set();
  for (let node = el; node; node = parentOf(node)) family.add(node);
  for (; hit && !family.has(hit); hit = parentOf(hit)) {
    if (!(hit instanceof Element)) continue;
    if (/^(IMG|VIDEO|CANVAS|IFRAME)$/.test(hit.tagName)) return true;
    const { backgroundColor, backgroundImage } = getComputedStyle(hit);
    const alpha = /^rgba\(.*, ([\d.]+)\)$/.exec(backgroundColor);
    if (backgroundImage !== 'none' || !alpha || Number(alpha[1]) > 0.9) return true;
  }
  return false;
}

function onScreen(el, rects, clip) {
  const boxes = [...rects].map((rect) => overlap(rect, clip)).filter(Boolean);
  return [boxes[0], boxes[boxes.length >> 1], boxes.at(-1)].some((box) => box && !covered(el, box));
}

// The part of a long text that is scrolled into view.
function visibleText(node, range, clip) {
  const text = node.data;
  const whole = range.getBoundingClientRect();
  if (text.length < 200 || (whole.top >= clip.top - 40 && whole.bottom <= clip.bottom + 40)) return text;
  const firstWhere = (test) => {
    let low = 0;
    let high = text.length;
    while (low < high) {
      const middle = (low + high) >> 1;
      range.setStart(node, middle);
      range.setEnd(node, middle + 1);
      if (test(range.getBoundingClientRect())) high = middle;
      else low = middle + 1;
    }
    return low;
  };
  const start = firstWhere((rect) => rect.bottom > clip.top);
  const end = firstWhere((rect) => rect.top >= clip.bottom);
  return (start ? '…' : '') + text.slice(start, end) + (end < text.length ? '…' : '');
}

function describeScreen() {
  const lines = [];
  let line = '';
  let prefix = '';
  let length = 0;
  const done = new Set(); // Fields already described by their label

  const flush = () => {
    const text = line.replace(/\s+/g, ' ').replace(/\] (?=[.,;:!?)])/g, ']').replace(/\( \[/g, '([').replace(/^[ |]+|[ |]+$/g, '');
    if (text) {
      lines.push(prefix + text);
      length += prefix.length + text.length + 1;
      prefix = '';
    }
    line = '';
  };
  const add = (el, text) => { line += ` [${text}${el === clicked ? ', last clicked' : ''}] `; };

  const walk = (node, clip) => {
    if (length > MAX_LENGTH) return;
    if (node.nodeType === Node.TEXT_NODE) {
      if (!node.data.trim()) { line += ' '; return; }
      const range = document.createRange();
      range.selectNodeContents(node);
      if (onScreen(node.parentElement || node.parentNode.host, range.getClientRects(), clip)) line += visibleText(node, range, clip);
      return;
    }
    if (node.nodeType !== Node.ELEMENT_NODE || /^(script|style|noscript|template|head)$/i.test(node.tagName)) return;

    const el = node;
    const style = getComputedStyle(el);
    if (style.display === 'none' || Number(style.opacity) === 0) return;
    const inline = /^(inline|contents|ruby)/.test(style.display);
    const cell = style.display === 'table-cell';
    const block = !inline && !cell;
    if (block && !el.textContent.trim() && !el.matches(CONTENT) && !el.querySelector(CONTENT) && ![el, ...el.querySelectorAll('*')].some((e) => e.shadowRoot || e.tagName === 'SLOT')) return;
    if (block) flush();
    const finish = () => { if (cell) line += ' | '; else if (block) { flush(); prefix = ''; } };

    const shown = style.visibility === 'visible' && onScreen(el, el.getClientRects(), clip);
    const box = el.getBoundingClientRect();

    if (el.tagName === 'LABEL' && el.control) {
      if (shown && !done.has(el.control)) { done.add(el.control); add(el.control, describeField(el.control)); }
      return finish();
    }
    if (el.matches(BUTTON)) {
      if (shown && !done.has(el)) { done.add(el); add(el, describeButton(el)); }
      return finish();
    }
    if (el.matches(FIELD)) {
      if (shown && !done.has(el) && el.type !== 'hidden') { done.add(el); add(el, describeField(el)); }
      return finish();
    }
    if (el.matches('a[href]')) {
      const name = nameOf(el);
      // A link around a whole card is described by its contents instead.
      if (name && !el.querySelector(`${FIELD}, ${BUTTON}`) && (el.innerText || '').length <= 120) {
        if (shown) add(el, name);
        return finish();
      }
    }
    if (/^(img|video|canvas|iframe|object|embed)$/i.test(el.tagName)) {
      const name = tidy(el.alt || el.getAttribute('aria-label') || el.title);
      const kind = { IMG: 'image', IFRAME: 'embedded page' }[el.tagName] || el.tagName.toLowerCase();
      const from = el.tagName === 'IFRAME' && /^https?:/.test(el.src) ? ` from ${new URL(el.src).host}` : '';
      if (shown && ((name && box.width > 16) || box.width > 100)) add(el, kind + from + (name ? ` "${name}"` : ''));
      return finish();
    }
    if (el.tagName === 'svg' && box.width <= 100) {
      const name = tidy(el.getAttribute('aria-label') || el.querySelector('title')?.textContent);
      if (shown && name) add(el, `icon "${name}"`);
      return finish();
    }

    if (el.matches(HEADING)) prefix = '#'.repeat(Number(el.getAttribute('aria-level') || el.tagName[1]) || 2) + ' ';
    else if (el.tagName === 'LI') prefix = '- ';

    let inner = style.position === 'fixed' ? { left: 0, top: 0, right: innerWidth, bottom: innerHeight } : clip;
    if (!inline && style.overflow !== 'visible' && el !== document.body && el !== document.documentElement) inner = overlap(box, inner);
    if (inner) {
      const children = el.shadowRoot ? el.shadowRoot.childNodes : el.tagName === 'SLOT' && el.assignedNodes().length ? el.assignedNodes() : el.childNodes;
      for (const child of children) walk(child, inner);
    }
    finish();
  };

  if (document.body) walk(document.body, { left: 0, top: 0, right: innerWidth, bottom: innerHeight });
  flush();
  const text = lines.join('\n');
  return text.length > MAX_LENGTH ? text.slice(0, MAX_LENGTH) + '\n… (cut short)' : text;
}

ipcRenderer.on('describe', () => {
  const selection = getSelection();
  const from = selection.anchorNode;
  const typed = (from?.nodeType === Node.ELEMENT_NODE ? from : from?.parentElement)?.closest(FIELD);
  const page = document.scrollingElement || document.documentElement;
  const hidden = page.scrollHeight - innerHeight;
  ipcRenderer.send('described', {
    title: tidy(document.title, 200),
    url: cleanURL(location.href),
    scroll: hidden > 20 ? Math.round((page.scrollTop / hidden) * 100) : null,
    selected: typed ? '' : tidy(selection.toString(), 1500),
    screen: describeScreen(),
  });
});
