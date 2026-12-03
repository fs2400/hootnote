# Vexa's meeting-joining code (vendored)

This folder holds source files from the joining layer of [Vexa](https://github.com/Vexa-ai/vexa), an
open-source meeting bot. Hootnote's notetaker uses them to get into Zoom, Microsoft Teams and Google Meet
calls.

- **Source:** `core/meetings/modules/join/src` in github.com/Vexa-ai/vexa
- **Commit:** `6b26f7b921756d6db128d42cd70b4b7046381407` (4 November 2026)
- **Licence:** Apache License 2.0, Copyright 2025-2026 Vexa.ai Inc. and the Vexa contributors.
  The licence text is [LICENSE](LICENSE) and Vexa's notice is [NOTICE](NOTICE), both copied unchanged.

The files under `src/` are unchanged copies from that commit.

## Updating

Copy the same files from a newer Vexa commit over `src/`, update the commit above, and run
`scripts/build_notetaker_join.sh` and `Hootnote --notetaker-test` to check.
