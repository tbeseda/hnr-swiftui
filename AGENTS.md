# Agent Guidelines for HNReader

## Build and run

After each change, build, kill, and restart the app in one command:

```sh
xcodebuild -project HNReader.xcodeproj -scheme HNReader -configuration Debug build 2>&1 | tail -3 && pkill -x HNReader 2>/dev/null; sleep 0.5 && open ~/Library/Developer/Xcode/DerivedData/HNReader-*/Build/Products/Debug/HNReader.app
```

Build in Release before you push: Release catches concurrency errors that Debug misses. There are no tests.

The build needs Xcode. The Command Line Tools cannot typecheck the views: they lack the SwiftUI macro plugin that `@State` needs in the macOS 27 SDK.

## Project

HNReader is a native macOS app that lists Hacker News stories newest first. It reads the official HN Firebase API, filters stories by a minimum points threshold, and marks the stories that are new since the last refresh. The app is read-only: no posts, no votes, no authentication.

## Constraints

- **Latest stable macOS only (macOS 27).** The deployment target, local Xcode, and the CI runner image all move to each new stable macOS. One target keeps availability checks out of the code. Older macOS is deliberately unsupported.
- **SwiftUI only.** Use AppKit only where SwiftUI has no equivalent. The one exception is `NSApp.dockTile.badgeLabel` for the dock badge. Use `@Environment(\.openURL)` to open links, `.pointerStyle(.link)` for the link pointer, and `defaultWindowPlacement` for the window size.
- **No dependencies.** Use Foundation, SwiftUI, and Apple frameworks only (FoundationModels for the classifier).
- **Swift 6 strict concurrency.** All model types are `Sendable`.
- **Minimal code.** Use SwiftUI defaults for spacing, colors, and materials. Use semantic styles (`.secondary`, `.tertiary`), not custom colors. Add a custom modifier only when the default is clearly wrong. If a feature fights SwiftUI, reconsider the feature.
- **Comments.** Write no comment by default. A needed comment is one terse line about the code as it is now. Rationale and measurements go in this file, not in code.
- **Git.** Ask the user before any git operation (commit, push, tag).

## Architecture

- Scenes: one `Window` and one `Settings`. The app is single-window: no File > New Window, and closing the window quits the app.
- `AppState` (`@MainActor @Observable`, injected with `.environment()`) holds the app state. `HNClient` and `StoryClassifier` are immutable `Sendable` structs.
- `@AppStorage` holds user preferences. Declare each key and its default once, in `Preferences.swift`, and use `@AppStorage(.name)`.
- Views are flat and declarative. Load data with `.task {}`, not `onAppear` plus `Task`. Show error and loading states inline. Prefer a computed property to a method that takes no parameters.
- A view that reads a fast-changing `AppState` property gets its own small subview, so the story list does not re-render. Examples: `HoveredLinkBar` reads `hoveredURL`, and `FilterPopover` reads the classification progress.
- `HNItem` (the API DTO) is `Decodable` only. `Story` is built from `HNItem` and is `Codable` for the local store.

### Filters and Settings

The toolbar filter button (`line.3.horizontal.decrease.circle`, filled while a filter narrows the list) opens `FilterPopover`. It holds the view filters: points threshold, community posts, front page, and hide AI. The toggles apply immediately. The points field and stepper edit a draft, and `FilterPopover` writes `minPoints` when the panel closes, so the list and any fetch wait until then. The panel states the counts in words ("Showing 627 of 967"). The toolbar search field filters by title and hostname.

Settings (Cmd+,) holds preferences that rarely change: background refresh interval, dock badge, and the classification opt-in. Keep this split: a filter is not a preference.

The points threshold is the only filter that uses the network. The store holds no stories below the threshold, so a lower threshold needs a fetch.

- `AppState.applyThreshold` shows the store at the new threshold at once, and fetches only when the threshold went down.
- It does not call `beginRefresh`, so the unread divider and the new-story count do not move.
- `ContentView` calls it from `.task(id: minPoints)`. A newer value cancels the running fetch, and `finishRefresh` then returns early without an error. The first run of that task is the launch load.

### Data loading

- Launch and manual refresh (Cmd+R) load stories.
- A background check runs at the Settings interval (default 5 minutes). It adds new stories to the store and counts them for the dock badge and the refresh button badge. It never changes the displayed list. Only user actions change the list.

## HN API

Base URL: `https://hacker-news.firebaseio.com/v0` (docs: https://github.com/HackerNews/API). The app used the Algolia HN API until July 2026. Algolia then stopped filtering by `points` and archived its repo, so the app moved to the official API.

```
GET /topstories.json     ~500 IDs, front-page ranking
GET /beststories.json    ~200 IDs, highest-scoring recent
GET /newstories.json     ~500 IDs, every submission (~8h deep), no ranking
GET /item/{id}.json      one item
```

- The API has no server-side filter or range query. Full enumeration is not practical (~15k items per day). The ID lists are the only queries.
- Refresh fetches the union of top, best, and new (~900-1000 items, concurrent) and filters by points on the client.
- The API is HTTP/1.1 only. `HNClient` sets `httpMaximumConnectionsPerHost = 40`. Measured July 2026: 40 is 2x faster than 20, and 64 is slower. Do not raise it.
- The API has no authentication and no rate limit (per the official docs).

**Item IDs increase with creation time.** The background check, the unread divider, and the list order (sorted by ID) all rely on this.

### Story store

The ranked lists forget. Measured July 2026: top and best cover qualifying stories completely for only ~48h, and flagged stories drop out first. So `AppState` keeps every qualifying story it sees in `~/Library/Application Support/HNReader/stories.json` (the app is not sandboxed), pruned to 14 days. The displayed list is the store filtered by the threshold, so a story never disappears once seen. Gap: a story that rises and falls while the app is closed for 2 or more days never appears.

### Fetch rules

- Refresh shows the store at once. The fetch updates scores afterward, so perceived latency is about zero.
- Refresh skips items that it fetched this session below the threshold (`checkedIDs`) while they are unranked. The score of an unranked story is effectively frozen, so the story cannot cross the threshold without a return to the rankings. A cold refresh fetches ~960 items; a warm refresh fetches about half.
- The background check fetches `topstories` and `newstories`, then only items with an ID above the newest displayed story, minus stored and checked IDs. It checks ranked IDs again, because their scores move. This is usually a few requests. Keep the full fetch on user-initiated refresh only.

### Item mapping (`HNItem` to `Story`)

| Firebase field | `Story` field |
|---|---|
| `id` (Int) | `storyID` (String) |
| `title` | `title` |
| `by` | `author` |
| `url` | `url` (absent on Ask HN and self posts) |
| `score` | `points` |
| `descendants` | `commentsCount` |
| `time` | `createdAtTimestamp` |
| `text` | `storyText` |
| (derived) | `tags`: always `story`; `show_hn`, `ask_hn`, `launch_hn` from the title prefix; `front_page` for the first 30 of topstories |

The client drops items with `deleted` or `dead`, and requests that return literal `null`. Story IDs are the same as in the Algolia era, so stored `lastSeenStoryID` values stay valid.

## Unread tracking

- On refresh, `AppState.beginRefresh` saves the current top story ID as `lastSeenStoryID`. It does this synchronously, so the divider moves in the same frame as the new stories. `finishRefresh` only settles scores.
- Stories above the divider are new since the last refresh. `lastSeenStoryID` persists with `@AppStorage`.
- The divider sits above the first displayed story with an ID at or below `lastSeenStoryID`. It does not need an exact match, so a filter that hides the last-seen story keeps the divider.
- An orange dot marks a story below the divider that was not displayed before the last refresh: it crossed the threshold since then, or a lower threshold revealed it. At launch, the store stands in for the last session's list, so stories that crossed the threshold while the app was closed also get the dot.

## Timestamps

The list shows relative time for today's stories ("2h ago", "15m ago"), `EEE HH:mm` for the six days before, and `yyyy-MM-dd HH:mm` for older stories. Each row redraws its label every minute (`TimelineView(.everyMinute)`), so the labels stay current without a refresh. A label must never mean two different dates, so a weekday is shown only where it cannot repeat. The expanded row always shows `yyyy-MM-dd HH:mm`. Do not use locale-dependent formats.

## AI story filter (experimental)

Two settings:

- `classifyAIStories` runs the classifier in the background over every stored story. Settings > Experimental > "Classify stories with Apple Intelligence" turns it on and off.
- `hideAIStories` is the "Hide AI stories" toggle in the filter panel, with "N of M stories are AI" under it. The panel shows the toggle only when the model is available. Turning it on also turns classification on.

Classification keeps running while hiding is off. The user hides AI bursts for a while and then shows them again, and a quick "hide" must not find the newest stories unclassified.

The filter needs Apple Intelligence on an Apple silicon Mac. `StoryClassifier.unavailableReason` explains why the Settings toggle is disabled. There are no API keys. Two kinds of request leave the Mac: the page fetch for recent stories, and the keyword list fetch from GitHub.

### Stages

1. **Keywords on the title and host.** A match against the lists in `HNReader/RemoteConfig.json` gives `.ai` with no model call. This settles ~25% of the store.
2. **Model on the title and host.** A strict "default is no" prompt.
3. **Keywords on the page description.** For a story under 7 days old that the model did not call AI, the app fetches the page `<head>` and matches the keyword lists against `og:description`, `twitter:description`, `description`, and `og:title`.

Measurements behind this design. Do not change the stages without new measurements.

- Sept 2026, model "26.4", 82 hard negatives (generic titles that a permissive prompt flagged: "bzip3", "Audacity 4.0", "Haiku R1" the OS) and 44 clear positives. A permissive rubric flagged 69/82 negatives. The strict prompt alone flagged 0/82 but missed 15/44 positives, mostly titles that say "AI". Keywords caught 37/44 with 0/82 false positives.
- 2026-09-21, the 80 newest stories that stages 1 and 2 passed as not AI. 75 pages answered (four 403, one 401), and 57 had a description tag. Fetch p50 was 0.39 s and p90 1.0 s. The head ended within 6 KB at the median and 58 KB at p90. Keywords on the descriptions flipped 8 stories: 6 AI, 1 borderline, 1 wrong. The strict prompt, shown the same excerpts, said yes to 2/70. So the model never sees page text; only the keyword stage does.
- Body text and HN comments were measured and rejected: 2 of 6 paragraph hits and about two thirds of comment hits were passing mentions.

### Keyword lists

- Keep the lists conservative. Cursor, bare Grok, Haiku, Astra, agent, and model are common words elsewhere. Where the bare word is common, anchor the product name on a version number (`Fable \d`, `Grok \d`, `GLM-?\d`).
- Prefer fewer false positives. A hidden story is a silent loss; a shown AI story is a visible nuisance.
- The lists are ICU regex fragments, compiled once per load into `NSRegularExpression` (`AIKeywords`). `NSRegularExpression` is immutable and `Sendable`. Swift `Regex` is neither, and takes ~0.5 ms to compile (a match takes ~1 µs).
- `terms` are wrapped in `\b...\b` and match case-sensitively, so "AI" does not match "aim". `phrases` and `hosts` match anywhere, case-insensitively.
- ICU's `\b` is the simple `\w`/`\W` kind, so it splits "Claude's" and "5.1". Swift `Regex`'s default Unicode boundaries treat each as one word, which made the old literal regexes miss every possessive.

### Model call

One plain-text yes/no prompt per story, a new `LanguageModelSession` each time, greedy sampling: ~300 ms per story, 0 refusals over 200 titles. Do not:

- use `@Generable` structured output (refused 30-100% of the time with a topic rubric, also with Apple's role-preamble mitigation);
- put several titles in one prompt (guardrail violation on every batch);
- send page descriptions or body text to the model (lower accuracy, more refusals).

Any model error (refusal, guardrail, context) gives an `.unknown` verdict, and the story stays visible. The filter fails open.

### Page fetch

The page fetch sends a request to the story's host from the user's IP, for a story the user may never open. So it is limited:

- Only stories under 7 days old at classification time, and only while classification is on.
- Its own ephemeral `URLSession`: 2 connections per host, 6 s timeout, no cookies, `Accept: text/html`, User-Agent `HNReader/<version> (macOS; +https://github.com/tbeseda/hnr-swiftui)`.
- It reads the response only until `</head>` or 256 KB.
- It runs alongside the model call (`async let`), and a "yes" from the model cancels it.
- Non-HTML content, a non-200 status, or a fetch error keeps the model's verdict. There are no retries.

### Remote config

`HNReader/RemoteConfig.json` is bundled into the app (the default lists). While classification is on, the app also fetches it from `https://raw.githubusercontent.com/tbeseda/hnr-swiftui/main/HNReader/RemoteConfig.json` at each refresh and when classification turns on.

- Top-level keys are namespaces (`aiKeywords` today). The app ignores unknown keys, so a new namespace is additive. Bump `schemaVersion` only for a change that an older app cannot read.
- A failed fetch (network, non-200, bad JSON, unsupported schema, a pattern that does not compile) keeps the current lists. A notice under the toolbar names GitHub and the reason, and the Settings footer repeats it.
- A successful load runs the keyword stage again over every stored story not already AI (`AppState.reapplyKeywords`). So a new term applies to stored titles at once. It reaches page descriptions only for stories classified later, because the app does not store descriptions.
- Removing a term never removes an AI verdict. Bump `promptVersion` for that.

### Verdict timing

Verdicts never remove a story mid-session. The background pass writes `AppState.storedVerdicts`. The list filters by `AppState.verdicts`, a snapshot that `syncVerdictSnapshot` copies wherever `stories` is assigned (`beginRefresh`, `finishRefresh`, `applyThreshold`) and when the user turns hiding on. A verdict that arrives in the background applies at the next user action.

### Where classification runs

`classifyPendingStories()` runs after each refresh, after each background check, and when `classifyAIStories` turns on. It runs only while that setting is on, whether or not hiding is on.

- It processes stored stories without a current verdict, newest first, one at a time, in one `Task`. A second call during a pass does nothing. The running pass picks up stories stored mid-pass and keyword lists that load mid-pass.
- The background check classifies its few new stories inline (`classifyNow`) before it counts them, so the badge excludes AI stories while hiding is on.
- A first pass over a full 14-day store (~1000 stories) takes about five minutes.

### Persistence and versions

Verdicts are in `~/Library/Application Support/HNReader/verdicts.json` as `[storyID: StoredVerdict]`, pruned with the store. Each verdict records:

- `source`: the stage that produced it (title, model, or page), shown in the expanded row.
- `promptVersion`: bump `StoryClassifier.promptVersion` when the instructions, prompt, stages, or bundled lists change.
- `modelVersion`: Apple ships distinct models at 26.0, 26.4, and 27.0. When a point release ships a new model, add an `#available` branch to `StoryClassifier.modelVersion`.

Stale verdicts still filter the list until the pass recomputes them, so a version bump does not flash unfiltered stories.

### Known gaps

- A story that a refresh fetch finds first shows once unfiltered, until the next refresh or the next time hiding turns on.
- A story already over a week old when first classified (the app was closed, or the store was reset) never gets the page stage.
- Page stage errors: sites that refuse the fetch (about 5%: Reuters, some forums) and site-wide boilerplate descriptions ("a blog about AI and ...").
- AI coding tools whose titles never name AI (Astra, harness, RTK) get through.

## Popover focus

macOS gives first responder to the first text field in a popover and selects its text, so any keystroke replaced the points threshold. `defaultFocus(_, false)` and a focus reset in `.task` at appearance did not stop it. `FilterPopover` resets focus 150 ms after appearance. Replace this if a cleaner hook turns up.

## Decisions

- **Rejected AI filter controls:** a pressed `sparkles` toolbar toggle that meant "hidden" (counterintuitive) and a segmented "All N | No AI M" picker (too wordy). The Settings label "AI story filter" read as the filter itself.
- **Open links in background: not shipped.** Chromium browsers (Chrome, Edge, Brave, Arc, Vivaldi) activate themselves on any open, with `activates = false` and with `open -g`. Only Safari honors the hint. Retested 2026-07-09 on macOS 26.5.1. On a retest, make sure that synthetic clicks land: System Events `click at` misses silently, CGEvent clicks do not.
- **Article previews (OpenGraph): not built.** If added, make it an opt-in toggle, separate from the classifier's page fetch. Sept 2026 scrape of 59 story URLs from a residential IP: 5 returned 403 and 1 returned 429.
- **Open idea:** a "show hidden" view or collapsed rows, to audit AI filter false positives.

## Assets

The app icon is the Icon Composer document `HNReader/AppIcon.icon`, with one SVG layer (`Assets/mark.svg`). Edit it in Icon Composer. Xcode compiles it into `Assets.car` and `AppIcon.icns`, so the app has no asset catalog and no PNG icon set.

To render a PNG of the icon, use the `ictool` inside Icon Composer.app (the one in `Developer/usr/bin` has no export command):

```sh
"/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool" HNReader/AppIcon.icon --export-image --output-file icon.png --platform macOS --rendition Default --width 1024 --height 1024 --scale 1
```

## Release

`.github/workflows/release.yml` runs on `v*` tags. It builds with `xcodebuild` on the `xcode-27` runner image (macOS 27, default Xcode), sets `MARKETING_VERSION` from the tag, zips the `.app`, and creates a GitHub Release with generated notes. The build is unsigned. The only secret is the tap token (`TAP_GITHUB_TOKEN`).

The workflow then edits `Casks/hn-reader.rb` in `tbeseda/homebrew-tap` with `sed` (`version`, `sha256`, and the `depends_on macos:` floor) and pushes.

- The floor comes from `CASK_MACOS` in the workflow, as a Homebrew symbol (`golden_gate` is macOS 27, `tahoe` is 26). Keep it in sync with `MACOSX_DEPLOYMENT_TARGET`: `brew audit` fails the cask when `depends_on` disagrees with the minimum OS of the shipped app. So the floor moves only with a release.
- Other cask changes (`desc`, `zap` paths, quarantine steps) are manual commits to the tap repo.
- Homebrew 6 replaced the Ruby `postflight do` block with the declarative `postflight_steps` stanza (`run "/usr/bin/xattr", args: [...], must_succeed: false`). `brew style Casks/*.rb` in the tap checks the stanza, and `brew update` prints any deprecation that the tap trips.
