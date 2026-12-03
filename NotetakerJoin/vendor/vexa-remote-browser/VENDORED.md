# Vexa's browser-launch helpers (vendored)

Two files from the `remote-browser` module of [Vexa](https://github.com/Vexa-ai/vexa). Hootnote's join
helper (`../../src/main.ts`) uses them when it starts Chrome.

- **Source:** `core/meetings/modules/remote-browser/src` in github.com/Vexa-ai/vexa
- **Commit:** `6b26f7b921756d6db128d42cd70b4b7046381407` (4 November 2026), the same as `../vexa-join`
- **Licence:** Apache License 2.0, Copyright 2025-2026 Vexa.ai Inc. and the Vexa contributors.
  [LICENSE](LICENSE) and [NOTICE](NOTICE) are copied unchanged.

The two files, both unchanged copies from that commit:

- `src/args.ts`: a Chrome settings list (`getAuthenticatedBrowserArgs`).
- `src/sandbox.ts`: keeps Chrome's sandbox on (`launchWithSandbox`) and gives Chrome a short list of
  environment variables (`browserEnv`).
