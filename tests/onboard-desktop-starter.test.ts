import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { chatFollower, desktopStarter } from "../cli/onboard.js";
import { storeKey } from "../connectors/computer/keys.js";
import { providerById } from "../connectors/computer/providers.js";
import { DesktopStartError } from "../src/desktop-start.js";

// Nothing here starts a desktop, a panel or a process: `start` is a stand-in.
const folders: string[] = [];
afterEach(() => {
  for (const folder of folders.splice(0))
    rmSync(folder, { recursive: true, force: true });
});
function home() {
  const path = realpathSync(mkdtempSync(join(tmpdir(), "clawdtime-starter-")));
  folders.push(path);
  return path;
}

/** The desktop folder of a home, bound to `project` as a first start binds it. */
function bound(home: string, project: string) {
  const state = join(home, ".local", "share", "clawdtime", "desktop");
  mkdirSync(state, { recursive: true, mode: 0o700 });
  writeFileSync(
    join(state, "local-config.json"),
    JSON.stringify({ projectRoot: project }),
    { mode: 0o600 },
  );
}

describe("the desktop start of setup", () => {
  it("shows a person only what they need while ClawdTime starts: no path, address or internal word", async () => {
    const said: string[] = [];
    const aside: string[] = [];
    const start = desktopStarter(
      false,
      { env: {}, home: home(), root: "/made/up" },
      async (_args, dependencies) => {
        for (const line of [
          "Coding work runs in /Users/made-up/clawdtime-work. To choose another folder, start with --project PATH the first time.",
          "Port 13326 is in use by another program (Stonepad). This desktop uses port 13327 from now on.",
          "Desktop panel requested for /Users/made-up/clawdtime-work. Task service remains running at http://127.0.0.1:13327 when the panel closes. Simulation: true.",
          "Click the mascot to open the chat. clawdtime computer doctor says what is ready.",
        ])
          dependencies!.print!(line);
      },
      (line) => aside.push(line),
    );
    await start((line) => said.push(line), { tucked: true });
    expect(said).toEqual([
      "Port 13326 is in use by another program (Stonepad). This desktop uses port 13327 from now on.",
    ]);
    // The rest goes to the log of the run, not to the person.
    expect(aside).toHaveLength(3);
  });

  it("says why a start failed with no path, and keeps the whole message in the details", async () => {
    const problems = [
      "The panel is missing from /Users/made-up/Library/Application Support/ClawdTime/runtime/0.4.0/app/native. Install ClawdTime again: curl -fsSL https://downloads.example/install.sh | sh",
      "/Users/made-up/.local/share/clawdtime/desktop/local-config.json is not an owner-only file of this user. Look at it before you start the desktop.",
      "The project folder of this desktop is gone. Make it again: mkdir -p /Volumes/Riverchat/work",
      "EACCES: permission denied, open '/Users/made-up/.local/share/clawdtime/desktop/x.json'",
    ];
    const reasons: string[] = [];
    for (const message of problems) {
      const start = desktopStarter(
        false,
        { env: {}, home: home(), root: "/made/up" },
        async () => {
          throw Error(message);
        },
      );
      const error = await start(() => {}).catch((caught: unknown) => caught);
      expect(error).toBeInstanceOf(DesktopStartError);
      const problem = error as DesktopStartError;
      expect(problem.reason).not.toMatch(/\//);
      expect(problem.reason).toMatch(/ClawdTime did not start/);
      expect(problem.details.join(" ")).toContain(message);
      reasons.push(problem.reason);
    }
    expect(reasons[0]).toBe(
      "The ClawdTime panel is missing from this install, so ClawdTime did not start. Install ClawdTime again, then try again.",
    );
    expect(reasons[2]).toBe(
      "The folder that ClawdTime works in is gone, so ClawdTime did not start. Make the folder again or connect its disk, then try again.",
    );
  });

  it("keeps the words of a start error that has them", async () => {
    const own = new DesktopStartError("port_in_use", "Port 13326 is in use.", [
      "made-up detail",
    ]);
    const start = desktopStarter(
      false,
      { env: {}, home: home(), root: "/made/up" },
      async () => {
        throw own;
      },
    );
    await expect(start(() => {})).rejects.toBe(own);
  });

  it("makes the default work folder again when the person removed it, and never a folder that the person chose", async () => {
    const person = home();
    const work = join(person, "clawdtime-work");
    bound(person, work);
    const said: string[] = [];
    let started = 0;
    const start = desktopStarter(
      false,
      { env: {}, home: person, root: "/made/up" },
      async () => {
        started++;
      },
    );
    await start((line) => said.push(line));
    expect(started).toBe(1);
    expect(statSync(work).isDirectory()).toBe(true);
    expect(statSync(work).mode & 0o777).toBe(0o700);
    expect(said).toEqual([
      "The folder that ClawdTime works in was gone. Setup made it again, empty.",
    ]);

    // A folder that the person chose may be on a disk that is not there now.
    const other = home();
    const chosen = join(other, "code", "my-project");
    bound(other, chosen);
    await desktopStarter(
      false,
      { env: {}, home: other, root: "/made/up" },
      async () => {},
    )(() => {});
    expect(existsSync(chosen)).toBe(false);
  });
});

describe("the chat model after setup stores a key", () => {
  const anthropic = providerById("anthropic")!;
  const openai = providerById("openai")!;
  const setting = (person: string) => {
    const file = join(person, ".local", "share", "clawdtime", "settings.json");
    return existsSync(file)
      ? JSON.parse(readFileSync(file, "utf8")).values["model.chat"]
      : undefined;
  };

  it("follows an Anthropic key when the chat has no OpenAI key, once", async () => {
    const person = home();
    const root = join(person, ".local", "share", "clawdtime");
    storeKey(root, anthropic, "sk-ant-made-up-key-for-the-chat-1");
    const follows = chatFollower({ env: {}, home: person });
    expect(await follows(anthropic)).toBe(true);
    expect(setting(person)).toBe(`anthropic/${anthropic.defaultModel}`);
    // Now the chat has a model it can use: nothing changes again.
    expect(await follows(anthropic)).toBe(false);
  });

  it("changes nothing when the chat can use its own model, or the person chose one", async () => {
    const person = home();
    const root = join(person, ".local", "share", "clawdtime");
    storeKey(root, openai, "sk-made-up-key-for-the-chat-1");
    expect(await chatFollower({ env: {}, home: person })(openai)).toBe(false);
    expect(setting(person)).toBeUndefined();

    // A chat model in the environment is the person's choice.
    const other = home();
    storeKey(
      join(other, ".local", "share", "clawdtime"),
      anthropic,
      "sk-ant-made-up-key-for-the-chat-2",
    );
    expect(
      await chatFollower({
        env: { CLAWDTIME_SUPERVISOR_MODEL: "gpt-5.4" },
        home: other,
      })(anthropic),
    ).toBe(false);
    expect(setting(other)).toBeUndefined();
  });
});
