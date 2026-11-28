# claude-extension-vivaldi-fix

Make the official **Claude for Chrome** extension work in **Vivaldi**: the side panel renders and chats, and Claude's browser tools (from Claude Desktop / Claude Code) can drive Vivaldi tabs.

> [!NOTE]
> This is a community patch, not affiliated with Anthropic or Vivaldi. It modifies a local copy of the extension on your own machine — no Anthropic code is redistributed by this repository.

Tested with Claude extension **1.0.109** on macOS. The code patches target that version's minified code; see [When the extension updates](#when-the-extension-updates).

## The problem

Installing the [Claude for Chrome](https://chromewebstore.google.com/detail/claude/fcoeoabgfenejglbffodgkkbkcdhcgfn) extension in Vivaldi looks fine — it appears in the extensions list, the toolbar icon renders — but it doesn't work:

1. Clicking the icon opens a **blank / `about:blank` side panel**.
2. Once that's fixed, the panel shows **"Claude isn't available on this page"**, or **"Can't reach Claude in Chrome"**.
3. Browser tools fail with **"Tab … is not in Claude's tab group for this session"**.

## Root causes

### 1. Blank panel: dynamic side-panel path

The extension's `manifest.json` declares the `sidePanel` permission but does **not** declare a static `side_panel.default_path`. Instead, the service worker sets the panel path at runtime via `chrome.sidePanel.setOptions({ path: "sidepanel.html" })`.

Vivaldi does **not** honor dynamic `setOptions()` calls — it only uses the static path in the manifest — so the panel opens empty. This is a known Vivaldi bug, tracked internally as **VB-120826** and discussed in:

- [Bug Report: Claude Extension for Chrome not working in Vivaldi Browser](https://forum.vivaldi.net/topic/111283/bug-report-claude-extension-for-chrome-not-working-in-vivaldi-browser)
- [chrome.sidePanel.setOptions is not effective in Vivaldi](https://forum.vivaldi.net/topic/109300/chrome.sidepanel.setoptions-is-not-effective-in-vivaldi.)
- [Extensions open a blank sidePanel when declaring the sidePanel permission](https://forum.vivaldi.net/topic/114345/extensions-open-a-blank-sidepanel-when-declaring-the-sidepanel-permission)

### 2. "Isn't available" / "Can't reach": Vivaldi's panel is a tab

In Chrome, a side-panel page has no tab: `chrome.tabs.getCurrent()` returns `undefined`, and messages it sends have no `sender.tab`. The extension relies on that to tell its side panel apart from the same page opened in an ordinary tab.

Vivaldi hosts the side panel as a tab (`getCurrent()` returns one, with URL `chrome-extension://…/sidepanel.html`). So:

- the side-panel page refuses to start ("Claude isn't available on this page");
- the service worker rejects the panel's connection, so claude.ai inside the panel gets no answer ("Can't reach Claude in Chrome");
- claude.ai inside the panel isn't given the account and panel features.

### 3. Browser tools refused: Vivaldi drops tab groups

The extension keeps each browser-tools session in a Chrome tab group, and every tool call checks that its target tab is in that group — that is what stops the agent touching your other tabs. Vivaldi accepts `chrome.tabs.group()` but doesn't keep the group: right afterwards the tab's `groupId` is `-1` and `chrome.tabGroups.get()` says `No group with id`. So every tool call is refused.

## The fix

The install script makes a patched copy of your installed extension:

1. **`manifest.json`**: adds a static `side_panel.default_path`, removes `update_url`, renames it to "Claude (Vivaldi-patched)". The `"key"` field is preserved, so the extension keeps its original ID (`fcoeoabgfenejglbffodgkkbkcdhcgfn`) and the existing native-messaging registration for Claude Desktop still matches.
2. **Side-panel detection** (four one-line edits in the extension's JavaScript): wherever "no tab" means "side panel", also accept a tab showing this extension's own `sidepanel.html`. Pages loaded inside a frame are still refused, and an ordinary claude.ai tab is still treated as "not the side panel".
3. **Tab-group shim** ([`patches/vivaldi-tabgroups-shim.js`](patches/vivaldi-tabgroups-shim.js), loaded before the extension's own code): replaces `chrome.tabs.group/ungroup`, `chrome.tabGroups.get/query/update/move`, and the `groupId` reported by `chrome.tabs.get/query/onUpdated` with the extension's own record of group membership. A tab is only in a group if the extension put it there, exactly as in Chrome, so the per-tool confinement check works unchanged. The service worker owns the records (kept in `chrome.storage.session`); the side panel and options pages forward their calls to it.

Each code patch must match exactly once, or the script stops with an error instead of patching blindly.

## Install

### Windows (PowerShell)

```powershell
git clone https://github.com/bigbrojake/claude-extension-vivaldi-fix.git
cd claude-extension-vivaldi-fix
.\scripts\install.ps1            # or: .\scripts\install.ps1 -Destination C:\path -Force
```

Copies to `%LOCALAPPDATA%\claude-extension-vivaldi-patched` by default.

### macOS / Linux

Requires `jq` and `perl`. Works with the bash 3.2 that ships with macOS. Tested on macOS; untested on Linux — please open an issue with your output if you run it there.

```bash
git clone https://github.com/bigbrojake/claude-extension-vivaldi-fix.git
cd claude-extension-vivaldi-fix
./scripts/install.sh             # or: ./scripts/install.sh --force /path/to/folder
```

Copies to `~/claude-extension-vivaldi-patched` by default.

### What the scripts do

1. Find the newest installed Claude extension across your Vivaldi profiles
2. Copy it to the destination folder, without the `_metadata` signature folder
3. Apply the manifest patch, the side-panel patches and the tab-group shim
4. Check whether the native-messaging host for Claude Desktop is registered for Vivaldi (warn if missing)
5. Print the manual steps below

### Manual steps in Vivaldi (all platforms)

These can't be scripted — they're browser UI actions you need to do yourself.

1. Open `vivaldi://extensions`
2. **Disable** (do not remove) the existing **Claude** extension installed from the Chrome Web Store
3. Toggle **Developer mode** ON (top-right)
4. Click **Load unpacked** and select the patched folder (the install script prints the exact path)
5. Pin the new **Claude (Vivaldi-patched)** icon to the toolbar
6. Click it → the side panel should now render the Claude UI
7. Sign in and pair with Claude Desktop as prompted

After re-running the script into the same folder, click the **reload** icon on Claude (Vivaldi-patched) in `vivaldi://extensions`.

## When the extension updates

The patched copy doesn't auto-update (`update_url` is removed), and the code patches match the minified code of a specific extension version.

- Loading the unpacked copy can remove the Web Store copy's files from your profile (the patched copy shares its ID). The script then reports "not found in any Vivaldi profile". To patch a newer version, reinstall Claude from the Chrome Web Store, then run the script again.
- If a newer version changed the patched code, the script stops with `Patch '…': expected … found …` and names the extension version. Please open an issue with that output.

## Verification

You'll see the normal Claude login / chat UI in Vivaldi's side panel. Two harmless CSP warnings may appear in the extension's error log — these occur in Chrome too and do not block functionality:

- `Executing inline script violates ... Content Security Policy` on `sidepanel.html:8` — the extension's dark-mode-preference inline script. Skipping it means no auto-detect of system dark mode on first paint.
- `Loading the script 'https://cdn.segment.com/...'` — analytics script blocked by the extension's own CSP.

`net::ERR_BLOCKED_BY_CLIENT` errors for `browser-intake-…datadoghq.com` are Vivaldi's tracker blocker stopping analytics requests; they're harmless.

To check browser tools, ask Claude Desktop or Claude Code to open a page in Vivaldi. It should open a new window, navigate and read the page.

## Known limitations

- **Tab groups aren't visible.** Vivaldi doesn't show the yellow "Claude (MCP)" group, so the tab bar doesn't mark which tabs the agent controls. The confinement itself still applies, and the extension's on-page indicator still shows while the agent is working.
- **Untested features.** Only the side-panel chat and browser tools have been tested. Other features that check for "no tab" may still fail in Vivaldi — for example, voice input in the side panel uses the same kind of check and isn't patched.

## Troubleshooting

### The patched extension won't load — "duplicate extension ID" error
The Chrome Web Store copy is still enabled. Both copies share the same ID (pinned by the `"key"` field). Disable the CWS copy at `vivaldi://extensions` before loading the unpacked version.

### Panel still blank, or "isn't available on this page"
- Make sure you reloaded the extension after running the script.
- Go to `vivaldi://extensions` → Claude (Vivaldi-patched) → **service worker** → Console, and right-click the panel → **Inspect** for the panel's own console.
- Any red errors from `assets/sidepanel-*.js` or `assets/service-worker.ts-*.js` are the real culprit. Open an issue with the output.

### Browser tools say "Tab … is not in Claude's tab group"
Check the shim is loaded. In the **service worker** console:

```js
console.log(globalThis.__vivaldiTabGroupShim, chrome.tabs.group.toString().slice(0, 30))
```

It should print `true` and a function that isn't `[native code]`. If not, re-run the install script and reload the extension.

### Claude Desktop doesn't see the extension
The native-messaging host is registered separately from the extension. On Windows, check:

```powershell
reg query "HKCU\Software\Vivaldi\NativeMessagingHosts\com.anthropic.claude_browser_extension"
```

It should return a path to `com.anthropic.claude_browser_extension.json` under your Claude Desktop install. If missing on macOS/Linux, see the [stolot0mt0m/claude-chromium-native-messaging](https://github.com/stolot0mt0m/claude-chromium-native-messaging) project, which automates native-host manifest creation for alternative Chromium browsers.

### MCP `switch_browser` tool says "no other browsers available"
Only one browser extension is paired at a time. Fully quit Chrome (close all windows), open the Claude panel in Vivaldi, and if needed restart Claude Desktop to force a re-scan.

## Relationship to Anthropic

This project is not affiliated with Anthropic. No Anthropic code is distributed by this repository — only scripts that patch a copy of the extension that the user has already installed from the Chrome Web Store, plus this project's own tab-group shim. The original extension is not altered; the script produces a separate unpacked copy.

If Anthropic ships a release that works in Vivaldi (or Vivaldi fixes `chrome.sidePanel.setOptions`, hosts side panels without a tab, and keeps extension-created tab groups), this repo becomes unnecessary — please open an issue so we can add a notice.

## Credits

- [stolot0mt0m/claude-chromium-native-messaging](https://github.com/stolot0mt0m/claude-chromium-native-messaging) — related project that handles the native-messaging side for non-Chrome Chromium browsers
- Vivaldi community threads linked above for diagnosis context

## License

[MIT](LICENSE)
