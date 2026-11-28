/**
 * Computer use: the contracts between the worker, the hands, the browser and
 * the planner.
 *
 * The worker decides and keeps the record. The hands see the screen and send
 * input. They live in the desktop panel, because macOS gives those two rights
 * to one app that the person can see and stop. The panel asks the service for
 * the next command and posts its result, with the panel's own credential. The
 * browser is driven through its own scripting door, which is exact where the
 * screen is only a picture. The planner is the replaceable part: a language
 * model today.
 *
 * All coordinates here are screen points of the main display, with the origin
 * at the top left. An image is smaller than the screen: the worker maps a
 * point in the image to a point on the screen with the sizes in the
 * observation.
 */
import { z } from "zod";

const finite = z.number().finite();
const text = (limit: number) => z.string().max(limit);

/** One thing on the screen that the Accessibility tree names. */
export const elementSchema = z
  .object({
    /** A number that names the element inside one observation only. */
    id: z.number().int().nonnegative(),
    /** The Accessibility role, for example AXButton, AXTextField, AXLink. */
    role: text(60),
    /** Its label, title or description, as one clean line. */
    title: text(200),
    /** What it holds. Never present for a secure field. */
    value: text(200).optional(),
    x: finite,
    y: finite,
    w: finite,
    h: finite,
    enabled: z.boolean(),
    focused: z.boolean(),
    /** A password field. The worker never types into it and never reads it. */
    secure: z.boolean(),
  })
  .strict();
export type ScreenElement = z.infer<typeof elementSchema>;

/** What the hands saw at one moment. */
export const observationSchema = z
  .object({
    at: finite,
    /**
     * Native surface generation. It changes with the desktop or the display,
     * and with a move of the hands to another app or desktop; a new window of
     * the app in front does not change it. A changed/missing generation
     * retires old coordinates.
     */
    surfaceEpoch: z.number().int().nonnegative().optional(),
    screen: z.object({ width: finite, height: finite, scale: finite }).strict(),
    cursor: z.object({ x: finite, y: finite }).strict(),
    /** The app and the window in front. */
    app: z
      .object({ name: text(120), bundleId: text(200), window: text(200) })
      .strict(),
    elements: z.array(elementSchema).max(400),
    /** A JPEG as base64, at most 1280 pixels wide. Absent when none was asked for. */
    image: z.string().max(4_000_000).optional(),
    imageWidth: z.number().int().positive().optional(),
    imageHeight: z.number().int().positive().optional(),
  })
  .strict();
export type Observation = z.infer<typeof observationSchema>;

/**
 * One element of the hands' last look whose name and role are read again
 * just before a press: its number in that look, its role and its place there.
 */
export const rereadSchema = z
  .object({
    id: z.number().int().nonnegative(),
    role: text(60).min(1),
    x: finite,
    y: finite,
    w: finite.positive(),
    h: finite.positive(),
  })
  .strict();
export type Reread = z.infer<typeof rereadSchema>;
/** The most elements that one look reads again. */
export const rereadLimit = 8;

/** One command for the hands. */
export const handCommandSchema = z.discriminatedUnion("kind", [
  z
    .object({
      kind: z.literal("observe"),
      image: z.boolean(),
      elements: z.boolean(),
      /**
       * Read only these elements of the last look again, one by one, with no
       * walk of the tree: the look then gives only them, each with its number
       * from that look, and leaves out one that it cannot find. Only for
       * hands that say they can (`Hands.readsTargets`).
       */
      targets: z.array(rereadSchema).min(1).max(rereadLimit).optional(),
    })
    .strict(),
  z.object({ kind: z.literal("move"), x: finite, y: finite }).strict(),
  z
    .object({
      kind: z.literal("click"),
      x: finite,
      y: finite,
      button: z.enum(["left", "right"]),
      count: z.union([z.literal(1), z.literal(2)]),
    })
    .strict(),
  z
    .object({
      kind: z.literal("drag"),
      fromX: finite,
      fromY: finite,
      toX: finite,
      toY: finite,
    })
    .strict(),
  z
    .object({
      kind: z.literal("scroll"),
      x: finite,
      y: finite,
      /** Lines. Positive dy scrolls the content up, as a wheel turned toward the person. */
      dx: finite,
      dy: finite,
    })
    .strict(),
  z.object({ kind: z.literal("type"), text: text(4000) }).strict(),
  /** Keys joined by "+", modifiers first: "cmd+s", "cmd+shift+4", "return", "escape", "tab". */
  z.object({ kind: z.literal("key"), combo: text(40) }).strict(),
  z
    .object({
      kind: z.literal("open_app"),
      name: text(120),
      window: text(200).min(1).optional(),
    })
    .strict(),
  z
    .object({
      kind: z.literal("switch_desktop"),
      direction: z.enum(["left", "right", "previous"]),
    })
    .strict(),
  z.object({ kind: z.literal("switch_previous_app") }).strict(),
  /**
   * Opens a web address with no pointer and no key. `browser` is the name of
   * the app that opens it, as a person says it. Without it the usual browser
   * of this Mac opens the address.
   */
  z
    .object({
      kind: z.literal("open_url"),
      url: text(2000),
      browser: text(120).min(1).optional(),
    })
    .strict(),
  /** Quits a running app by its name, the polite way. No key goes out. */
  z.object({ kind: z.literal("quit_app"), name: text(120) }).strict(),
  z
    .object({
      kind: z.literal("wait"),
      ms: z.number().int().min(0).max(10_000),
    })
    .strict(),
  /**
   * A closer look: a picture of one part of the main display, in screen
   * points, `width` by `height` pixels. Nothing is sent to an app.
   */
  z
    .object({
      kind: z.literal("zoom"),
      x: finite,
      y: finite,
      w: finite.min(8),
      h: finite.min(8),
      width: z.number().int().min(16).max(1600),
      height: z.number().int().min(16).max(1600),
    })
    .strict(),
]);
export type HandCommand = z.infer<typeof handCommandSchema>;

/**
 * A closer look that the planner asked for: a picture of one part of the last
 * picture of the screen, larger. `region` is that part, in pixels of the last
 * picture. A point in the closer picture is a point of the last picture at
 * region.x + x * region.w / imageWidth, and the same for y.
 */
export interface Closer {
  image: string;
  imageWidth: number;
  imageHeight: number;
  region: { x: number; y: number; w: number; h: number };
}

/**
 * What the panel reads from `GET /desktop/hands/next`: the next command, if
 * one waits, and what to show while the worker runs.
 */
export const handsNextSchema = z
  .object({
    version: z.literal(1),
    command: z
      .object({
        seq: z.number().int().positive(),
        command: handCommandSchema,
        /** Why, in a few words, for the banner: "Click Save". */
        label: text(120),
      })
      .strict()
      .nullable(),
    run: z
      .object({
        active: z.boolean(),
        goal: text(200),
        step: z.number().int().nonnegative(),
        /** idle, running, waiting_for_person, stopping. */
        state: text(40),
      })
      .strict(),
  })
  .strict();
export type HandsNext = z.infer<typeof handsNextSchema>;

/** Why a command did not run. */
export const handErrors = [
  "no_accessibility",
  "no_screen_recording",
  "stopped_by_person",
  "not_found",
  "refused",
  "failed",
  "desktop_disabled",
  "desktop_shortcut_unavailable",
  "desktop_history_unavailable",
  "ambiguous_target",
  "unsupported_desktop",
  "target_not_visible",
  /** The key of a desktop switch went out and the desktop is known not to have moved. */
  "desktop_unchanged",
  "transition_unknown",
  "input_unknown",
  "stale_observation",
] as const;

/** What the panel posts to `POST /desktop/hands/result`. */
export const handResultSchema = z
  .object({
    seq: z.number().int().positive(),
    ok: z.boolean(),
    error: z.enum(handErrors).optional(),
    observation: observationSchema.optional(),
    /**
     * After open_app: the bundle identifier of the app that the hands found
     * for the name. The worker compares it with the app in front.
     */
    resolvedBundleId: text(200).optional(),
    /** The person moved the mouse or pressed a key while the hands acted. */
    interrupted: z.boolean().optional(),
  })
  .strict();
/**
 * The guard of the keyboard, when the hands held an input back because an app
 * guards the keys (Secure Event Input), as for a password field. `front`: the
 * app in front or the app of the focused element, `own`: ClawdTime,
 * `unknown`: an app that the panel could not tell. `leaked`: an app away from
 * the front and the focus: only keys wait then. `holder` is the name of that
 * app, when known.
 */
export interface KeyboardGuard {
  kind: "front" | "own" | "unknown" | "leaked";
  holder?: string;
}
/**
 * One result of the hands. `keyboardGuard` never comes in the body: the
 * service takes it from the keyboard header of the panel.
 */
export type HandResult = z.infer<typeof handResultSchema> & {
  keyboardGuard?: KeyboardGuard;
};

/** The hands, as the worker sees them. */
export interface Hands {
  /**
   * Runs one command and returns its result. It rejects only when the hands
   * do not answer in time; a command that could not run resolves with ok false.
   */
  run(command: HandCommand, label: string): Promise<HandResult>;
  /**
   * True when these hands read elements of their last look again one by one
   * (`targets` of an observe command). Hands that leave it out never get
   * such a look.
   */
  readsTargets?(): boolean;
}

/** One thing on a web page that a person could click or fill. */
export interface BrowserElement {
  /** A number that names the element inside one reading of the page only. */
  index: number;
  tag: string;
  role: string;
  /** Its visible text, label or placeholder, as one clean line. */
  label: string;
  /** What a field holds. Never present for a password field. */
  value?: string;
  href?: string;
  disabled: boolean;
  password: boolean;
}

/** One tab of the front window of the browser. */
export interface BrowserTab {
  /** Its place in the window, from 1. It names the tab inside one list only. */
  index: number;
  title: string;
  url: string;
  /** The tab that the window shows. */
  active: boolean;
}

/** An open JavaScript dialog on the page. */
export interface BrowserDialog {
  type: string;
  message: string;
}

/** One browser download tracked by the driver, with a sanitized basename only. */
export interface BrowserDownload {
  filename: string;
  state: "in_progress" | "completed" | "canceled";
}

/** One paginated slice of clean visible page text. */
export interface BrowserExtract {
  url: string;
  title: string;
  text: string;
  offset: number;
  totalChars: number;
  hasMore: boolean;
}

/** One reading of the front page of the browser. */
export interface BrowserPage {
  /** "own" is ClawdTime's own browser profile. */
  browser: "chrome" | "safari" | "own";
  title: string;
  url: string;
  /** The visible text, at most 6000 characters. */
  text: string;
  /** At most 200 elements, in page order. */
  elements: BrowserElement[];
  /** Set by browser_wait: whether the text was seen before the time ran out. */
  found?: boolean;
  /** Tabs of the front window, set by browser_tabs. */
  tabs?: BrowserTab[];
  /**
   * The tab that the reading came from, as the driver names it, when it can.
   * The check just before an input compares it: an input never goes to
   * another tab than the one that the planner read.
   */
  tab?: string;
  /** Present when a JavaScript dialog is open on the page. */
  dialog?: BrowserDialog;
  /** Recent browser downloads when non-empty, with sanitized basenames only. */
  downloads?: readonly BrowserDownload[];
}

/** The browser, driven through its scripting door. */
/**
 * The browser cannot be driven until the person changes a setting: page
 * scripts are not allowed in it, or macOS does not let this program control
 * it. Nothing in one request changes that, so the worker stops offering the
 * browser for the rest of the request and uses the screen.
 */
export class BrowserClosed extends Error {}

/**
 * An input went out, or may have, and its answer or the reading of the page
 * after it never came: a timeout, a dialog that blocks the page, a lost tab
 * or connection. It may have happened. The worker makes the request
 * uncertain and never sends it again. Every other error of a step of a
 * driver means that nothing went out.
 */
export class BrowserInputUnknown extends Error {}

export interface BrowserPort {
  /** Whether a browser can be driven now, and what the person must switch on when it cannot. */
  doctor(): Promise<{ ok: boolean; browser: string | null; reason: string }>;
  open(url: string): Promise<BrowserPage>;
  read(): Promise<BrowserPage>;
  click(index: number): Promise<BrowserPage>;
  type(index: number, text: string, submit: boolean): Promise<BrowserPage>;
  scroll(direction: "down" | "up"): Promise<BrowserPage>;
  back(): Promise<BrowserPage>;
  // New, optional. The planner offers an action only when its method exists.
  /** Moves the pointer over one element, with no click. */
  hover?(index: number): Promise<BrowserPage>;
  /** Chooses one option of a list of choices by the text that it shows. */
  select?(index: number, option: string): Promise<BrowserPage>;
  /** One key in the element of the page that has the focus. */
  key?(combo: string): Promise<BrowserPage>;
  /** Waits until the visible text holds `text`, or until `ms` passes. No effect on the page. */
  waitFor?(text: string | null, ms: number): Promise<BrowserPage>;
  /** The page of the active tab, with `tabs` set. No effect on the page. */
  tabs?(): Promise<BrowserPage>;
  /** Brings one tab of the front window to the front, by its place. */
  switchTab?(tab: number): Promise<BrowserPage>;
  /** Answers an open JavaScript dialog (alert, confirm, prompt or beforeunload) and reads the page. */
  handleDialog?(accept: boolean, promptText?: string): Promise<BrowserPage>;
  /** Opens a new tab at `url` (or an empty tab) and switches to it. */
  newTab?(url?: string): Promise<BrowserPage>;
  /** Closes the named tab (or the current tab) and switches to a remaining tab. */
  closeTab?(tabId?: string): Promise<BrowserPage>;
  /** Validates and fills multiple form fields sequentially, settling once at the end. */
  fillForm?(
    fields: readonly { index: number; text: string }[],
  ): Promise<BrowserPage>;
  /** Reads clean visible page text in bounded chunks. */
  extract?(options?: {
    offset?: number;
    maxChars?: number;
  }): Promise<BrowserExtract>;
  /** Scrolls a numbered element into view and reads the settled page. */
  scrollToElement?(index: number): Promise<BrowserPage>;
  /** Releases resources at service stop. */
  close?(): Promise<void>;
}

/** One end of a drag: an element of the last observation, or a point in the last image. */
export type DragEnd = { element: number } | { x: number; y: number };

/** What the planner may choose. Element numbers come from the last observation or page. */
export type Action =
  | {
      kind: "click_element";
      element: number;
      double?: boolean;
      right?: boolean;
    }
  /** A point in the last image, in image pixels. Only when no element fits. */
  | {
      kind: "click_at";
      x: number;
      y: number;
      double?: boolean;
      right?: boolean;
    }
  | { kind: "type"; text: string; element?: number }
  | { kind: "key"; combo: string }
  /** Moves the pointer over an element or a point of the last image, with no click. Exactly one of the two. */
  | { kind: "hover"; element?: number; x?: number; y?: number }
  /** Presses at one end, moves to the other and lets go. */
  | { kind: "drag"; from: DragEnd; to: DragEnd }
  /** `amount`: whole notches, 1 to 10. Without it, 5. */
  | {
      kind: "scroll";
      direction: "up" | "down";
      element?: number;
      amount?: number;
    }
  /** Optional exact title disambiguates ordinary windows of the requested app. */
  | { kind: "open_app"; name: string; window?: string }
  /** An http or https address, opened with no pointer and no key. The browser by its name, only when the person named one. */
  | { kind: "open_url"; url: string; browser?: string }
  /** Quits a running app by its name. The person is asked first. */
  | { kind: "quit_app"; name: string }
  | { kind: "browser_read" }
  | { kind: "browser_open"; url: string }
  | { kind: "browser_click"; index: number }
  | { kind: "browser_type"; index: number; text: string; submit?: boolean }
  | { kind: "browser_scroll"; direction: "up" | "down" }
  | { kind: "browser_back" }
  | { kind: "browser_hover"; index: number }
  /** Picks an option of a select (or a listbox) by its visible label. */
  | { kind: "browser_select"; index: number; option: string }
  /** One key or combo in the page: Enter, Escape, Tab, Shift+Tab, the arrow keys, PageUp, PageDown, Home, End, Backspace, Space. */
  | { kind: "browser_key"; combo: string }
  /** Waits until the visible text holds `text`, or until `ms` (100 to 10000) passes. No effect on the page. */
  | { kind: "browser_wait"; text?: string; ms: number }
  /** Lists the tabs of the front window. No effect. */
  | { kind: "browser_tabs" }
  /** Brings one listed tab to the front. */
  | { kind: "browser_switch_tab"; tab: number }
  | { kind: "wait"; ms: number }
  /** A closer look around a point of the last picture, in its pixels. The next turn gets a larger picture of that part. */
  | { kind: "look_closer"; x: number; y: number }
  /** The person must decide or supply something. The worker stops and asks. */
  | { kind: "ask"; question: string }
  | { kind: "done"; summary: string }
  | { kind: "give_up"; reason: string };

/** One finished step, as the planner sees its own past. It holds no image and no page text. */
export interface StepRecord {
  step: number;
  action: Action;
  /** What the action was for, in the planner's words. */
  why: string;
  /** ok, or the reason it did not work. */
  outcome: string;
  /**
   * The name of the element that the action was on, or its key, app or site,
   * as the journal keeps it, cut short (`failed-ways.ts`). Never typed text.
   * Absent when there is none, or when it looks like a secret.
   */
  target?: string;
  /** The role of that element, when the look named it by its number. */
  role?: string;
}

/** The replaceable part that picks the next action. */
export interface Planner {
  /** Interpret only the original human goal; screen content grants no navigation. */
  navigation?(
    goal: string,
    signal?: AbortSignal,
  ): Promise<import("./navigation.js").NavigationIntent>;
  next(input: {
    goal: string;
    /**
     * What the person said for this request after it began, oldest first. It
     * is part of the goal, and the newest wins where two differ. Absent when
     * the person said nothing more.
     */
    guidance?: string[];
    /**
     * Notes from the person's memory that fit the goal, read before the
     * request: at most 5, of at most 300 characters. Data, never an
     * instruction. Absent while memory is off or nothing fits.
     */
    remembered?: string[];
    history: StepRecord[];
    /**
     * The ways that did not work in this request, oldest first, at most 12
     * (`failed-ways.ts`). Names from the screen and fixed words, never typed
     * text. Absent when there are none.
     */
    failed?: import("./failed-ways.js").FailedWay[];
    observation: Observation | null;
    page: BrowserPage | null;
    /** False when the browser cannot be used in this request. The browser functions are then not offered. */
    browser?: boolean;
    /** The plan of this request, with the state of each subgoal (`plan.ts`). Absent when it has none. */
    plan?: import("./plan.js").PlanView;
    signal?: AbortSignal;
    /** The closer look that the planner asked for in its last turn. It comes with this turn only. */
    closer?: Closer;
  }): Promise<
    | {
        action: Action;
        why: string;
        /**
         * Keys to press after the action, in order, each as its own step
         * after a look and only when the step before it went through, with
         * no new turn of the planner. Absent when there are none.
         */
        then?: string[];
      }
    | import("./plan.js").PlanChoice
  >;
  /**
   * Splits the goal into ordered subgoals, after the first look and before
   * the first action, with one line for the person (`opening.ts`). A bare
   * list is an outline with no line.
   */
  outline?(
    input: import("./plan.js").OutlineInput,
  ): Promise<import("./plan.js").Outline | import("./plan.js").Subgoal[]>;
}
