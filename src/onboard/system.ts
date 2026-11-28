/**
 * The real Mac behind the setup engine's ports. Every check here is read
 * only: the panel's `--check-access` and the capture helper's `--preflight`
 * ask macOS without a prompt, and `--list-displays` reads display metadata
 * with no screen image. Starting the desktop and the shared connection are the
 * only effects, and the engine asks for each first.
 */
import { execFile, spawn } from "node:child_process";
import {
  closeSync,
  constants,
  existsSync,
  lstatSync,
  mkdirSync,
  openSync,
  readFileSync,
  realpathSync,
  rmSync,
  statSync,
} from "node:fs";
import { release } from "node:os";
import { basename, dirname, join, relative } from "node:path";
import { z } from "zod";
import {
  desktopStateFolder,
  findDesktopService,
  linkDesktopFolder,
  unlinkDesktopFolder,
} from "../../connectors/agents/desktop-chat.js";
import { stateRoot } from "../../connectors/agents/hooks.js";
import { DesktopStartError, type OtherInstall } from "../desktop-start.js";
import { inspectDesktopReadiness } from "../../connectors/agents/desktop-readiness.js";
import { readDesktopPrivateJSON } from "../control/task-desktop-config.js";
import type { Provider } from "../../connectors/computer/providers.js";
import {
  readPrivateJSON,
  writePrivateJSON,
} from "../../connectors/shared/private-file.js";
import { findNativeHelper } from "../native-helpers.js";
import { processLockHolder } from "../process-lock.js";
import type { OnboardPorts, PermissionFacts } from "./engine.js";
import { shellKeys } from "./known-keys.js";
import {
  listSharedDisplays,
  resolveSharedDisplay,
  sharedConnectionLock,
  sharedPairingPaths,
} from "./pairing.js";

const run = (binary: string, args: string[], timeout = 10_000) =>
  new Promise<string>((done, fail) =>
    execFile(
      binary,
      args,
      { timeout, maxBuffer: 64 * 1024 },
      (error, stdout) =>
        error ? fail(Error("check_unavailable")) : done(stdout),
    ),
  );

/** Darwin 23 is macOS 14. */
export function darwinMajor(platform = process.platform, version = release()) {
  if (platform !== "darwin") return null;
  const major = Number.parseInt(version.split(".")[0] ?? "", 10);
  return Number.isInteger(major) ? major : null;
}

async function appleSilicon() {
  if (process.arch === "arm64") return true;
  // An Intel Node under translation still runs on Apple silicon.
  try {
    return (
      (await run("/usr/sbin/sysctl", ["-n", "hw.optional.arm64"])).trim() ===
      "1"
    );
  } catch {
    return false;
  }
}

/** Checks a key with its provider's list of models: one GET, the key in a header. */
export async function checkProviderKey(
  provider: Provider,
  key: string,
  request: typeof fetch = fetch,
): Promise<"valid" | "refused" | "unchecked"> {
  let url: string;
  let headers: Record<string, string>;
  if (provider.id === "anthropic") {
    url = "https://api.anthropic.com/v1/models";
    headers = { "x-api-key": key, "anthropic-version": "2023-06-01" };
  } else if (provider.endpoint?.endsWith("/chat/completions")) {
    url = provider.endpoint.replace(/\/chat\/completions$/, "/models");
    headers = { authorization: `Bearer ${key}` };
  } else return "unchecked";
  try {
    const response = await request(url, {
      method: "GET",
      headers,
      redirect: "error",
      signal: AbortSignal.timeout(10_000),
    });
    await response.body?.cancel().catch(() => {});
    if (response.status === 401 || response.status === 403) return "refused";
    return response.ok ? "valid" : "unchecked";
  } catch {
    return "unchecked";
  }
}

/**
 * The record of the managed connection. `processStart` and `command` are what
 * `ps` said of the process right after it started: a process id is reused
 * after its process ends, so a signal goes to the id only while `ps` still
 * says the same of it.
 */
const recordSchema = z
  .object({
    version: z.literal(2),
    pid: z.number().int().positive(),
    instanceId: z.string().min(1).max(200),
    startedAt: z.number(),
    processStart: z.string().min(1).max(100),
    command: z.string().min(1).max(8192),
  })
  .strict();
type ConnectionRecord = z.infer<typeof recordSchema>;
const alive = (pid: number) => {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
};

/** One process as `ps` shows it: when it started, and its whole command line. */
export interface ProcessIdentity {
  start: string;
  command: string;
}

/**
 * What `ps` says of one process now, or null when it is gone or `ps` cannot
 * tell. The start time is to the second, in a fixed format.
 */
export function processIdentity(pid: number): Promise<ProcessIdentity | null> {
  return new Promise((done) =>
    execFile(
      "/bin/ps",
      ["-ww", "-o", "lstart=", "-o", "command=", "-p", String(pid)],
      {
        timeout: 5000,
        maxBuffer: 64 * 1024,
        env: { LC_ALL: "C", PATH: "/usr/bin:/bin", TZ: "UTC" },
      },
      (error, stdout) => {
        const found =
          !error &&
          /^(\w{3} \w{3} [ \d]\d \d\d:\d\d:\d\d \d{4}) +(\S.*)$/.exec(
            stdout.trim(),
          );
        done(found ? { start: found[1]!, command: found[2]! } : null);
      },
    ),
  );
}

const months = [
  "Jan",
  "Feb",
  "Mar",
  "Apr",
  "May",
  "Jun",
  "Jul",
  "Aug",
  "Sep",
  "Oct",
  "Nov",
  "Dec",
];
/** The start time of `processIdentity` (in UTC) in milliseconds, or NaN. */
export function processStartMs(start: string) {
  const parts = /^\w{3} (\w{3}) +(\d{1,2}) (\d\d):(\d\d):(\d\d) (\d{4})$/.exec(
    start,
  );
  const month = parts ? months.indexOf(parts[1]!) : -1;
  if (!parts || month < 0) return Number.NaN;
  return Date.UTC(
    Number(parts[6]),
    month,
    Number(parts[2]),
    Number(parts[3]),
    Number(parts[4]),
    Number(parts[5]),
  );
}

const sameProcess = async (record: {
  pid: number;
  processStart: string;
  command: string;
}) => {
  const now = await processIdentity(record.pid);
  return (
    !!now && now.start === record.processStart && now.command === record.command
  );
};

/**
 * The shared connection that setup manages: one `clawdtime shared run` in
 * the background, bound to one desktop lifetime. Its record is an owner-only
 * file beside the pairing. It holds no credential.
 */
export function managedConnection(input: {
  home: string;
  /** The command that runs `clawdtime`: node, its flags and the entry file. */
  command: { executable: string; args: string[] };
  env: Record<string, string | undefined>;
}): OnboardPorts["connection"] {
  const { directory } = sharedPairingPaths(input.home);
  const file = join(directory, "onboard-connection.json");
  /**
   * The record, only while its process runs: the same start time and the
   * same command as when it started. A record of an earlier release, or of
   * a process that has ended (its id may belong to another process now), is
   * cleared without a signal. A file that is not private is left as it is.
   */
  const live = async (): Promise<ConnectionRecord | null> => {
    const loaded = readPrivateJSON(file);
    if (loaded.problem || loaded.value === undefined || loaded.value === null)
      return null;
    const parsed = recordSchema.safeParse(loaded.value);
    if (parsed.success && (await sameProcess(parsed.data))) return parsed.data;
    rmSync(file, { force: true });
    return null;
  };
  return {
    status: async (instanceId) => {
      const record = await live();
      if (!record) return "stopped";
      return record.instanceId === instanceId ? "running" : "stale";
    },
    holder: async () => {
      const held = processLockHolder(sharedConnectionLock(input.home));
      if (!held) return null;
      const record = await live();
      return {
        instanceId:
          typeof held.instanceId === "string" ? held.instanceId : null,
        managed: !!record && held.pid === record.pid,
      };
    },
    stop: async () => {
      const record = await live();
      if (!record) return;
      // Shared run closes its calls and its capture on SIGTERM. Only the
      // moment between the check above and this signal is left: macOS hands
      // out process ids in turn, so an id comes back only after the others.
      process.kill(record.pid, "SIGTERM");
      const deadline = Date.now() + 15_000;
      while (await sameProcess(record)) {
        if (Date.now() > deadline) throw Error("connection_did_not_stop");
        await new Promise((done) => setTimeout(done, 200));
      }
      rmSync(file, { force: true });
    },
    start: async (instanceId) => {
      mkdirSync(directory, { recursive: true, mode: 0o700 });
      const log = openSync(
        join(directory, "connection.log"),
        constants.O_WRONLY | constants.O_APPEND | constants.O_CREAT,
        0o600,
      );
      let exited = false;
      try {
        const child = spawn(
          input.command.executable,
          [...input.command.args, "shared", "run"],
          {
            detached: true,
            stdio: ["ignore", log, log],
            env: input.env as NodeJS.ProcessEnv,
          },
        );
        child.once("exit", () => {
          exited = true;
        });
        await new Promise<void>((done, fail) => {
          child.once("spawn", done);
          child.once("error", () => fail(Error("connection_did_not_start")));
        });
        child.unref();
        // What ps says of it now is what a later stop compares before any
        // signal. Without it the process could never be stopped safely.
        const identity = await processIdentity(child.pid!);
        if (!identity) {
          child.kill("SIGTERM");
          throw Error("connection_not_identified");
        }
        writePrivateJSON(file, {
          version: 2,
          pid: child.pid!,
          instanceId,
          startedAt: Date.now(),
          processStart: identity.start,
          command: identity.command,
        } satisfies ConnectionRecord);
        // A connection that the coordinator refuses ends at once.
        await new Promise((done) => setTimeout(done, 2000));
        if (exited) throw Error("connection_ended");
      } finally {
        closeSync(log);
      }
    },
  };
}

/** The lock of a `clawdtime start --foreground` that owns the desktop. */
const foregroundLock = "desktop-owner.lock";

/**
 * Ends the desktop service of this Mac with SIGTERM and waits until it has
 * left and removed its owner lock. The panel stays: it finds the next service
 * of the same desktop by itself. A desktop that a foreground owner runs (the
 * Mac app) is left to that owner.
 */
export async function stopDesktopService(
  system: { env: Record<string, string | undefined>; home: string },
  options: {
    waitMs?: number;
    /** Only this process: a service with another id gets no signal. */
    pid?: number;
  } = {},
) {
  const folder = desktopStateFolder(system);
  if (!folder) return;
  if (processLockHolder(join(folder, foregroundLock)))
    throw Error("desktop_owned_in_foreground");
  let pid: number;
  try {
    pid = z
      .object({ pid: z.number().int().positive() })
      .strict()
      .parse(readDesktopPrivateJSON(join(folder, "owner.lock"))).pid;
  } catch {
    return;
  }
  if (options.pid !== undefined && pid !== options.pid) return;
  // The service writes its lock once, as it starts. The process with that id
  // is the service only when it began before the lock was written and runs
  // the task server; else the id belongs to another process now, and it gets
  // no signal. The lock is left to the person: setup never takes it.
  const identity = await processIdentity(pid);
  if (!identity) return;
  let written: number;
  try {
    written = statSync(join(folder, "owner.lock")).mtimeMs;
  } catch {
    return;
  }
  if (
    !(processStartMs(identity.start) <= written) ||
    !/[/\\]task-server\.(?:ts|js)(?:\s|$)/.test(identity.command)
  )
    throw Error("desktop_not_verified");
  process.kill(pid, "SIGTERM");
  const deadline = Date.now() + (options.waitMs ?? 20_000);
  while (alive(pid) || existsSync(join(folder, "owner.lock"))) {
    if (Date.now() > deadline) throw Error("desktop_did_not_stop");
    await new Promise((done) => setTimeout(done, 200));
  }
}

/** Plain words for a stop of another install that did not happen. */
const otherStopProblems: Record<string, string> = {
  desktop_owned_in_foreground:
    "That ClawdTime is held by its app or by a Terminal that runs it in the foreground, so setup did not stop it. Quit it there, then try again.",
  desktop_not_verified:
    "That process could not be confirmed as a ClawdTime desktop, so setup did not stop it. Quit it yourself, then try again.",
  desktop_did_not_stop:
    "That ClawdTime did not stop in time. Wait a moment, then try again.",
};

/**
 * Ends the desktop of another install that holds this desktop's port: its
 * service, checked as `stopDesktopService` checks it (the owner lock of its
 * folder, the start time and the command of its process), then the panels
 * that run exactly its panel file. A link to its folder ends too, so this
 * install starts its own desktop.
 */
export async function stopOtherInstall(
  system: { env: Record<string, string | undefined>; home: string },
  other: OtherInstall,
  options: {
    waitMs?: number;
    panels?: (config: string) => Promise<number[]>;
  } = {},
) {
  if (!other.verified || !other.state || !other.pid)
    throw Error(otherStopProblems.desktop_not_verified);
  // The owner lock of its folder must still name the process, or nothing
  // of it gets a signal: not its service, not its panel.
  let owner: number | null = null;
  try {
    owner = z
      .object({ pid: z.number().int().positive() })
      .passthrough()
      .parse(readDesktopPrivateJSON(join(other.state, "owner.lock"))).pid;
  } catch {
    owner = null;
  }
  if (owner !== other.pid) throw Error(otherStopProblems.desktop_not_verified);
  try {
    await stopDesktopService(
      {
        env: { ...system.env, CLAWDTIME_DESKTOP_STATE: other.state },
        home: system.home,
      },
      {
        pid: other.pid,
        ...(options.waitMs !== undefined ? { waitMs: options.waitMs } : {}),
      },
    );
  } catch (error) {
    const code = error instanceof Error ? error.message : "";
    throw Error(
      otherStopProblems[code] ?? otherStopProblems.desktop_did_not_stop,
    );
  }
  for (const pid of await (options.panels ?? panelProcesses)(
    join(other.state, "desktop-panel.json"),
  ))
    try {
      process.kill(pid, "SIGTERM");
    } catch {
      // It ended by itself.
    }
  unlinkDesktopFolder(stateRoot(system), other.state);
}

/** The panels of this user that run exactly this panel file. */
function panelProcesses(config: string): Promise<number[]> {
  return new Promise((done) =>
    execFile(
      "/bin/ps",
      ["-U", String(process.getuid?.() ?? ""), "-ww", "-o", "pid=,command="],
      { timeout: 5000, maxBuffer: 1024 * 1024, env: { LC_ALL: "C" } },
      (error, stdout) => {
        if (error) return done([]);
        const found: number[] = [];
        for (const line of stdout.split("\n")) {
          const match = /^\s*(\d+)\s+(.*)$/.exec(line);
          if (!match) continue;
          const command = match[2]!;
          const at = command.indexOf("ClawdTimeTaskPanel --config ");
          if (at < 0) continue;
          const rest = command.slice(
            at + "ClawdTimeTaskPanel --config ".length,
          );
          if (rest === config || rest.startsWith(`${config} --`))
            found.push(Number(match[1]));
        }
        done(found);
      },
    ),
  );
}

/**
 * The path of a file of a release runtime through the `current` link of its
 * folder of versions, when the file sits in the version that `current` names
 * now. An update switches `current` and a later one deletes the old version,
 * so a path that is saved for later (the capture helper of a pairing) goes
 * through the link. Any other path stays as it is.
 */
export function stableRuntimePath(path: string): string {
  let real: string;
  try {
    real = realpathSync(path);
  } catch {
    return path;
  }
  for (let folder = dirname(real); dirname(folder) !== folder;) {
    const link = join(dirname(folder), "current");
    try {
      if (
        basename(folder) !== "current" &&
        existsSync(join(folder, "manifest.json")) &&
        lstatSync(link).isSymbolicLink() &&
        realpathSync(link) === folder
      )
        return join(link, relative(folder, real));
    } catch {
      // No link here: look one folder up.
    }
    folder = dirname(folder);
  }
  return path;
}

/**
 * The record of the desktop service that setup started: what `ps` said of
 * it right after the start, and whether the app's setup started it. It holds
 * no credential.
 */
const desktopRecordSchema = z
  .object({
    version: z.literal(1),
    pid: z.number().int().positive(),
    processStart: z.string().min(1).max(100),
    command: z.string().min(1).max(8192),
    app: z.boolean(),
  })
  .strict();
type DesktopRecord = z.infer<typeof desktopRecordSchema>;

/**
 * The desktop service that setup started, remembered across setup runs. A
 * stop ends only that process, after `ps` still says the same of it, and
 * only while it is the service of the owner lock. A desktop that the person
 * started is never in it.
 */
function setupDesktop(
  system: { env: Record<string, string | undefined>; home: string },
  file: string,
) {
  const servicePid = (): number | null => {
    const folder = desktopStateFolder(system);
    if (!folder) return null;
    try {
      return z
        .object({ pid: z.number().int().positive() })
        .strict()
        .parse(readDesktopPrivateJSON(join(folder, "owner.lock"))).pid;
    } catch {
      return null;
    }
  };
  /** The record, only while its process is the running desktop service. */
  const live = async (): Promise<DesktopRecord | null> => {
    const loaded = readPrivateJSON(file);
    if (loaded.problem || loaded.value === undefined || loaded.value === null)
      return null;
    const parsed = desktopRecordSchema.safeParse(loaded.value);
    if (
      parsed.success &&
      servicePid() === parsed.data.pid &&
      (await sameProcess(parsed.data))
    )
      return parsed.data;
    rmSync(file, { force: true });
    return null;
  };
  return {
    servicePid,
    live,
    /** Remembers the service that runs now, which this start made. */
    remember: async (app: boolean) => {
      const pid = servicePid();
      const identity = pid ? await processIdentity(pid) : null;
      if (!pid || !identity) return rmSync(file, { force: true });
      mkdirSync(dirname(file), { recursive: true, mode: 0o700 });
      writePrivateJSON(file, {
        version: 1,
        pid,
        processStart: identity.start,
        command: identity.command,
        app,
      } satisfies DesktopRecord);
    },
    forget: () => rmSync(file, { force: true }),
  };
}

/** A message with each path in it as "a file", for a reason that names no path. */
const withoutPaths = (text: string) =>
  text
    .replace(/'?(?:~|\.{0,2})?\/[^\s'",)]*'?/g, "a file")
    .replace(/\s+/g, " ")
    .trim();

/** The plain reason of each problem that `clawdtime start` names in its own words. */
const startReasons: [RegExp, string][] = [
  [
    /^The panel is missing from /,
    "The ClawdTime panel is missing from this install, so ClawdTime did not start. Install ClawdTime again, then try again.",
  ],
  [
    /^The project folder of this desktop is gone\./,
    "The folder that ClawdTime works in is gone, so ClawdTime did not start. Make the folder again or connect its disk, then try again.",
  ],
  [
    /is not an owner-only file of this user|cannot be read\. Look at it before you start the desktop\./,
    "A settings file of ClawdTime is not private to you or cannot be read, so ClawdTime did not start. Look at the file in the details, then try again.",
  ],
  [
    /^Another desktop launch runs now\./,
    "Another start of ClawdTime runs now, so ClawdTime did not start. Wait until it ends, then try again.",
  ],
];

/**
 * Why a desktop start failed, as a setup screen says it: a reason that names
 * no path, and the whole message in the details. `clawdtime start` names a
 * problem with its path (the panel, the project folder, a file of the
 * desktop folder); a reason with a path in it would reach the person only as
 * a fixed sentence. A DesktopStartError has its own words already.
 */
export function startProblem(error: unknown): unknown {
  if (error instanceof DesktopStartError || !(error instanceof Error))
    return error;
  const message = error.message.slice(0, 1000);
  const known = startReasons.find(([pattern]) => pattern.test(message))?.[1];
  const said = withoutPaths(message);
  // A message that may hold a secret stays out of the reason.
  const quotable =
    said.length <= 200 &&
    !/[A-Za-z0-9_+/=-]{32,}/.test(said) &&
    !/\+?\d[\d ]{6,}/.test(said);
  return new DesktopStartError(
    "stopped",
    known ??
      (quotable
        ? `ClawdTime did not start: ${said}`
        : "ClawdTime did not start. Nothing was replaced."),
    [`It said: ${message}`],
  );
}

/** The ports of the real Mac. */
export function macPorts(input: {
  env: Record<string, string | undefined>;
  home: string;
  root: string;
  /** The Mac app drives setup: a desktop that setup starts is the app's to own or end. */
  app?: boolean;
  command: { executable: string; args: string[] };
  /** Starts the desktop. `tucked`: the panel, when one opens, takes no focus. */
  startDesktop: (
    log: (message: string) => void,
    options?: { tucked?: boolean },
  ) => Promise<void>;
  /** Opens the chat of the running desktop with the keys. Terminal setup only. */
  openChat?: (log: (message: string) => void) => Promise<void>;
  /** Lets the chat use the provider of a key that setup has (OnboardPorts.chatFollows). */
  chatFollows?: OnboardPorts["chatFollows"];
  request?: typeof fetch;
}): OnboardPorts {
  const request = input.request ?? fetch;
  const where = { root: input.root, env: input.env };
  const panel = () => findNativeHelper("ClawdTimeTaskPanel", where);
  const capture = () => findNativeHelper("ClawdTimeTaskCapture", where);
  const system = { env: input.env, home: input.home };
  const started = setupDesktop(
    system,
    join(sharedPairingPaths(input.home).directory, "onboard-desktop.json"),
  );
  const app = input.app === true;
  return {
    mac: async () => ({
      darwinMajor: darwinMajor(),
      appleSilicon: await appleSilicon(),
    }),
    helpers: () => ({ panel: !!panel(), capture: !!capture() }),
    desktop: {
      status: () => inspectDesktopReadiness(system),
      instanceId: async () => {
        const folder = desktopStateFolder(system);
        return (folder ? findDesktopService(folder) : null)?.instanceId ?? null;
      },
      // Setup starts the desktop only when none runs. A service that runs
      // after the start, with no owner lock before it, is the one it made.
      // The panel starts tucked: the person still answers setup. The chat
      // opens when setup ends.
      start: async (log) => {
        const before = started.servicePid();
        try {
          await input.startDesktop(log, { tucked: true });
        } finally {
          if (before === null) await started.remember(app);
        }
      },
      // Only the service that setup started, checked by its process. The
      // panels of its desktop end with it: a mascot with no service behind
      // it would wait for a service that never comes.
      stop: async () => {
        const record = await started.live();
        if (!record) return;
        await stopDesktopService(system, { pid: record.pid });
        started.forget();
        const folder = desktopStateFolder(system);
        if (!folder) return;
        for (const pid of await panelProcesses(
          join(folder, "desktop-panel.json"),
        ))
          try {
            process.kill(pid, "SIGTERM");
          } catch {
            // It ended by itself.
          }
      },
      setupStarted: async () => {
        const record = await started.live();
        const folder = desktopStateFolder(system);
        return (
          !!record &&
          record.app &&
          !(folder && processLockHolder(join(folder, foregroundLock)))
        );
      },
      // An open panel stays and finds the new service by itself; a new one
      // opens tucked, so the restart takes no focus. A desktop that setup
      // started stays setup's after the restart.
      restart: async (log) => {
        const record = await started.live();
        await stopDesktopService(system);
        if (!record) started.forget();
        await input.startDesktop(log, { tucked: true });
        if (record) await started.remember(record.app);
      },
      // The desktop of another install, confirmed by its own files, is used
      // from now on: every command of this install looks in its folder.
      useOther: async (other) => {
        if (!other.verified || !other.state)
          throw Error(
            "That ClawdTime could not be confirmed by its own files, so setup cannot use it. Quit it there, then try again.",
          );
        linkDesktopFolder(stateRoot(system), other.state);
      },
      stopOther: (other) => stopOtherInstall(system, other),
      ...(input.openChat ? { openChat: input.openChat } : {}),
    },
    knownKeys: async () => shellKeys(input.home, input.env),
    permissions: async (): Promise<PermissionFacts> => {
      const panelPath = panel();
      const capturePath = capture();
      const facts: PermissionFacts = {
        panel: {
          ...(panelPath ? { path: panelPath } : {}),
          accessibility: false,
          screenRecording: false,
        },
        capture: {
          ...(capturePath ? { path: capturePath } : {}),
          screenRecording: false,
        },
      };
      if (panelPath) {
        const access = z
          .object({ accessibility: z.boolean(), screenRecording: z.boolean() })
          .passthrough()
          .parse(JSON.parse(await run(panelPath, ["--check-access"])));
        facts.panel.accessibility = access.accessibility;
        facts.panel.screenRecording = access.screenRecording;
      }
      if (capturePath) {
        const access = z
          .object({ screenPermission: z.boolean() })
          .passthrough()
          .safeParse(
            JSON.parse(
              await run(capturePath, ["--preflight"]).catch(() => "{}"),
            ),
          );
        facts.capture.screenRecording =
          access.success && access.data.screenPermission;
      }
      return facts;
    },
    displays: {
      // The pairing saves this path, so it must outlive updates.
      capture: () => {
        const found = capture();
        return found && stableRuntimePath(found);
      },
      list: async () => {
        const binary = capture();
        return binary ? listSharedDisplays(binary) : [];
      },
      resolve: async (displayId) => {
        const binary = capture();
        if (!binary) throw Error("capture_missing");
        return resolveSharedDisplay(binary, displayId);
      },
    },
    connection: managedConnection({
      home: input.home,
      command: input.command,
      env: input.env,
    }),
    validateKey: (provider, key) => checkProviderKey(provider, key, request),
    ...(input.chatFollows ? { chatFollows: input.chatFollows } : {}),
    request,
  };
}

/** The version of this package, from its package.json. */
export function packageVersion(root: string) {
  try {
    const file = join(root, "package.json");
    if (!existsSync(file)) return "unknown";
    const value = JSON.parse(readFileSync(file, "utf8")) as {
      version?: unknown;
    };
    return typeof value.version === "string" ? value.version : "unknown";
  } catch {
    return "unknown";
  }
}
