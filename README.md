# Rollpick

Rollpick is a fast, native, low-intrusiveness macOS photo-culling tool for large shoots. It pairs local asset indexing with Gemini Decisions-compatible providers to rank frames, reject technical failures, and choose burst champions without moving or rewriting your originals.

## Principles

- **Native and fast**: Swift 6, SwiftPM, pure AppKit UI, ImageIO/Vision/local SQLite; Apple's swift-argument-parser is the only package dependency and is used by the CLI.
- **Low intrusiveness**: originals stay in place. Rollpick writes conservative XMP sidecar merges, Finder tags, and macOS 27 PhotoKit ratings where supported.
- **Calibrated decisions**: hard gates catch closed eyes, unintended blur, edge distractions, severe exposure failure, and accidental frames; ordered 0–4 rubric answers are weighted into normalized 0.0–1.0 scores.
- **Burst-aware**: visually similar frames are grouped before culling, and 2–6 surviving burst frames are compared directly so only the champion can be a pick; non-champions in a resolved burst are capped at review and 4 stars (never 5), while unresolved bursts stay uncapped.
- **Auditable cache**: every answer is keyed by a deterministic canonical question hash, so rubric edits invalidate only the questions that changed.

## Quickstart: Rollpick.app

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

## Quickstart: `rollpick` CLI

Build the CLI locally:

```sh
swift build
.build/debug/rollpick --help
```

Scan a folder and persist the default report to `<folder>/.rollpick/report.json`:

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

Inspect and edit the same saved session file the app writes. These commands accept either `<folder>/.rollpick/report.json` or the photo folder itself:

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
rollpick report photos/.rollpick/report.json --reset
rollpick report photos/.rollpick/report.json --review-min 0.5 --out adjusted-session.json
```

Preview or write outputs. Dry-run is the default; `--yes` is required for mutations:

```sh
rollpick apply photos/.rollpick/report.json --xmp
rollpick apply photos/.rollpick/report.json --xmp --finder-tags --yes
rollpick apply photos/.rollpick/report.json --xmp --finder-tags --photos --yes
```

Evaluate a labeled manifest and benchmark local rendition performance:

```sh
rollpick eval labels.json --report photos/.rollpick/report.json --sweep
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

`rollpick scan --progress-json` emits newline-delimited progress events on stderr, at most twice per second plus a final event. The stream is independent of `--json` and TTY detection. Each line has this shape:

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

Reports, scan caches, and restored app sessions live in the scanned folder's `.rollpick/` directory unless you choose different paths.

## Keyboard shortcuts

| Keys | Action |
| --- | --- |
| `P` / `U` / `X` | Mark the selected photo as Pick, Review, or Reject |
| `1`–`5` / `0` | Set or clear the star rating |
| `B` | Keep the selected frame and reject the rest of its burst |
| `⌘Z` / `⇧⌘Z` | Undo or redo marks, ratings, threshold changes, and rubric switches |
| Arrow keys, `Home`, `End` | Move through the photo grid |
| `Space` | Open or close Quick Look |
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

Marking or rating a photo moves to the next one. Turn this off with **Photo › Move to Next Photo After Marking** or in **Settings › General**. Every mark is saved to `.rollpick/report.json` in the background, so there is nothing to save manually.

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

## License

MIT © David Weng
