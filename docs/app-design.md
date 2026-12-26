# Ossover.app: design and build plan

Status: proposal, 2026-12-02. Nothing in this file is built yet. Numbers that were not measured are "pending".

This file describes the macOS app that sits on top of `OssoverKit`. It covers the product, the store paths
(Steam, Epic, own files), "Report a Problem", packaging, what code to reuse, the build plan and the open questions.

## 0. Sources and tags

| Prefix | Source | Commit or date |
|---|---|---|
| `ossover:` | this repository | working tree, 2026-12-02 |
| `landscape:` | `local/research/2026-12-02-landscape.md` (local, not exported) | 2026-12-02 |
| `highball:` | github.com/gauthierpiarrette/highball, GPL-3.0 | 825ced5 |
| `highball-db:` | github.com/gauthierpiarrette/highball-db, CC0-1.0 (+ MIT, ODbL parts) | e0a3b34 |
| `NotProton:` | github.com/NotProtonNot/NotProton, GPL-3.0 | cf90996 |
| `Bridgeplay:` | github.com/raymondchins/Bridgeplay, GPL-3.0 | 1a48045 |
| `legendary:` | github.com/legendary-gl/legendary, GPL-3.0-or-later | 170964e (master; one commit after the 0.21.1 tag 42f6bde, `uv.lock` only, `gh api …/compare`) |
| `heroic:` | github.com/Heroic-Games-Launcher/HeroicGamesLauncher, GPL-3.0-only (heroic:package.json:11) | d7a54b9 |

Citations use the form `repo:path:line`. Tags: **[observed]** means read in the cited file or command output.
**[inferred]** means reasoning from cited facts. **[unknown]** means not established. The reference clones were
read only. None of their code was run.

## 1. Product

### 1.1 Position

- highball already ships the same shape: SwiftUI app, notarized dmg, cask, Steam client in a bottle, Epic through
  Legendary, GOG, CC0 recipes and a report button (landscape:453). [observed]
- What ossover has that highball does not have: an engine built from CodeWeavers' CrossOver 26.3 LGPL sources (build
  in progress), an evidence ledger for every behaviour, and a frame-time benchmark harness (ossover:README.md). [observed]
- The performance claim is pending. The app cannot make ossover faster. The engine and the renderer do that. [inferred]
- So the app must show measured data where it exists: the game page shows the latest `result.json` of `ossover bench`
  for that bottle and program. It never shows an fps figure that `bench` did not write. [design rule]

### 1.2 Shape

- `Ossover.app`: SwiftUI, macOS 15+, Apple Silicon only, a new executable target over `OssoverKit`.
- The app calls `OssoverKit` in process. It does not shell out to the `ossover` CLI. The CLI ships inside the bundle
  for terminal users and for the cask `binary` stanza.
- App state is one `@Observable @MainActor` class, as in highball (highball:Sources/HighballApp/AppState.swift:24).
  Keep it small: highball's is 6,054 lines with 273 Kit references, so it is not liftable as a unit. [observed]
- Long tasks (install, download, prefix boot) show in a bottom activity strip, not in modal sheets
  (highball:Sources/HighballApp/HighballApp.swift:222). [observed]
- Data stays plain files under `$OSSOVER_HOME`. A new `library.json` holds only UI state: hidden, last played, cover
  overrides, per-game launch arguments. Bottle settings stay in `bottle.json`.

### 1.3 Screens

| Screen | Content | Main Kit calls |
|---|---|---|
| **Library** | One grid with filter chips: All, Steam, Epic, My Games, Installed. Search. Tile = cover, title, source badge, Play or Install button. | `BottleStore.list`, `AppManifestACF`, Legendary JSON, `library.json` |
| **Game detail** | Play / Stop / Install. Settings: renderer (DXMT, DXVK, D3DMetal when imported, WineD3D), sync (msync, esync, none), Metal HUD on/off, launch arguments. Logs: list of `logs/*.log`, "Show in Finder", live tail while running. Latest bench result if present. "Report a Problem". | `BottleStore.save`, `WineRunner`, `WineServer.shutdown`, `RendererSelection` |
| **Add Game** | Cards: Steam, Epic, "A Windows program or disc image I have" (exe, msi, iso, folder). Window-wide drop of the same file types. | see §4 |
| **Settings** | Engines (install, verify, remove, default), Renderers (GPTK import with licence sheet), Storage location, Updates (Sparkle channel), Troubleshooting (doctor output, open logs folder). | `EngineStore`, `RendererStore`, `LicenceRecord`, doctor checks |
| **Report a Problem** | Review sheet with the redacted text, then "Open GitHub issue" or "Copy". See §5. | new `ReportBundle` |
| **First run** | Rosetta check and install prompt, default engine download (481 MB, pinned), optional GPTK import. | doctor checks, `EngineStore.install` |

### 1.4 Bottle policy

| Source | Bottle | Why |
|---|---|---|
| My Games (exe, ISO, folder) | One bottle per game, cloned from an initialised template bottle with `BottleClone` (APFS clonefile) | Per-game sync and Windows version. One `WINEMSYNC` value per prefix lifetime (ossover:AGENTS.md §4) |
| Epic | One bottle per game, same template clone | ossover starts the game itself, so per-game env works |
| Steam (client in bottle) | One shared `steam` bottle for the client and all its games | The game must run under the Steam client's wineserver |

Steam caveat: the Steam client starts the game, so the game inherits the client's environment. A per-game renderer
or sync therefore needs a Steam client restart with that game's environment. highball does this in
`restartSteamIfMismatched` (highball:Sources/HighballApp/AppState.swift:3349-3410). [observed] Strategy B (DLLs
copied into `system32`) makes the renderer bottle-wide in any case. [inferred from ossover:README.md "Renderer overlays"]

### 1.5 Kit changes the app needs first

- `BottleSession` (open bottle, resolve engine, resolve renderer, materialise, launch) lives in the CLI target
  (ossover:Sources/ossover/WineAdapters.swift:53). [observed] Move it into `OssoverKit` so the app and the CLI share
  one launch path.
- Manifests and recipes are found through `RepoRoot`, which looks for a repository checkout or `$OSSOVER_REPO`
  (ossover:Sources/ossover/RepoRoot.swift:10-58). [observed] Add the app bundle's `Contents/Resources` as the first
  candidate and move the locator into `OssoverKit`.
- The launch log header writes the full command line (ossover:Sources/OssoverKit/Wine/WineRunner.swift:100-111).
  [observed] Epic launch arguments carry a game token (`-AUTH_PASSWORD=`, legendary:legendary/core.py:899-912).
  [observed] The header must redact secret arguments before Epic ships.

## 2. Steam

### 2.1 Three routes

| Criterion | (a) Steam Play hook in Mac Steam (NotProton, Bridgeplay) | (b) Windows Steam client in a bottle (CrossOver, highball) | (c) steamcmd depot fetch (ossover today) |
|---|---|---|---|
| UX | Best. Native Mac Steam library, the user's existing Mac Steam sign-in, Install and Play buttons, per-game settings in Steam's own Properties (Bridgeplay:README.md:74, 127). [observed] Requirements: NotProton needs CrossOver 26.3 or CrossOver Preview (NotProton:README.md:8-9). Bridgeplay needs macOS 26 or later (Bridgeplay:README.md:93). ossover targets macOS 15. [observed] | Good. The app shows the library and sends `steam://install/<appid>` and `-applaunch <appid>` (highball:Sources/HighballApp/AppState.swift:981-1013, 3349-3410). A second, Windows Steam window exists. The Mac Steam sign-in is not reused: the user signs in again in the Windows client (highball-db:recipes/launchers/steam.json:61). [observed] Whether the same account can stay signed in to Mac Steam and the bottle's Steam at the same time is [unknown]. First Steam start under Rosetta is slow: highball says 15-25 min (highball-db:recipes/launchers/steam.json:40, landscape:345). [observed claim] | Poor for a GUI. No owned-library view. steamcmd asks for the password in a terminal (ossover:README.md "Get started"). [observed] |
| Steamworks DRM, `SteamAPI_Init` | Works through lsteamclient to the running Mac Steam client (NotProton:lsteamclient/unixlib.cpp:807-845). [observed code, IPC inferred] VAC titles start in Insecure Mode with no matchmaking (NotProton:README.md:21). [observed claim] | Works. The real Steam client runs in the same prefix. [observed in CrossOver, landscape:281-283] VAC under this route is [unknown]. | Fails or loses features for games that call `SteamAPI_Init` or `RestartAppIfNecessary` (landscape:269). Works for Witcher 3 4.04. [observed] |
| Fragility on Steam updates | High. Per-Steam-build AOB signature database, minified-JS web patch, Steam.app replaced by the bootstrapper (NotProton:dylib/core/loader.c:59-108, Bridgeplay:app/Sources/BridgeplayApp/Model/SteamPatchKeeper.swift:3-70). Bridgeplay needs an hourly canary CI and a signed pause list. [observed] | Medium. CEF black window, steamwebhelper hangs, self-updates, a networking assert (landscape:252-258). Login hang under msync in highball's recipe (highball-db:recipes/launchers/steam.json:53-57). A new client quits once after its first self-update, an upstream Steam regression (highball-db:recipes/launchers/steam.json:58-62). [observed] | Low. No client UI. Valve can still change steamcmd. |
| Change to `/Applications/Steam.app` | Yes. Injects a dylib through `LSEnvironment`, re-signs ad hoc, removes Valve's hardened runtime, resets TCC (NotProton:app/Sources/NotProtonApp/Model/SteamInstaller.swift:169-172, 337-431). Bridgeplay says it "may go against" the Steam Subscriber Agreement (Bridgeplay:README.md:117-132). [observed] | None. | None. |
| Licence | Code GPL-3.0: usable. lsteamclient is under the Steamworks SDK licence, which is not GPL-compatible (NotProton:LICENSE.lsteamclient:33-41). [observed, inferred] | Code from highball GPL-3.0: usable. The Steam client is Valve's. The user installs it. | Clean. steamcmd is Valve's and the user installs it. |
| Conflicts with ossover rules | Sets `DYLD_INSERT_LIBRARIES` and adds `allow-dyld-environment-variables` to Wine loaders (NotProton:dylib/feats/compat_run.sh:3600-3684, NotProton:app/Sources/NotProtonApp/Model/RunnerPatcher.swift:9-18). ossover forbids both (ossover:AGENTS.md §4). [observed] | `recipes/steam.json` sync choice conflicts with highball's evidence. Decisions 21 and 36 want msync (ossover:docs/rea/decisions.md:169, 248). [observed] | None. |

A fourth route (d) exists only as an idea. Mac Steam runs natively and signed in. ossover fetches Windows depots with
steamcmd. The game runs with lsteamclient pointed at Mac Steam's `steamclient.dylib`. It needs no change to
Steam.app. Whether Mac Steam accepts a Windows-only appid that it did not install is [unknown]. lsteamclient's licence
blocks shipping it inside GPL source. The frankea bootstrap engine already contains an `lsteamclient.so` of unknown
provenance and licence. [observed strings, unknown origin]

### 2.2 Recommendation

- **Default: (b), the Windows Steam client in a dedicated `steam` bottle, driven by the app.** It is the only route
  that gives Steamworks DRM without patching Steam.app. It matches CrossOver's own Steam path, and the own engine is
  built from CrossOver's Wine sources. Its Steam fixes therefore may carry over [inferred, not tested]. The library,
  install and launch code exists in highball under GPL-3.0.
- **Fallback: (c), steamcmd depot fetch, per game.** Use it for DRM-free titles and for pinned old versions (Witcher 3
  4.04 `next-gen`). The app opens Terminal.app with the `ossover steam fetch` command. steamcmd then asks for the
  password there, so the app never sees it (ossover:AGENTS.md §4 "No passwords, ever").
- **Not now: (a).** Bridgeplay already does it for free. The upkeep is a per-Steam-build signature database and a
  canary CI. It breaks two ossover rules. If Mac Steam integration is wanted later, propose an ossover engine
  adapter to Bridgeplay instead of forking their dylib. Do not target NotProton: it says that support for
  alternatives to CrossOver "is not planned" (NotProton:README.md:13). [observed] Whether Bridgeplay accepts an
  adapter is [unknown].
- **Research spike later: (d).** Gate it on a licence decision about lsteamclient.

### 2.3 Steam flow (route b)

1. Get Steam. The README promises that ossover never downloads the Steam client (ossover:README.md "Security"). So
   the app opens Valve's download page, and the user picks the saved `SteamSetup.exe`. The app then runs it in the
   `steam` bottle with `recipes/steam.json`. (Open question Q3.)
2. First start. The app shows "Steam is updating" in the activity strip and waits for the login window.
3. Library. Installed games come from `steamapps/appmanifest_*.acf` in the bottle (ossover:Sources/OssoverKit/Steam/AppManifestACF.swift).
   Owned games come from the binary `appinfo.vdf` plus `appcache/librarycache` folder names
   (highball:Sources/HighballKit/SteamOwnedLibrary.swift:33-60, 114-171, NotProton:helpers/appinfo.swift:198, 283-306).
   No Web API key is needed. [observed]
4. Install. `wine steam.exe steam://install/<appid>` to the running client. Steam's own dialog does the rest.
5. Play. `steam.exe -silent -applaunch <appid> <args>`. The app finds the game process by the `ps` marker
   `steamapps/common/<installdir>/` (highball:Sources/HighballKit/Sessions.swift:58-63). [observed]
6. Art. `cdn.akamai.steamstatic.com/steam/apps/<appid>/library_600x900.jpg`, local `librarycache` first
   (highball:Sources/HighballKit/SteamLibrary.swift:58-59). [observed]

## 3. Epic (Legendary)

### 3.1 Binary

- Legendary 0.21.1 is GPL-3.0-or-later (legendary:pyproject.toml:19). The release has a `legendary_macOS_arm64`
  asset (gh release view, 2026-12-02). [observed]
- Run it as a subprocess. It is a separate program, so the app and Legendary are an aggregate. [inferred]
- Recommended: download it on first "Connect Epic", pinned by URL + SHA-256 + size in a new `tools/legendary.json`
  manifest, into `$OSSOVER_HOME/tools/legendary/`. This is highball's method (highball:Sources/HighballKit/EpicStore.swift:12-37).
  [observed] Reason: a PyInstaller binary inside a hardened-runtime, notarized bundle is [unknown] territory. A pinned
  download also keeps Legendary updates out of the app release cycle. Bundle it later only if a notarization test passes.
  A bundled binary makes ossover a distributor of it: the release must then also offer that binary's Corresponding
  Source (GPL-3.0 §6). The pinned download from Legendary's own release does not. [inferred from the licence text]
- `LEGENDARY_CONFIG_PATH=$OSSOVER_HOME/legendary` (legendary:legendary/lfs/lgndry.py:26-27). [observed] Folder mode
  0700 is ossover's rule, not Legendary's. [design rule]
- Only one Legendary install, import or move can run at a time (legendary:legendary/cli.py:844-848). The app queues
  installs. [observed]

### 3.2 Sign-in

1. The app opens a sheet with a `WKWebView`.
   - Data store: `WKWebsiteDataStore.nonPersistent()`, so Epic cookies never reach the disk.
   - `customUserAgent`: `Mozilla/5.0 (Windows NT 10.0; Win64; x64) EpicGamesLauncher` (heroic:src/frontend/screens/WebView/index.tsx:182).
   - Start URL: `https://www.epicgames.com/id/login?responseType=code` (heroic:src/frontend/screens/WebView/index.tsx:100).
2. In `decidePolicyFor navigationAction`, the app cancels a navigation to host `localhost` and reads the `code` query
   item. This is what Heroic does in Electron (heroic:src/frontend/screens/WebView/index.tsx:378-389). [observed in
   Heroic, the WKWebView port is inferred]
3. The app runs `legendary auth --code <code>`. A failure shows as stderr that contains `ERROR: Logging in`
   (heroic:src/backend/storeManagers/legendary/user.ts:15-53). [observed]
4. Fallback: a "Paste code" field. The user opens `https://legendary.gl/epiclogin` in the browser and pastes the
   `authorizationCode` (legendary:legendary/cli.py:166-193). [observed]
5. Sign out: `legendary auth --delete`, then the app deletes the web view data.

The macOS Legendary binary has no built-in web view (legendary:.github/workflows/build-base.yml:34-36). So the app must
get the code itself. [observed]

### 3.3 Install and launch

| Step | Command | Note |
|---|---|---|
| Owned | `legendary list --platform Windows --json` | `keyImages` DieselGameBoxTall for the tile (highball:Sources/HighballKit/EpicStore.swift:116-160) |
| Installed | `legendary list-installed --json` | fields in legendary:legendary/models/game.py:215-240 |
| Size before install | `legendary info <app> --json --platform Windows` | download and disk size for the confirm sheet |
| Install | `legendary -y install <app> --platform Windows --base-path <prefix>/drive_c/Games --skip-sdl` | progress from stderr lines `= Progress: N%` (legendary:legendary/downloader/mp/manager.py:766) |
| Launch | `legendary launch <app> --json --skip-version-check` | returns exe, parameters, env. ossover starts Wine itself through `WineRunner` (highball:Sources/HighballKit/EpicStore.swift:444-470) |
| Uninstall | `legendary -y uninstall <app>` | then offer to delete the bottle |

### 3.4 Token rules

- The authorization code is single use. It is on the `auth` command line for about one process lifetime. [inferred]
  Heroic and highball do the same.
- The refresh token stays in Legendary's `user.json` in the 0700 folder. The app never reads it.
- The launch JSON carries a game token in `-AUTH_PASSWORD=` and other EGL arguments (legendary:legendary/core.py:899-944).
  [observed] The app builds a `Program` in memory for that launch only and never saves it to `bottle.json`.
- The log header and every report redact these argument prefixes: `-AUTH_PASSWORD=`, `-epicusername=`, `-epicuserid=`,
  `-epicovt=`, `-ticket=`, `-token=`, `-password=` (highball:Sources/HighballKit/WineRunner.swift:120-133). [observed]
  The match is case-insensitive and the value becomes `[redacted]`, as in highball. A golden test proves it.
- Legendary contacts `api.legendary.gl/v1/version.json` at login and update checks. That response can change the EGL
  client id and UA (legendary:legendary/api/lgd.py:12-24, legendary:legendary/api/egs.py:67-81). [observed] Keep this
  on, because it keeps login working when Epic changes the client. Say so in the privacy note.

## 4. Own files: exe, ISO, folder

| Input | Flow |
|---|---|
| Installer `.exe` / `.msi` | 1. Clone the template bottle to a new bottle named after the file. 2. Run the installer with `launchMode: .start`, because installers often re-exec. 3. Wait for the bottle's wineserver to exit. 4. Diff the `.exe` files and Start Menu `.lnk` files under `drive_c` before and after. 5. The user picks the main exe. 6. Save a `Program`. |
| Disc image `.iso` | 1. `hdiutil attach -readonly -nobrowse -plist <iso>` and read the mount point (highball:Sources/HighballApp/AppState.swift:1147-1180; highball uses `-readonly -plist` only, line 1153, `-nobrowse` is ossover's addition). 2. List `setup.exe`, `autorun.inf` targets and other `.exe` files at the root. 3. Run the chosen installer as above. 4. Keep the image attached until the installer exits, because disc 2 prompts and copy protection checks may read it [inferred]. 5. `hdiutil detach`. |
| Game `.exe` that needs no install | Clone the template bottle. Save a `Program` whose `exe` is the `Z:\` path of the file. Nothing is copied. `Z:` maps to the Unix root (ossover:Sources/OssoverKit/Util/WindowsPath.swift:8, 49). [observed] |
| Installed folder | The user picks the folder, then the exe in it. Same as above. A folder on an external volume works while it is mounted. |

- Tile art: the exe icon from PE resources (highball:Sources/HighballKit/PEIcon.swift:1-20), then a letter placeholder. [observed]
- Finder "Open With Ossover" for `.exe`, `.msi`, `.iso`: document types in `Info.plist`, as in highball
  (highball:Sources/HighballApp/HighballApp.swift:120-130). [observed]
- A recipe can still apply to an own-file game (`ossover recipe apply`). The Add Game sheet offers matching recipes by
  exe name. [inferred, small]

## 5. Report a Problem

### 5.1 Flow

1. Entry points: the Help menu, the game page, and the "It did not run" answer after a session ends.
2. The app builds a local report folder `~/Library/Logs/Ossover/report-<timestamp>/` with:
   - `summary.txt`: app version, engine id, renderer, sync, Windows version, macOS version, chip, RAM, recipe ids.
   - `digest.txt`: the game's newest log, reduced the highball way: launch header, first backend marker lines,
     de-duplicated errors, last 40 lines, 8,000-character budget (highball:Sources/HighballKit/Paths.swift:352-445). [observed]
   - `full.log`: 1 MiB head plus 256 KiB tail of the same log (highball:Sources/HighballKit/Paths.swift:264-265, 325-338). [observed]
   - All three are redacted (§5.2) before they are written.
3. A review sheet shows the exact text of `summary.txt` and `digest.txt`. The user can edit it.
4. "Open GitHub issue" builds `https://github.com/hemkum/ossover/issues/new?template=bug_report.yml&...`. The query
   fills the existing form ids: `what-happened`, `version`, `engine`, `macos`, `chip`, `output`
   (ossover:.github/ISSUE_TEMPLATE/bug_report.yml:12-66). [observed] The URL budget is 5,000 characters, shrunk from
   the middle (highball:Sources/HighballKit/Paths.swift:259, 540-546). [observed] The user posts with their own
   GitHub account. Bridgeplay does the same in 34 lines (Bridgeplay:app/Sources/BridgeplayUI/GitHubIssue.swift:1-34). [observed]
5. "Show full log in Finder" lets the user drag `full.log` into the issue.
6. "Copy" puts the same text on the clipboard for people who do not use GitHub.

No gist: a gist needs a GitHub token in the app. No server: ossover has none, and Bridgeplay's relay needs a hosted
endpoint and a GitHub App key (Bridgeplay:docs/RELEASING.md:402-425). [observed]

### 5.2 Privacy rules

- Nothing leaves the Mac until the user presses a button in the review sheet.
- Redaction runs on every file in the report folder. Rules, from Bridgeplay (Bridgeplay:app/Sources/BridgeplayApp/Model/GameReport.swift:153-176),
  highball (highball:Sources/HighballKit/WineRunner.swift:120-133, highball:Sources/HighballKit/GOGStore.swift:253-266)
  and the ossover export gate (ossover:docs/release-checklist.md:46-47): [observed]
  - home path → `~`. Any other `/Users/<name>` → `/Users/<user>`.
  - Mac user name and computer names (ComputerName, LocalHostName) as words → `<user>`, `<computer>`.
  - Wine user folders `C:\users\<name>` → `C:\users\<user>`.
  - SteamID64 `7656119…`, `[U:1:n]`, `userdata/<id>`, `SteamUser=` lines.
  - Email addresses, `/Volumes/<name>`.
  - Secret launch arguments (§3.4) and OAuth fields: `access_token`, `refresh_token`, `id_token`, `session_id`,
    `code=`, `--code`, `Bearer`.
  - Lines clipped to 300 characters.
- IP addresses are not in Bridgeplay's list. Add an IPv4/IPv6 rule. [inferred gap]
- The report never includes `bottle.json` env values that are not on the logged-key list
  (ossover:Sources/OssoverKit/Wine/WineRunner.swift:95-97), Legendary's folder, or Steam's `config/` folder.
- Each rule has a golden test with a synthetic log. The tests use `/Users/x`, as the fixtures do today.

### 5.3 Later, opt in only

- A compatibility report ("It played fine / Had problems") prefilled into
  `ossover:.github/ISSUE_TEMPLATE/compatibility_report.yml`, after highball's PlayReport
  (highball:Sources/HighballKit/PlayReport.swift:31-84). [observed]
- Statistics: keep a local `funnel.jsonl` and send it only as a public issue that the user reads first
  (highball:Sources/HighballKit/FunnelLog.swift:1-30). [observed] No crash reporter that is on by default.

## 6. Packaging

| Item | Plan | Source |
|---|---|---|
| Build | SwiftPM: a new `OssoverApp` executable target plus `scripts/release/make-app.sh` that assembles `Ossover.app`. No Xcode project. | highball:Scripts/make-app.sh:1-288 [observed] |
| Bundle resources | `engines/*.json`, `renderers/*.json`, `recipes/*.json`, `scripts/vendor/winetricks`, the `ossover` CLI. The 481 MB engine is a pinned download at first run, not in the bundle. | ossover:README.md [observed] |
| Licence texts in the bundle | `Contents/Resources/Licenses/`: ossover `LICENSE` (GPL-3.0 §4 and §6 need a copy with the binary), `NOTICE.md`, Sparkle's `LICENSE` (its bsdiff and SUSignatureVerifier parts are BSD-2-Clause, which needs the notice in binary distributions), and the LGPL-2.1 text for the bundled `winetricks` (LGPL-2.1 §1). The repository has only `LICENSES/CC0-1.0.txt` today, so the LGPL-2.1 text must be added. The release notes link the tagged source (GPL-3.0 §6(d)) and Sparkle's source at the pinned tag. | ossover:LICENSES/, Bridgeplay:LICENSE.sparkle:27-134, Bridgeplay:NOTICE:32-34 [observed] |
| Signing order | nested tools → Sparkle XPC services → Sparkle.framework → CLI → app, all with `--options runtime --timestamp` | highball:Scripts/make-app.sh:227-256 [observed] |
| App entitlements | Proposal: only `com.apple.security.device.audio-input`, as highball. Wine runs as separate ad-hoc-signed executables with their own signatures, so the app's hardened runtime may not apply to them [inferred]. ROADMAP lists three `cs.*` entitlements for the app (ossover:ROADMAP.md:49-51). Test both before release. Never `cs.allow-dyld-environment-variables` or `cs.allow-jit`. | highball:Scripts/make-app.sh:216-225 [observed] |
| Notarization | `xcrun notarytool submit --keychain-profile <profile> --wait`, then `stapler staple`. The release script refuses an unnotarized build. | highball:Scripts/make-app.sh:258-287 [observed] |
| DMG | `hdiutil create -format UDZO` with the app and an `/Applications` link. Sign, notarize and staple the dmg. Post-publish gate: download again, `stapler validate`, `spctl --assess`. Unversioned asset name `Ossover.dmg` so `/releases/latest/download/Ossover.dmg` works. | highball:Scripts/release.sh:205-262 [observed] |
| Updates | Sparkle 2.x (MIT). EdDSA key pair held by the owner. `SUPublicEDKey` and `SUFeedURL` in `Info.plist`. `appcast.xml` in the repository. The zip is the update enclosure, the dmg is the user download. Off in DEBUG builds. | highball:Sources/HighballApp/HighballApp.swift:102-118, highball:Scripts/release.sh:147-197 [observed] |
| Homebrew | Start with an own tap (`hemkum/homebrew-ossover`) with `auto_updates true`, `depends_on arch: :arm64`, `macos: ">= :sequoia"`, `binary` for the bundled CLI and a `zap` stanza. The official homebrew-cask repository has notability limits that a 2-star repository may not meet [inferred, Homebrew policy not re-read]. | highball cask in Homebrew/homebrew-cask Casks/h/highball.rb [observed] |
| Signing identity | **Blocker.** On 2026-12-02 the login keychain has two "Apple Development" certificates and **no "Developer ID Application" certificate** (`security find-identity -v -p codesigning`). [observed] A Developer ID certificate needs a paid Apple Developer Program membership. Whether one exists is [unknown]. Without it, only ad-hoc builds are possible, and Gatekeeper blocks them on other Macs. | ossover:.github/workflows/release.yml:4-9 [observed TODO] |

Owner-only files (ossover:AGENTS.md §5): the new target and the Sparkle dependency change `Package.swift`. Proposed diff:

```swift
// dependencies:
.package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
// targets:
.executableTarget(
    name: "OssoverApp",
    dependencies: ["OssoverKit", .product(name: "Sparkle", package: "Sparkle")],
    path: "Sources/OssoverApp",
    swiftSettings: [.swiftLanguageMode(.v6)],
    linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
),
```

## 7. Reuse table

Licence rule: only GPL-3.0, LGPL, Apache-2.0, MIT, BSD and zlib code enters the repository. Heroic states
GPL-3.0-only (heroic:package.json:11). [observed] highball, NotProton and Bridgeplay state "GPL-3.0" with no "or later"
text (highball:README.md:162, NotProton:NOTICE:4-5, Bridgeplay:NOTICE:18). [observed] GPL-3.0 §14 then gives no "later
version" option, so they are read as GPL-3.0-only. [inferred] Code from them can go into ossover. The combined binary
is then distributable under GPL-3.0 only. ossover already has 29 files adapted from highball (`grep -rl 'Adapted from
highball' Sources Tests`). [observed]

Header rules for every adapted or copied file:

1. **SPDX tag.** A file with code from highball, NotProton or Bridgeplay carries
   `// SPDX-License-Identifier: GPL-3.0-only`. ossover cannot offer "or later" for another author's code. The 29
   existing adapted files carry `GPL-3.0-or-later` (for example ossover:Sources/ossover/RunCommand.swift:1-2). [observed]
   That is a mislabel, and AGENTS.md §4 requires `GPL-3.0-or-later` on every Swift file. Owner decision: change the
   tag on those files and the AGENTS.md rule (documentation agent), or get the authors' consent to "or later".
2. **Copyright line.** highball, NotProton and Bridgeplay source files carry no copyright notice, and their LICENSE
   files carry no copyright line. [observed] Many files have more than one author. Examples from `gh api
   repos/…/commits?path=`: highball `GOGStore.swift` is by gabeperez only, `EpicStore.swift` is 12 of 25 commits by
   gabeperez, `LibraryView.swift` is 17 of 57. [observed] The NOTICE.md template "Copyright © 2026 Gauthier Piarrette"
   (ossover:NOTICE.md:12) is therefore incomplete. Write "Copyright © 2026 Gauthier Piarrette and highball
   contributors", "Raymond Chin and the Bridgeplay contributors" (Bridgeplay:NOTICE:5-7), or "NotProtonNot and the
   NotProton contributors" (Bridgeplay:NOTICE:5).
3. **Source and date.** `Adapted from <project> <path> at <commit> (<date>)`. The commit and date are the "relevant
   date" of the modification notice that GPL-3.0 §5(a) asks for.

| Component | Source | Licence | Reuse | Attribution |
|---|---|---|---|---|
| Library model: `LibraryItem`, stable ids `steam:`/`epic:`/`pin:`, `LibraryStore`, `CoverStore` | highball:Sources/HighballKit/Library.swift:9-882 | GPL-3.0 | adapt (drop GOG, Battle.net) | file header |
| Library grid, tile, filter chips, cover fallback chain | highball:Sources/HighballApp/LibraryView.swift:1-674 | GPL-3.0 | adapt (re-target at ossover AppState) | file header |
| Add Games page | highball:Sources/HighballApp/AddGamesView.swift:1-117 | GPL-3.0 | adapt | file header |
| App scene, commands, AppDelegate (Sparkle, Finder open, quit prompt while Wine runs) | highball:Sources/HighballApp/HighballApp.swift:6-206 | GPL-3.0 | adapt | file header |
| AppState flows (play, install, stop) | highball:Sources/HighballApp/AppState.swift:680-900, 981-1013, 3061-3087, 3349-3410 | GPL-3.0 | idea only (rewrite small) | none |
| Game detail and bottle settings pages | highball:Sources/HighballApp/GameDetailView.swift, BottleView.swift:307-647 | GPL-3.0 | idea only, lift sections | file header per lifted section |
| Session watch (`ps` markers) | highball:Sources/HighballKit/Sessions.swift:6-100 | GPL-3.0 | adapt | file header |
| ISO mount and own-file intake | highball:Sources/HighballApp/AppState.swift:1133-1180, HighballApp.swift:227-243 | GPL-3.0 | adapt | file header |
| PE icon extraction | highball:Sources/HighballKit/PEIcon.swift | GPL-3.0 | copy | file header |
| PE import reader (does an exe import `steam_api64.dll`?) | highball:Sources/HighballKit/PEImports.swift:1-15 | GPL-3.0 | copy | file header |
| Steam owned library and binary `appinfo.vdf` reader | highball:Sources/HighballKit/SteamOwnedLibrary.swift:33-171, NotProton:helpers/appinfo.swift:1-306 | GPL-3.0 | adapt one of them | file header |
| Steam console-log EULA wait, restart on env mismatch | highball:Sources/HighballKit/SteamGameAction.swift:1-120, AppState.swift:3349-3410 | GPL-3.0 | adapt | file header |
| Epic store wrapper around Legendary | highball:Sources/HighballKit/EpicStore.swift:12-470 | GPL-3.0 | adapt | file header |
| Epic web login (UA, localhost code catch) | heroic:src/frontend/screens/WebView/index.tsx:100-389 | GPL-3.0-only | idea only (TypeScript, rewrite in Swift) | none |
| Legendary binary | legendary-gl/legendary 0.21.1 `legendary_macOS_arm64` | GPL-3.0-or-later | depend (subprocess, pinned download) | ATTRIBUTION.md + NOTICE.md row |
| Secret-argument redaction | highball:Sources/HighballKit/WineRunner.swift:120-133 | GPL-3.0 | copy | file header |
| OAuth token redaction regexes | highball:Sources/HighballKit/GOGStore.swift:253-266 | GPL-3.0 | copy | file header |
| Log redaction rules (home, user, computer, SteamID, email, volumes, Wine user dirs) | Bridgeplay:app/Sources/BridgeplayApp/Model/GameReport.swift:153-176 | GPL-3.0 | copy | file header |
| Bug report: log picker, digest, bounded read, URL builder | highball:Sources/HighballKit/Paths.swift:200-559 | GPL-3.0 | adapt (add IP rule, point at ossover repo) | file header |
| Prefilled issue URL | Bridgeplay:app/Sources/BridgeplayUI/GitHubIssue.swift:1-34 | GPL-3.0 | copy | file header |
| Compatibility report URL and local funnel | highball:Sources/HighballKit/PlayReport.swift:1-85, FunnelLog.swift:1-84 | GPL-3.0 | idea only (later) | none |
| Setup assistant steps | Bridgeplay:app/Sources/BridgeplayApp/SetupAssistant.swift:12-13, 169-360 | GPL-3.0 | idea only (drop the GPTK download step) | none |
| make-app, dmg, release, gate scripts | highball:Scripts/make-app.sh, make-dmg.sh, dmg-stage.sh, release.sh, gate.sh | GPL-3.0 | adapt (drop WineLoader helper and its entitlements) | file header |
| Sparkle | github.com/sparkle-project/Sparkle 2.x | MIT, with bsdiff and SUSignatureVerifier under BSD-2-Clause, sais-lite MIT, ed25519 zlib (Bridgeplay:LICENSE.sparkle:27-134) | depend (SwiftPM) | ATTRIBUTION.md + NOTICE.md row, and Sparkle's `LICENSE` inside the app bundle (§6) |
| AreWeAntiCheatYet list for anti-cheat badges | via highball-db:db/anticheat.json | MIT (© 2021 Starz0r, Curve) for the AWACY data; highball's `macVerdict` values are CC0-1.0 (highball-db:db/anticheat.LICENSE:1-7, highball-db:README.md:22-25) | depend (data, later) | NOTICE.md row, and ship the MIT notice text with the data (MIT requires it in all copies) |
| highball-db game verdicts and recipes | highball-db:db/games, recipes | CC0-1.0 | idea or import as a labelled third-party source, never as REA evidence | none needed, credit anyway |
| steam.exe shim (Proton steam_helper port) | NotProton:steam-shim/steam.cpp | BSD-3-Clause, built against Steamworks SDK headers | not now (route d only) | — |
| lsteamclient | NotProton:lsteamclient/, Valve Proton | Steamworks SDK licence | **avoid** in source | — |
| Steam.app dylib, hooks, web patch, signature DB | NotProton:dylib/ | GPL-3.0 + Dobby Apache-2.0 | **avoid** (route a) | — |
| WineLoader helper with JIT and DYLD entitlements | highball:Sources/HighballKit/WineLoaderHelper.swift, make-app.sh:45-94 | GPL-3.0 | **avoid** (breaks ossover rules) | — |
| D3DMetal from a third-party template or GPTK zip | highball engine manifest notes, Bridgeplay:NOTICE:125-136 | Apple GPTK licence | **avoid** (ossover is import-only) | — |
| AppleGamingWiki ratings | Bridgeplay:compat/reported.json | CC BY-NC-SA 3.0 | **avoid** | — |
| highball-db derived predictions | highball-db:db/derived/derived.json | ODbL-1.0 | **avoid** in the bundle | — |

## 8. Build plan

Rules for every subtask: one day or less, `swift test` passes, `--scratch-path .build-<name>`, no commit (the owner
commits). "∥" marks subtasks that can run in parallel with the others in the same group once their stated
prerequisite is done.

### T1. App shell and library of existing bottles (first)

Goal: the existing `witcher3` bottle shows up as a tile and plays. The bottle and its program `witcher3` exist in
`~/Library/Application Support/ossover/bottles/witcher3/bottle.json` today. [observed]

| Id | Subtask | Prerequisite | Acceptance check |
|---|---|---|---|
| T1.1 | Move `BottleSession` and its launch steps from `Sources/ossover/WineAdapters.swift` into `OssoverKit` as `PlaySession`. The CLI calls it. | none | `swift test` passes. `ossover run witcher3 witcher3 --print-env` output is byte-identical before and after. |
| T1.2 ∥ | Move the `RepoRoot` locator into `OssoverKit` as `ResourceLocator`, with the app bundle's `Contents/Resources` as the first candidate. | none | New test: a temporary `Foo.app/Contents/Resources/engines` tree is found before `$OSSOVER_REPO`. |
| T1.3 ∥ | Propose the `Package.swift` diff (§6). Add `Sources/OssoverApp/OssoverApp.swift` with an empty window. Owner applies the `Package.swift` change. | owner OK | `swift build --product OssoverApp` succeeds. |
| T1.4 ∥ | `scripts/release/make-app.sh --dev`: assemble `dist/Ossover.app`, `Info.plist` (bundle id from Q4, `LSMinimumSystemVersion` 15.0), resources from T1.2, ad-hoc signature. | T1.3 | `open dist/Ossover.app` shows the window. `codesign -dv` shows the bundle id. |
| T1.5 | `LibraryItem` and `LibraryIndex`: one item per bottle program, id `pin:<bottle>:<program>`. `library.json` for UI state. | T1.3 | Unit test with fixture bottles gives the expected items. |
| T1.6 | Library grid, tile, letter-placeholder cover, filter chips, search. | T1.5 | The Witcher 3 tile shows on this Mac. Screenshot in the PR. |
| T1.7 | Play and Stop: `PlaySession` launch, session state, activity strip with live log tail, Stop = `WineServer.shutdown`. Quit prompt while Wine runs. | T1.1, T1.6 | Click Play: The Witcher 3 reaches the main menu. Click Stop: `ProcessTable.processes(ofPrefix:)` is empty within 10 s. |
| T1.8 | Game detail: renderer, sync, HUD, launch-argument controls that write `bottle.json`. A sync change stops the wineserver first. Log list with "Show in Finder". Latest bench `result.json` if present. | T1.7 | Set renderer to DXVK, Play: the log header says `renderer=dxvk`. Change sync while running: the app asks to stop first. |
| T1.9 ∥ | Settings: engines (install from bundled manifests, verify, remove), GPTK import with licence sheet, Rosetta check. | T1.2, T1.3 | With an empty `OSSOVER_HOME`: install the engine from the app, then create a bottle from the app. |

### T2. Add Game: exe, ISO, folder

| Id | Subtask | Prerequisite | Acceptance check |
|---|---|---|---|
| T2.1 | Template bottle: create and initialise one hidden bottle per engine. `BottleClone` makes per-game bottles from it. | T1.1 | Unit test of the clone plan. A cloned bottle runs `notepad.exe`. |
| T2.2 | Add Game sheet: open panel and window drop for `.exe .msi .iso` and folders. Name field, bottle choice (new or existing). | T1.6 | Drop an exe: the sheet opens with the name filled. |
| T2.3 ∥ | Installer run plus before/after diff of `.exe` and `.lnk` files under `drive_c`. The user picks the main exe. A `Program` is saved. | T2.1, T2.2 | Unit test of the diff on a fixture tree. Installing a small freeware installer puts a tile in the library. |
| T2.4 ∥ | ISO: `hdiutil attach -readonly -nobrowse -plist`, list installer candidates, run as T2.3, detach at the end. | T2.3 | A test ISO with an installer gives a tile. `hdiutil info` shows the image detached afterwards. |
| T2.5 ∥ | Portable exe and installed folder: `Program.exe` = `Z:\` path, no copy. | T2.1, T2.2 | A folder on an external volume runs. `drive_c` size does not grow by the game size. |
| T2.6 ∥ | PE icon as tile art (copy highball PEIcon). Finder "Open With" document types. | T1.6 | Tiles show exe icons. Double-click a `.exe` in Finder opens the Add Game sheet. |

### T3. Epic

| Id | Subtask | Prerequisite | Acceptance check |
|---|---|---|---|
| T3.1 | `tools/legendary.json` manifest (URL, SHA-256, size from the real 0.21.1 download) and a `ToolStore` on top of `Download`. | none | Download, hash check, `legendary --version` prints 0.21.1. A wrong hash is refused. |
| T3.2 ∥ | Secret-argument redaction in the log header and a shared `Redactor` type (also used by T5). | none | Golden test: a header with `-AUTH_PASSWORD=abc` contains `[redacted]` and not `abc`. |
| T3.3 ∥ | `EpicStore`: config path with mode 0700, decode `status`, `list`, `list-installed`, `info` JSON. | T3.1 | Fixture JSON tests pass. No network in tests. |
| T3.4 ∥ | Sign-in sheet: WKWebView as §3.2, paste fallback, sign out. | T3.1 | The owner signs in. `legendary status --json` shows the account. `grep -r` for the code in `$OSSOVER_HOME/logs` finds nothing. |
| T3.5 | Install queue: one install at a time, progress bar from `= Progress:`, cancel, per-game bottle from the template. | T2.1, T3.3 | A free Epic game installs. A second install waits in the queue. |
| T3.6 | Launch: `launch --json`, in-memory `Program`, `PlaySession` launch. | T3.2, T3.5 | The game starts. `bottle.json` has no token. The log header shows `[redacted]`. |
| T3.7 ∥ | Epic tiles in the library, `keyImages` art, source filter. | T3.3, T1.6 | Owned and installed Epic games show with covers. |

### T4. Steam

| Id | Subtask | Prerequisite | Acceptance check |
|---|---|---|---|
| T4.0 | Spike (gate for T4.3-T4.5): Windows Steam in a bottle on the bootstrap engine and, when packaged, the own engine, with msync and without. Hand the result to the evidence agents for `docs/rea/unknowns.md` (decisions 21/36 vs highball's msync login hang). | engine | A written table: login works yes/no, CEF window draws yes/no, per engine and sync. Timings "pending" unless measured. |
| T4.1 ∥ | `appinfo.vdf` binary reader (formats 28, 29, sharded) with fixtures. | none | Fixture tests give names and Windows-only flags. |
| T4.2 ∥ | Steam art cache from the CDN, local `librarycache` first. | T1.6 | Witcher 3 tile shows `library_600x900` art. |
| T4.3 | Get Steam flow: open Valve's page, pick `SteamSetup.exe`, create the `steam` bottle, apply `recipes/steam.json`, first-start wait. | T4.0 pass | On a fresh `OSSOVER_HOME`, the Steam login window appears. |
| T4.4 | Steam library: installed from ACF files, owned from `appinfo.vdf`. Install = `steam://install/<appid>`. | T4.1, T4.3 | Owned games show. Install opens Steam's dialog. |
| T4.5 | Play: `-silent -applaunch <appid>`, session by `ps` marker, Steam restart when the game's env differs. | T4.4 | A game that calls `SteamAPI_Init` starts and shows the Steam overlay or achievements (test title from Q2). |
| T4.6 ∥ | steamcmd fallback in the GUI: "Download without Steam client" opens Terminal.app with the `ossover steam fetch` command. | T1.6 | The Witcher 3 4.04 fetch runs from the app button. The password is typed only in Terminal. |

### T5. Report a Problem

| Id | Subtask | Prerequisite | Acceptance check |
|---|---|---|---|
| T5.1 | `Redactor` rules of §5.2, each with a golden test. | T3.2 (or start it here) | Every rule has a positive and a negative test. `/Users/x` fixtures only. |
| T5.2 ∥ | `ReportBundle`: log picker, digest, head and tail read, `summary.txt`, report folder. | T5.1 | Unit test on a fixture log gives the expected digest under 8,000 characters. |
| T5.3 | Review sheet, "Open GitHub issue" URL builder (5,000-character budget, existing form ids), "Copy", "Show in Finder". | T5.2 | The URL opens a prefilled form. A test asserts no home path, user name or computer name in the URL. |
| T5.4 ∥ | Propose `renderer` and `sync` fields for `bug_report.yml` (documentation agent applies). | none | The form ids match the URL builder query keys. |

### T6. Packaging

| Id | Subtask | Prerequisite | Acceptance check |
|---|---|---|---|
| T6.1 | Owner: Developer ID Application certificate, `notarytool store-credentials` profile, Sparkle EdDSA key pair. | Q1 | `security find-identity -v -p codesigning` lists "Developer ID Application". |
| T6.2 ∥ | `make-app.sh --release`: signing order, hardened runtime, entitlements test (§6), notarize, staple, licence texts (§6). Refuse an unnotarized build. | T6.1 | `spctl --assess --type execute dist/Ossover.app` passes. Witcher 3 plays from the notarized app. `Contents/Resources/Licenses/` holds the GPL-3.0, NOTICE, Sparkle and LGPL-2.1 texts. |
| T6.3 ∥ | Sparkle wiring: updater controller, "Check for Updates…", `appcast.xml`, release script signs the zip. | T6.1 | Version N updates to N+1 from a test feed. |
| T6.4 ∥ | DMG build, sign, notarize, staple, post-publish gate. | T6.2 | Downloaded `Ossover.dmg` passes `stapler validate` and `spctl --assess`. |
| T6.5 ∥ | Own Homebrew tap and cask. | T6.4 | `brew install --cask hemkum/ossover/ossover` installs the app and links the CLI. `brew uninstall --zap` removes the listed folders. |
| T6.6 ∥ | CI: build `OssoverApp` on a macos-15 runner, ad-hoc artifact. No secrets in CI until the owner adds them. | T1.4 | Green CI run with an `Ossover.app` artifact. |

T6.2-T6.6 can start early with ad-hoc signing. Only the notarized release waits for T6.1.

### Parallel map

- T1.1, T1.2, T1.3 start together. T1.9 runs beside T1.5-T1.8.
- T2 starts after T1.6. T3.1-T3.4 can start at the same time as T2, because they do not touch the UI.
- T4.0 (spike) can run at any time and should start early, because T4.3-T4.5 depend on its result.
- T5.1 can start at the same time as T3.2. T6.6 can start after T1.4.

## 9. Risks and open questions

### Risks

| Risk | Effect | Mitigation |
|---|---|---|
| No Developer ID certificate today [observed] | No notarized dmg, no cask that installs cleanly | Q1. Ad-hoc dev builds until then. |
| Windows Steam in a bottle may not log in or may draw a black window on ossover's engines [unknown] | Default Steam route fails | T4.0 spike before T4.3. steamcmd fallback stays. |
| Rosetta general availability ends after macOS 27 (landscape:455) [observed claim] | Every x86_64 engine needs an arm64 + FEX path in 2027 | Out of scope for the app. Track in ROADMAP v0.3. |
| highball ships the same app shape today [observed] | Users see no reason to switch | Show measured bench data per game. Publish the v0.1 benchmark first. |
| GPL-3.0-only code from highball and Bridgeplay [inferred] | The shipped app is GPL-3.0, not "or later" in practice. The 29 adapted files are tagged `GPL-3.0-or-later` [observed] | Already the case. Fix the per-file SPDX tags and copyright lines (§7 header rules). Say it in `docs/licensing.md` and `NOTICE.md` (documentation agent). |

### Questions for Hemant

1. **Apple Developer ID.** The keychain has Apple Development certificates only. Do you have a paid Apple Developer
   Program membership, and under which team should the app be signed? This blocks the notarized dmg and the cask.
2. **Steam route.** Do you accept the Windows Steam client in a bottle as the default and steamcmd as the fallback,
   with no change to `/Applications/Steam.app`? Which Steamworks-DRM game should be the acceptance test for T4.5
   (Dead Island Riptide Definitive Edition is a candidate)?
3. **SteamSetup.exe.** The README promises that ossover never downloads the Steam client. Keep it (the user downloads
   `SteamSetup.exe` from Valve)? Or pin it by URL and SHA-256 and download it in the app (README "Security" changes)?
4. **Bundle id and feed.** Which reverse-DNS bundle id (for example `io.github.hemkum.ossover`)? Is `appcast.xml` on
   the `main` branch through raw.githubusercontent.com acceptable as the Sparkle feed?
5. **Package.swift.** Do you approve the `OssoverApp` target and the Sparkle dependency in `Package.swift` (§6)?
