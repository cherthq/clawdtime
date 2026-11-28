import { afterEach, describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import { runInNewContext } from "node:vm";
import { request as httpRequest } from "node:http";
import { serve } from "@hono/node-server";
import { createRuntime } from "../src/runtime.js";
import { createApp } from "../src/app.js";
import { HumanRouter } from "../src/control/human-router.js";
import {
  ControlCoordinator,
  SimulatedDevice,
} from "../src/control/coordinator.js";
import {
  agentInstallCommand,
  agentInstallPrompt,
  agentUsePrompt,
  ambitionLine,
  appCommandPath,
  installCommand,
  macDownloadUrl,
  websiteOrigin,
  websitePages,
} from "../src/website.js";
import { WEBSITE_PUBLIC_PATHS } from "../src/storage/website-metrics.js";

const operator = "website-test-operator-not-a-real-secret";
const runtimes: ReturnType<typeof createRuntime>[] = [];
const fixture = (enabled = true) => {
  const runtime = createRuntime({
    CLAWDTIME_MODE: "simulation",
    CLAWDTIME_DATABASE: ":memory:",
    CLAWDTIME_ORIGIN: websiteOrigin,
    CLAWDTIME_OPERATOR_TOKEN: operator,
    CLAWDTIME_WEBSITE_ANALYTICS_ENABLED: String(enabled),
  });
  runtimes.push(runtime);
  return runtime;
};
afterEach(() => {
  for (const runtime of runtimes.splice(0)) runtime.store.close();
});
const payload = {
  event: "landing_view",
  path: "/",
  channel: "direct",
  availability: "preview",
};
const post = (
  runtime: ReturnType<typeof fixture>,
  body: unknown = payload,
  headers: Record<string, string> = {},
) =>
  runtime.app.request(`${websiteOrigin}/api/website/events`, {
    method: "POST",
    headers: {
      origin: websiteOrigin,
      "content-type": "application/json",
      ...headers,
    },
    body: JSON.stringify(body),
  });
const report = (runtime: ReturnType<typeof fixture>, query = "") =>
  runtime.app.request(`/api/operator/website-metrics${query}`, {
    headers: { authorization: `Bearer ${operator}` },
  });

/** The text of the pre element with this id: what its copy button copies. */
const preText = (html: string, id: string) =>
  html
    .match(new RegExp(`<pre\\b[^>]*id="${id}"[^>]*>([\\s\\S]*?)</pre>`))?.[1]
    ?.trim();

describe("public website discovery and isolation", () => {
  it("renders six distinct canonical pages, share metadata and consistent structured data", async () => {
    const runtime = fixture();
    expect(Object.keys(websitePages).sort()).toEqual(
      [...WEBSITE_PUBLIC_PATHS].sort(),
    );
    for (const path of Object.keys(websitePages)) {
      const response = await runtime.app.request(path);
      const html = await response.text();
      expect(response.status).toBe(200);
      expect(response.headers.get("x-robots-tag")).toBe("noindex, follow");
      expect(response.headers.get("content-security-policy")).not.toContain(
        "unsafe-inline",
      );
      expect(html.match(/<h1\b/g)).toHaveLength(1);
      expect(html.match(/<title>/g)).toHaveLength(1);
      expect(html).toContain(`rel="canonical" href="${websiteOrigin}${path}"`);
      expect(html).toContain('property="og:image"');
      expect(html).toContain('name="twitter:card"');
      expect(html).not.toContain("WEBSITE_METADATA");
      const schema = JSON.parse(
        html.match(
          /<script type="application\/ld\+json">([\s\S]*?)<\/script>/,
        )![1]!,
      );
      expect(
        schema["@graph"].find(
          (item: Record<string, unknown>) => item["@type"] === "WebPage",
        ).url,
      ).toBe(websiteOrigin + path);
      expect(JSON.stringify(schema)).not.toMatch(
        /"Offer"|aggregateRating|"price"/,
      );
      // Every local page/asset reference resolves; fragment targets checked in browser QA.
      for (const match of html.matchAll(
        /(?:href|src)="(\/[^"#]*)(?:#[^"]*)?"/g,
      )) {
        const target = await runtime.app.request(match[1]!);
        if (match[1] === "/download") {
          expect(target.status).toBe(302);
          continue;
        }
        expect(target.status, `${path} links to ${match[1]}`).toBe(200);
      }
    }
    expect((await runtime.app.request("/missing-guide")).status).toBe(404);
    const image = await runtime.app.request("/assets/social-card.png");
    expect(image.headers.get("content-type")).toBe("image/png");
    const bytes = new Uint8Array(await image.arrayBuffer());
    const dimensions = new DataView(bytes.buffer);
    expect(dimensions.getUint32(16)).toBe(1200);
    expect(dimensions.getUint32(20)).toBe(630);
  });

  it("allows the recorded demo only on the homepage and discloses the early release", async () => {
    const runtime = fixture();
    const home = await runtime.app.request("/");
    const html = await home.text();
    expect(home.headers.get("content-security-policy")).toContain(
      "frame-src https://www.youtube-nocookie.com",
    );
    expect(html).toContain("https://youtu.be/1DTf_1M67aw");
    expect(html).not.toContain("<iframe");
    expect(html).toContain('href="/download"');
    expect(html).toContain("signed and notarized by Apple");
    expect(html).not.toContain("Release pending");
    const operational = await runtime.app.request("/pair");
    expect(operational.headers.get("content-security-policy")).not.toContain(
      "youtube",
    );
  });

  it("indexes canonical live marketing HTML but excludes aliases without redirecting APIs", async () => {
    const runtime = fixture();
    const control = new ControlCoordinator(
      runtime.store,
      new SimulatedDevice(),
    );
    const app = createApp(
      runtime.service,
      control,
      new HumanRouter(runtime.service, control),
      {
        origin: websiteOrigin,
        simulation: false,
        dispatchEnabled: false,
      },
    );
    expect(
      (await app.request(websiteOrigin + "/")).headers.get("x-robots-tag"),
    ).toBeNull();
    const alias = await app.request("https://fixture-railway.example/");
    expect(alias.status).toBe(200);
    expect(alias.headers.get("x-robots-tag")).toBe("noindex, follow");
    expect(alias.headers.get("link")).toContain(websiteOrigin);
    const health = await app.request("https://fixture-railway.example/health");
    expect(health.status).toBe(200);
    expect(health.headers.get("location")).toBeNull();
  });

  it("exposes a canonical-only sitemap and keeps operational routes untracked and noindex", async () => {
    const runtime = fixture();
    const robots = await (await runtime.app.request("/robots.txt")).text();
    expect(robots).toContain(`Sitemap: ${websiteOrigin}/sitemap.xml`);
    expect(robots).toContain("Allow: /");
    expect(robots).not.toContain("Disallow: /pair");
    const response = await runtime.app.request("/sitemap.xml");
    expect(response.headers.get("content-type")).toContain("application/xml");
    const xml = await response.text();
    expect([...xml.matchAll(/<loc>(.*?)<\/loc>/g)].map((m) => m[1])).toEqual(
      Object.keys(websitePages).map((path) => websiteOrigin + path),
    );
    for (const path of ["/pair", "/setup", "/agents"]) {
      const response = await runtime.app.request(path);
      expect(response.headers.get("x-robots-tag")).toBe("noindex, nofollow");
      expect(await response.text()).not.toContain("website-analytics.js");
      expect(xml).not.toContain(`<loc>${websiteOrigin}${path}</loc>`);
    }
    expect(runtime.store.effects()).toHaveLength(0);
  });
});

describe("install routes", () => {
  it("serves the install script as plain text that no cache keeps", async () => {
    const runtime = fixture();
    const response = await runtime.app.request("/install.sh");
    expect(response.status).toBe(200);
    expect(response.headers.get("content-type")).toBe(
      "text/plain; charset=utf-8",
    );
    expect(response.headers.get("cache-control")).toBe("no-store");
    expect(response.headers.get("x-content-type-options")).toBe("nosniff");
    expect(response.headers.get("x-robots-tag")).toBe("noindex");
    expect(await response.text()).toBe(
      readFileSync(new URL("../scripts/install.sh", import.meta.url), "utf8"),
    );
    const head = await runtime.app.request("/install.sh", { method: "HEAD" });
    expect(head.status).toBe(200);
    expect(await head.text()).toBe("");
    expect(installCommand).toBe(
      "curl -fsSL https://www.clawdtime.com/install.sh | sh",
    );
  });

  it("sends Download for Mac to the disk image of the latest release", async () => {
    const runtime = fixture();
    const response = await runtime.app.request("/download");
    expect(response.status).toBe(302);
    expect(response.headers.get("location")).toBe(macDownloadUrl);
    expect(macDownloadUrl).toBe(
      "https://github.com/cherthq/clawdtime/releases/latest/download/ClawdTime-arm64.dmg",
    );
    expect(response.headers.get("cache-control")).toBe("no-store");
    expect(response.headers.get("x-robots-tag")).toBe("noindex");
    const sitemap = await (await runtime.app.request("/sitemap.xml")).text();
    expect(sitemap).not.toContain("/download");
    expect(sitemap).not.toContain("/install.sh");
  });
});

describe("homepage install routes", () => {
  it("leads the homepage with both routes and a prompt for a coding agent", async () => {
    // A word break hint changes the line breaks, never the copied text.
    const html = (await (await fixture().app.request("/")).text()).replace(
      /<wbr \/>/g,
      "",
    );
    const hero = html.match(
      /<section\b[^>]*class="hero\b[^>]*>([\s\S]*?)<\/section>/,
    )![1]!;
    expect(hero).toContain('href="/download"');
    expect(hero).toContain(installCommand);
    expect(hero).toContain("macOS 14 or later");
    expect(hero).toContain("Apple silicon");
    expect(hero).not.toMatch(/invited|invitation/i);
    const routes = html.slice(html.indexOf('id="get-clawdtime"'));
    expect(routes).toContain('href="/download"');
    expect(routes).toContain(installCommand);
    // Each copy button copies an element that exists on the page.
    const targets = [...html.matchAll(/data-copy-target="([^"]+)"/g)].map(
      (match) => match[1]!,
    );
    expect(targets.length).toBeGreaterThanOrEqual(3);
    for (const id of targets) expect(html).toContain(`id="${id}"`);
    // A copy button copies the exact command: one line, nothing around it.
    for (const id of ["hero-command", "route-command"]) {
      const command = html.match(
        new RegExp(`<pre\\b[^>]*id="${id}"[^>]*>([\\s\\S]*?)</pre>`),
      )![1]!;
      expect(command.trim()).toBe(installCommand);
    }
    // The hero offers the prompt for a coding agent next to the command:
    // a Copy prompt button, and the same words in a disclosure.
    const button = hero.match(
      /<button\b[^>]*data-copy-target="agent-prompt"[^>]*>/,
    )?.[0];
    expect(button).toContain('data-metric-action="copy_prompt"');
    expect(hero.indexOf('id="hero-command"')).toBeLessThan(
      hero.indexOf('data-copy-target="agent-prompt"'),
    );
    const details = hero.match(/<details\b[\s\S]*?<\/details>/)?.[0] ?? "";
    expect(details).toContain("<summary");
    expect(preText(details, "agent-prompt")).toBe(agentInstallPrompt);
  });

  it("keeps em and en dashes and contact instructions out of the changed pages", async () => {
    const runtime = fixture();
    for (const path of Object.keys(websitePages)) {
      const html = await (await runtime.app.request(path)).text();
      expect(html, path).not.toMatch(/[\u2013\u2014]/);
      expect(html, path).not.toMatch(/pilot contact|contact that person/i);
    }
    expect(
      readFileSync(new URL("../public/landing.js", import.meta.url), "utf8"),
    ).not.toMatch(/[\u2013\u2014]/);
  });
});

describe("one line for what ClawdTime is, and prompts for a coding agent", () => {
  const visible = (html: string) =>
    html
      .replace(/<[^>]+>/g, " ")
      .replace(/\s+/g, " ")
      .replace(/ ([.,:])/g, "$1")
      .trim();
  // Simplified Technical English: an instruction has 20 words or fewer.
  const longSentences = (text: string) =>
    text
      .split(/\n|(?<=[.:])\s+/)
      .filter((sentence) => sentence.trim().split(/\s+/).length > 20);

  it("says it in the homepage title, the description, the hero and the README", async () => {
    const page = websitePages["/"];
    expect(page.title).toBe(ambitionLine);
    expect(page.description.startsWith(ambitionLine)).toBe(true);
    const html = await (await fixture().app.request("/")).text();
    expect(html).toContain(`<title>${ambitionLine}</title>`);
    const hero = html.match(
      /<section\b[^>]*class="hero\b[^>]*>([\s\S]*?)<\/section>/,
    )![1]!;
    expect(visible(hero)).toContain(ambitionLine);
    expect(visible(hero)).toContain("FaceTime your Mac. It does the work.");
    // Built on Chert links to Chert, the company that runs the FaceTime lines.
    expect(hero).toMatch(
      /<a\b[^>]*href="https:\/\/www\.trychert\.com"[^>]*>\s*Built on Chert\s*<\/a\s*>/,
    );
    const readme = readFileSync(
      new URL("../README.md", import.meta.url),
      "utf8",
    );
    const top = visible(readme.split("\n").slice(0, 6).join("\n"));
    expect(top).toContain("Talk to your Mac. It does the work.");
    expect(top).toContain(ambitionLine);
  });

  it("gives the coding agent the same install prompt on the homepage, the setup guide and the README", async () => {
    const runtime = fixture();
    const guide = await (
      await runtime.app.request("/guides/getting-started")
    ).text();
    expect(preText(guide, "guide-agent-prompt")).toBe(agentInstallPrompt);
    expect(guide).toMatch(
      /<button\b[^>]*data-copy-target="guide-agent-prompt"[^>]*data-metric-action="copy_prompt"/,
    );
    const readme = readFileSync(
      new URL("../README.md", import.meta.url),
      "utf8",
    );
    const block = "```text\n" + agentInstallPrompt + "\n```";
    expect(readme).toContain(block);
    // Near the top: before the README says what ClawdTime does.
    expect(readme.indexOf(block)).toBeLessThan(
      readme.indexOf("## What it does"),
    );
    // The agent installs. The person runs the setup and types the key.
    expect(agentInstallPrompt).toContain(agentInstallCommand);
    expect(agentInstallCommand).toContain(`${websiteOrigin}/install.sh`);
    expect(agentInstallCommand).toContain("CLAWDTIME_NO_ONBOARD=1");
    expect(agentInstallPrompt).toContain("clawdtime onboard");
    expect(agentInstallPrompt).toMatch(/Never ask me for a key/);
    expect(agentInstallPrompt).toMatch(/computer use agent/);
    expect(longSentences(agentInstallPrompt)).toEqual([]);
    expect(agentInstallPrompt).not.toMatch(/[\u2013\u2014]/);
  });

  it("tells a coding agent how to hand tasks to ClawdTime, with the words of the Mac app", async () => {
    const html = await (await fixture().app.request("/")).text();
    const dev = html.match(
      /<section\b[^>]*id="coding-agents"[^>]*>([\s\S]*?)<\/section>/,
    )![1]!;
    expect(preText(dev, "use-prompt")).toBe(agentUsePrompt);
    expect(dev).toMatch(
      /<button\b[^>]*data-copy-target="use-prompt"[^>]*data-metric-action="copy_prompt"/,
    );
    // Only commands that the clawdtime command has.
    const help = readFileSync(
      new URL("../cli/supervisor.ts", import.meta.url),
      "utf8",
    );
    expect(help).toMatch(/\n {2}chat \[TEXT\] /);
    expect(agentUsePrompt).toContain('clawdtime chat "');
    expect(agentUsePrompt).toContain("\nclawdtime agents\n");
    expect(agentUsePrompt).toContain("clawdtime help");
    expect(agentUsePrompt).toContain(appCommandPath);
    expect(longSentences(agentUsePrompt)).toEqual([]);
    // The last screen of the Mac app's setup copies the same words. It ends
    // with the path of its own command instead of the usual one.
    const swift = readFileSync(
      new URL("../mac/Sources/ClawdTimeApp/SetupViews.swift", import.meta.url),
      "utf8",
    );
    const literal = swift.match(
      /static let agentPromptBody = """\n([\s\S]*?)\n( *)"""/,
    )!;
    const body = literal[1]!
      .split("\n")
      .map((line) => line.slice(literal[2]!.length))
      .join("\n");
    expect(agentUsePrompt.startsWith(body + "\n")).toBe(true);
    expect(agentUsePrompt.slice(body.length + 1)).toBe(
      `If your shell does not find clawdtime, use the full path: ${appCommandPath}`,
    );
  });
});

describe("plain words for a first-time visitor", () => {
  const visibleText = (html: string) =>
    html
      .replace(/<script\b[\s\S]*?<\/script>/g, " ")
      .replace(/<svg\b[\s\S]*?<\/svg>/g, " ")
      .replace(/<[^>]+>/g, " ")
      .replace(/&nbsp;/g, " ")
      .replace(/\s+/g, " ");
  const section = (html: string, id: string) =>
    html.match(
      new RegExp(`<section\\b[^>]*id="${id}"[^>]*>([\\s\\S]*?)</section>`),
    )?.[1] ?? "";

  it("leads the homepage with the benefit, the download and three things it does with examples", async () => {
    const html = await (await fixture().app.request("/")).text();
    const hero = html.match(
      /<section\b[^>]*class="hero\b[^>]*>([\s\S]*?)<\/section>/,
    )![1]!;
    expect(visibleText(hero.match(/<h1[\s\S]*?<\/h1>/)![0]).trim()).toMatch(
      /^FaceTime your Mac\./,
    );
    // The download comes before the command, and the hero has no other button.
    expect(hero.indexOf('href="/download"')).toBeLessThan(
      hero.indexOf('id="hero-command"'),
    );
    expect(hero.match(/class="button\b/g)).toHaveLength(1);
    const things = section(html, "what-it-does");
    expect(things.match(/<article\b/g)).toHaveLength(3);
    expect(things.match(/<q\b/g)).toHaveLength(3);
    // The coding agent route is a later, secondary section.
    expect(html.indexOf('id="what-it-does"')).toBeLessThan(
      html.indexOf('id="coding-agents"'),
    );
    expect(html.indexOf('id="get-clawdtime"')).toBeLessThan(
      html.indexOf('id="coding-agents"'),
    );
  });

  it("keeps jargon off the homepage outside the coding agent section", async () => {
    const html = await (await fixture().app.request("/")).text();
    const text = visibleText(
      html.replace(/<section\b[^>]*id="coding-agents"[\s\S]*?<\/section>/, ""),
    );
    for (const word of [
      /\bline\b/i,
      /pairing|paired/i,
      /coordinator/i,
      /walkthrough/i,
      /\bpilot\b/i,
      /unqualified|qualification/i,
      /computer-use agent/i,
    ])
      expect(text, String(word)).not.toMatch(word);
  });

  it("offers Download in the header of every page, and no pilot or invitation wording", async () => {
    const runtime = fixture();
    for (const path of Object.keys(websitePages)) {
      const html = await (await runtime.app.request(path)).text();
      const header = html.match(
        /<header class="site-header">([\s\S]*?)<\/header>/,
      )![1]!;
      expect(header, path).toContain('href="/download"');
      expect(visibleText(html), path).not.toMatch(
        /pilot availability|invitation|invited pilot|operator-provided|pilot contact/i,
      );
    }
  });

  it("gives the setup guide numbered steps for both routes, under ten each", async () => {
    const html = (
      await (await fixture().app.request("/guides/getting-started")).text()
    ).replace(/<wbr \/>/g, "");
    const lists = [
      ...html.matchAll(/<ol class="guide-steps"[^>]*>([\s\S]*?)<\/ol>/g),
    ].map((match) => match[1]!);
    expect(lists).toHaveLength(2);
    for (const list of lists) {
      const steps = list.match(/<li\b/g)!.length;
      expect(steps).toBeGreaterThanOrEqual(3);
      expect(steps).toBeLessThan(10);
    }
    expect(lists[0]).toContain('href="/download"');
    expect(lists[1]).toContain(installCommand);
  });
});

describe("first-party measurement boundary", () => {
  it("handles HTTPS terminated at a proxy without trusting forwarded hosts", async () => {
    const runtime = fixture();
    const control = new ControlCoordinator(
      runtime.store,
      new SimulatedDevice(),
    );
    const app = createApp(
      runtime.service,
      control,
      new HumanRouter(runtime.service, control),
      {
        origin: "https://fixture-service.example",
        simulation: false,
        dispatchEnabled: false,
        websiteAnalyticsEnabled: true,
        operatorToken: operator,
      },
    );
    const server = serve({ fetch: app.fetch, hostname: "127.0.0.1", port: 0 });
    await new Promise<void>((resolve) => server.on("listening", resolve));
    const address = server.address();
    if (!address || typeof address === "string")
      throw new Error("Missing fixture port");
    const upstream = (
      path: string,
      method: string,
      headers: Record<string, string>,
    ) =>
      new Promise<{
        status: number;
        headers: import("node:http").IncomingHttpHeaders;
        body: string;
      }>((resolve, reject) => {
        const request = httpRequest(
          { hostname: "127.0.0.1", port: address.port, path, method, headers },
          (response) => {
            let body = "";
            response.on("data", (chunk) => {
              body += String(chunk);
            });
            response.on("end", () =>
              resolve({
                status: response.statusCode!,
                headers: response.headers,
                body,
              }),
            );
          },
        );
        request.on("error", reject);
        request.end(method === "POST" ? JSON.stringify(payload) : undefined);
      });
    try {
      const canonical = await upstream("/", "GET", {
        host: "www.clawdtime.com",
      });
      expect(canonical.status).toBe(200);
      expect(canonical.headers["x-robots-tag"]).toBeUndefined();
      expect(canonical.body).toContain('data-website-analytics="on"');
      expect(
        (
          await upstream("/api/website/events", "POST", {
            host: "www.clawdtime.com",
            origin: websiteOrigin,
            "content-type": "application/json",
            "x-forwarded-proto": "https",
          })
        ).status,
      ).toBe(202);
      const alias = await upstream("/", "GET", {
        host: "fixture-service.example",
        "x-forwarded-host": "www.clawdtime.com",
      });
      expect(alias.headers["x-robots-tag"]).toBe("noindex, follow");
      expect(alias.body).toContain('data-website-analytics="off"');
      expect(
        (
          await upstream("/api/website/events", "POST", {
            host: "fixture-service.example",
            origin: websiteOrigin,
            "x-forwarded-host": "www.clawdtime.com",
            "content-type": "application/json",
          })
        ).status,
      ).toBe(403);
      const result = await app.request("/api/operator/website-metrics", {
        headers: { authorization: `Bearer ${operator}` },
      });
      expect((await result.json()).rows[0].count).toBe(1);
    } finally {
      await new Promise<void>((resolve) => server.close(() => resolve()));
    }
  });
  it("counts a view/click and exposes only authenticated daily aggregates", async () => {
    const runtime = fixture();
    expect((await post(runtime)).status).toBe(202);
    expect(
      (
        await post(runtime, {
          ...payload,
          event: "pilot_cta_clicked",
          action: "availability",
          placement: "hero",
        })
      ).status,
    ).toBe(202);
    expect(
      (await runtime.app.request("/api/operator/website-metrics")).status,
    ).toBe(401);
    const response = await report(runtime);
    const data = await response.json();
    expect(data.timezone).toBe("UTC");
    expect(data.rows).toHaveLength(2);
    expect(data.operational).toMatchObject({
      available: true,
      timezone: "UTC",
      datasetMixedMode: true,
      attribution: "none",
      rows: [],
    });
    expect(data.operational.coverage.first_pilot_loop_verified).toMatch(
      /^unavailable:/,
    );
    expect(
      data.rows.reduce(
        (sum: number, row: { count: number }) => sum + row.count,
        0,
      ),
    ).toBe(2);
    expect(JSON.stringify(data)).not.toContain(operator);
    expect((await report(runtime, "?days=999999")).status).toBe(400);
  });

  it("rejects private fields, operational paths, cross-origin posts and forged milestones", async () => {
    const runtime = fixture();
    for (const bad of [
      { ...payload, path: "/pair" },
      { ...payload, token: "private-fixture" },
      { ...payload, referrer: "https://private.example" },
      { ...payload, event: "pairing_completed" },
      { ...payload, path: "/?token=private-fixture" },
    ]) {
      const response = await post(runtime, bad);
      expect(response.status).toBe(400);
      expect(await response.text()).not.toContain("private");
    }
    expect(
      (await post(runtime, payload, { origin: "https://foreign.example" }))
        .status,
    ).toBe(403);
    expect((await post(runtime, payload, { origin: "" })).status).toBe(403);
    expect(
      (await post(runtime, payload, { "sec-fetch-site": "cross-site" })).status,
    ).toBe(403);
    expect(
      (await post(runtime, { ...payload, extra: "x".repeat(2000) })).status,
    ).toBe(413);
    expect((await (await report(runtime)).json()).rows).toHaveLength(0);
    expect(runtime.store.effects()).toHaveLength(0);
    expect(runtime.store.all("pairing")).toHaveLength(0);
  });

  it("honors privacy and bot signals, and disables collection without configuration", async () => {
    const runtime = fixture();
    const privacyHeaders: Record<string, string>[] = [
      { dnt: "1" },
      { "sec-gpc": "1" },
      { "user-agent": "ExampleBot" },
    ];
    for (const headers of privacyHeaders)
      expect((await post(runtime, payload, headers)).status).toBe(204);
    expect((await (await report(runtime)).json()).rows).toHaveLength(0);
    const disabled = fixture(false);
    expect((await post(disabled)).status).toBe(404);
    expect(await (await disabled.app.request("/")).text()).toContain(
      'data-website-analytics="off"',
    );
    const disabledReport = await report(disabled);
    expect(disabledReport.status).toBe(404);
    expect(await disabledReport.json()).not.toHaveProperty("operational");
  });
});

function browserFixture(
  overrides: {
    path?: string;
    enabled?: string;
    nav?: Record<string, unknown>;
    referrer?: string;
  } = {},
) {
  const listeners = new Map<string, (event?: unknown) => void>();
  const requests: { url: string; options: { body: string } }[] = [];
  const doc = {
    body: {
      dataset: {
        websiteAnalytics: overrides.enabled ?? "on",
        availability: "preview",
      },
    },
    visibilityState: "visible",
    referrer:
      overrides.referrer ?? "https://chatgpt.com/?private=not-collected",
    addEventListener: (name: string, callback: (event?: unknown) => void) =>
      listeners.set(name, callback),
  };
  runInNewContext(
    readFileSync(
      new URL("../public/website-analytics.js", import.meta.url),
      "utf8",
    ),
    {
      document: doc,
      location: {
        pathname: overrides.path ?? "/",
        hostname: "www.clawdtime.com",
        search: "?token=private-fixture",
        hash: "#private-fragment",
      },
      navigator: { userAgent: "ordinary-browser", ...overrides.nav },
      URL,
      Set,
      fetch: (url: string, options: { body: string }) => {
        requests.push({ url, options });
        return Promise.resolve({ status: 202 });
      },
    },
  );
  return { requests, listeners };
}

describe("public browser measurement", () => {
  it("sends only fixed dimensions and deduplicates views and repeated clicks within a page", () => {
    const { requests, listeners } = browserFixture();
    listeners.get("visibilitychange")?.();
    const link = {
      dataset: { metricAction: "availability" },
      closest: (selector: string) => selector === ".hero",
    };
    const click = { target: { closest: () => link } };
    listeners.get("click")?.(click);
    listeners.get("click")?.(click);
    expect(requests).toHaveLength(2);
    expect(JSON.parse(requests[0]!.options.body)).toEqual({
      ...payload,
      channel: "ai",
    });
    expect(JSON.parse(requests[1]!.options.body)).toEqual({
      ...payload,
      channel: "ai",
      event: "pilot_cta_clicked",
      action: "availability",
      placement: "hero",
    });
    expect(JSON.stringify(requests)).not.toContain("private");
    expect(requests[0]!.options).toMatchObject({
      credentials: "omit",
      referrerPolicy: "no-referrer",
      keepalive: true,
    });
  });
  it.each(["download", "install_command", "copy_prompt"])(
    "sends %s clicks from links and buttons to the collector",
    async (action) => {
      const { requests, listeners } = browserFixture();
      const button = {
        dataset: { metricAction: action },
        closest: (selector: string) => selector === ".hero",
      };
      listeners.get("click")?.({
        target: {
          closest: (selector: string) =>
            selector.includes("button[data-metric-action]") ? button : null,
        },
      });
      expect(requests).toHaveLength(2);
      const input = JSON.parse(requests[1]!.options.body);
      expect(input).toMatchObject({
        event: "pilot_cta_clicked",
        action,
        placement: "hero",
      });
      const runtime = fixture();
      expect((await post(runtime, input)).status).toBe(202);
      const data = await (await report(runtime)).json();
      expect(data.rows).toEqual([
        expect.objectContaining({ action, count: 1 }),
      ]);
    },
  );
  it("never instruments operational paths, disabled pages, privacy opt-outs or automation", () => {
    for (const config of [
      { path: "/pair" },
      { path: "/setup" },
      { enabled: "off" },
      { nav: { globalPrivacyControl: true } },
      { nav: { doNotTrack: "1" } },
      { nav: { webdriver: true } },
      { nav: { userAgent: "SearchBot" } },
    ])
      expect(browserFixture(config).requests).toHaveLength(0);
  });
});
