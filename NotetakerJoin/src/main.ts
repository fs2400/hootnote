/**
 * Hootnote's notetaker join helper.
 *
 * Hootnote runs this with Node when you click "Record with notetaker". It starts Google Chrome the way
 * Vexa's bot does (vendor/vexa-remote-browser and vendor/vexa-join, Apache-2.0), with a throwaway
 * profile and its window out of sight. Chrome's camera is the notetaker card (a video file), its
 * microphone is silence, and everything it would play is muted; the Mac's real camera and microphone
 * are never used. Vexa's join code then gets it into the Zoom, Teams or Meet call. This file starts
 * Chrome, turns the card on once it's in, reports progress and leaves when asked.
 *
 * The launcher: Vexa's own (remote-browser/src/browser.ts, launchPersistentBrowser) loads a "stealth"
 * plugin the moment it is imported, so it can't be called without it. startChrome below makes the same
 * launch call with Vexa's own settings lists and sandbox handling, and differs only as LAUNCH_DIFFERENCES
 * says: three pieces that hide automation are left out, and five things are needed on a Mac. Chrome
 * therefore runs in its normal automation mode: the notetaker joins as what it is, an automated guest
 * under its configured name, and each meeting's own rules for bots (waiting for the host's approval, or
 * being blocked) apply. When a meeting refuses or blocks it, this stops and reports what the page said.
 *
 * Talking to Hootnote:
 *  - stdin, first line: the job, as JSON (see Job). Then one command per line: "leave", "show", "hide",
 *    "shot" (a picture of the page, for checking a join).
 *    stdin closing (Hootnote quit or crashed) means leave.
 *  - stdout: one JSON object per line (see stdio.ts). Vexa's own log goes to stderr.
 */
import { emit, emitLast } from "./stdio";
import { chromium, type BrowserContext, type Page } from "playwright-core";
import { execFileSync } from "child_process";
import * as fs from "fs";
import * as http from "http";
import * as os from "os";
import * as path from "path";
import * as readline from "readline";
import {
  joinMeeting,
  resolvePlatform,
  leaveMicrosoftTeams,
  leaveZoomMeeting,
  leaveGoogleMeet,
  startTeamsRemovalMonitor,
  startZoomRemovalMonitor,
  startGoogleRemovalMonitor,
  AdmissionError,
  AuthSessionError,
  GoogleJoinRefusedError,
  TeamsJoinRedirectError,
  TeamsPreJoinBlockedError,
  getJoinBrowserArgs,
  type BotConfig,
  type Platform,
} from "../vendor/vexa-join/src/index";
import { getAuthenticatedBrowserArgs } from "../vendor/vexa-remote-browser/src/args";
import { browserEnv, launchWithSandbox, NO_SANDBOX_ARGS } from "../vendor/vexa-remote-browser/src/sandbox";

interface Job {
  mode?: "join" | "selftest";
  meetingUrl?: string;
  platform?: Platform;
  botName?: string;
  /** The card, as an .mjpeg or .y4m file: what Chrome's camera shows. */
  video: string;
  /** Silence, as a .wav file: what Chrome's microphone hears. */
  audio: string;
  waitingRoomTimeoutMs?: number;
  /** Start with the window on screen (for watching a join). */
  show?: boolean;
  /** Folder for pictures: selftest.png, and shot-N.png for each "shot" command. */
  out?: string;
}

/** Far off every display. */
const OFF_SCREEN = -32000;
const WINDOW = { width: 1280, height: 800 };

let context: BrowserContext | null = null;
let page: Page | null = null;
let profile: string | null = null;
let platform: Platform | null = null;
let botConfig: BotConfig | null = null;
let inCall = false;
let ending = false;
let stopMonitor: (() => void) | null = null;
let chrome: number | null = null;
let shown = false;

// MARK: - Chrome

/**
 * Every way this launch differs from Vexa's (capture-bridge.ts launchBrowser → remote-browser
 * launchPersistentBrowser, for a guest bot). Reported in the "started" message.
 */
const LAUNCH_DIFFERENCES = {
  leftOut: [
    "the stealth plugin (playwright-extra + puppeteer-extra-plugin-stealth): hides that Chrome is automated",
    "--disable-blink-features=AutomationControlled and dropping --enable-automation: hide that Chrome is automated",
    "the script that reports an invented graphics chip, memory size and chrome.runtime",
  ],
  joining: [
    "Google Meet is asked once. Vexa asks again, up to 10 times, when Meet answers \"You can't join this video call\"; a meeting that doesn't admit guests gives that same answer, so the helper stops at the first and reports it",
  ],
  forTheMac: [
    "the installed Google Chrome (channel 'chrome') in place of Playwright's own Chromium build",
    "--use-fake-device-for-media-stream with the card and a silent file as camera and microphone: Vexa's list names no stand-in devices because its servers have none, and on a Mac Chrome would open the real ones",
    "--mute-audio and --disable-audio-output: the call must not play a second time through the Mac's speakers or reach Hootnote's recording, so Chrome opens no sound output at all",
    "the window is placed off screen and Chrome is hidden: Vexa's runs on a virtual display nobody sees",
    "frames in the page may not load msteams: or zoommtg: addresses: where the Teams app is installed, Teams' first page asks macOS to open it, Chrome shows its \"Open Microsoft Teams?\" prompt, and the page stops receiving clicks (Vexa's servers have no such app)",
  ],
};

/** The flag in Vexa's lists that hides automation. */
const HIDES_AUTOMATION = "--disable-blink-features=AutomationControlled";
/** Vexa points Chrome's camera at nothing; Hootnote's is the card. */
const VEXA_CAMERA_FILE = "--use-file-for-fake-video-capture=";

/**
 * Chrome's settings: Vexa's two lists as shipped and in Vexa's order (remote-browser's, then the join
 * layer's), minus the one flag that hides automation, with the card as the camera and the Mac's needs
 * added at the end.
 */
function chromeArgs(job: Job): string[] {
  const vexa = [...getAuthenticatedBrowserArgs(), ...getJoinBrowserArgs()]
    .filter((a) => a !== HIDES_AUTOMATION && !a.startsWith(VEXA_CAMERA_FILE));
  return [
    ...vexa,
    "--use-fake-device-for-media-stream",
    `${VEXA_CAMERA_FILE}${job.video}`,
    `--use-file-for-fake-audio-capture=${job.audio}`,
    "--mute-audio",
    "--disable-audio-output",
    `--window-size=${WINDOW.width},${WINDOW.height}`,
    job.show ? "--window-position=80,60" : `--window-position=${OFF_SCREEN},${OFF_SCREEN}`,
  ];
}

/**
 * Runs in every page and frame before the page's own code. A meeting page must not hand the meeting to
 * a desktop app: Teams' first page loads a hidden frame with a web+msteams: address, and on a Mac with
 * Teams installed Chrome then shows "Open Microsoft Teams?" and passes the page no clicks until it's
 * answered, which nobody can do in a hidden window. Frames are refused those addresses, so the prompt
 * never appears. (Seen on Teams, December 2026: "Continue on this browser" got no click without this.)
 */
function refuseDesktopAppHandoff(): void {
  const outside = (v: unknown) => /^\s*(web\+)?(msteams|ms-teams|zoommtg|zoomus)\s*:/i.test(String(v));
  try {
    const d = Object.getOwnPropertyDescriptor(HTMLIFrameElement.prototype, "src")!;
    Object.defineProperty(HTMLIFrameElement.prototype, "src", {
      configurable: true,
      enumerable: d.enumerable,
      get: d.get,
      set(v) { if (!outside(v)) d.set!.call(this, v); },
    });
    const setAttribute = Element.prototype.setAttribute;
    Element.prototype.setAttribute = function (name: string, value: string) {
      if (this instanceof HTMLIFrameElement && String(name).toLowerCase() === "src" && outside(value)) return;
      return setAttribute.call(this, name, value);
    };
  } catch { /* the page then behaves as it would have */ }
}

async function startChrome(job: Job): Promise<void> {
  profile = fs.mkdtempSync(path.join(os.tmpdir(), "hootnote-notetaker-"));
  const dataDir = profile;
  const args = chromeArgs(job);
  const frontBefore = frontmostPid();
  // The same call as Vexa's launchPersistentBrowser, without `ignoreDefaultArgs: ['--enable-automation']`
  // and with `channel` (see LAUNCH_DIFFERENCES). Vexa's launchWithSandbox keeps Chrome's sandbox on.
  const { result, sandboxed } = await launchWithSandbox(args, (sandbox) =>
    chromium.launchPersistentContext(dataDir, {
      channel: "chrome",
      headless: false,
      chromiumSandbox: sandbox,
      args: [...(sandbox ? [] : NO_SANDBOX_ARGS), ...args],
      env: browserEnv(),
      viewport: null,
      locale: "en-US",
    }), { log: (line) => console.log(line) });
  context = result;
  await context.addInitScript(refuseDesktopAppHandoff);
  page = context.pages()[0] ?? (await context.newPage());
  chrome = chromePid();
  context.on("close", () => { void end("closed"); });
  page.on("crash", () => { void end("crashed"); });
  shown = !!job.show;
  const bounds = await placeWindow(shown);
  if (!shown) hideChrome(frontBefore);
  emit({
    type: "started",
    chromePid: chrome,
    window: bounds,
    hidden: !shown && chromeIsHidden(),
    launcher: {
      startedBy: "Hootnote's launcher (NotetakerJoin/src/main.ts), making Vexa's launch call. Not Vexa's launchPersistentBrowser.",
      playwrightCore: playwrightVersion(),
      chrome: context.browser()?.version() ?? null,
      sandboxed,
      args,
      ...LAUNCH_DIFFERENCES,
    },
  });
}

function playwrightVersion(): string | null {
  try { return require("playwright-core/package.json").version; } catch { return null; }
}

/** The pid of the Chrome this helper started (its direct child). */
function chromePid(): number | null {
  try {
    const out = execFileSync("/bin/ps", ["-Ao", "pid=,ppid=,comm="], { encoding: "utf8" });
    for (const line of out.split("\n")) {
      const m = line.trim().match(/^(\d+)\s+(\d+)\s+(.*)$/);
      if (m && Number(m[2]) === process.pid && /Google Chrome/.test(m[3])) return Number(m[1]);
    }
  } catch { /* not essential */ }
  return null;
}

// macOS keeps part of a titled window on a display however far off it's placed, so the window alone
// can't be put out of sight. Hiding the app (as Cmd-H does) can: its pages keep running and count as
// visible, and hidden apps aren't in screen shares. These run AppKit through osascript; they send no
// Apple events, so macOS asks no permission.

function appKit(script: string): string {
  try {
    return execFileSync("/usr/bin/osascript", ["-l", "JavaScript", "-e", `ObjC.import("AppKit"); ${script}`],
      { encoding: "utf8", timeout: 5000 }).trim();
  } catch (e: any) {
    console.log(`[Hootnote] AppKit call failed: ${String(e?.message ?? e).split("\n")[0]}`);
    return "";
  }
}

function frontmostPid(): number | null {
  const pid = Number(appKit("$.NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier"));
  return Number.isFinite(pid) && pid > 0 ? pid : null;
}

/** Hides the helper's Chrome and gives the keyboard back to the app that had it. */
function hideChrome(giveFocusTo?: number | null): void {
  if (!chrome) return;
  appKit(`const a = $.NSRunningApplication.runningApplicationWithProcessIdentifier(${chrome}); a.isNil() ? false : a.hide`);
  if (giveFocusTo && giveFocusTo !== chrome && frontmostPid() === chrome) {
    appKit(`const a = $.NSRunningApplication.runningApplicationWithProcessIdentifier(${giveFocusTo}); a.isNil() ? false : a.activateWithOptions(0)`);
  }
}

function unhideChrome(): void {
  if (!chrome) return;
  appKit(`const a = $.NSRunningApplication.runningApplicationWithProcessIdentifier(${chrome}); a.isNil() ? false : (a.unhide, a.activateWithOptions(2))`);
}

function chromeIsHidden(): boolean {
  if (!chrome) return false;
  return appKit(`const a = $.NSRunningApplication.runningApplicationWithProcessIdentifier(${chrome}); a.isNil() ? false : a.hidden`) === "true";
}

/** Puts the window on screen (for you to finish something) or back off screen. */
async function placeWindow(onScreen: boolean): Promise<Record<string, unknown> | null> {
  if (!page || !context) return null;
  const cdp = await context.newCDPSession(page);
  try {
    const { windowId } = await cdp.send("Browser.getWindowForTarget");
    await cdp.send("Browser.setWindowBounds", { windowId, bounds: { windowState: "normal" } });
    await cdp.send("Browser.setWindowBounds", {
      windowId,
      bounds: onScreen
        ? { left: 80, top: 60, ...WINDOW }
        : { left: OFF_SCREEN, top: OFF_SCREEN, ...WINDOW },
    });
    const { bounds } = await cdp.send("Browser.getWindowBounds", { windowId });
    return bounds as unknown as Record<string, unknown>;
  } catch (e: any) {
    console.log(`[Hootnote] couldn't place the window: ${e?.message ?? e}`);
    return null;
  } finally {
    await cdp.detach().catch(() => {});
  }
}

async function show(): Promise<void> {
  shown = true;
  const bounds = await placeWindow(true);
  unhideChrome();
  emit({ type: "window", shown: true, bounds });
}

async function hide(): Promise<void> {
  shown = false;
  const bounds = await placeWindow(false);
  hideChrome();
  emit({ type: "window", shown: false, bounds, hidden: chromeIsHidden() });
}

/** Vexa's Meet join brings its page to the front, which un-hides Chrome; put it back out of sight. */
function keepHidden(): void {
  if (!shown && chrome && !ending && !chromeIsHidden()) hideChrome();
}

// MARK: - Joining

async function join(job: Job): Promise<void> {
  if (!job.meetingUrl) return end("join_failure", null, "No meeting link was given");
  // Vexa's own setting for how many times a Google Meet is asked (googlemeet/refusal.ts, default 10).
  // Meet's "You can't join this video call" is what a meeting that doesn't admit guests answers, as well
  // as a refusal Vexa found to come and go. The notetaker asks once, stops and reports it; you can send
  // it again from the notetaker button.
  if (!process.env.VEXA_GOOGLE_JOIN_MAX_KNOCKS) process.env.VEXA_GOOGLE_JOIN_MAX_KNOCKS = "1";
  platform = job.platform ?? resolvePlatform(job.meetingUrl);
  const wait = job.waitingRoomTimeoutMs ?? 15 * 60_000;
  botConfig = { platform, botName: job.botName, automaticLeave: { waitingRoomTimeout: wait } };
  try {
    const result = await joinMeeting(page!, {
      meetingUrl: job.meetingUrl,
      platform,
      botName: job.botName,
      waitingRoomTimeoutMs: wait,
      // Plain clicks. Vexa's other mode for Meet moves the mouse with xdotool on an X11 display, which a
      // Mac doesn't have; Vexa itself falls back to plain clicks where that's missing.
      uiInteractionMode: "synthetic",
      hooks: {
        onState: (state, detail) => {
          if (!ending) emit({ type: "state", state, detail: brief(detail) });
          keepHidden();
        },
      },
    });
    if (ending) return;
    if (!result.admitted) return end("lobby_timeout", await pageMessage());
    inCall = true;
    emit({ type: "state", state: "admitted" });
    keepHidden();
    const monitor = platform === "teams" ? startTeamsRemovalMonitor
      : platform === "zoom" ? startZoomRemovalMonitor
      : platform === "google_meet" ? startGoogleRemovalMonitor : null;
    if (monitor) stopMonitor = monitor(page!, () => { void end("removed"); });
    await ensureCameraOn();
    await ensureMicMuted();
  } catch (e: any) {
    if (ending) return;
    const code = classify(e);
    const said = await pageMessage();
    await end(code, said, firstLine(e));
  }
}

/** Vexa's typed failures, as the reasons Hootnote shows. */
function classify(e: any): string {
  if (e instanceof TeamsJoinRedirectError) return "sign_in_required";
  if (e instanceof TeamsPreJoinBlockedError) return "name_refused";
  if (e instanceof AuthSessionError) return "google_account_required";
  if (e instanceof GoogleJoinRefusedError) return "refused";
  if (e instanceof AdmissionError) {
    switch (e.outcome) {
      case "denial": return "refused";
      case "lobby_timeout": return "lobby_timeout";
      case "auth_session_missing": return "google_account_required";
      default: return "join_failure";
    }
  }
  return "join_failure";
}

/**
 * The words the meeting page is showing (a heading or alert, such as why it won't let the notetaker
 * in), so a refusal or a block is reported in the meeting's own words. At most 200 characters, no links.
 */
async function pageMessage(): Promise<string | null> {
  if (!page || page.isClosed()) return null;
  try {
    const text = await page.evaluate(() => {
      const picks: string[] = [];
      const sel = 'h1, h2, h3, [role="alert"], [role="alertdialog"], [role="dialog"] [role="heading"], [aria-live="assertive"], [aria-live="polite"]';
      for (const el of Array.from(document.querySelectorAll(sel))) {
        const r = (el as HTMLElement).getBoundingClientRect();
        if (r.width === 0 || r.height === 0) continue;
        const t = ((el as HTMLElement).innerText || "").replace(/\s+/g, " ").trim();
        if (t.length < 4 || t.length > 160 || picks.includes(t)) continue;
        picks.push(t);
        if (picks.length >= 4) break;
      }
      // A sentence says why; short status lines beside it ("Video now stopped") are left out.
      const sentences = picks.filter((t) => t.length >= 30);
      return (sentences.length ? sentences.slice(0, 2) : picks.slice(0, 3)).join(" / ");
    });
    return text ? text.replace(/https?:\/\/\S+/g, "").slice(0, 200) : null;
  } catch {
    return null;
  }
}

// MARK: - In the call

/** Each platform's camera button, as "turn it on" and "it's on" (the button then offers to turn it off). */
const CAMERA: Record<string, { on: string[]; isOn: string[] }> = {
  teams: {
    on: ['button[aria-label*="Turn on camera"]', 'button[aria-label*="Turn camera on"]',
         'button[aria-label*="Turn on video"]', 'button[aria-label*="Turn video on"]'],
    isOn: ['button[aria-label*="Turn off camera"]', 'button[aria-label*="Turn camera off"]',
           'button[aria-label*="Turn off video"]', 'button[aria-label*="Turn video off"]'],
  },
  zoom: {
    on: ['button[aria-label="start my video"]', 'button[aria-label*="Start Video" i]'],
    isOn: ['button[aria-label="stop my video"]', 'button[aria-label*="Stop Video" i]'],
  },
  google_meet: {
    on: ['[role="button"][aria-label*="Turn on camera" i]', 'button[aria-label*="Turn on camera" i]'],
    isOn: ['[role="button"][aria-label*="Turn off camera" i]', 'button[aria-label*="Turn off camera" i]'],
  },
};

/** Each platform's microphone button: "mute it" and "it's muted". The microphone is silent either way. */
const MIC: Record<string, { mute: string[]; isMuted: string[] }> = {
  teams: {
    mute: ['button[aria-label="Mute mic"]', 'button[aria-label^="Mute mic"]', 'button[aria-label="Mute"]'],
    isMuted: ['button[aria-label="Unmute mic"]', 'button[aria-label^="Unmute mic"]', 'button[aria-label="Unmute"]'],
  },
  zoom: {
    mute: ['button[aria-label="mute my microphone"]'],
    isMuted: ['button[aria-label="unmute my microphone"]'],
  },
  google_meet: {
    mute: ['[role="button"][aria-label*="Turn off microphone" i]', 'button[aria-label*="Turn off microphone" i]'],
    isMuted: ['[role="button"][aria-label*="Turn on microphone" i]', 'button[aria-label*="Turn on microphone" i]'],
  },
};

async function visible(selectors: string[]): Promise<boolean> {
  if (!page) return false;
  return page.locator(selectors.join(", ")).first().isVisible().catch(() => false);
}

async function click(selectors: string[]): Promise<void> {
  if (!page) return;
  await page.locator(selectors.join(", ")).first().click({ timeout: 3000 }).catch(() => {});
}

/**
 * Vexa's join turns the camera off before joining, to be unobtrusive. The notetaker's camera is how the
 * call sees that notes are being taken, so it's turned on once the notetaker is in.
 */
async function ensureCameraOn(): Promise<void> {
  const c = platform ? CAMERA[platform] : undefined;
  if (!c) return;
  const until = Date.now() + 30_000;
  while (!ending && Date.now() < until) {
    if (await visible(c.isOn)) { emit({ type: "camera", on: true }); return; }
    if (await visible(c.on)) await click(c.on);
    await page?.waitForTimeout(1500).catch(() => {});
  }
  if (!ending) emit({ type: "camera", on: false });
}

async function ensureMicMuted(): Promise<void> {
  const m = platform ? MIC[platform] : undefined;
  if (!m) return;
  const until = Date.now() + 10_000;
  while (!ending && Date.now() < until) {
    if (await visible(m.isMuted)) return;
    if (await visible(m.mute)) await click(m.mute);
    await page?.waitForTimeout(1000).catch(() => {});
  }
}

// MARK: - Pictures

let shots = 0;

/** For checking a join: saves a picture of the page to the job's `out` folder and says what the page shows. */
async function shot(): Promise<void> {
  if (!page || page.isClosed() || !job?.out) return;
  shots += 1;
  const file = path.join(job.out, `shot-${shots}.png`);
  let saved = true;
  try {
    fs.mkdirSync(job.out, { recursive: true });
    await page.screenshot({ path: file, timeout: 10_000 });
  } catch (e: any) {
    saved = false;
    console.log(`[Hootnote] couldn't take a picture: ${firstLine(e)}`);
  }
  const c = platform ? CAMERA[platform] : undefined;
  const camera = !c ? "unknown" : (await visible(c.isOn)) ? "on" : (await visible(c.on)) ? "off" : "no camera button";
  emit({ type: "shot", file: saved ? file : null, says: await pageMessage(), camera, hidden: chromeIsHidden() });
}

// MARK: - Leaving

/**
 * Ends the helper: clicks Leave if it's in the call (so its tile goes at once), closes Chrome, deletes
 * the profile, says why, and exits. `code` is the reason (left, removed, lobby_timeout, refused,
 * sign_in_required, name_refused, google_account_required, join_failure, no_chrome, chrome_failed,
 * closed, crashed); `said` is what the meeting page was showing, in its own words; `detail` is for the log.
 */
async function end(code: string, said?: string | null, detail?: string | null): Promise<void> {
  if (ending) return;
  ending = true;
  try { stopMonitor?.(); } catch { /* already stopped */ }
  if (inCall && page && !page.isClosed() && platform) {
    const leave = platform === "teams" ? leaveMicrosoftTeams(page, botConfig ?? undefined, "manual_leave")
      : platform === "zoom" ? leaveZoomMeeting(page, botConfig ?? undefined)
      : platform === "google_meet" ? leaveGoogleMeet(page, botConfig ?? undefined, "manual_leave")
      : Promise.resolve(true);
    await withTimeout(leave, 10_000);
  }
  if (context) await withTimeout(context.close(), 8000);
  if (profile) { try { fs.rmSync(profile, { recursive: true, force: true }); } catch { /* temp folder */ } }
  await emitLast({ type: "end", code, said: said ?? undefined, detail: detail ?? undefined });
  process.exit(0);
}

function withTimeout<T>(p: Promise<T>, ms: number): Promise<T | undefined> {
  return Promise.race([p.catch(() => undefined), new Promise<undefined>((r) => setTimeout(() => r(undefined), ms))]);
}

// MARK: - Self-test

/**
 * Checks Chrome's side without a meeting: opens a local page that asks for the camera and microphone the
 * way a meeting does, and reports what it gets (the card's colours, the device names, how loud the
 * microphone is), with a picture of the page.
 */
async function selftest(job: Job): Promise<void> {
  const server = http.createServer((_, res) => {
    res.writeHead(200, { "content-type": "text/html" });
    res.end(`<!doctype html><title>Hootnote notetaker self-test</title><body style="margin:0;background:#888">
      <video id="v" autoplay playsinline muted style="width:640px;height:360px;display:block"></video></body>`);
  });
  await new Promise<void>((r) => server.listen(0, "127.0.0.1", () => r()));
  const port = (server.address() as any).port;
  await page!.goto(`http://127.0.0.1:${port}/`);
  const results = await page!.evaluate(async () => {
    const r: Record<string, unknown> = {};
    const stream = await navigator.mediaDevices.getUserMedia({ video: { width: 1280, height: 720 }, audio: true });
    const video = stream.getVideoTracks()[0];
    const audio = stream.getAudioTracks()[0];
    r.videoLabel = video?.label;
    r.audioLabel = audio?.label;
    r.videoSettings = video?.getSettings();
    const v = document.getElementById("v") as HTMLVideoElement;
    v.srcObject = stream;
    await v.play();
    await new Promise((res) => setTimeout(res, 2000));
    const c = document.createElement("canvas");
    c.width = v.videoWidth;
    c.height = v.videoHeight;
    const g = c.getContext("2d")!;
    g.drawImage(v, 0, 0);
    const px = (x: number, y: number) => Array.from(g.getImageData(x, y, 1, 1).data.slice(0, 3));
    r.frameSize = [c.width, c.height];
    r.cornerColour = px(8, 8);
    const d = g.getImageData(0, 0, c.width, c.height).data;
    let sum = 0, n = 0, dark = 0;
    for (let i = 0; i < d.length; i += 4 * 61) {
      const b = (d[i] + d[i + 1] + d[i + 2]) / 3;
      sum += b; n++; if (b < 100) dark++;
    }
    r.meanBrightness = Math.round(sum / n);
    r.darkShare = Math.round((dark / n) * 1000) / 1000;
    const ac = new AudioContext();
    await ac.resume();
    const analyser = ac.createAnalyser();
    analyser.fftSize = 2048;
    ac.createMediaStreamSource(stream).connect(analyser);
    const buf = new Float32Array(2048);
    let peak = 0;
    for (let i = 0; i < 20; i++) {
      await new Promise((res) => setTimeout(res, 50));
      analyser.getFloatTimeDomainData(buf);
      for (const x of buf) peak = Math.max(peak, Math.abs(x));
    }
    r.audioPeak = peak;
    r.audioContextState = ac.state;
    r.devices = (await navigator.mediaDevices.enumerateDevices()).map((x) => `${x.kind}: ${x.label}`);
    let frames = 0;
    const count = () => { frames++; (v as any).requestVideoFrameCallback(count); };
    (v as any).requestVideoFrameCallback(count);
    await new Promise((res) => setTimeout(res, 3000));
    r.cameraFramesIn3s = frames;
    r.visibility = document.visibilityState;
    r.webdriver = navigator.webdriver;
    r.userAgent = navigator.userAgent;
    return r;
  });
  if (job.out) {
    fs.mkdirSync(job.out, { recursive: true });
    await page!.screenshot({ path: path.join(job.out, "selftest.png") });
  }
  server.close();
  (results as any).chromeHidden = chromeIsHidden();
  emit({ type: "selftest", results });
  await end("selftest_done");
}

// MARK: - Helpers

function brief(detail: unknown): string | undefined {
  if (detail === undefined || detail === null) return undefined;
  try { return JSON.stringify(detail).replace(/https?:\/\/\S+/g, "").slice(0, 300); } catch { return undefined; }
}

function firstLine(e: any): string {
  return String(e?.message ?? e).split("\n")[0].replace(/https?:\/\/\S+/g, "").slice(0, 300);
}

// MARK: - Main

async function run(job: Job): Promise<void> {
  try {
    await startChrome(job);
  } catch (e: any) {
    const msg = firstLine(e);
    const missing = /Chromium distribution 'chrome' is not found|executable doesn't exist/i.test(msg);
    return end(missing ? "no_chrome" : "chrome_failed", null, msg);
  }
  if (job.mode === "selftest") return selftest(job);
  return join(job);
}

let job: Job | null = null;
const input = readline.createInterface({ input: process.stdin });
input.on("line", (line) => {
  const text = line.trim();
  if (!text) return;
  if (!job) {
    try { job = JSON.parse(text) as Job; } catch { void end("join_failure", null, "The job wasn't readable"); return; }
    run(job).catch((e) => end("join_failure", null, firstLine(e)));
    return;
  }
  if (text === "leave") void end("left");
  else if (text === "shot") void shot();
  else if (text === "show") void show();
  else if (text === "hide") void hide();
});
input.on("close", () => { void end("left"); });
process.on("SIGTERM", () => { void end("left"); });
process.on("SIGINT", () => { void end("left"); });
