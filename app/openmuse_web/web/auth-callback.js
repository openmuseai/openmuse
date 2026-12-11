(() => {
  const callback = window.location.href;
  window.history.replaceState(null, '', window.location.pathname);
  if (window.opener && callback.length <= 4096) {
    window.opener.postMessage('openmuse.oauth:' + callback, window.location.origin);
  }
})();
