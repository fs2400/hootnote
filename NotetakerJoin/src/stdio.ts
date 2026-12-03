/**
 * stdout carries only the messages Hootnote reads (one JSON object per line, written by `emit`).
 * Vexa's join code logs with console.log, so every console method is sent to stderr instead, which
 * Hootnote keeps for its log. Imported first by main.ts, so it's in place before any other code runs.
 */
function text(parts: unknown[]): string {
  return parts.map((p) => {
    if (typeof p === "string") return p;
    if (p instanceof Error) return p.stack || p.message;
    try { return JSON.stringify(p); } catch { return String(p); }
  }).join(" ");
}

const toStderr = (...parts: unknown[]): void => { process.stderr.write(text(parts) + "\n"); };
console.log = toStderr;
console.info = toStderr;
console.warn = toStderr;
console.error = toStderr;
console.debug = toStderr;

/** One message to Hootnote. */
export function emit(event: Record<string, unknown>): void {
  process.stdout.write(JSON.stringify(event) + "\n");
}

/** The last message: resolves once it has been handed to the pipe, so exiting right after doesn't lose it. */
export function emitLast(event: Record<string, unknown>): Promise<void> {
  return new Promise((resolve) => process.stdout.write(JSON.stringify(event) + "\n", () => resolve()));
}
