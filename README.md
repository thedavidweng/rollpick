# Rollpick

Rollpick is a fast, native, low-intrusiveness macOS photo-culling tool for large shoots. It pairs local asset indexing with Gemini Decisions-compatible providers to rank frames, reject technical failures, and choose burst champions without moving or rewriting your originals.

## Principles

- **Native and fast**: Swift 6, SwiftPM, pure AppKit UI, ImageIO/Vision/local SQLite; Apple's swift-argument-parser is the only package dependency and is used by the CLI.
- **Low intrusiveness**: originals stay in place. Rollpick writes conservative XMP sidecar merges, optional embedded JPEG XMP, Finder tags, and macOS 27 PhotoKit ratings where supported.
- **Calibrated decisions**: hard gates catch closed eyes, unintended blur, edge distractions, severe exposure failure, and accidental frames; ordered 0–4 rubric answers are weighted into normalized 0.0–1.0 scores.
- **Burst-aware**: visually similar frames are grouped before culling, and 2–6 surviving burst frames are compared directly so only the strongest champion is picked.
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

`zsh`, `bash`, and `fish` are supported. Commands that accept `--json` keep stdout reserved for one compact result object. If such a command fails, stderr carries one compact error line instead:

```json
{"error":{"code":"usage","message":"--dry-run cannot be used together with --yes","exitCode":2}}
```

The error `code` is one of `usage`, `runtime`, `missing_api_key`, `payment_required`, or `apply_failed`; `exitCode` matches the process exit status. Without `--json`, human-readable errors remain on stderr.

## Decisions providers

`rollpick scan` defaults to Google AI Studio's native wire format:

```sh
rollpick scan photos/ --provider google
```

Google keys resolve in this order: `--api-key`, `GEMINI_API_KEY`, then `GEMINI_DECISION_API_KEY`.

OpenRouter uses the System One-compatible wire format, bearer authentication, endpoint `https://openrouter.ai/api/alpha/decisions`, and the `google/gemini-decision-1` model for the default rubric:

```sh
rollpick scan photos/ --provider openrouter
```

OpenRouter keys resolve from `--api-key` or `OPENROUTER_API_KEY`.

Custom System One-compatible endpoints use the same wire format and can be configured explicitly:

```sh
rollpick scan photos/ \
  --provider systemone \
  --endpoint <endpoint-url> \
  --model <provider/model-id>
```

System One keys resolve in this order: `--api-key`, `ROLLPICK_API_KEY`, then `OPENROUTER_API_KEY`. A key may be omitted only when the endpoint host is `127.0.0.1` or `localhost`. Use `--model <id>` with any provider to override the rubric's model ID.

In the macOS app, open a folder and choose **AI Cull** (`⌘R`). If no provider is connected yet, Rollpick asks for a key right there and starts the cull once it works. Paste a key as-is: Rollpick recognizes Google AI Studio (`AIza…`) and OpenRouter (`sk-or-…`) keys, strips `export NAME=`, quotes, and `Bearer`, switches to the matching provider, and checks the key with that provider before saving it. **Rollpick › Settings › AI Provider** (`⌘,`) holds the same controls, with endpoint and model overrides under **Advanced**. Provider, endpoint, and model live in `UserDefaults`; keys stay in Keychain and are never shown again after entry.

## Outputs and safety

Rollpick never moves or rewrites original image data. Applying culling results can write only the outputs you select:

- **XMP**: conservative sidecar merges, plus optional embedded XMP for JPEGs where supported. Existing metadata is preserved; Rollpick merges only the fields it owns.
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

The gate builds and tests with warnings as errors and verifies that `RollpickApp` contains no SwiftUI imports. CI runs the same build, test, and pure-AppKit checks in one slim macOS job.

## Status

Rollpick is an early public preview. The scanner, rendition pipeline, cache, culling engine, metadata writers, headless CLI, and pure AppKit app compile and are covered by contract tests. Hosted Decisions API scans generally require a user-provided API key; local System One-compatible endpoints may not.

## License

MIT © David Weng
