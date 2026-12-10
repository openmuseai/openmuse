Repository Review now keeps Diff/code at the center, moves file actions into the header, and uses a collapsible Host-style file tree. The companion [Review plugin MR #2](https://github.com/openmuseai/muse-gitreview/pull/2) provides repository-first branch/MR/commit selection, remote Git trees, previous/next file navigation, font sizing, expandable unchanged context with top/bottom collapse markers, and inline comments entered from line numbers. The bottom review panel is removed.

This Client change supplies the scoped Home directory capability and native review integration. Web removes its duplicate title bar and keeps workspace actions in the sidebar. CI now composes pinned plugin sources, generates real WASM and runtime assets, uses canonical locked package sources, installs the missing HTML test dependency, waits for actual loopback media responses, and scopes Linux container Git trust. Internal Android/iOS builds use the existing 1.0.3 digest-checked Slides closure profile; the scanner, original notices and rejection tests remain intact.

Fixed candidate: **v1.0.3-review.3** (`bb59c8038be7ca3c1d8e5dd4e4f47303ddbea0a9`), Review plugin `6735bb1e99c332e174afaa453bcfac347d82af9e`. Previous candidate tags and failure receipts are retained. The [GitHub prerelease](https://github.com/openmuseai/openmuse/releases/tag/v1.0.3-review.3) contains verified packages, corresponding source, build instructions and SHA256SUMS.

| Fixed-commit release workflow | Actual status |
| --- | --- |
| Linux build | [success](https://github.com/openmuseai/openmuse/actions/runs/46107837035) |
| iOS build | [success](https://github.com/openmuseai/openmuse/actions/runs/46107787279) |
| Android build | [success](https://github.com/openmuseai/openmuse/actions/runs/46107787204) |
| Web build | [success](https://github.com/openmuseai/openmuse/actions/runs/46107787205) |
| Windows build | [failure](https://github.com/openmuseai/openmuse/actions/runs/46107787112) |
| macOS build | [failure](https://github.com/openmuseai/openmuse/actions/runs/46107787102) |

Validation: Review plugin 28 tests + typecheck; Web 5 widget and 10 Chrome adapter tests; source composition 6 tests; generated-asset boundary 7 tests; mobile closure 15 tests plus actual pinned Slides/tamper checks. The final Android and iOS runners each passed 123 tests; the Linux amd64 CN runner passed 113 tests with 4 existing optional external-fixture skips. Final platform runner results are linked above. Successful packages are checked against the candidate commit, hashes, region/base path, architecture, notices and package closure before distribution.

Real CN Web validation, after explicit consent authorization: login, same-account Desktop discovery/pairing, authorized workspace children, DSH loading and session persistence after refresh. The standalone Review UI uses the same fixed HTML bytes as Desktop and passed repository selection, remote branch/MR lists, full tree, navigation, font, folding and inline-comment checks. The current Repository Review loaded this exact MR head: 31 files read and marked viewed, decision pending; this is author self-review, not independent human approval.

Known limits: unpublished Desktop Word/PDF/Spreadsheet engine sources were deferred by the user, so macOS/Windows and Host-dependent checks remain blocked. The Web shell does not yet provide a generic MCP Apps entry to open Review: standalone UI verification and paired Web workspace verification are distinct; that direct end-to-end path is not claimed. US validates its `/app/` build and region entry, without authenticated pairing. Android is internally signed, and the iOS artifact is unsigned; previous physical Android acceptance belongs to its recorded acceptance APK, not the final CI package. No MR merge, production deployment or store submission is included.

Build instructions: [REVIEW-1.0.3.zh-CN.md](https://github.com/openmuseai/openmuse/blob/bb59c8038be7ca3c1d8e5dd4e4f47303ddbea0a9/docs/release/REVIEW-1.0.3.zh-CN.md).
