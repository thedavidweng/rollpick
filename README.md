# Rollpick

Rollpick culls a shoot for you. Point it at a folder of RAW or JPEG files and it sorts every frame into Pick, Review, or Reject, rates it, and keeps only the best frame of each burst. You make the final calls with single keystrokes. Your originals are never moved or rewritten.

![Rollpick showing a culled folder: a grid of photos with pick badges and star ratings, and an inspector with the selected photo's camera details and AI score](docs/screenshots/grid.jpg)

## Highlights

- **A native Mac app.** Pure AppKit, Swift 6, ImageIO, and Vision. Thumbnails come from embedded RAW previews, so a large shoot is browsable right away and stays responsive while it culls.
- **Decisions you can check.** Hard gates catch closed eyes, unintended blur, edge distractions, severe exposure failures, and accidental frames. Every verdict shows the scores and reasons behind it, and the reject thresholds are drawn right on the score bars.
- **Burst-aware.** Similar frames are grouped, and 2–6 surviving frames are compared head to head, so only the strongest frame of a burst becomes a pick. The others drop to Review with at most 4 stars.
- **Nothing changes until you say so.** Results are saved as `Rollpick.json` in the photo folder, or in Rollpick's library if you'd rather the folder stay untouched. XMP sidecars, Finder tags, and Apple Photos ratings are written only when you apply them, and a preview comes first.
- **A full command-line twin.** The `rollpick` CLI reads and writes the same session file as the app, with JSON output, stable exit codes, and progress events for scripts and AI agents.
- **Cheap to rerun.** Every model answer is cached by a hash of its question, so editing the rubric re-asks only the questions that changed.

## Install

Download `Rollpick-v0.1.0-macos-arm64.zip` from the GitHub release, unzip it, and open `Rollpick.app`. The release is ad-hoc signed rather than notarized; if Gatekeeper warns, control-click the app and choose **Open**.

The app can also be built locally:

```sh
mise run app
open dist/Rollpick.app
```

The signed bundle is written to `dist/Rollpick.app`, and the distributable zip is written beside it. `dist/` is ignored by git. To produce a versioned artifact explicitly:

```sh
VERSION=0.1.0 mise run app
```

The bundle embeds the headless CLI at:

```sh
dist/Rollpick.app/Contents/MacOS/rollpick
```

## Using the app

1. Choose **File › Open Folder** (`⌘O`) and pick a folder of photos. Thumbnails appear right away; RAW files use their embedded previews.
2. Click **AI Cull** (`⌘R`). The first time, Rollpick asks for a Google AI Studio or OpenRouter key and checks it before saving it to Keychain.
3. Work through **Review** (`⌘3`). Press `Space` to see a photo large, then `P`, `U`, or `X` to keep, hold, or reject it. Rollpick moves on to the next photo after each mark.
4. Choose **Apply** (`⇧⌘A`) to preview, then write XMP sidecars, Finder tags, or Apple Photos ratings.

![The photo viewer showing a mountain photo large, with a caption bar reading 13, 1 of 23, Pick, and three stars](docs/screenshots/viewer.jpg)

The inspector shows why each photo landed where it did: the overall score out of 100, each answer behind it, and how close each hard gate came to its reject threshold. When AI Cull preferred another frame of a burst, the inspector says so, and `B` keeps the current frame instead.

If too many photos land in Review, mark a few dozen yourself as Pick, Review, or Reject, then open **Thresholds** in the inspector and choose **Fit to My Marks**. Rollpick moves the Pick and Review cutoffs to where the AI agrees with the most of your marks, using the answers it already has, so no API calls are made. `⌘Z` undoes it.

## Keyboard shortcuts

| Keys | Action |
| --- | --- |
| `P` / `U` / `X` | Mark the selected photo as Pick, Review, or Reject |
| `1`–`5` / `0` | Set or clear the star rating |
| `B` | Keep the selected frame and reject the rest of its burst |
| `⌘Z` / `⇧⌘Z` | Undo or redo marks, ratings, threshold changes, and rubric switches |
| Arrow keys, `Home`, `End` | Move through the photo grid |
| `Space` or double-click | View the selected photo large in the window; `Esc` returns to the grid |
| `⌘Y` | Open Quick Look |
| `⌘⏎` | Reveal the selected photo in Finder |
| `⌘1`–`⌘5` | Show All, Picks, Review, Rejects, or Bursts |
| `⌘+` / `⌘−` | Make thumbnails larger or smaller |
| `⌘O` | Open a photo folder |
| `⌘R` | Run or stop AI Cull |
| `⇧⌘A` | Preview and apply XMP, Finder tags, and Photos outputs |
| `⇧⌘R` | Use a custom rubric JSON |
| `⌘,` | Settings, including the AI provider |
| `⌥⌘I` | Show or hide the inspector |
| `?` | Show the shortcut guide |

Marking or rating a photo moves to the next one. Turn this off with **Photo › Move to Next Photo After Marking** or in **Settings › General**. Every mark is saved in the background, so there is nothing to save manually. See [Where results are saved](#where-results-are-saved).

## Quickstart: `rollpick` CLI

Build the CLI locally:

```sh
swift build
.build/debug/rollpick --help
```

Scan a folder and save its session where the app would (see [Where results are saved](#where-results-are-saved)):

```sh
rollpick scan photos/
```

Use machine-readable output, a custom rubric, or a custom report path:

```sh
rollpick scan photos/ --json
rollpick scan photos/ --rubric rubric.json --report cull-report.json
```

Create and validate rubrics:

```sh
rollpick rubric init rubric.json
rollpick rubric validate rubric.json
rollpick rubric validate rubric.json --json
```

Inspect and edit the same saved session file the app writes. These commands accept either the photo folder or a session file such as `photos/Rollpick.json`:

```sh
rollpick list photos/ --filter bursts --sort score
rollpick list photos/ --filter picks --manual --json
rollpick show photos/ IMG_0001 --json
rollpick mark photos/ IMG_0001 IMG_0002 --verdict reject --stars 1
rollpick mark photos/ IMG_0001 --clear
rollpick burst list photos/
rollpick burst keep photos/ IMG_0002 --dry-run
```

`list` rows contain the stem, effective verdict and stars, weighted score, burst metadata, manual-override state, and reject reasons. Its human output is an aligned table; with two synthetic burst frames it looks like:

```text
Showing 2 of 2 photo(s)
stem     verdict  stars  score  burst    best  manual  reasons
frame-a  review   2      0.860  burst-1  yes   no      -
frame-b  review   2      0.800  burst-1  no    no      -
```

`show --json` returns `stem`, the `effective` evaluation, the base `ai` evaluation, and `override` (`null` when unmarked). `mark` validates every stem before writing and saves atomically unless `--dry-run` is passed. `burst keep` picks the requested burst frame and rejects its siblings.

Reclassify a saved session after changing normalized thresholds. Manual overrides are preserved; `--write` atomically updates the input session, while `--out` writes a separate persisted session:

```sh
rollpick report photos/ --pick-min 0.7 --write
rollpick report photos/Rollpick.json --reset
rollpick report photos/Rollpick.json --review-min 0.5 --out adjusted-session.json
```

`--fit-to-marks` sets the pick and review minimums that agree with the most of your Pick, Review, and Reject marks, and prints how many marks agree before and after:

```sh
rollpick report photos/ --fit-to-marks --write
```

Preview or write outputs. Dry-run is the default; `--yes` is required for mutations:

```sh
rollpick apply photos/Rollpick.json --xmp
rollpick apply photos/Rollpick.json --xmp --finder-tags --yes
rollpick apply photos/Rollpick.json --xmp --finder-tags --photos --yes
```

Evaluate a labeled manifest and benchmark local rendition performance:

```sh
rollpick eval labels.json --report photos/Rollpick.json --sweep
rollpick bench photos/ --limit 100
rollpick bench photos/ --vision --json
```

Show detailed command help with either form:

```sh
rollpick help scan
rollpick scan --help
```

Print shell completions with the discoverable subcommand or ArgumentParser's built-in option:

```sh
rollpick completion zsh
rollpick --generate-completion-script zsh
```

`zsh`, `bash`, and `fish` are supported.

## Automation and agents

Commands that accept `--json` keep stdout reserved for exactly one compact JSON object. Progress and diagnostics stay on stderr. If a command invoked with `--json` fails, stdout stays empty and stderr carries one compact error line. The one exception is `apply`: when some writes fail it still prints its `ApplySummary` on stdout, then the error line on stderr, and exits 5. The error line looks like this:

```json
{"error":{"code":"usage","message":"endpoint must be an absolute http or https URL; got not-a-url","exitCode":2}}
```

The error `code` is one of `usage`, `runtime`, `missing_api_key`, `invalid_api_key`, `payment_required`, or `apply_failed`; `exitCode` matches the process exit status:

| Exit | Meaning |
| --- | --- |
| 0 | success |
| 1 | runtime failure |
| 2 | invalid arguments or invalid rubric |
| 3 | payment required by the Decisions API |
| 4 | missing or invalid API key |
| 5 | apply completed with errors or failed writes |

`rollpick scan --progress-json` emits newline-delimited progress events on stderr, at most twice per second plus a final event. It is independent of `--json`, and it replaces the interactive progress line, so progress never mixes terminal escapes into the stream. Each line has this shape:

```json
{"progress":{"completed":2,"total":5,"cacheHits":7,"apiCalls":1}}
```

`provider status --json` is the stable way to inspect the effective shared provider configuration. With a synthetic Google key in the environment it prints output like:

```sh
GEMINI_API_KEY='AIza00000000000000000000000000000000000' rollpick provider status --provider google --json
```

```json
{"endpoint":"https://generativelanguage.googleapis.com/v1beta/decisions","endpointIsDefault":true,"maskedKey":"••••0000","keySource":"environment:GEMINI_API_KEY","provider":"google"}
```

`provider key set` reads the key only from stdin, so it stays out of shell history and process lists, and no command prints a full key. (`scan --api-key` still accepts a key for one invocation; prefer the environment or Keychain.)

```sh
printf %s "$KEY" | rollpick provider key set
```

`rollpick --experimental-dump-help` prints the full command tree as JSON for agents that need machine-readable flags, value names, defaults, and help text. Shell completions are available as either `rollpick completion zsh` or `rollpick --generate-completion-script zsh` (substitute `bash` or `fish`).

## Decisions providers

The CLI and macOS app share the same provider configuration. Provider, endpoint, and model overrides live in the app's `UserDefaults` domain; API keys live in Keychain. The saved provider is the default for `rollpick scan` and the `provider` commands (Google when nothing is saved). For scans, precedence is command-line flags, then environment variables, then saved settings and Keychain keys.

Inspect or change the shared configuration:

```sh
rollpick provider status --json
rollpick provider use openrouter
rollpick provider endpoint https://endpoint.example/decisions --provider systemone
rollpick provider endpoint --clear --provider systemone
rollpick provider model google/gemini-decision-1 --provider openrouter
rollpick provider model --clear --provider openrouter
```

When `--provider` is omitted, `status`, `endpoint`, `model`, `key check`, and `key delete` use the saved provider. `key set` instead uses the detected key format: Google AI Studio (`AIza…`) or OpenRouter (`sk-or-…`). Pass `--provider` for a custom System One key or an unrecognized format.

```sh
printf %s "$KEY" | rollpick provider key set
rollpick provider key check --provider openrouter
rollpick provider key delete --provider openrouter
```

Google and OpenRouter keys are verified before saving unless `--no-check` is passed. Invalid keys are not saved. System One keys cannot be verified generically and are saved without a check. Output shows only the masked key and its source (`flag`, `environment:<NAME>`, `keychain`, or `none`).

Google AI Studio uses its native wire format. OpenRouter uses the System One-compatible wire format, bearer authentication, endpoint `https://openrouter.ai/api/alpha/decisions`, and the `google/gemini-decision-1` model for the default rubric. Custom System One-compatible endpoints use the same wire format:

```sh
rollpick scan photos/ --provider openrouter
rollpick scan photos/ \
  --provider systemone \
  --endpoint <endpoint-url> \
  --model <provider/model-id>
```

Key environment fallback order:

- google: `GEMINI_API_KEY`, then `GEMINI_DECISION_API_KEY`
- openrouter: `OPENROUTER_API_KEY`
- systemone: `ROLLPICK_API_KEY`, then `OPENROUTER_API_KEY`

`--api-key` wins over every environment or Keychain key for that invocation. A System One key may be omitted only when the endpoint host is `127.0.0.1` or `localhost`. Use `--model <id>` with any provider to override the rubric's model ID for that scan.

In the macOS app, open a folder and choose **AI Cull** (`⌘R`). If no provider is connected yet, Rollpick asks for a key right there and starts the cull once it works. Paste a key as-is: Rollpick recognizes Google AI Studio and OpenRouter keys, strips `export NAME=`, quotes, and `Bearer`, switches to the matching provider, and checks the key before saving it. **Rollpick › Settings › AI Provider** (`⌘,`) holds the same controls, with endpoint and model overrides under **Advanced**. Keys stay in Keychain and are never shown again after entry.

## Outputs and safety

Rollpick never moves or rewrites original image data. Applying culling results can write only the outputs you select:

- **XMP**: conservative sidecar merges. Existing metadata is preserved; Rollpick merges only the fields it owns. Embedded JPEG XMP is not supported; JPEG files are left unchanged by XMP writing.
- **Finder tags**: Rollpick-managed verdict tags are replaced without removing unrelated user tags.
- **Photos ratings**: on macOS 27 where the PhotoKit rating API is available, star ratings can be written to matching Apple Photos assets after you explicitly apply them.

## Where results are saved

A folder's session holds every verdict, rating, and manual mark. **Settings › General › Save results** decides where it goes:

- **In the photo folder** (the default): `Rollpick.json` beside the photos, so results travel with the folder when you move or back it up.
- **In Rollpick's library**: `~/Library/Application Support/Rollpick/Sessions/`, so the photo folder is never written to. Use this for read-only folders and memory cards.

A session saved under the other setting is still found when you open the folder, and the next save moves it. Model answers go to one shared cache, `~/Library/Application Support/Rollpick/answers.sqlite`. It is keyed by image content, so a re-scan costs nothing even after you move or rename a folder.

The CLI uses the same setting:

```sh
rollpick session location            # show it
rollpick session location library    # change it
rollpick session path photos/ --json # where this folder's session is
```

`scan --report` and `--cache` still write anywhere you choose.

## Threshold scale

`weightedScore` is normalized to `0.0...1.0`. Rubric `pickMinScore`, `reviewMinScore`, and every `starCutoffs` value use that same normalized scale and are validated during rubric loading. `hardRejectThreshold` and `minConfidence` are hard-gate probabilities on `0.01...0.99`. `rollpick report --pick-min 0.65` compares stored normalized weighted scores directly against `0.65`, and `rollpick eval --sweep` covers normalized thresholds from `0.0` through `1.0`.

## Repository layout

- `Sources/RollpickCore` — shared models, Google-native and System One Decisions wire contracts, rubric loader, cache and output protocols
- `Sources/RollpickCLI` — thin `rollpick` executable entry point
- `Sources/RollpickCLIKit` — `rollpick` commands built with swift-argument-parser
- `Sources/RollpickApp` — native macOS app shell (pure AppKit, no SwiftUI)
- `Tests/RollpickCoreTests` — core contract tests
- `Tests/RollpickCLITests` — CLI parsing tests
- `rubrics/default-photography.json` — generic photography culling rubric
- `scripts/build-app.sh` — signed release bundle packager

## Build and test

```sh
mise run gate
```

CI and the pre-push hook run this same gate.

## Status

Rollpick is an early public preview. The scanner, rendition pipeline, cache, culling engine, metadata writers, headless CLI, and pure AppKit app compile and are covered by contract tests. Hosted Decisions API scans generally require a user-provided API key; local System One-compatible endpoints may not.

Screenshot photos are public domain (CC0) from Wikimedia Commons; see [credits](docs/screenshots/CREDITS.md).

## License

MIT © David Weng
