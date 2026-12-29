const $ = (id) => document.getElementById(id);

for (const name of ['back', 'forward', 'reload']) $(name).onclick = () => browser.action(name);
$('copy').onclick = () => browser.action('copy');
$('new').onclick = () => browser.action('newTab');

$('form').onsubmit = (event) => {
  event.preventDefault();
  shownUrl = null; // Show the full address even if it's the page already open
  browser.action('go', $('address').value);
  $('address').blur();
};
$('address').onfocus = () => $('address').select();

function button(className, onclick) {
  const element = document.createElement('button');
  element.type = 'button';
  element.className = className;
  element.onclick = onclick;
  return element;
}

const elements = new Map(); // Tab id to its element, kept so a title change can't interrupt a click
let shownTab;
let shownUrl;

function showTabs(tabs, active) {
  for (const [id, tab] of elements) {
    if (!tabs.some((t) => t.id === id)) { tab.remove(); elements.delete(id); }
  }
  for (const { id, title } of tabs) {
    let tab = elements.get(id);
    if (!tab) {
      tab = document.createElement('div');
      const close = button('close', () => browser.action('closeTab', id));
      close.textContent = '×';
      close.title = 'Close tab';
      tab.append(button('title', () => browser.action('selectTab', id)), close);
      tab.onauxclick = (event) => { if (event.button === 1) browser.action('closeTab', id); };
      elements.set(id, tab);
      $('tabs').append(tab);
    }
    tab.className = id === active ? 'tab active' : 'tab';
    const [name, close] = tab.children;
    name.textContent = name.title = title;
    name.setAttribute('aria-current', id === active);
    close.setAttribute('aria-label', `Close ${title}`);
  }
}

let timer;
browser.onCopied((result) => {
  $('copy').textContent = result;
  clearTimeout(timer);
  timer = setTimeout(() => { $('copy').textContent = 'Copy for AI'; }, 2500);
});

browser.onFocus(() => { $('address').focus(); $('address').select(); });
browser.onState(({ tabs, active, url, error, back, forward }) => {
  showTabs(tabs, active);
  const switched = active !== shownTab;
  if (switched) elements.get(active).scrollIntoView();
  const typing = document.hasFocus() && document.activeElement === $('address');
  if (switched || (url !== shownUrl && !typing)) $('address').value = url;
  shownTab = active;
  shownUrl = url;
  $('back').disabled = !back;
  $('forward').disabled = !forward;
  $('copy').disabled = !url;
  $('error').textContent = error;
});
