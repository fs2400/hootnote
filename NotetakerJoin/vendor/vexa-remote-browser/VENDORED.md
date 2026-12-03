# Vexa's browser-launch helpers (vendored, in part)

Two files from the `remote-browser` module of [Vexa](https://github.com/Vexa-ai/vexa), the module
Vexa's bot starts its browser with. Hootnote's join helper (`../../src/main.ts`) uses them to start
Chrome the way Vexa does.

- **Source:** `core/meetings/modules/remote-browser/src` in github.com/Vexa-ai/vexa
- **Commit:** `6b26f7b921756d6db128d42cd70b4b7046381407` (4 November 2026), the same as `../vexa-join`
- **Licence:** Apache License 2.0, Copyright 2025-2026 Vexa.ai Inc. and the Vexa contributors.
  [LICENSE](LICENSE) and [NOTICE](NOTICE) are copied unchanged.

## What was copied, unchanged

- `src/args.ts`: Vexa's Chrome settings list for a bot (`getAuthenticatedBrowserArgs`).
- `src/sandbox.ts`: keeps Chrome's sandbox on (`launchWithSandbox`) and gives Chrome a short list of
  environment variables (`browserEnv`).

## What was not copied

- `src/browser.ts` (`launchPersistentBrowser`), Vexa's launcher. It loads the stealth plugin
  (`playwright-extra` with `puppeteer-extra-plugin-stealth`) the moment it is imported, removes Chrome's
  `--enable-automation` setting, and adds a script that reports an invented graphics chip. Those three
  things stop a meeting site from seeing that the browser is automated. Hootnote's notetaker joins as an
  automated guest, so its launcher makes the same launch call without them. The exact differences are
  listed in `LAUNCH_DIFFERENCES` in `../../src/main.ts` and sent to Hootnote each time Chrome starts.
- `session-store.ts`, `login.ts`, `navigation.ts`, `validate.ts`, `provision-cli.ts`: saved sign-ins for
  bots that join with an account. Hootnote's notetaker joins as a guest and has no account.
- The tests.
