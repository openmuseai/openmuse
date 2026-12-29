// Deployment configuration only. Never derive either endpoint from a request.
export function readOrigins(env) {
  function origin(key) {
    const value = env[key]?.trim();
    if (!value) throw new Error(`Missing ${key}`);
    let url;
    try {
      url = new URL(value);
    } catch {
      throw new Error(`Invalid ${key}`);
    }
    if (!['http:', 'https:'].includes(url.protocol) ||
        url.username || url.password || url.pathname !== '/' ||
        url.search || url.hash) {
      throw new Error(`Invalid ${key}`);
    }
    return url.origin;
  }
  return {
    main: origin('MOBILE_SOCIAL_MAIN_ORIGIN'),
    native: origin('MOBILE_SOCIAL_NATIVE_ORIGIN'),
  };
}
