// YouTube sends its video ads from the same place as its videos, so they can't be blocked by address.
// Instead, this takes them out of the data that tells YouTube's player what to play.
(() => {
  let host = location.hostname;
  try { host ||= parent.location.hostname; } catch {}
  if (!/(^|\.)youtube(-nocookie)?\.com$/.test(host)) return;

  const adKeys = ['adPlacements', 'adSlots', 'playerAds', 'adBreakHeartbeatParams'];

  function clean(data) {
    if (!data || typeof data !== 'object') return data;
    for (const item of Array.isArray(data) ? data : [data]) {
      const prefetched = item?.endpoint?.watchEndpoint?.unserializedPrefetchData?.playerResponse;
      for (const player of [item, item?.playerResponse, prefetched]) {
        if (player && typeof player === 'object') for (const key of adKeys) if (key in player) delete player[key];
      }
    }
    // Ads between Shorts
    for (const holder of [data, data.reelWatchSequenceResponse]) {
      if (Array.isArray(holder?.entries)) {
        holder.entries = holder.entries.filter((entry) => !entry?.command?.reelWatchEndpoint?.adClientParams?.isAd);
      }
    }
    return data;
  }

  // A proxy keeps the name and errors of the browser's own function.
  const wrap = (owner, name, after) => {
    owner[name] = new Proxy(owner[name], { apply: (run, self, args) => after(Reflect.apply(run, self, args)) });
  };
  wrap(JSON, 'parse', clean);
  wrap(Response.prototype, 'json', (answer) => answer.then(clean));
  const { get, ...response } = Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype, 'response');
  Object.defineProperty(XMLHttpRequest.prototype, 'response', {
    ...response,
    get: new Proxy(get, {
      apply: (run, self, args) => {
        const value = Reflect.apply(run, self, args);
        return self.responseType === 'json' ? clean(value) : value;
      },
    }),
  });

  // The first video's data is written into the page itself.
  let first;
  Object.defineProperty(window, 'ytInitialPlayerResponse', {
    configurable: true, enumerable: true, get: () => first, set: (value) => { first = clean(value); },
  });

  // If an ad still gets through, go to its end.
  const skip = ({ target }) => {
    const player = target instanceof HTMLVideoElement && target.closest('.html5-video-player.ad-showing');
    if (!player) return;
    if (Number.isFinite(target.duration) && target.currentTime < target.duration - 0.1) target.currentTime = target.duration;
    player.querySelector('.ytp-skip-ad-button, .ytp-ad-skip-button-modern, .ytp-ad-skip-button')?.click();
  };
  for (const event of ['playing', 'timeupdate', 'durationchange']) document.addEventListener(event, skip, true);
})();
