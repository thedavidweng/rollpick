# Rollpick

Rollpick is a fast, native, low-intrusiveness macOS photo-culling tool for large shoots. It pairs local asset indexing with the Gemini Decisions API (`gemini-decision-1`) to rank frames, reject technical failures, and choose burst champions without moving or rewriting your originals.

## Principles

- **Native and fast**: Swift 6, SwiftPM, pure AppKit UI, ImageIO/Vision/local SQLite, and zero third-party package dependencies.
- **Low intrusiveness**: originals stay in place. Rollpick writes conservative XMP sidecar merges, optional embedded JPEG XMP, Finder tags, and macOS 27 PhotoKit ratings where supported.
- **Calibrated decisions**: hard gates catch closed eyes, unintended blur, edge distractions, severe exposure failure, and accidental frames; ordered 0–4 rubrics score composition, light, moment, and keeper impact.
- **Burst-aware**: visually similar frames are grouped before culling, and 2–6 surviving burst frames are compared directly so only the strongest champion is picked.
- **Auditable cache**: every answer is keyed by a deterministic canonical question hash, so rubric edits invalidate only the questions that changed.

## Repository layout

- `Sources/RollpickCore` — shared models, Decisions API v1beta wire contracts, rubric loader, cache and output protocols
- `Sources/RollpickCLI` — `rollpick` command-line executable
- `Sources/RollpickApp` — native macOS app shell (pure AppKit, no SwiftUI)
- `Tests/RollpickCoreTests` — contract tests
- `rubrics/default-photography.json` — generic photography culling rubric

## Build and test

```sh
mise run gate
```

The gate builds and tests with warnings as errors and verifies that `RollpickApp` contains no SwiftUI imports.

## Status

Rollpick is an early public preview. The scanner, rendition pipeline, cache, culling engine, metadata writers, headless CLI, and pure AppKit app compile and are covered by contract tests. Gemini Decisions API scans require a user-provided API key.

## License

MIT © David Weng
