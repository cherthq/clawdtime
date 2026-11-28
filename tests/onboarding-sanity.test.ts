/**
 * The onboarding sanity suite: the real release runtime, built, served from
 * 127.0.0.1, installed with scripts/install.sh into a new home folder, and set
 * up with the installed `clawdtime onboard`, through every path a person
 * takes. The harness (onboarding-sanity-harness.ts) says what is faked.
 *
 *   npm run test:onboarding:sanity
 *
 * It runs only when CLAWDTIME_ONBOARDING_SANITY=1: it builds the runtime once
 * for each commit (scripts/release/build-runtime.sh, about a minute), and it
 * starts real desktop services. It writes what it measured to
 * artifacts/onboarding-sanity/report.json and the Terminal text to
 * artifacts/onboarding-sanity/terminal.txt.
 */
import {
  existsSync,
  mkdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { join } from "node:path";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import {
  buildRelease,
  fakeInternet,
  freePort,
  person,
  releaseAs,
  releaseServer,
  SanityMac,
  workRoot,
  type Event,
  type FakeInternet,
  type OnboardRun,
  type Policy,
  type Release,
} from "./onboarding-sanity-harness.js";

const enabled = process.env.CLAWDTIME_ONBOARDING_SANITY === "1";

// Made-up keys: the fake providers know them. No real key is used.
const openaiKey = "sk-made-up-openai-key-for-setup-1";
const anthropicKey = "sk-ant-made-up-anthropic-key-for-setup-1";
const refusedKey = "sk-made-up-key-that-the-provider-refuses";

let release: Release;
let newer: Release;
let server: Awaited<ReturnType<typeof releaseServer>>;
let internet: FakeInternet;
const macs: SanityMac[] = [];
const measured: Record<string, unknown> = {};
const terminalText: string[] = [];

/** A new Mac with the release installed: the home folder of a new person. */
async function installed(
  name: string,
  options: { port?: number; panel?: boolean; release?: Release } = {},
) {
  const mac = new SanityMac(
    name,
    options.port ?? (await freePort()),
    internet,
    options.panel === false ? { panel: false } : {},
  );
  macs.push(mac);
  server.serve(options.release ?? release);
  const result = await mac.install(server.url);
  expect(result.code, result.output).toBe(0);
  return { mac, install: result };
}

/** The report row of a step. */
const row = (run: OnboardRun, id: string) =>
  run.done?.report?.find((one) => one.id === id);

/** Stops at a failure no test expects, so that a test never hangs. */
const strict =
  (policy: Policy, handled: (event: Event) => boolean = () => false): Policy =>
  (event, run) =>
    event.state === "failed" && !handled(event)
      ? { type: "cancel" }
      : policy(event, run);

/**
 * Plain words: no file path, no address, no internal name, no em dash or
 * en dash, and sentences of 25 words or fewer.
 */
function plainProblems(text: string): string[] {
  const problems: string[] = [];
  if (/[\u2013\u2014]/.test(text)) problems.push("a dash");
  if (/(^|\s)(~|\.{0,2})\/[\w.-]+/.test(text)) problems.push("a path");
  if (/https?:\/\/127\.0\.0\.1|localhost/.test(text))
    problems.push("a local address");
  if (
    /Simulation: |Task service|task service|desktop service|ClawdTimeTask(Panel|Capture)/.test(
      text,
    )
  )
    problems.push("an internal name");
  for (const sentence of text.split(/(?<=[.!?:])\s+/)) {
    const words = sentence.split(/\s+/).filter(Boolean).length;
    if (words > 25) problems.push(`${words} words: ${sentence}`);
  }
  return problems;
}

/** Every detail and every shown log of a run, in plain words. */
function expectPlain(run: OnboardRun, options: { logs?: "warn" | "all" } = {}) {
  const texts: string[] = [];
  for (const event of run.events) {
    if (event.type === "step" && event.detail) texts.push(event.detail);
    if (event.type === "step" && event.input?.prompt)
      texts.push(event.input.prompt);
    if (
      event.type === "log" &&
      (options.logs === "all" || event.level === "warn")
    )
      texts.push(event.message!);
  }
  for (const entry of run.done?.report ?? []) texts.push(entry.detail);
  const found = texts.flatMap((text) =>
    plainProblems(text).map((problem) => `${problem} in: ${text}`),
  );
  expect(found).toEqual([]);
}

describe.skipIf(!enabled)(
  "onboarding on a new Mac, with the real runtime",
  // A case installs a release, starts desktops and waits for them.
  { timeout: 240_000 },
  () => {
    beforeAll(async () => {
      release = buildRelease((line) => console.log(line));
      const [major, minor, patch] = release.version.split(".").map(Number);
      newer = releaseAs(release, `${major}.${minor}.${patch! + 1}`);
      server = await releaseServer();
      internet = await fakeInternet(join(workRoot, "certs"));
      internet.keys.add(openaiKey);
      internet.keys.add(anthropicKey);
    }, 600_000);

    // Each test ends what it started: no desktop runs into the next one.
    afterEach(async () => {
      for (const mac of macs) await mac.stopAll();
    }, 60_000);

    afterAll(async () => {
      for (const mac of macs) await mac.remove();
      await server?.close();
      await internet?.close();
      if (enabled) {
        mkdirSync(workRoot, { recursive: true });
        writeFileSync(
          join(workRoot, "report.json"),
          `${JSON.stringify(measured, null, 2)}\n`,
        );
        writeFileSync(join(workRoot, "terminal.txt"), terminalText.join("\n"));
      }
    }, 120_000);

    it("a fresh first run in the app goes to Start talking with three answers", async () => {
      const { mac, install } = await installed("fresh");
      // With no terminal, the installer says where to finish.
      expect(install.output).toContain(
        "Run clawdtime onboard in Terminal to finish setup.",
      );
      const requests = internet.requests.length;
      const run = await mac.onboard(
        ["--app"],
        strict(person(mac, { key: openaiKey })),
      );
      expect(run.code, run.stderr).toBe(0);
      expect(run.done?.ready).toBe(true);
      expect(run.done?.report?.map((one) => [one.id, one.state])).toEqual([
        ["preflight", "ready"],
        ["model", "ready"],
        ["desktop", "ready"],
        ["computer", "ready"],
        ["permissions", "ready"],
        ["ready", "ready"],
      ]);
      // The provider, the key, the yes to computer use. The switches in System
      // Settings are the one thing the person does outside setup.
      expect(run.answers).toBe(3);
      expect(run.outside).toBe(1);
      // One key check, and no other host.
      expect(internet.requests.slice(requests)).toEqual([
        { host: "api.openai.com", path: "/v1/models", status: 200 },
      ]);
      expect(internet.unexpected).toEqual([]);
      // The chat reads the stored key: no "no model key" at the desktop.
      expect(row(run, "desktop")?.detail).not.toMatch(/no model key/i);
      // The permission text names the app that System Settings lists.
      expect(run.last("permissions")?.detail ?? "").not.toMatch(
        /ClawdTimeTask/,
      );
      expect(
        run.steps("permissions").find((one) => one.state === "needs_input")
          ?.detail,
      ).toContain("turn on ClawdTime");
      expectPlain(run);
      // The keys file is the person's alone.
      expect(mac.read(".local/share/clawdtime/computer/keys.json")).toContain(
        openaiKey,
      );
      expect(run.stderr).not.toContain(openaiKey);
      expect(JSON.stringify(run.events)).not.toContain(openaiKey);

      // Start talking: the app starts the desktop with the chat open.
      const talk = await mac.startTalking(
        { CLAWDTIME_APP_BUNDLE: "/Applications/ClawdTime.app" },
        { keep: true },
      );
      expect(talk.ready, talk.output).toBe(true);
      expect(talk.panel).toMatch(
        /--config \S+ --chat app=\/Applications\/ClawdTime\.app/,
      );
      expect(mac.realHelpers()).toEqual([]);
      expect(mac.outsideConnections()).toEqual([]);
      measured.app = {
        setupMs: run.ms,
        startTalkingMs: talk.ms,
        timeToFirstChatMs: run.ms + talk.ms,
        answers: run.answers,
        systemSettingsChanges: run.outside,
      };

      // Run setup again while the app runs ClawdTime: every step is checked
      // again, and nothing is asked.
      const again = await mac.onboard(["--app"], strict(person(mac)));
      await talk.stop();
      expect(again.code, again.stderr).toBe(0);
      expect(again.answers).toBe(0);
      expect(row(again, "desktop")?.detail).toBe(
        "ClawdTime runs already. Its work is kept.",
      );
      expect(row(again, "model")?.detail).toBe(
        "A key for OpenAI is in the protected key store.",
      );
      measured.rerun = { setupMs: again.ms, answers: again.answers };
    });

    it("a rerun after a stop goes on where setup stopped", async () => {
      const { mac } = await installed("resume");
      const stopAt: Policy = (event, run) =>
        event.id === "computer"
          ? { type: "cancel" }
          : person(mac, { key: openaiKey })(event, run);
      const first = await mac.onboard(["--app"], strict(stopAt));
      expect(first.code).toBe(1);
      // The app's Stop ends the desktop that its setup started.
      expect(mac.service()).toBeUndefined();
      const second = await mac.onboard(
        ["--app"],
        strict(person(mac, { key: "" })),
      );
      expect(second.code, second.stderr).toBe(0);
      // The key is kept: only computer use is asked.
      expect(second.answers).toBe(1);
      expect(
        second.steps("model").some((one) => one.state === "needs_input"),
      ).toBe(false);
    });

    it("a Stop while ClawdTime starts ends what that start made, in the app and in Terminal", async () => {
      for (const app of [true, false]) {
        const { mac } = await installed(app ? "stop-app" : "stop-terminal");
        const run = await mac.onboard(
          app ? ["--app"] : [],
          strict((event, run) =>
            event.id === "desktop" && event.state === "in_progress"
              ? { type: "cancel" }
              : person(mac, { key: openaiKey })(event, run),
          ),
        );
        expect(run.code, run.stderr).toBe(1);
        // No service, and no panel with no service behind it.
        expect(
          mac.processes().map((one) => one.command),
          app ? "app" : "terminal",
        ).toEqual([]);
      }
    });

    it("each step can be skipped, and the report says what is left and how to finish it", async () => {
      const lines = {
        model:
          "No model key is stored, so ClawdTime cannot plan or chat yet. To add one later, run clawdtime onboard, or clawdtime keys set PROVIDER.",
        desktop:
          "ClawdTime does not run, so the chat and computer use do not work yet. To start it later, run clawdtime start, or clawdtime onboard.",
        computer:
          "Computer use stays off. Turn it on later: clawdtime computer on",
        permissions:
          "Screen Recording and Accessibility are not on yet, so ClawdTime cannot see or use this Mac. Turn them on in System Settings, then run clawdtime onboard.",
      };
      const results: Record<string, unknown> = {};
      for (const [id, line] of Object.entries(lines)) {
        const { mac } = await installed(`skip-${id}`);
        const run = await mac.onboard(
          ["--app"],
          strict(
            person(mac, {
              key: openaiKey,
              skip: [id],
              grant: id !== "permissions",
            }),
          ),
        );
        const ready = id === "computer" || id === "permissions";
        expect(run.code, `${id}: ${run.stderr}`).toBe(ready ? 0 : 2);
        expect(row(run, id), id).toEqual({
          id,
          state: "skipped",
          detail: line,
        });
        const title = run.last(id)?.title;
        expect(row(run, "ready")?.detail, id).toContain(
          `Skipped for now: ${title}.`,
        );
        expect(row(run, "ready")?.state, id).toBe(ready ? "ready" : "skipped");
        expectPlain(run);
        // A skip of the desktop while it starts leaves no process.
        if (id === "desktop") expect(mac.service()).toBeUndefined();
        // A skipped step is asked again on the next run.
        if (id === "model") {
          const again = await mac.onboard(
            ["--app"],
            strict(person(mac, { key: openaiKey })),
          );
          expect(again.code, again.stderr).toBe(0);
          expect(
            again.steps("model").some((one) => one.state === "needs_input"),
          ).toBe(true);
        }
        results[id] = { code: run.code, answers: run.answers };
        await mac.stopAll();
      }
      measured.skips = results;
    });

    it("a broken install without the panel can skip the check, and says so", async () => {
      const { mac } = await installed("no-panel", { panel: false });
      rmSync(
        join(
          mac.runtimes,
          release.version,
          "app",
          "native",
          "ClawdTimeTaskPanel",
        ),
      );
      // With no panel, no switch in System Settings can ever be on: the person
      // skips the permissions too.
      const run = await mac.onboard(
        ["--app"],
        strict(
          (event, run) =>
            event.state === "failed"
              ? { type: "action", action: "skip" }
              : person(mac, { key: openaiKey, skip: ["permissions"] })(
                  event,
                  run,
                ),
          () => true,
        ),
      );
      expect(run.code, run.stderr).toBe(2);
      expect(
        run.steps("preflight").find((one) => one.state === "failed")?.detail,
      ).toBe(
        "The ClawdTime panel is missing from this install. Install ClawdTime again, then try again.",
      );
      expect(row(run, "preflight")?.state).toBe("skipped");
      // The desktop says why it did not start, with no path.
      expect(
        run.steps("desktop").find((one) => one.state === "failed")?.detail,
      ).toBe(
        "The ClawdTime panel is missing from this install, so ClawdTime did not start. Install ClawdTime again, then try again.",
      );
      expectPlain(run);
    });

    it("finds a key in the environment and in the shell settings, and asks for none", async () => {
      const { mac } = await installed("keys");
      const fromEnvironment = await mac.onboard(
        ["--app", "--local"],
        strict(person(mac, { skip: ["desktop"] })),
        { env: mac.env({ OPENAI_API_KEY: openaiKey }) },
      );
      expect(row(fromEnvironment, "model")?.detail).toBe(
        "A key for OpenAI is set in OPENAI_API_KEY.",
      );
      expect(
        fromEnvironment
          .steps("model")
          .some((one) => one.state === "needs_input"),
      ).toBe(false);

      // The app starts from Finder with no shell variables: setup reads the
      // shell settings as text.
      writeFileSync(
        join(mac.home, ".zshrc"),
        `# made up\nexport PATH="$HOME/bin:$PATH"\nexport OPENAI_API_KEY="${openaiKey}"\n`,
      );
      const requests = internet.requests.length;
      const fromShell = await mac.onboard(
        ["--app"],
        strict(person(mac, { skip: ["desktop"] })),
      );
      expect(row(fromShell, "model")?.detail).toBe(
        "ClawdTime found your OpenAI key in your shell settings. It checked the key. It keeps the key in the protected key store.",
      );
      expect(
        fromShell.steps("model").some((one) => one.state === "needs_input"),
      ).toBe(false);
      expect(internet.requests.slice(requests)).toEqual([
        { host: "api.openai.com", path: "/v1/models", status: 200 },
      ]);
      expect(mac.read(".local/share/clawdtime/computer/keys.json")).toContain(
        openaiKey,
      );
      expect(JSON.stringify(fromShell.events)).not.toContain(".zshrc");
      expectPlain(fromShell);
    });

    it("a refused key in the shell settings is not used, and setup asks", async () => {
      const { mac } = await installed("shell-refused");
      writeFileSync(
        join(mac.home, ".zprofile"),
        `export OPENAI_API_KEY=${refusedKey}\n`,
      );
      const run = await mac.onboard(
        ["--app"],
        strict(person(mac, { key: openaiKey, skip: ["desktop"] })),
      );
      expect(
        run.events.some(
          (one) =>
            one.type === "log" &&
            one.message ===
              "OpenAI refused the key in your shell settings, so ClawdTime does not use it.",
        ),
      ).toBe(true);
      expect(row(run, "model")?.detail).toBe(
        "A key for OpenAI is in the protected key store.",
      );
      expect(
        mac.read(".local/share/clawdtime/computer/keys.json"),
      ).not.toContain(refusedKey);
    });

    it("an Anthropic key switches the provider, and an OpenAI key switches it back", async () => {
      const { mac } = await installed("anthropic");
      const run = await mac.onboard(
        ["--app"],
        strict(person(mac, { key: anthropicKey })),
      );
      expect(run.code, run.stderr).toBe(0);
      expect(
        run.events.some(
          (one) =>
            one.type === "log" &&
            one.message ===
              "This key is for Anthropic, so ClawdTime uses Anthropic.",
        ),
      ).toBe(true);
      // The chat's default model is of OpenAI: the chat follows the key.
      expect(row(run, "model")?.detail).toBe(
        "A key for Anthropic is in the protected key store. The chat uses Anthropic too.",
      );
      const model = await mac.clawdtime(["computer", "model", "--json"]);
      expect(model.output).toContain("anthropic/");
      expect(internet.requests.at(-1)).toEqual({
        host: "api.anthropic.com",
        path: "/v1/models",
        status: 200,
      });
      // The chat of the desktop can use the Anthropic key too.
      expect(row(run, "desktop")?.detail).not.toMatch(/no model key/i);
      expectPlain(run);
      measured.anthropic = {
        answers: run.answers,
        desktop: row(run, "desktop")?.detail,
      };

      // Anthropic chosen, an OpenAI key pasted: ClawdTime uses OpenAI.
      const { mac: back } = await installed("anthropic-back");
      const other = await back.onboard(
        ["--app"],
        strict(
          person(back, {
            provider: "anthropic",
            key: openaiKey,
            skip: ["desktop"],
          }),
        ),
      );
      expect(row(other, "model")?.detail).toBe(
        "A key for OpenAI is in the protected key store.",
      );
      expect(
        other.events.some(
          (one) =>
            one.message === "This key is for OpenAI, so ClawdTime uses OpenAI.",
        ),
      ).toBe(true);
    });

    it("a refused key is not stored, and setup asks again", async () => {
      const { mac } = await installed("refused");
      let pasted = 0;
      const run = await mac.onboard(
        ["--app"],
        strict((event, run) => {
          if (event.id === "model" && event.input?.kind === "secret")
            return { type: "input", value: pasted++ ? openaiKey : refusedKey };
          return person(mac, { skip: ["desktop"] })(event, run);
        }),
      );
      const asked = run
        .steps("model")
        .filter((one) => one.input?.kind === "secret");
      expect(asked).toHaveLength(2);
      expect(asked[1]!.detail).toBe(
        "OpenAI refused this key. Nothing was stored. Paste another key.",
      );
      expect(asked[0]!.question).not.toBe(asked[1]!.question);
      expect(row(run, "model")?.state).toBe("ready");
      expect(
        mac.read(".local/share/clawdtime/computer/keys.json"),
      ).not.toContain(refusedKey);
      // A pasted key with a space in it is refused before any check.
      const { mac: other } = await installed("refused-space");
      let typed = 0;
      const spaced = await other.onboard(
        ["--app"],
        strict((event, run) => {
          if (event.id === "model" && event.input?.kind === "secret")
            return { type: "input", value: typed++ ? openaiKey : "sk-made up" };
          return person(other, { skip: ["desktop"] })(event, run);
        }),
      );
      expect(
        spaced.steps("model").filter((one) => one.input?.kind === "secret")[1]
          ?.detail,
      ).toBe(
        "The key has a space, a line end or another character that a key does not have. Paste only the key. Nothing was stored.",
      );
    });

    it("offline, setup says plainly that it could not check the key, and goes on", async () => {
      const { mac } = await installed("offline");
      internet.offline = true;
      try {
        const run = await mac.onboard(
          ["--app"],
          strict(person(mac, { key: openaiKey })),
        );
        expect(run.code, run.stderr).toBe(0);
        const warned = run.events
          .filter((one) => one.type === "log" && one.level === "warn")
          .map((one) => one.message);
        expect(warned).toContain(
          "OpenAI could not be reached to check the key. It is stored anyway.",
        );
        // The report says it too: the key is not checked yet.
        expect(row(run, "model")?.detail).toBe(
          "A key for OpenAI is in the protected key store. OpenAI could not be reached to check it, so check the internet connection.",
        );
        expectPlain(run);
        measured.offline = {
          model: row(run, "model")?.detail,
          ready: row(run, "ready")?.detail,
        };
      } finally {
        internet.offline = false;
      }
    });

    it("a desktop that does not start says why and how to recover, and a retry works", async () => {
      // The default work folder that the person removed comes back by itself.
      const { mac } = await installed("work-folder");
      const first = await mac.onboard(
        ["--app"],
        strict(person(mac, { key: openaiKey })),
      );
      expect(first.code, first.stderr).toBe(0);
      await mac.stopAll();
      rmSync(join(mac.home, "clawdtime-work"), {
        recursive: true,
        force: true,
      });
      const again = await mac.onboard(["--app"], strict(person(mac)));
      expect(again.code, again.stderr).toBe(0);
      expect(again.answers).toBe(0);
      expect(
        again.events.some(
          (one) =>
            one.message ===
            "The folder that ClawdTime works in was gone. Setup made it again, empty.",
        ),
      ).toBe(true);

      // A folder that the person chose is never made: setup says why, and a
      // retry works once the folder is back.
      const { mac: chosen } = await installed("start-fails");
      const project = join(chosen.home, "code", "my-project");
      mkdirSync(project, { recursive: true, mode: 0o700 });
      const own = await chosen.clawdtime([
        "start",
        "--project",
        project,
        "--tucked",
        "true",
      ]);
      expect(own.code, own.output).toBe(0);
      await chosen.stopAll();
      rmSync(project, { recursive: true, force: true });
      let retried = false;
      const run = await chosen.onboard(
        ["--app"],
        strict(
          (event, run) => {
            if (event.id === "desktop" && event.state === "failed") {
              if (retried) return { type: "cancel" };
              retried = true;
              mkdirSync(project, { recursive: true, mode: 0o700 });
              return { type: "action", action: "retry" };
            }
            return person(chosen, { key: openaiKey })(event, run);
          },
          (event) => event.id === "desktop",
        ),
      );
      const failed = run.steps("desktop").find((one) => one.state === "failed");
      expect(failed?.recovery).toEqual({ label: "Try again", action: "retry" });
      expect(failed?.detail).toBe(
        "The folder that ClawdTime works in is gone, so ClawdTime did not start. Make the folder again or connect its disk, then try again.",
      );
      expect(failed?.details?.join(" ")).toContain(project);
      expect(row(run, "desktop")?.state).toBe("ready");
      expect(run.code, run.stderr).toBe(0);
      measured.desktopFailure = {
        detail: failed?.detail,
        details: failed?.details,
      };
    });

    it("with another ClawdTime running, setup offers to use it or to stop it", async () => {
      const port = await freePort();
      const { mac: other } = await installed("other", { port });
      const started = await other.onboard(
        ["--app"],
        strict(person(other, { key: openaiKey })),
      );
      expect(started.code, started.stderr).toBe(0);
      const before = other.service();
      expect(before).toBeDefined();

      // Use it: setup goes on with the running ClawdTime.
      const { mac: use } = await installed("use-other", { port });
      const choices: string[] = [];
      const used = await use.onboard(
        ["--app"],
        strict((event, run) => {
          if (event.id === "desktop" && event.input?.kind === "choice") {
            choices.push(...event.input.options!.map((one) => one.label));
            return { type: "input", value: "use" };
          }
          return person(use, { key: openaiKey })(event, run);
        }),
      );
      expect(choices).toEqual([
        "Use the running ClawdTime",
        "Stop it and try again",
        "Try again",
      ]);
      expect(used.code, used.stderr).toBe(0);
      expect(row(used, "desktop")?.detail).toBe(
        "ClawdTime runs already. Its work is kept.",
      );
      expect(other.service()?.pid).toBe(before!.pid);
      expectPlain(used);

      // Stop it: only after its own files confirm that it is the other install.
      const { mac: stop } = await installed("stop-other", { port });
      const stopped = await stop.onboard(
        ["--app"],
        strict((event, run) => {
          if (event.id === "desktop" && event.input?.kind === "choice") {
            // Only a desktop of this test is ever stopped.
            expect((event.details ?? []).join(" ")).toContain(other.base);
            return { type: "input", value: "stop" };
          }
          return person(stop, { key: openaiKey })(event, run);
        }),
      );
      expect(stopped.code, stopped.stderr).toBe(0);
      expect(row(stopped, "desktop")?.detail).toBe("ClawdTime started.");
      expect(other.service()).toBeUndefined();
      expect(stop.service()).toBeDefined();
    });

    it("an update keeps the key and the settings, and setup asks nothing after it", async () => {
      const { mac } = await installed("update");
      const first = await mac.onboard(
        ["--app"],
        strict(person(mac, { key: openaiKey })),
      );
      expect(first.code, first.stderr).toBe(0);
      const kept = [
        ".local/share/clawdtime/computer/keys.json",
        ".local/share/clawdtime/computer/config.json",
        ".local/share/clawdtime/desktop/desktop-port.json",
        ".local/share/clawdtime/desktop/local-config.json",
      ].map((path) => [path, mac.read(path)] as const);
      server.serve(newer);
      const update = await mac.install(server.url);
      expect(update.code, update.output).toBe(0);
      expect(update.output).toContain(
        `ClawdTime is updated from ${release.version} to ${newer.version}. Your settings, keys and pairing are kept.`,
      );
      for (const [path, text] of kept) expect(mac.read(path), path).toBe(text);
      const after = await mac.onboard(["--app"], strict(person(mac)));
      expect(after.events[0]).toMatchObject({
        type: "hello",
        version: newer.version,
      });
      expect(after.code, after.stderr).toBe(0);
      expect(after.answers).toBe(0);
      // The desktop of the version before still runs, and setup says so.
      measured.update = {
        install: update.output
          .split("\n")
          .filter((line) => /updated|still runs/.test(line)),
        desktop: row(after, "desktop")?.detail,
      };
    });

    it("uninstall, then install again: a fresh start, or the kept key with --keep-settings", async () => {
      for (const keep of [false, true]) {
        const { mac } = await installed(keep ? "uninstall-keep" : "uninstall");
        const first = await mac.onboard(
          ["--app"],
          strict(person(mac, { key: openaiKey })),
        );
        expect(first.code, first.stderr).toBe(0);
        const plan = await mac.clawdtime([
          "uninstall",
          "--plan",
          "--json",
          ...(keep ? ["--keep-settings"] : []),
        ]);
        expect(plan.code, plan.output).toBe(0);
        const listed = JSON.parse(plan.output) as {
          move: { path: string; settings: boolean }[];
          blocked: string | null;
        };
        expect(listed.blocked).toBeNull();
        expect(
          listed.move.some(
            (one) =>
              one.path === mac.runtimes || mac.runtimes.startsWith(one.path),
          ),
        ).toBe(true);
        expect(listed.move.some((one) => one.settings)).toBe(!keep);
        // What `clawdtime uninstall --yes` does, with the Trash of this home.
        await mac.stopAll();
        for (const item of listed.move) mac.trash(item.path);
        expect(existsSync(mac.launcher)).toBe(false);

        server.serve(release);
        const again = await mac.install(server.url);
        expect(again.code, again.output).toBe(0);
        expect(again.output).toContain(
          `ClawdTime ${release.version} is installed.`,
        );
        const run = await mac.onboard(
          ["--app"],
          strict(person(mac, { key: openaiKey })),
        );
        expect(run.code, run.stderr).toBe(0);
        expect(
          run.steps("model").some((one) => one.state === "needs_input"),
        ).toBe(!keep);
      }
    });

    it("clawdtime onboard with no terminal prints one line and exits 3", async () => {
      const { mac } = await installed("no-terminal");
      const result = await mac.clawdtime(["onboard"]);
      expect(result.code).toBe(3);
      expect(result.output.trim()).toBe(
        "Run clawdtime onboard in Terminal to finish setup.",
      );
    });

    it("in Terminal, the install starts setup, and every line is plain and short", async () => {
      const mac = new SanityMac("terminal", await freePort(), internet);
      macs.push(mac);
      server.serve(release);
      // The switches are on before the step: the wizard checks them once.
      mac.grant({ accessibility: true, screenRecording: true });
      const run = await mac.terminalInstall(server.url, [
        {
          expect: /press Enter for 1\. Type skip to do this later: $/m,
          type: "\r",
        },
        {
          expect:
            /OpenAI API key \(it is not shown\)\. Type skip to do this later: $/m,
          type: `${openaiKey}\r`,
        },
        {
          expect:
            /Turn on computer use\? Type yes or no\. Type skip to do this later: $/m,
          type: "yes\r",
        },
      ]);
      terminalText.push("== Terminal: install and setup ==", run.output);
      expect(run.code, run.output).toBe(0);
      expect(run.output).toContain("Setup is done.");
      expect(run.output).toContain(
        "Try: Open Calculator and calculate 15 percent of 240.",
      );
      // The last line comes once, after the report.
      expect(run.output.split("Try: Open Calculator").length).toBe(2);
      expect(run.output).not.toContain(openaiKey);
      // The chat opened at the end.
      expect(mac.panelRuns().some((one) => one.includes("--chat"))).toBe(true);
      const setup = run.output.slice(run.output.indexOf("ClawdTime setup."));
      const problems = setup
        .split("\n")
        .filter((line) => !/^\s{4}/.test(line)) // the Details lines may name paths
        .flatMap((line) =>
          plainProblems(line).map((problem) => `${problem} in: ${line}`),
        );
      expect(problems).toEqual([]);
      measured.terminal = { setupMs: run.ms, answers: run.answered };
    });

    it("in Terminal, the permission question names Terminal and skip leaves it for later", async () => {
      const { mac } = await installed("terminal-permissions");
      const run = await mac.terminal(
        [mac.launcher, "onboard"],
        [
          {
            expect: /press Enter for 1\. Type skip to do this later: $/m,
            type: "\r",
          },
          {
            expect: /\(it is not shown\)\. Type skip to do this later: $/m,
            type: `${openaiKey}\r`,
          },
          {
            expect: /Type yes or no\. Type skip to do this later: $/m,
            type: "yes\r",
          },
          // Enter here opens System Settings: the test types skip instead.
          {
            expect:
              /Press Enter to open System Settings, type skip to do this later, or type quit to stop: $/m,
            type: "skip\r",
          },
        ],
      );
      terminalText.push("== Terminal: permissions skipped ==", run.output);
      expect(run.code, run.output).toBe(0);
      expect(run.output).toContain("In Accessibility, turn on Terminal.");
      expect(run.output).toContain("Permissions:       skipped.");
      const problems = run.output
        .split("\n")
        .filter((line) => !/^\s{4}/.test(line))
        .flatMap((line) =>
          plainProblems(line).map((problem) => `${problem} in: ${line}`),
        );
      expect(problems).toEqual([]);
    });

    it("never reached a host but the model providers", () => {
      expect(internet.unexpected).toEqual([]);
      for (const mac of macs) {
        expect(mac.realHelpers(), mac.name).toEqual([]);
        expect(mac.foreignRuns, mac.name).toBe(0);
      }
    });
  },
);
