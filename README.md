# Rollpick

Rollpick is a fast, native, low-intrusiveness macOS photo-culling tool for large shoots. It pairs local asset indexing with Gemini Decisions-compatible providers to rank frames, reject technical failures, and choose burst champions without moving or rewriting your originals.

## Principles

- **Native and fast**: Swift 6, SwiftPM, pure AppKit UI, ImageIO/Vision/local SQLite, and zero third-party package dependencies.
- **Low intrusiveness**: originals stay in place. Rollpick writes conservative XMP sidecar merges, optional embedded JPEG XMP, Finder tags, and macOS 27 PhotoKit ratings where supported.
- **Calibrated decisions**: hard gates catch closed eyes, unintended blur, edge distractions, severe exposure failure, and accidental frames; ordered 0–4 rubric answers are weighted into normalized 0.0–1.0 scores.
- **Burst-aware**: visually similar frames are grouped before culling, and 2–6 surviving burst frames are compared directly so only the strongest champion is picked.
- **Auditable cache**: every answer is keyed by a deterministic canonical question hash, so rubric edits invalidate only the questions that changed.

## Repository layout

- `Sources/RollpickCore` — shared models, Google-native and System One Decisions wire contracts, rubric loader, cache and output protocols
- `Sources/RollpickCLI` — `rollpick` command-line executable
- `Sources/RollpickApp` — native macOS app shell (pure AppKit, no SwiftUI)
- `Tests/RollpickCoreTests` — contract tests
- `rubrics/default-photography.json` — generic photography culling rubric

## Threshold scale

`weightedScore` is normalized to `0.0...1.0`. Rubric `pickMinScore`, `reviewMinScore`, and every `starCutoffs` value use that same normalized scale and are validated during rubric loading. `hardRejectThreshold` and `minConfidence` are hard-gate probabilities on `0.01...0.99`. `rollpick report --pick-min 0.65` compares stored normalized weighted scores directly against `0.65`, and `rollpick eval --sweep` covers normalized thresholds from `0.0` through `1.0`.

## Build and test

```sh
mise run gate
```

The gate builds and tests with warnings as errors and verifies that `RollpickApp` contains no SwiftUI imports.

## Decisions providers

`rollpick scan` defaults to Google AI Studio's native wire format:

```sh
rollpick scan <dir> --provider google
```

Google keys resolve in this order: `--api-key`, `GEMINI_API_KEY`, then `GEMINI_DECISION_API_KEY`.

OpenRouter uses the System One-compatible wire format, bearer authentication, endpoint `https://openrouter.ai/api/alpha/decisions`, and the `google/gemini-decision-1` model for the default rubric:

```sh
rollpick scan <dir> --provider openrouter
```

OpenRouter keys resolve from `--api-key` or `OPENROUTER_API_KEY`.

Custom System One-compatible endpoints use the same wire format and can be configured explicitly:

```sh
rollpick scan <dir> \
  --provider systemone \
  --endpoint <endpoint-url> \
  --model <provider/model-id>
```

System One keys resolve in this order: `--api-key`, `ROLLPICK_API_KEY`, then `OPENROUTER_API_KEY`. A key may be omitted only when the endpoint host is `127.0.0.1` or `localhost`. Use `--model <id>` with any provider to override the rubric's model ID.

The macOS app's API Settings sheet stores provider, endpoint, and model choices in `UserDefaults`; API keys remain in Keychain and are never displayed after entry.

## Status

Rollpick is an early public preview. The scanner, rendition pipeline, cache, culling engine, metadata writers, headless CLI, and pure AppKit app compile and are covered by contract tests. Hosted Decisions API scans generally require a user-provided API key; local System One-compatible endpoints may not.

## License

MIT © David Weng
