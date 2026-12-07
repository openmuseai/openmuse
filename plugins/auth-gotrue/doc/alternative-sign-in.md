# Domestic sign-in increment (UX104-CN)

This PR depends on the overseas/shared foundation in PR #20. It adds CN-only
WeChat/broker policy, +86 OTP UI and transports, the server-side SMS hook, and CN
acceptance entry points. The shared Google/Apple PKCE adapters are inherited;
they are not a second implementation in this PR. SMS delivery and WeChat live
acceptance remain outstanding. The full compatibility contract follows.

This adds an optional SDK capability. Existing email-only providers remain valid.
All methods use the existing GoTrue session store and account bootstrap. A phone
identity carries its actual phone and stable subject; no synthetic email is created.
Contactless WeChat/broker identities are accepted only when GoTrue's server-owned
`app_metadata` declares `wechat`, `google`, `apple`, or a valid `custom:<id>` provider.
That marker survives session round-trips; a bare malformed user still fails. It is
not an authorization grant. Real tokens and cloud bootstrap remain authoritative.
UI uses the existing localized account label when contact details are absent,
keeps the internal subject out of contact labels, and hides an empty contact card.

## Enablement

Methods are disabled by default. In a **signed runtime snapshot** with the existing
`settings.v1` capability, the deployment owner may configure boolean features:

- `auth.wechat.enabled`
- `auth.google.enabled`
- `auth.apple.enabled`
- `auth.phone.enabled`

The client intersects these flags with GoTrue `/settings` capabilities **after the
user explicitly checks the terms/privacy agreement**. Initial rendering, opening
legal links, and unchecked login controls perform no authentication discovery,
OAuth, or SMS requests. Language never selects a country. WeChat and +86 SMS are
restricted to installed country `cn`; Google and Apple follow enabled deployment
policy. An unavailable method is hidden; email remains usable if discovery fails.
No production flags or identity-provider credentials are changed by this patch.

WeChat requires a GoTrue-compatible broker advertised by the actual service.
Standard GoTrue must not be assumed to support it. The signed string parameter
`auth.wechat.provider` accepts `wechat` (default) or `custom:<provider-id>` only;
the exact provider identifier must also be returned as enabled by `/settings`.
Other provider names/URLs are rejected. The broker and its app registration must
be verified before enabling the WeChat flag.

## Service and callback setup

GoTrue handles the provider's own registered OAuth callback. Its post-auth
`redirect_to` allowlist must separately permit the relevant client callback:

| Client | Callback |
|---|---|
| Android / iOS / macOS | `openmuse-auth://callback/complete` |
| Windows / Linux | `http://127.0.0.1:43879/openmuse/oauth/callback` |
| Web | `<application-origin><base-href>auth-callback.html` |

The client appends a random `openmuse_state` query parameter to `redirect_to`.
Allowlisting must preserve it on success and error redirects without permitting
arbitrary callback hosts. Preserve the original callback's `code` and query nonce;
do not place access or refresh tokens in callback URLs. Web must serve both callback
files at the actual Flutter base href, without authentication or SPA fallback.
Callback HTML uses an external same-origin script, a restrictive CSP and no-referrer;
configure HTTP `Cache-Control: no-store` and `Referrer-Policy: no-referrer` as well.
The authentication popup needs its opener preserved (review the deployment's COOP
policy). Blocked/closed popups fail safely and allow another login method.

All clients use S256 PKCE with a cryptographic verifier kept only in memory. The
callback is exact scheme/host/port/path, nonce-bound, single-use and expires after
five minutes. An empty trailing fragment returned by iOS is accepted; nonempty
fragments, duplicate parameters, unexpected parameters, missing code
and replay are rejected. Web additionally validates message origin and source.
Cancellation, sign-out and disposal invalidate old responses; canceled results
cannot bootstrap, persist or publish a session. Temporary loopback listeners,
popup listeners/timers and native auth sessions are closed.

SMS uses GoTrue `/otp` with `phone`, `channel: sms`, `create_user: true`, followed by
`/verify` with `type: sms`, `phone`, `token`. Only +86 mobile numbers and six-digit
codes are accepted by this version. A code challenge expires locally after five
minutes; the server may enforce a shorter lifetime. Client resend cooldown is
60 seconds and survives changing the number within that controller. Server-side
rate limits, abuse checks, code lifetime and replay prevention remain authoritative.
No SMS reading permission is requested. Sending requires configured SMS credentials,
approved templates/signature and quota; none are bundled. Phone-only and contactless OAuth account
bootstrap compatibility must be verified against the deployment's actual cloud API.

## Dependencies and rollback

`flutter_web_auth_2 5.1.0` and its platform interface `5.0.0` are fixed (MIT).
Native Apple/Android use OS authorization; Windows/Linux explicitly use a loopback
listener and external system browser. The plugin's transitive desktop window
packages are still in the dependency closure, even though this adapter does not
invoke an embedded desktop webview: `desktop_webview_window 0.3.2` (Apache-2.0)
and `window_to_front 0.0.4` (MIT). Flutter incorporates package LICENSE notices;
verify those notices in final packages. `crypto 3.0.7` (BSD-3-Clause) supplies S256.
No third-party source or font was copied into the shipped application.

Rollback by disabling signed flags, then reverting the optional adapters/UI if
needed. Existing email session JSON remains readable; phone and the OAuth provider marker are optional fields. Downgrading to a pre-UX104 client cannot restore phone-only/contactless sessions; upgrade again or use an already linked supported method, and never invent an email for rollback.
Live provider callbacks, SMS delivery, physical-device behavior and signed release
packages are separate acceptance evidence. Unit/Widget and Chrome fixture results
must not be reported as live authentication success.
