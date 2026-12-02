{{flutter_js}}
{{flutter_build_config}}

// CanvasKit's default fallback registry uses Google font URLs. Mirror the
// fallback assets required by this release on the same origin, including
// bootstrap/login screens that precede the workbench theme.
_flutter.loader.load({
  config: {
    fontFallbackBaseUrl: new URL('font-fallback/', document.baseURI).href,
  },
});
