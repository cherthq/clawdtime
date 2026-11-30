import { describe, expect, it } from "vitest";
import { BoardScanner } from "../connectors/agents/board.js";
import { dexterPaneLog, piName } from "../connectors/agents/evidence.js";
import { inputRoute } from "../connectors/agents/input.js";
import { where } from "../connectors/agents/render.js";
import {
  boardSnapshotSchema,
  type AgentSession,
  type BoardSnapshot,
} from "../connectors/agents/types.js";
import { defaultRules, Watcher } from "../connectors/agents/watch.js";
import {
  fakeSystem,
  jsonl,
  type FakeFile,
  type FakeProcess,
} from "./connectors-agents-fixture.js";

/**
 * dexter runs each task of a parallel subagent call in its own process and
 * shows it in a tmux pane that runs `dexter __subagent-pane <log>`. The log,
 * written by the dexter that started the call, carries the task's state and
 * that dexter's pid. Made-up names, folders and text only.
 */
const now = new Date(2026, 10, 20, 12, 0, 0).getTime();
const minute = 60_000;
const home = "/Users/tester";
const work = "/Users/tester/work";
const logs = "/var/folders/zz/T/dexter-tmux-panes-Ab12Cd";
const viewer = (pid: number, task: number, tty: string): FakeProcess => ({
  pid,
  ppid: 40,
  tty,
  startedAt: now - 5 * minute,
  exe: "node",
  command: `node /opt/homebrew/bin/dexter __subagent-pane ${logs}/task-${task}.jsonl`,
  cwd: work,
});
const startRecord = (task: number, total: number, extra = {}) => ({
  type: "start",
  label: `${task}/${total} worker: fix the flaky login test in the shop`,
  agent: "worker",
  task: "fix the flaky login test in the shop",
  cwd: work,
  closeDelayMs: 15000,
  parentPid: 500,
  at: now - 5 * minute,
  ...extra,
});
const run = { type: "run", at: now - 5 * minute + 200 };
const sessionFile = `${home}/.dexter/agent/sessions/--Users-tester-work--/2026-11-20T06-20-00-000Z_01a1f72c-934f-703b-b944-5a1718c6f5f9.jsonl`;

function scanBoard(
  files: Record<string, FakeFile>,
  processes: FakeProcess[] = [],
) {
  const system = fakeSystem({
    now,
    home,
    processes: [
      { pid: 1, ppid: 0, startedAt: now - 999 * minute, exe: "launchd" },
      {
        pid: 20,
        ppid: 1,
        tty: "ttys020",
        startedAt: now - 60 * minute,
        exe: "-zsh",
        foreground: false,
      },
      // The dexter that started the call.
      {
        pid: 500,
        ppid: 20,
        tty: "ttys020",
        startedAt: now - 40 * minute,
        exe: "dexter",
        cwd: work,
      },
      // The detached tmux session that holds the panes.
      {
        pid: 40,
        ppid: 1,
        startedAt: now - 5 * minute,
        exe: "tmux",
        command: "tmux new-session -d -s dexter-agents",
        foreground: false,
      },
      viewer(510, 1, "ttys030"),
      viewer(511, 2, "ttys031"),
      viewer(512, 3, "ttys032"),
      viewer(513, 4, "ttys033"),
      viewer(514, 5, "ttys034"),
      ...processes,
    ],
    files: { "/opt/homebrew/bin/tmux": { text: "" }, ...files },
    commands(command, args) {
      if (command === "/opt/homebrew/bin/tmux" && args.includes("list-panes"))
        return {
          status: 0,
          stdout: [0, 1, 2, 3, 4]
            .map(
              (pane) =>
                `/dev/ttys03${pane}:%${pane + 10}:0:${pane}:dexter-agents`,
            )
            .join("\n"),
        };
      if (command === "/opt/homebrew/bin/tmux" && args.includes("list-clients"))
        return { status: 0, stdout: "" };
      return undefined;
    },
  });
  const snapshot = new BoardScanner(system).scan(3000);
  boardSnapshotSchema.parse(snapshot);
  return snapshot;
}
const panes = (): Record<string, FakeFile> => ({
  [`${logs}/task-1.jsonl`]: {
    text: jsonl(
      startRecord(1, 5),
      run,
      { type: "thinking" },
      { type: "tool", name: "bash", args: "npm test" },
    ),
    mtimeMs: now - 20_000,
  },
  [`${logs}/task-2.jsonl`]: {
    text: jsonl(
      startRecord(2, 5),
      run,
      { type: "text", text: "All green." },
      {
        type: "end",
        status: "completed",
        summary: "3 turns",
        output: "SECRET-OUTPUT",
        at: now - 2 * minute,
      },
    ),
    mtimeMs: now - 2 * minute,
  },
  [`${logs}/task-3.jsonl`]: {
    text: jsonl(startRecord(3, 5), run, {
      type: "end",
      status: "failed",
      summary: "1 turn",
      output: "",
      error: "exit code 1",
      at: now - 3 * minute,
    }),
    mtimeMs: now - 3 * minute,
  },
  [`${logs}/task-4.jsonl`]: {
    text: jsonl(startRecord(4, 5), run, {
      type: "end",
      status: "aborted",
      summary: "1s",
      output: "",
      error: "aborted",
      at: now - minute,
    }),
    mtimeMs: now - minute,
  },
  // Waits for a free slot: the call runs, the task has not begun.
  [`${logs}/task-5.jsonl`]: {
    text: jsonl(startRecord(5, 5)),
    mtimeMs: now - 5 * minute,
  },
  [sessionFile]: {
    text: jsonl(
      { type: "session", version: 3, cwd: work },
      { type: "session_info", name: "release prep" },
      {
        type: "message",
        timestamp: new Date(now - 30_000).toISOString(),
        message: { role: "assistant", stopReason: "toolUse" },
      },
    ),
    mtimeMs: now - 30_000,
  },
});

describe("dexter subagent panes on the board", () => {
  it("shows each task of a parallel call as a session that its dexter started, with the state of its pane log", () => {
    const snapshot = scanBoard(panes());
    const by = (pid: number) =>
      snapshot.sessions.find((session) => session.pid === pid)!;
    const parent = by(500);
    expect(parent).toMatchObject({
      agent: "dexter",
      mode: "interactive",
      name: "release prep",
      state: "working",
      detail: "tool_running",
      spawnedBy: null,
    });
    expect(by(510)).toMatchObject({
      agent: "dexter",
      name: "worker 1/5",
      mode: "background",
      spawnedBy: parent.id,
      state: "working",
      detail: "tool_running",
      since: now - 5 * minute + 200,
      activeAt: now - 20_000,
      source: "transcript",
      project: "work",
      focus: "pane",
      terminal: {
        tty: "ttys030",
        tmux: { session: "dexter-agents", window: 0, pane: 0, paneId: "%10" },
      },
    });
    expect(by(511)).toMatchObject({
      name: "worker 2/5",
      state: "idle",
      detail: "turn_complete",
      since: now - 2 * minute,
    });
    expect(by(512)).toMatchObject({ state: "idle", detail: "turn_failed" });
    expect(by(513)).toMatchObject({
      state: "idle",
      detail: "turn_interrupted",
    });
    expect(by(514)).toMatchObject({
      name: "worker 5/5",
      state: "working",
      detail: "turn_running",
      since: now - 5 * minute,
    });
    // The board keeps structure only: no task, label, reply or output text.
    expect(JSON.stringify(snapshot)).not.toMatch(
      /flaky|All green|SECRET-OUTPUT|exit code|npm test|__subagent-pane/,
    );
  });

  it("reads a pane's state from its own log, never from a session file of the same folder", () => {
    const files = panes();
    // A newer session file in the folder that says the opposite of task 1.
    files[
      `${home}/.dexter/agent/sessions/--Users-tester-work--/2026-11-20T06-58-00-000Z_01a1f72c-934f-703b-b944-5a1718c6f5fa.jsonl`
    ] = {
      text: jsonl(
        { type: "session", version: 3, cwd: work },
        {
          type: "message",
          timestamp: new Date(now - 5_000).toISOString(),
          message: { role: "assistant", stopReason: "stop" },
        },
      ),
      mtimeMs: now - 5_000,
    };
    const snapshot = scanBoard(files);
    for (const pid of [510, 511, 512, 513, 514]) {
      const pane = snapshot.sessions.find((session) => session.pid === pid)!;
      expect(pane.mode).toBe("background");
    }
    expect(
      snapshot.sessions.find((session) => session.pid === 510),
    ).toMatchObject({ state: "working", detail: "tool_running" });
  });

  it("reads a start record and an end record that are longer than one read", () => {
    const files = panes();
    const long = "x".repeat(200_000);
    files[`${logs}/task-1.jsonl`] = {
      text: jsonl(startRecord(1, 5, { task: long }), run, {
        type: "end",
        status: "completed",
        summary: "9 turns",
        output: long,
        at: now - minute,
      }),
      mtimeMs: now - minute,
    };
    const snapshot = scanBoard(files);
    const parent = snapshot.sessions.find((session) => session.pid === 500)!;
    expect(
      snapshot.sessions.find((session) => session.pid === 510),
    ).toMatchObject({
      name: "worker 1/5",
      spawnedBy: parent.id,
      state: "idle",
      detail: "turn_complete",
      since: now - minute,
    });
  });

  it("keeps a pane whose log is gone as a pane, with no state it cannot see", () => {
    const files = panes();
    delete files[`${logs}/task-3.jsonl`];
    const snapshot = scanBoard(files);
    expect(
      snapshot.sessions.find((session) => session.pid === 512),
    ).toMatchObject({
      mode: "background",
      state: "unknown",
      detail: "no_signal",
      spawnedBy: null,
      name: null,
      focus: "pane",
    });
  });

  it("names a pi or dexter session from its newest session_info record, also one set early in a long file", () => {
    const head = jsonl(
      { type: "session", version: 3 },
      { type: "session_info", name: "nightly\u0007 build" },
    );
    const tail = jsonl({ type: "message", message: { role: "user" } });
    expect(piName(tail, head)).toBe("nightly build");
    // The newest record wins, and an empty name clears the name.
    expect(
      piName(
        jsonl(
          { type: "session_info", name: "first" },
          { type: "session_info", name: "second" },
        ),
        null,
      ),
    ).toBe("second");
    expect(piName(jsonl({ type: "session_info", name: " " }), head)).toBeNull();
    expect(piName(tail, null)).toBeNull();
  });

  it("takes a pane log only from a dexter pane command", () => {
    expect(
      dexterPaneLog(
        "node /opt/homebrew/bin/dexter __subagent-pane /var/folders/zz/T/dexter-tmux-panes-Q1w2E3/task-2.jsonl",
      ),
    ).toBe("/var/folders/zz/T/dexter-tmux-panes-Q1w2E3/task-2.jsonl");
    expect(
      dexterPaneLog(
        "dexter __subagent-pane /tmp/my folder/dexter-tmux-panes-x9/task-12.jsonl",
      ),
    ).toBe("/tmp/my folder/dexter-tmux-panes-x9/task-12.jsonl");
    for (const command of [
      "dexter",
      "dexter __subagent-pane /etc/passwd",
      "dexter __subagent-pane dexter-tmux-panes-x9/task-1.jsonl",
      "dexter __subagent-pane /tmp/dexter-tmux-panes-x9/task-1.jsonl --other",
      "dexter fix __subagent-pane",
      "dexter -p __subagent-pane-ish /tmp/dexter-tmux-panes-x9/task-1.jsonl",
    ])
      expect(dexterPaneLog(command)).toBeNull();
  });
});

describe("dexter subagent panes: what ClawdTime does with them", () => {
  const pane = (values: Partial<AgentSession> = {}): AgentSession => ({
    id: "510-abc",
    pid: 510,
    agent: "dexter",
    agentLabel: "dexter",
    agentVersion: null,
    name: "worker 1/4",
    project: "work",
    cwd: work,
    mode: "background",
    state: "working",
    detail: "turn_running",
    since: now,
    source: "transcript",
    startedAt: now - minute,
    spawnedBy: "500-abc",
    terminal: {
      tty: "ttys030",
      app: null,
      appPath: null,
      tmux: {
        session: "dexter-agents",
        window: 0,
        pane: 1,
        paneId: "%11",
        socketArgs: [],
        clientTty: null,
      },
      remote: false,
    },
    focus: "pane",
    ...values,
  });
  const board = (at: number, sessions: AgentSession[]): BoardSnapshot =>
    boardSnapshotSchema.parse({
      version: 1,
      generatedAt: at,
      intervalMs: 3000,
      counts: {
        needs_you: 0,
        working: sessions.filter((item) => item.state === "working").length,
        idle: sessions.filter((item) => item.state === "idle").length,
        unknown: 0,
      },
      sessions,
    });

  it("shows where the pane is, and types nothing into a pane that only shows a task", () => {
    expect(where(pane())).toBe("background · tmux dexter-agents:0.1");
    expect(
      where(
        pane({
          terminal: { ...pane().terminal, tmux: null, tty: null },
          focus: "none",
        }),
      ),
    ).toBe("background");
    expect(inputRoute(pane())).toBe("none");
  });

  it("tells when a task fails, and leaves its finish to the dexter that started it", () => {
    const clock = { now };
    const watcher = new Watcher({
      now: () => clock.now,
      rules: () => defaultRules,
      exists: () => false,
    });
    watcher.observe(board(now, [pane(), pane({ id: "511-abc", pid: 511 })]));
    clock.now = now + 20 * minute;
    const { raised } = watcher.observe(
      board(clock.now, [
        pane({ state: "idle", detail: "turn_complete", since: clock.now }),
        pane({
          id: "511-abc",
          pid: 511,
          state: "idle",
          detail: "turn_failed",
          since: clock.now,
        }),
      ]),
    );
    expect(
      raised.map((incident) => [incident.kind, incident.sessionId]),
    ).toEqual([["failed", "511-abc"]]);
    // A pane that closes after its task is not news either.
    clock.now += 3000;
    watcher.observe(board(clock.now, []));
    clock.now += 3000;
    expect(watcher.observe(board(clock.now, [])).raised).toEqual([]);
  });
});
