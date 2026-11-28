import { afterEach, describe, expect, it } from "vitest";
import { existsSync, readFileSync, readdirSync } from "node:fs";
import { createRuntime } from "../src/runtime.js";
import { websiteOrigin } from "../src/website.js";

/**
 * The pictures of the install steps: the setup screens of the Mac app, drawn
 * off screen with made-up data, in the docs and on the setup guide.
 */
const root = new URL("../", import.meta.url);
const read = (path: string) => readFileSync(new URL(path, root), "utf8");
const docsFolder = "docs/images/install/";
const siteFolder = "public/images/install/";
const setupScreens = [
  "setup-permissions.png",
  "setup-permissions-reset.png",
  "setup-ready.png",
];
/** Pictures of System Settings: a person adds real, cropped ones later. */
const placeholders = [
  "system-settings-accessibility.png",
  "system-settings-screen-recording.png",
];
const pngs = (folder: string) =>
  existsSync(new URL(folder, root))
    ? readdirSync(new URL(folder, root))
        .filter((name) => name.endsWith(".png"))
        .sort()
    : [];

/** The width and height in the header of a PNG. */
const pngSize = (bytes: Uint8Array) => {
  expect([...bytes.slice(0, 8)]).toEqual([137, 80, 78, 71, 13, 10, 26, 10]);
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  return { width: view.getUint32(16), height: view.getUint32(20) };
};

/** The markup without its comments: a placeholder may hold the tag to paste later. */
const shown = (text: string) => text.replace(/<!--[\s\S]*?-->/g, "");

const attribute = (tag: string, name: string) =>
  tag.match(new RegExp(`\\s${name}="([^"]*)"`))?.[1];

/** The visible text, one sentence for each entry. */
const sentences = (html: string) =>
  html
    .replace(/<!--[\s\S]*?-->/g, " ")
    .replace(/<[^>]+>/g, " ")
    .replace(/&amp;/g, "&")
    .replace(/\s+/g, " ")
    .split(/(?<=[.:])\s+/)
    .map((sentence) => sentence.trim())
    .filter(Boolean);

const runtimes: ReturnType<typeof createRuntime>[] = [];
const fixture = () => {
  const runtime = createRuntime({
    CLAWDTIME_MODE: "simulation",
    CLAWDTIME_DATABASE: ":memory:",
    CLAWDTIME_ORIGIN: websiteOrigin,
    CLAWDTIME_OPERATOR_TOKEN: "install-images-test-not-a-real-secret",
  });
  runtimes.push(runtime);
  return runtime;
};
afterEach(() => {
  for (const runtime of runtimes.splice(0)) runtime.store.close();
});

describe("pictures of the install steps", () => {
  it("keeps each picture under 150 KB, and the same in the docs and on the website", () => {
    const docs = pngs(docsFolder);
    expect(docs).toEqual(expect.arrayContaining(setupScreens));
    expect(pngs(siteFolder)).toEqual(docs);
    for (const name of docs) {
      const bytes = readFileSync(new URL(docsFolder + name, root));
      expect(bytes.byteLength, name).toBeLessThan(150_000);
      pngSize(bytes);
      expect(
        readFileSync(new URL(siteFolder + name, root)).equals(bytes),
        name,
      ).toBe(true);
    }
  });

  it("shows the setup screens in INSTALL.md, and one at most in the README", () => {
    const install = read("INSTALL.md");
    const readme = read("README.md");
    for (const [file, text] of [
      ["INSTALL.md", install],
      ["README.md", readme],
    ] as const) {
      const tags = shown(text).match(/<img\b[^>]*>/g) ?? [];
      const local = tags.filter((tag) =>
        attribute(tag, "src")?.startsWith(docsFolder),
      );
      for (const tag of local) {
        const src = attribute(tag, "src")!;
        expect(existsSync(new URL(src, root)), `${file}: ${src}`).toBe(true);
        expect(
          attribute(tag, "alt")?.length,
          `${file}: ${src}`,
        ).toBeGreaterThan(10);
        expect(attribute(tag, "width"), `${file}: ${src}`).toMatch(/^\d+$/);
      }
      // No Markdown picture: it has no width, and a missing file shows broken.
      expect(text, file).not.toMatch(/!\[[^\]]*\]\(docs\/images\//);
      if (file === "INSTALL.md")
        expect(local.map((tag) => attribute(tag, "src"))).toEqual(
          expect.arrayContaining(setupScreens.map((name) => docsFolder + name)),
        );
      else expect(local.length).toBeLessThanOrEqual(1);
    }
  });

  it("serves the pictures of the setup guide with width, height and alt text", async () => {
    const runtime = fixture();
    const html = await (
      await runtime.app.request("/guides/getting-started")
    ).text();
    const tags = (html.match(/<img\b[^>]*>/g) ?? []).filter((tag) =>
      attribute(tag, "src")?.startsWith("/images/install/"),
    );
    expect(tags.map((tag) => attribute(tag, "src"))).toEqual(
      expect.arrayContaining(
        setupScreens.map((name) => "/images/install/" + name),
      ),
    );
    for (const tag of tags) {
      const src = attribute(tag, "src")!;
      expect(attribute(tag, "alt")?.length, src).toBeGreaterThan(10);
      const width = Number(attribute(tag, "width"));
      const height = Number(attribute(tag, "height"));
      expect(width, src).toBeGreaterThan(0);
      expect(height, src).toBeGreaterThan(0);
      const response = await runtime.app.request(src);
      expect(response.status, src).toBe(200);
      expect(response.headers.get("content-type")).toBe("image/png");
      const size = pngSize(new Uint8Array(await response.arrayBuffer()));
      // A sharp picture: as many pixels as the page shows, or more, in the same shape.
      expect(size.width, src).toBeGreaterThanOrEqual(width);
      expect(Math.abs(size.width / size.height - width / height)).toBeLessThan(
        0.01,
      );
    }
    for (const path of [
      "/images/install/missing.png",
      "/images/install/..%2F..%2Fpackage.json",
      "/images/install/setup-ready.PNG",
      "/images/install/.png",
    ])
      expect((await runtime.app.request(path)).status, path).toBe(404);
  });

  it("marks a place for each System Settings picture, and shows none that is missing", async () => {
    const install = read("INSTALL.md");
    const guide = read("public/getting-started.html");
    for (const name of placeholders) {
      const there = existsSync(new URL(docsFolder + name, root));
      for (const [file, text, src] of [
        ["INSTALL.md", install, docsFolder + name],
        ["getting-started.html", guide, "/images/install/" + name],
      ] as const) {
        if (there) continue;
        expect(
          new RegExp(`<img\\b[^>]*src="${src}"`).test(shown(text)),
          `${file}: ${name}`,
        ).toBe(false);
        expect(text, `${file}: ${name}`).toMatch(
          new RegExp(`<!-- PLACEHOLDER: ${name.replace(".", "\\.")}`),
        );
      }
    }
  });

  it("gives the permission steps in short sentences, and says why each permission is needed", async () => {
    const swift = read("mac/Sources/ClawdTimeAppCore/PermissionAccess.swift");
    const reset = swift.match(/resetLabel = "([^"]+)"/)![1]!;
    const html = await (
      await fixture().app.request("/guides/getting-started")
    ).text();
    const section = html.match(
      /<section\b[^>]*id="permissions"[^>]*>([\s\S]*?)<\/section>/,
    )?.[1];
    expect(section).toBeDefined();
    const install = read("INSTALL.md");
    const steps = install.match(
      /## Give the two macOS permissions\n([\s\S]*?)\n## /,
    )?.[1];
    expect(steps).toBeDefined();
    for (const [where, text] of [
      ["guide", section!],
      ["INSTALL.md", steps!],
    ] as const) {
      expect(text, where).toContain(reset);
      expect(text, where).toContain("/Applications/ClawdTime.app");
      expect(text, where).toMatch(/Accessibility[^.]*click and type for you/);
      expect(text, where).toMatch(/Screen Recording[^.]*see the screen/);
      expect(text, where).not.toMatch(/[–—]/);
      const long = sentences(
        text.replace(/```[\s\S]*?```/g, " ").replace(/[*`]/g, ""),
      ).filter((sentence) => sentence.split(/\s+/).length > 20);
      expect(long, where).toEqual([]);
    }
    // The steps are numbered, and the setup guide links to them.
    expect(section).toMatch(/<ol\b/);
    expect(html).toContain('href="#permissions"');
  });
});
