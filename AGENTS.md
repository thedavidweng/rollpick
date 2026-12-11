# Rollpick

Native macOS photo-culling package: Swift 6, AppKit-only UI, SwiftPM, zero third-party dependencies.

## Targets

- `RollpickCore`: shared domain contracts, Decisions API wire types, rubric loading, cache/output boundaries. Uses system frameworks only (`Foundation`, `ImageIO`, `Vision`, `CoreGraphics`, `UniformTypeIdentifiers`, `Photos`, `CryptoKit`, `Security`) and links system `sqlite3`.
- `RollpickCLI`: headless `rollpick` executable.
- `RollpickApp`: pure AppKit executable. Never import SwiftUI in `Sources/RollpickApp`; `mise run hygiene` enforces this invariant.
- `RollpickCoreTests`: Swift Testing contract tests.

## Gate

Run `mise run gate` before pushing. It runs `swift build`, `swift test`, and the pure-AppKit hygiene check with warnings treated as errors. `hk.pkl` installs the same gate as a pre-push hook.

## Public record

This repository is public. Keep code, commits, tests, fixtures, comments, issues, and documentation free of personal data, machine or host names, absolute user paths, private service details, collection sizes, credentials, and secrets. Use generic paths and synthetic fixtures.

## Engineering rules

- Keep contracts `Sendable`, `Codable`, and `Equatable` unless a type is explicitly transport-only.
- Prefer value types and system frameworks; do not add package dependencies without a clear need.
- Question-level answer caching must use `RubricLoader` canonical hashes so rubric edits invalidate exactly the affected prompts.
- XMP writing must preserve existing metadata and merge only the fields Rollpick owns.
- Track future work in GitHub Issues rather than durable plan files.
