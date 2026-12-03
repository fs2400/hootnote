# Vexa's meeting-joining code (vendored)

This folder is a copy of the joining layer of [Vexa](https://github.com/Vexa-ai/vexa), an open-source
meeting bot, used by Hootnote's notetaker to get into Zoom, Microsoft Teams and Google Meet calls.

- **Source:** `core/meetings/modules/join/src` in github.com/Vexa-ai/vexa
- **Commit:** `6b26f7b921756d6db128d42cd70b4b7046381407` (4 November 2026)
- **Licence:** Apache License 2.0, Copyright 2025-2026 Vexa.ai Inc. and the Vexa contributors.
  The licence text is [LICENSE](LICENSE) and Vexa's notice is [NOTICE](NOTICE), both copied unchanged.

## What was copied

Every source file under `src/` as it was at that commit, **unchanged**. Left out:

- the tests (`*.test.ts`, `__tests__/`, `__fixtures__/`), which need Vexa's own test setup;
- `node.ts` and `zoom-sdk/`, the native Zoom SDK backend, which needs Zoom's SDK and isn't used.

## What Hootnote does not use

- `googlemeet/humanized/` is copied but never runs: it moves the mouse with `xdotool` on an X11
  display, which a Mac doesn't have. The helper asks for plain clicks, which is also what Vexa falls
  back to where `xdotool` is missing.
- From the settings list in `browser-args.ts`, the helper drops `--disable-blink-features=AutomationControlled`
  (it hides that Chrome is automated) and replaces the empty camera file with the notetaker card.
  See `../vexa-remote-browser/VENDORED.md` for the launcher.

## What Hootnote sets differently

- `VEXA_GOOGLE_JOIN_MAX_KNOCKS` (Vexa's own setting, read by `googlemeet/refusal.ts`) is set to 1 by the
  helper; Vexa's default is 10. When Meet answers "You can't join this video call", Vexa asks again up
  to ten times, because it found that answer to come and go. A meeting that doesn't admit guests gives
  the same answer, and the notetaker has to stop and report a refusal, so it asks once.

## Updating

Copy the same folder from a newer Vexa commit over `src/` (leaving out the same files), update the
commit above, and run `scripts/build_notetaker_join.sh` and `Hootnote --notetaker-test` to check.
