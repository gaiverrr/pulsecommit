export const STORE_SIZE = { width: 1320, height: 2868 };

export const STORE_MEDIUM_SIZE = { width: 1206, height: 2622 };

export const STORE_CAPTURE = { width: 1320, height: 2868 };

export const TELEGRAM_FRAME = 540;

export type DrawnScreen = "workout-chat" | "telegram";
export type CapturedScreen = "store-webhook" | "store-github" | "store-share" | "store-history";
export type StoreScreen = DrawnScreen | CapturedScreen;

export type FocusZoom = {
  width: number;
  widthShare?: number;
  align?: "center" | "right";
  anchor?: "center" | "top";
  radius?: number;
  offset?: number;
};

export type StoreShot = { slug: string; screen: StoreScreen; kicker: string; title: string; focus?: FocusZoom };

export const STORE_SHOTS: StoreShot[] = [
  { slug: "workout", screen: "workout-chat", kicker: "> event_type: workout", title: "Finish a workout. Your AI agent replies." },
  { slug: "webhook", screen: "store-webhook", kicker: "$ pulse remote add webhook", title: "Finished workouts,\nsent as JSON", focus: { width: 1200, widthShare: 0.94, offset: 48 } },
  { slug: "telegram", screen: "telegram", kicker: "> telegram", title: "Apple Health,\nevery evening,\nin your chat" },
  { slug: "github", screen: "store-github", kicker: "$ cat latest.json", title: "A repo your agent can read", focus: { width: 1040 } },
  { slug: "share", screen: "store-share", kicker: "$ pbcopy < summary.md", title: "Hand a day to any app, as ZIP or Markdown", focus: { width: 800, align: "right", radius: 100, offset: 94 } },
  { slug: "history", screen: "store-history", kicker: "$ git log --oneline", title: "One commit per day, in your own repo", focus: { width: 1200, anchor: "top" } },
];

const DRAWN: StoreScreen[] = ["workout-chat", "telegram"];

export function isCaptured(screen: StoreScreen): screen is CapturedScreen {
  return !DRAWN.includes(screen);
}

export const CAPTURED_SCREENS = STORE_SHOTS.map((s) => s.screen).filter(isCaptured);

export function caption(shot: StoreShot): string {
  return shot.title.replaceAll("\n", " ");
}

export function storeFileName(index: number): string {
  return `${String(index + 1).padStart(2, "0")}-${STORE_SHOTS[index].slug}.png`;
}
