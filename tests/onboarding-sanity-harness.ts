/**
 * The harness of the onboarding sanity suite (tests/onboarding-sanity.test.ts).
 *
 * It runs the real release runtime: it builds it with
 * scripts/release/build-runtime.sh, serves it from 127.0.0.1, installs it
 * with scripts/install.sh into a new home folder, and drives the installed
 * `clawdtime onboard`. Fakes stand only where the outside world is:
 *
 * - The model providers: a local proxy (HTTPS_PROXY with NODE_USE_ENV_PROXY)
 *   ends TLS with a test certificate for api.openai.com and api.anthropic.com
 *   and answers GET /v1/models. It can be offline.
 * - The panel and the capture helper: small scripts in CLAWDTIME_NATIVE_DIR
 *   answer `--check-access` and `--preflight` from files that the test sets,
 *   as a person who turns the switches on in System Settings. As the panel,
 *   the script stays up until SIGTERM. No window opens.
 * - The Trash: `clawdtime uninstall` cannot run osascript here, so the
 *   harness moves its planned paths to the Trash folder of the test home.
 *
 * The setup process reaches the network only through the proxy, which lets
 * no other host through. The suite never presses Enter at the System
 * Settings question of the terminal wizard, so `open` never runs, and it
 * never runs the real panel or capture helper: `realHelpers` and `outside`
 * check that. Every desktop gets a port of its own (desktop-port.json), so a
 * ClawdTime that runs on this Mac is never touched.
 */
import { spawn, spawnSync, type ChildProcess } from "node:child_process";
import { createHash } from "node:crypto";
import {
  chmodSync,
  copyFileSync,
  createReadStream,
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { createServer as createHttpServer, type Server } from "node:http";
import { createServer as createHttpsServer } from "node:https";
import { createServer as createNetServer, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

export const root = resolve(fileURLToPath(new URL("..", import.meta.url)));
export const workRoot = join(root, "artifacts", "onboarding-sanity");

const sh = (
  command: string,
  args: string[],
  options: { cwd?: string } = {},
) => {
  const result = spawnSync(command, args, {
    encoding: "utf8",
    maxBuffer: 64 * 1024 * 1024,
    ...options,
  });
  if (result.status !== 0)
    throw Error(
      `${command} ${args.join(" ")} failed: ${result.stderr || result.stdout}`,
    );
  return result.stdout;
};

/** A free port on 127.0.0.1, other than the default desktop port. */
export function freePort(): Promise<number> {
  return new Promise((done, fail) => {
    const server = createNetServer();
    server.once("error", fail);
    server.listen(0, "127.0.0.1", () => {
      const port = (server.address() as { port: number }).port;
      server.close(() => (port === 13326 ? freePort().then(done) : done(port)));
    });
  });
}

// The release.

export interface Release {
  /** The folder of latest.json and the archive. */
  folder: string;
  version: string;
  commit: string;
}

/**
 * The runtime of the commit at HEAD, built once by build-runtime.sh and kept
 * in artifacts/onboarding-sanity/build-COMMIT. CLAWDTIME_SANITY_BUILD names a
 * build folder to use instead.
 */
export function buildRelease(log: (line: string) => void): Release {
  const named = process.env.CLAWDTIME_SANITY_BUILD;
  const commit = sh("git", ["-C", root, "rev-parse", "HEAD"]).trim();
  const folder = named
    ? resolve(named)
    : join(workRoot, `build-${commit.slice(0, 12)}`);
  if (!existsSync(join(folder, "latest.json"))) {
    if (named) throw Error(`${folder} holds no built release.`);
    rmSync(folder, { recursive: true, force: true });
    mkdirSync(workRoot, { recursive: true });
    log(`Building the runtime of ${commit.slice(0, 12)} into ${folder}`);
    const logFile = join(workRoot, `build-${commit.slice(0, 12)}.log`);
    const result = spawnSync(
      "bash",
      [join(root, "scripts/release/build-runtime.sh"), "--out", folder],
      { cwd: root, encoding: "utf8", maxBuffer: 256 * 1024 * 1024 },
    );
    writeFileSync(logFile, `${result.stdout}\n${result.stderr}`);
    if (result.status !== 0)
      throw Error(`The runtime did not build. The log is ${logFile}.`);
  }
  const latest = JSON.parse(readFileSync(join(folder, "latest.json"), "utf8"));
  return { folder, version: latest.version, commit: latest.commit };
}

/**
 * The same runtime as a release of another version: its package.json,
 * release.json and manifest say `version`. Signatures stay valid: only JSON
 * files change.
 */
export function releaseAs(base: Release, version: string): Release {
  const folder = join(
    workRoot,
    `release-${base.commit.slice(0, 12)}-${version}`,
  );
  if (existsSync(join(folder, "latest.json")))
    return { folder, version, commit: base.commit };
  rmSync(folder, { recursive: true, force: true });
  const stage = join(folder, ".stage");
  mkdirSync(stage, { recursive: true });
  sh("cp", ["-Rc", join(base.folder, "runtime"), join(stage, "runtime")]);
  const runtime = join(stage, "runtime");
  for (const file of ["app/package.json", "app/release.json"]) {
    const path = join(runtime, file);
    const value = JSON.parse(readFileSync(path, "utf8"));
    value.version = version;
    writeFileSync(path, `${JSON.stringify(value, null, 2)}\n`);
  }
  const manifest = JSON.parse(
    readFileSync(join(runtime, "manifest.json"), "utf8"),
  );
  sh(join(runtime, "node/bin/node"), [
    join(root, "scripts/release/manifest.mjs"),
    runtime,
    version,
    base.commit,
    manifest.node,
  ]);
  const archive = `clawdtime-${version}-darwin-arm64.tar.gz`;
  const packed = spawnSync(
    "tar",
    [
      "--no-mac-metadata",
      "--no-xattrs",
      "-czf",
      join(folder, archive),
      "-C",
      stage,
      "runtime",
    ],
    { env: { ...process.env, COPYFILE_DISABLE: "1" }, encoding: "utf8" },
  );
  if (packed.status !== 0) throw Error(packed.stderr);
  const sha256 = createHash("sha256")
    .update(readFileSync(join(folder, archive)))
    .digest("hex");
  writeFileSync(
    join(folder, "latest.json"),
    JSON.stringify({
      version,
      commit: base.commit,
      arch: "arm64",
      url: archive,
      sha256,
      minimumMacOS: "14.0",
    }),
  );
  rmSync(stage, { recursive: true, force: true });
  return { folder, version, commit: base.commit };
}

/** Serves one release folder on 127.0.0.1, as the release download does. */
export async function releaseServer() {
  let folder = "";
  const served: string[] = [];
  const server = createHttpServer((request, response) => {
    const name = basename(new URL(request.url ?? "/", "http://x").pathname);
    const file = join(folder, name);
    served.push(name);
    if (!folder || !name || !existsSync(file) || !statSync(file).isFile()) {
      response.writeHead(404).end();
      return;
    }
    response.writeHead(200, { "content-length": statSync(file).size });
    createReadStream(file).pipe(response);
  });
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  return {
    url: `http://127.0.0.1:${(server.address() as { port: number }).port}`,
    served,
    serve: (release: Release) => {
      folder = release.folder;
    },
    close: () => closeServer(server),
  };
}

const closeServer = (server: Server) =>
  new Promise<void>((done) => {
    server.closeAllConnections?.();
    server.close(() => done());
  });

// The model providers.

export interface ProviderRequest {
  host: string;
  path: string;
  status: number;
}

/**
 * The internet as the setup sees it: a proxy that knows api.openai.com and
 * api.anthropic.com. A key in `keys` is valid; any other key gets 401.
 * `offline` makes every connection fail at once, as with no network. (A
 * proxy that drops the connection instead makes undici connect again in a
 * tight loop that never ends, which no real network does.) A connection
 * to any other host is refused and listed in `unexpected`.
 */
export async function fakeInternet(folder: string) {
  mkdirSync(folder, { recursive: true });
  const ca = join(folder, "ca.pem");
  if (!existsSync(join(folder, "leaf.pem"))) {
    const run = (args: string[]) =>
      sh("/usr/bin/openssl", args, { cwd: folder });
    run(["genrsa", "-out", "ca.key", "2048"]);
    run([
      "req",
      "-x509",
      "-new",
      "-key",
      "ca.key",
      "-sha256",
      "-days",
      "2",
      "-subj",
      "/CN=ClawdTime sanity test CA",
      "-out",
      "ca.pem",
    ]);
    run(["genrsa", "-out", "leaf.key", "2048"]);
    run([
      "req",
      "-new",
      "-key",
      "leaf.key",
      "-subj",
      "/CN=api.openai.com",
      "-out",
      "leaf.csr",
    ]);
    writeFileSync(
      join(folder, "leaf.ext"),
      "subjectAltName=DNS:api.openai.com,DNS:api.anthropic.com\nextendedKeyUsage=serverAuth\n",
    );
    run([
      "x509",
      "-req",
      "-in",
      "leaf.csr",
      "-CA",
      "ca.pem",
      "-CAkey",
      "ca.key",
      "-CAcreateserial",
      "-days",
      "2",
      "-sha256",
      "-extfile",
      "leaf.ext",
      "-out",
      "leaf.pem",
    ]);
  }
  const state = {
    keys: new Set<string>(),
    offline: false,
    requests: [] as ProviderRequest[],
    unexpected: [] as string[],
  };
  const known = new Set(["api.openai.com:443", "api.anthropic.com:443"]);
  const tls = createHttpsServer(
    {
      key: readFileSync(join(folder, "leaf.key")),
      cert: readFileSync(join(folder, "leaf.pem")),
    },
    (request, response) => {
      const host = (request.headers.host ?? "").split(":")[0]!;
      const key =
        host === "api.anthropic.com"
          ? String(request.headers["x-api-key"] ?? "")
          : String(request.headers.authorization ?? "").replace(/^Bearer /, "");
      const status =
        request.method === "GET" && request.url === "/v1/models"
          ? state.keys.has(key)
            ? 200
            : 401
          : 404;
      state.requests.push({ host, path: request.url ?? "", status });
      response
        .writeHead(status, { "content-type": "application/json" })
        .end(status === 200 ? '{"data":[]}' : '{"error":"invalid key"}');
    },
  );
  const proxy = createHttpServer((request, response) => {
    state.unexpected.push(`${request.method} ${request.url}`);
    response.writeHead(403).end();
  });
  proxy.on("connect", (request, socket: Socket) => {
    const target = request.url ?? "";
    // No network: every connection fails at once, as with no route.
    if (state.offline) return socket.end("HTTP/1.1 502 Bad Gateway\r\n\r\n");
    if (!known.has(target)) {
      state.unexpected.push(`CONNECT ${target}`);
      return socket.end("HTTP/1.1 403 Forbidden\r\n\r\n");
    }
    socket.write("HTTP/1.1 200 Connection Established\r\n\r\n", () =>
      tls.emit("connection", socket),
    );
  });
  await new Promise<void>((done) => proxy.listen(0, "127.0.0.1", done));
  const origin = `http://127.0.0.1:${(proxy.address() as { port: number }).port}`;
  return {
    ...state,
    get offline() {
      return state.offline;
    },
    set offline(value: boolean) {
      state.offline = value;
    },
    keys: state.keys,
    requests: state.requests,
    unexpected: state.unexpected,
    env: {
      HTTPS_PROXY: origin,
      HTTP_PROXY: origin,
      NO_PROXY: "127.0.0.1,localhost",
      NODE_USE_ENV_PROXY: "1",
      NODE_EXTRA_CA_CERTS: ca,
    },
    close: async () => {
      await closeServer(proxy);
      tls.close();
    },
  };
}
export type FakeInternet = Awaited<ReturnType<typeof fakeInternet>>;

// One Mac: a new home folder with its own fakes.

/** What setup writes and reads, as the protocol says it. */
export interface Event {
  type: string;
  id?: string;
  state?: string;
  title?: string;
  detail?: string;
  details?: string[];
  question?: string;
  recovery?: { label: string; action: string; url?: string };
  input?: {
    kind: string;
    prompt: string;
    options?: { id: string; label: string; detail?: string }[];
    default?: string;
    consent?: boolean;
  };
  ready?: boolean;
  report?: { id: string; state: string; detail: string }[];
  level?: string;
  message?: string;
  protocol?: number;
  version?: string;
  setupDesktop?: boolean;
}

export type Command =
  | { type: "input"; value: string | boolean | string[] }
  | { type: "action"; action: "retry" | "recheck" | "skip" }
  | { type: "cancel" };

/** What the person does at one question: an answer, or nothing (null) to wait. */
export type Policy = (
  event: Event,
  run: OnboardRun,
) => Command | null | Promise<Command | null>;

export interface OnboardRun {
  events: Event[];
  /** When each event came, in ms from the start of the run. */
  times: number[];
  steps: (id: string) => Event[];
  /** The answers that the person gave: inputs and actions. */
  answers: number;
  /** Changes the person made outside setup, such as a System Settings switch. */
  outside: number;
  ms: number;
  code: number | null;
  stderr: string;
  done?: Event;
  /** Setup met a ClawdTime that this suite did not start, and was cancelled. */
  foreign?: boolean;
  /** The last event of each step. */
  last: (id: string) => Event | undefined;
}

export class SanityMac {
  readonly base: string;
  readonly home: string;
  readonly fakes: string;
  readonly native: string;
  readonly launcher: string;
  readonly runtimes: string;
  private children = new Set<ChildProcess>();
  private trashed = 0;
  /** Setup runs that met a ClawdTime of another person: always 0. */
  foreignRuns = 0;
  private runs = 0;

  constructor(
    readonly name: string,
    readonly port: number,
    private internet: FakeInternet,
    options: { panel?: boolean } = {},
  ) {
    this.base = realpathSync(
      mkdtempSync(join(tmpdir(), `clawdtime-sanity-${name}-`)),
    );
    this.home = join(this.base, "home");
    this.fakes = join(this.base, "fakes");
    this.native = join(this.fakes, "native");
    this.launcher = join(this.home, ".local", "bin", "clawdtime");
    this.runtimes = join(
      this.home,
      "Library",
      "Application Support",
      "ClawdTime",
      "runtime",
    );
    mkdirSync(this.home, { mode: 0o700 });
    mkdirSync(this.native, { recursive: true });
    mkdirSync(join(this.base, "tmp"));
    this.ensurePort();
    if (options.panel !== false) this.writeFakePanel();
    this.writeFakeCapture();
    this.grant({ accessibility: false, screenRecording: false });
  }

  /**
   * The port of this desktop: never the default one, which a ClawdTime of
   * this Mac may hold. Every command of this Mac checks it first, also after
   * an uninstall moved the settings away.
   */
  ensurePort() {
    const desktop = join(this.home, ".local", "share", "clawdtime", "desktop");
    const record = join(desktop, "desktop-port.json");
    if (existsSync(record)) return;
    mkdirSync(desktop, { recursive: true, mode: 0o700 });
    for (let at = desktop; at !== this.home; at = dirname(at))
      chmodSync(at, 0o700);
    writeFileSync(record, JSON.stringify({ version: 1, port: this.port }), {
      mode: 0o600,
    });
  }

  /** The panel's answer to --check-access, as System Settings has it now. */
  grant(access: { accessibility: boolean; screenRecording: boolean }) {
    writeFileSync(join(this.fakes, "access.json"), JSON.stringify(access));
    writeFileSync(
      join(this.fakes, "capture.json"),
      JSON.stringify({ screenPermission: access.screenRecording }),
    );
  }

  /** Each start of the panel, with its arguments. */
  panelRuns(): string[] {
    const file = join(this.fakes, "panel-runs.log");
    return existsSync(file)
      ? readFileSync(file, "utf8").split("\n").filter(Boolean)
      : [];
  }

  private writeFakePanel() {
    const file = join(this.native, "ClawdTimeTaskPanel");
    writeFileSync(
      file,
      `#!/bin/sh
# Stands in for the panel: it answers the access check from a file, and as
# the panel it stays up until it gets a signal. It opens no window.
case "$1" in
  --check-access) cat '${this.fakes}/access.json'; exit 0 ;;
  --config)
    echo "$* app=\${CLAWDTIME_APP_BUNDLE:-none}" >> '${this.fakes}/panel-runs.log'
    trap 'kill $sleeper 2>/dev/null; exit 0' TERM INT HUP
    while :; do sleep 600 & sleeper=$!; wait $sleeper; done ;;
esac
exit 0
`,
      { mode: 0o755 },
    );
  }

  private writeFakeCapture() {
    writeFileSync(
      join(this.native, "ClawdTimeTaskCapture"),
      `#!/bin/sh
case "$1" in
  --preflight) cat '${this.fakes}/capture.json' ;;
  --list-displays) echo '[]' ;;
esac
exit 0
`,
      { mode: 0o755 },
    );
  }

  /**
   * The environment of a process that the Mac app starts from Finder: no
   * shell variables, no TERM_PROGRAM. `terminal` adds what Terminal sets.
   */
  env(extra: Record<string, string> = {}, terminal = false) {
    return {
      HOME: this.home,
      USER: process.env.USER ?? "sanity",
      LOGNAME: process.env.USER ?? "sanity",
      SHELL: "/bin/zsh",
      PATH: "/usr/bin:/bin:/usr/sbin:/sbin",
      TMPDIR: `${join(this.base, "tmp")}/`,
      LANG: "en_US.UTF-8",
      CLAWDTIME_NATIVE_DIR: this.native,
      ...this.internet.env,
      ...(terminal
        ? {
            TERM: "xterm-256color",
            TERM_PROGRAM: "Apple_Terminal",
            PATH: `${join(this.home, ".local", "bin")}:/usr/bin:/bin:/usr/sbin:/sbin`,
          }
        : {}),
      ...extra,
    };
  }

  private spawn(
    command: string,
    args: string[],
    env: Record<string, string>,
    stdin: "pipe" | "ignore" = "pipe",
  ) {
    this.ensurePort();
    const child = spawn(command, args, {
      cwd: this.home,
      env,
      detached: true,
      stdio: [stdin, "pipe", "pipe"],
    });
    this.children.add(child);
    child.once("exit", () => this.children.delete(child));
    return child;
  }

  /** Runs a command to its end. */
  exec(
    command: string,
    args: string[],
    options: { env?: Record<string, string>; timeoutMs?: number } = {},
  ) {
    const started = Date.now();
    const child = this.spawn(
      command,
      args,
      options.env ?? this.env(),
      "ignore",
    );
    let output = "";
    child.stdout!.on("data", (chunk) => (output += chunk));
    child.stderr!.on("data", (chunk) => (output += chunk));
    return new Promise<{ code: number | null; output: string; ms: number }>(
      (done) => {
        const timer = setTimeout(
          () => child.kill("SIGKILL"),
          options.timeoutMs ?? 120_000,
        );
        child.once("close", (code) => {
          clearTimeout(timer);
          done({ code, output, ms: Date.now() - started });
        });
      },
    );
  }

  /** `clawdtime ARGS` through the installed command link. */
  clawdtime(args: string[], env?: Record<string, string>) {
    return this.exec(this.launcher, args, env ? { env } : {});
  }

  /** scripts/install.sh from the release server, with no terminal. */
  install(releaseUrl: string, extra: Record<string, string> = {}) {
    return this.exec("/bin/sh", [join(root, "scripts", "install.sh")], {
      env: this.env({ CLAWDTIME_RELEASE_BASE: releaseUrl, ...extra }),
    });
  }

  /**
   * `clawdtime onboard ARGS` with the JSON protocol, as the Mac app drives
   * it. At each question `policy` answers or waits.
   */
  onboard(
    args: string[],
    policy: Policy,
    options: { env?: Record<string, string>; timeoutMs?: number } = {},
  ): Promise<OnboardRun> {
    const started = Date.now();
    const child = this.spawn(
      this.launcher,
      ["onboard", "--json", ...args],
      options.env ?? this.env(),
    );
    const run: OnboardRun = {
      events: [],
      steps: (id) => run.events.filter((event) => event.id === id),
      last: (id) => run.steps(id).at(-1),
      times: [],
      answers: 0,
      outside: 0,
      ms: 0,
      code: null,
      stderr: "",
    };
    child.stderr!.on("data", (chunk) => (run.stderr += chunk));
    let buffer = "";
    let queue = Promise.resolve();
    const send = (event: Event, command: Command) => {
      if (command.type === "cancel") {
        child.stdin!.write(`${JSON.stringify({ type: "cancel" })}\n`);
        return;
      }
      run.answers++;
      child.stdin!.write(
        `${JSON.stringify({ ...command, id: event.id, question: event.question })}\n`,
      );
    };
    child.stdout!.on("data", (chunk) => {
      buffer += chunk;
      let at: number;
      while ((at = buffer.indexOf("\n")) >= 0) {
        const line = buffer.slice(0, at);
        buffer = buffer.slice(at + 1);
        let event: Event;
        try {
          event = JSON.parse(line);
        } catch {
          event = { type: "not_json", message: line };
        }
        run.events.push(event);
        run.times.push(Date.now() - started);
        if (event.type === "done") {
          run.done = event;
          run.ms = Date.now() - started;
          child.stdin!.end();
        }
        // Only a ClawdTime of this suite is ever used or stopped: another
        // one, such as the person's own, ends the run with a cancel.
        if (
          event.type === "step" &&
          event.input?.options?.some((one) => one.id === "stop") &&
          !(event.details ?? []).join(" ").includes("clawdtime-sanity-")
        ) {
          run.foreign = true;
          this.foreignRuns++;
          send(event, { type: "cancel" });
          continue;
        }
        if (event.type === "step" && event.question)
          queue = queue.then(async () => {
            const command = await policy(event, run);
            if (command && child.exitCode === null) send(event, command);
          });
      }
    });
    return new Promise((done) => {
      const timer = setTimeout(
        () => child.kill("SIGKILL"),
        options.timeoutMs ?? 120_000,
      );
      child.once("close", async (code) => {
        clearTimeout(timer);
        await queue;
        run.code = code;
        if (!run.ms) run.ms = Date.now() - started;
        // Each run's events stay for a look after the suite.
        const folder = join(workRoot, "runs");
        mkdirSync(folder, { recursive: true });
        writeFileSync(
          join(folder, `${this.name}-${++this.runs}.jsonl`),
          [
            ...run.events.map((event, at) =>
              JSON.stringify({ ms: run.times[at], ...event }),
            ),
            JSON.stringify({ exit: code, ms: run.ms, answers: run.answers }),
            run.stderr,
          ].join("\n"),
        );
        done(run);
      });
    });
  }

  /**
   * A command in a terminal (a pseudo terminal that terminal.py relays), driven by a
   * script of prompts and replies. Each reply is typed only once its prompt
   * shows. It returns the whole terminal text.
   */
  terminal(
    command: string[],
    dialog: { expect: RegExp; type: string }[],
    options: { timeoutMs?: number; env?: Record<string, string> } = {},
  ) {
    const started = Date.now();
    const relay = join(this.fakes, "terminal.py");
    writeFileSync(relay, terminalRelay);
    const child = this.spawn(
      "/usr/bin/python3",
      ["-I", relay, ...command],
      options.env ?? this.env({}, true),
    );
    let output = "";
    let seen = 0;
    let step = 0;
    const advance = () => {
      while (step < dialog.length) {
        const next = dialog[step]!;
        const rest = output.slice(seen);
        const found = next.expect.exec(rest);
        if (!found) return;
        seen += found.index + found[0].length;
        step++;
        // The wizard drops what is typed before its prompt shows: type after.
        setTimeout(() => child.stdin!.write(next.type), 50);
      }
    };
    child.stdout!.on("data", (chunk) => {
      output += chunk;
      advance();
    });
    child.stderr!.on("data", (chunk) => (output += chunk));
    return new Promise<{
      code: number | null;
      output: string;
      ms: number;
      answered: number;
    }>((done) => {
      const timer = setTimeout(
        () => child.kill("SIGKILL"),
        options.timeoutMs ?? 120_000,
      );
      child.once("close", (code) => {
        clearTimeout(timer);
        done({
          code,
          output: output.replace(/\r/g, ""),
          ms: Date.now() - started,
          answered: step,
        });
      });
    });
  }

  /** scripts/install.sh in a terminal: it starts the guided setup. */
  terminalInstall(
    releaseUrl: string,
    dialog: { expect: RegExp; type: string }[],
  ) {
    return this.terminal(
      ["/bin/sh", join(root, "scripts", "install.sh")],
      dialog,
      {
        env: this.env({ CLAWDTIME_RELEASE_BASE: releaseUrl }, true),
      },
    );
  }

  /**
   * "Start talking" in the Mac app: `clawdtime start --chat --foreground`,
   * until it says ready. It returns the time it took and then ends it.
   */
  async startTalking(
    env: Record<string, string> = {},
    options: { keep?: boolean } = {},
  ): Promise<{
    ms: number;
    ready: boolean;
    output: string;
    panel?: string;
    stop: () => Promise<void>;
  }> {
    const started = Date.now();
    const before = this.panelRuns().length;
    const child = this.spawn(
      this.launcher,
      ["start", "--chat", "--foreground"],
      this.env(env),
      "pipe",
    );
    let output = "";
    let ready = false;
    let ms = 0;
    await new Promise<void>((done) => {
      const timer = setTimeout(done, 60_000);
      child.stdout!.on("data", (chunk) => {
        output += chunk;
        if (!ready && output.includes('{"type":"ready"}')) {
          ready = true;
          ms = Date.now() - started;
          clearTimeout(timer);
          done();
        }
      });
      child.stderr!.on("data", (chunk) => (output += chunk));
      child.once("close", () => {
        clearTimeout(timer);
        done();
      });
    });
    // The panel says how it started before the owner ends it.
    for (let i = 0; i < 50 && this.panelRuns().length <= before; i++)
      await new Promise((done) => setTimeout(done, 100));
    const stop = async () => {
      if (child.exitCode !== null || child.signalCode !== null) return;
      child.kill("SIGTERM");
      await new Promise((done) => child.once("close", done));
    };
    if (!options.keep) await stop();
    const panel = this.panelRuns()[before];
    return { ms, ready, output, stop, ...(panel ? { panel } : {}) };
  }

  /** The processes that run from this Mac's folder: pid, group and command. */
  processes() {
    const listing = spawnSync("/bin/ps", ["-axww", "-o", "pid=,pgid=,args="], {
      encoding: "utf8",
    }).stdout;
    return listing
      .split("\n")
      .map((line) => /^\s*(\d+)\s+(\d+)\s+(.*)$/.exec(line))
      .filter((match): match is RegExpExecArray => !!match)
      .map((match) => ({
        pid: Number(match[1]),
        group: Number(match[2]),
        command: match[3]!,
      }))
      .filter((one) => one.command.includes(this.base));
  }

  /** The desktop service of this Mac, when it runs. */
  service() {
    return this.processes().find((one) =>
      /task-server\.js --state /.test(one.command),
    );
  }

  /** A real panel or capture helper of the runtime that runs now: never. */
  realHelpers() {
    return this.processes().filter((one) =>
      /\/app\/native\/ClawdTimeTask(Panel|Capture)(\s|$)/.test(one.command),
    );
  }

  /** Connections of this Mac's processes to anything but 127.0.0.1. */
  outsideConnections() {
    const pids = this.processes().map((one) => one.pid);
    if (!pids.length) return [];
    const listing = spawnSync(
      "/usr/sbin/lsof",
      ["-nP", "-a", "-p", pids.join(","), "-iTCP", "-iUDP", "-Fn"],
      { encoding: "utf8" },
    ).stdout;
    return listing
      .split("\n")
      .filter((line) => line.startsWith("n") && line.includes("->"))
      .filter((line) => !/->(127\.0\.0\.1|\[::1\]):/.test(line));
  }

  /**
   * Ends every process of this Mac: each process group that a process of
   * this folder leads, then any process of this folder. Nothing else.
   */
  async stopAll() {
    for (const child of this.children) child.kill("SIGTERM");
    const signal = (name: NodeJS.Signals) => {
      for (const one of this.processes()) {
        try {
          if (one.group === one.pid) process.kill(-one.group, name);
          else process.kill(one.pid, name);
        } catch {
          // It ended.
        }
      }
    };
    signal("SIGTERM");
    for (let i = 0; i < 50 && this.processes().length; i++)
      await new Promise((done) => setTimeout(done, 200));
    signal("SIGKILL");
  }

  /** Moves a path to the Trash folder of this home, as the Finder does. */
  trash(path: string) {
    const trash = join(this.home, ".Trash");
    mkdirSync(trash, { recursive: true });
    if (existsSync(path) || isLink(path))
      renameSync(path, join(trash, `${basename(path)} ${++this.trashed}`));
  }

  async remove() {
    await this.stopAll();
    rmSync(this.base, { recursive: true, force: true });
  }

  read(path: string) {
    return readFileSync(join(this.home, path), "utf8");
  }

  copyIn(from: string, to: string) {
    mkdirSync(dirname(join(this.home, to)), { recursive: true });
    copyFileSync(from, join(this.home, to));
  }
}

/**
 * Runs a command on a new pseudo terminal, as Terminal does, and relays its
 * input and output over pipes. It exits with the command's code.
 */
const terminalRelay = `import os, pty, select, sys
pid, fd = pty.fork()
if pid == 0:
    os.execv(sys.argv[1], sys.argv[1:])
reading = True
while True:
    ready, _, _ = select.select([fd] + ([0] if reading else []), [], [], 0.5)
    if fd in ready:
        try:
            data = os.read(fd, 65536)
        except OSError:
            data = b""
        if not data:
            break
        os.write(1, data)
    if 0 in ready:
        data = os.read(0, 65536)
        if data:
            os.write(fd, data)
        else:
            reading = False
_, status = os.waitpid(pid, 0)
sys.exit(os.waitstatus_to_exitcode(status))
`;

const isLink = (path: string) =>
  lstatSync(path, { throwIfNoEntry: false })?.isSymbolicLink() === true;

/**
 * The person of the fresh first run: OpenAI (the default), the key, yes to
 * computer use, and the two switches in System Settings. `skip` skips the
 * step with that id at its first question.
 */
export function person(
  mac: SanityMac,
  options: {
    key?: string;
    provider?: string;
    computer?: boolean;
    skip?: string[];
    grant?: boolean;
  } = {},
): Policy {
  const skip = new Set(options.skip ?? []);
  return (event, run) => {
    if (skip.has(event.id!)) return { type: "action", action: "skip" };
    if (event.state === "failed") return null;
    if (event.state !== "needs_input") return null;
    const input = event.input!;
    if (event.id === "model" && input.kind === "choice")
      return { type: "input", value: options.provider ?? input.default ?? "" };
    if (event.id === "model" && input.kind === "secret")
      return { type: "input", value: options.key ?? "" };
    if (event.id === "computer")
      return { type: "input", value: options.computer ?? true };
    if (event.id === "permissions") {
      if (options.grant === false) return null;
      // The person opens System Settings and turns both switches on. Setup
      // sees it by itself.
      if (!run.outside) {
        run.outside++;
        mac.grant({ accessibility: true, screenRecording: true });
      }
      return null;
    }
    return null;
  };
}
