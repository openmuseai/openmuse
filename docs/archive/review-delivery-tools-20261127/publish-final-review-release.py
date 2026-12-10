import importlib.util,pathlib,json,subprocess,datetime
s=importlib.util.spec_from_file_location('g',str(pathlib.Path(__file__).with_name('release-github.py')));g=importlib.util.module_from_spec(s);s.loader.exec_module(g)
e=pathlib.Path('/Users/mac/src/openmuse-io/Muse-CI/docs/releases/draft-review-git-tree/evidence/web-release');f=json.loads((e/'frozen-version-final.json').read_text());sha=f['clientCommit'];assert json.loads((e/'source-account-value-check-final.json').read_text())['passed'];assert subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip()==sha;assert not subprocess.check_output(['git','status','--porcelain'],text=True).strip();mr=g.api('repos/openmuseai/openmuse/pulls/6');assert mr['head']['sha']==sha and not mr['merged']
ref=g.api('repos/openmuseai/openmuse/git/ref/tags/'+f['tag'])['object'];target=g.api('repos/openmuseai/openmuse/git/tags/'+ref['sha'])['object'] if ref['type']=='tag' else ref;assert target['sha']==sha
snap=json.loads((e/'github-final-ci-snapshot.json').read_text());required=['Web build','Linux build','Android build','iOS build']
for name in required:
 run=next(r for r in snap['runs'] if r['name']==name and r['head_branch']==f['tag']);fresh=g.api(f"repos/openmuseai/openmuse/actions/runs/{run['id']}");assert fresh['head_sha']==sha and fresh['conclusion']=='success',name
release=g.api('repos/openmuseai/openmuse/releases/461255797');assert release['draft'] and release['prerelease'] and release['tag_name']==f['tag'];expected=json.loads((e/'github-final-assets.json').read_text());actual={a['name']:a for a in release['assets']};assert set(actual)=={a['name'] for a in expected}
for a in expected:assert actual[a['name']]['digest']==a['digest'] and actual[a['name']]['size']==a['size']
assert len(expected)>=20 and 'SHA256SUMS.txt' in actual and 'VERIFICATION-preview3.json' in actual
body='''## Review usability preview

Fixed Client commit `'''+sha+'''` with Repository Review `'''+f['reviewPluginCommit']+'''`. [Client MR #6](https://github.com/openmuseai/openmuse/pull/6) and [Review MR #2](https://github.com/openmuseai/muse-gitreview/pull/2) remain open for human review. Previous preview tags and failure receipts are retained.

Review focuses on the full-width Diff and Git tree: repository-first branch/MR/commit selection, collapsible sidebar, previous/next file, font sizing, unchanged-context expansion with top/bottom collapse markers, and inline comments from line numbers. Web workspace actions now sit in the sidebar with a single title bar.

### Verified builds and downloads

- **Web cn and us:** full tested GitHub builds; source SHA, `/` and `/app/` base paths, CRC, hashes, three WASM modules and notices verified.
- **Linux amd64 and arm64, cn and us:** tested release packages; clean fixed source, ELF architecture, `.deb` control, dependency closure and hashes verified. Linux package version remains its actual `1.0.0`; this Review iteration is tagged 1.0.3.
- **Android arm64:** tested, internally signed APK; signature v2, 16 KiB ELF load alignment, native relay symbols and exact pinned plugin closure verified. This is not a store upload key.
- **iOS arm64:** tested unsigned `.app` ZIP; bundle identity, privacy manifests, architecture, native symbols and exact plugin closure verified. It is not installable on a phone or TestFlight without distribution signing.

CI generates real pinned WASM/runtime assets, uses strict canonical package locks and the missing HTML test dependency, waits for real loopback media responses, and applies the existing version-scoped mobile closure without disabling checks. See `VERIFICATION-preview3.json`, per-platform build info, and `SHA256SUMS.txt`. Corresponding source and original license/notice texts are included in the source archive; build guidance is in `BUILD-GUIDE-preview3.zh-CN.md`.

### Validation and retained limits

CN Web login, same-account Desktop discovery/pairing, authorized workspace children, DSH loading and session persistence passed after explicit consent authorization, through a fixed-region loopback QA gateway. Standalone Review UI browser checks use the same fixed HTML bytes as Desktop. US validates the region entry and build, without authenticated pairing.

**The Web shell still lacks a generic MCP Apps entry to open Review.** Standalone Review UI and paired Web workspace are separate validations; that direct end-to-end path is not claimed. **Desktop Word/PDF/Spreadsheet engine sources were deferred by the user**, so macOS/Windows and Host-dependent checks remain failed. This prerelease does not claim an all-platform green MR.

The current Repository Review loaded the exact Client MR head: 31 files read and marked viewed, decision pending. This is author self-review, not independent human approval. Previous physical Android acceptance applies to its recorded acceptance APK; the final CI APK has not been newly installed on a physical phone. No MR merge, production Web deployment or store submission was performed.
'''
r=g.api('repos/openmuseai/openmuse/releases/461255797',{'body':body,'draft':False,'prerelease':True,'make_latest':'false'},method='PATCH');assert not r['draft'] and r['tag_name']==f['tag'] and r['prerelease'];(e/'github-final-assets-draft.json').write_text((e/'github-final-assets.json').read_text());(e/'github-final-assets.json').write_text(json.dumps([{k:a[k] for k in ['id','name','size','digest','browser_download_url']} for a in r['assets']],indent=2));(e/'github-release-published.json').write_text(json.dumps(r,indent=2));(e/'github-release-draft.json').write_text(json.dumps(r,indent=2));print('Published GitHub prerelease',r['html_url'],len(r['assets']),'assets')
