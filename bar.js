const $ = (id) => document.getElementById(id);

for (const name of ['back', 'forward', 'reload']) $(name).onclick = () => browser.action(name);

$('form').onsubmit = (event) => {
  event.preventDefault();
  browser.action('go', $('address').value);
  $('address').blur();
};
$('address').onfocus = () => $('address').select();

browser.onFocus(() => { $('address').focus(); $('address').select(); });
browser.onState(({ url, error, back, forward }) => {
  if (document.activeElement !== $('address')) $('address').value = url; // Don't overwrite typing
  $('back').disabled = !back;
  $('forward').disabled = !forward;
  $('error').textContent = error;
});
