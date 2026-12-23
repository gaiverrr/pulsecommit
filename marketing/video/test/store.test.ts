import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import {
  APP_CLOCK,
  DEMO_DAY,
  DEMO_WORKOUT,
  EVENING_REPLY,
  TELEGRAM_CLOCK,
  WORKOUT_FACTS,
  WORKOUT_REPLY,
  plainText,
} from "../src/demo.ts";
import { CAPTURED_SCREENS, STORE_MEDIUM_SIZE, STORE_SHOTS, STORE_SIZE, caption, storeFileName } from "../src/store.ts";

const read = (path: string) => readFileSync(new URL(`../../../${path}`, import.meta.url), "utf8");
const demoSwift = read("PulseCommit/Marketing/MarketingDemo.swift");

test("store stills use Apple's large and medium Dynamic Island sizes", () => {
  assert.deepEqual(STORE_SIZE, { width: 1320, height: 2868 });
  assert.deepEqual(STORE_MEDIUM_SIZE, { width: 1206, height: 2622 });
});

test("six stills in the 1.2.0 order", () => {
  assert.deepEqual(STORE_SHOTS.map(caption), [
    "Finish a workout. Your AI agent replies.",
    "Finished workouts, sent as JSON",
    "Apple Health, every evening, in your chat",
    "A repo your agent can read",
    "Hand a day to any app, as ZIP or Markdown",
    "One commit per day, in your own repo",
  ]);
  assert.deepEqual(
    STORE_SHOTS.map((s) => s.screen),
    ["workout-chat", "store-webhook", "telegram", "store-github", "store-share", "store-history"],
  );
});

test("output files are numbered in order", () => {
  assert.deepEqual(
    STORE_SHOTS.map((_, i) => storeFileName(i)),
    ["01-workout.png", "02-webhook.png", "03-telegram.png", "04-github.png", "05-share.png", "06-history.png"],
  );
});

test("the capture test saves every captured screen", () => {
  const source = read("PulseCommitMarketingUITests/StoreCaptureUITests.swift");
  const saved = [...source.matchAll(/capture\("([^"]+)"/g)].map((m) => m[1]);
  assert.deepEqual(saved.sort(), [...CAPTURED_SCREENS].sort());
});

test("the plan documents every file and caption", () => {
  const plan = read("docs/store/screenshots-plan.md");
  STORE_SHOTS.forEach((shot, i) => {
    assert.ok(plan.includes(`| \`${storeFileName(i)}\` | \`${shot.kicker}\` | ${caption(shot)} |`), storeFileName(i));
  });
});

test("drawn scenes use the numbers the demo app shows", () => {
  const constant = (name: string) => Number(demoSwift.match(new RegExp(`static let ${name} = ([\\d_]+)`))?.[1].replaceAll("_", ""));
  assert.equal(DEMO_DAY.steps, constant("steps"));
  assert.equal(DEMO_DAY.activeKcal, constant("activeKcal"));
  assert.equal(DEMO_DAY.sleepMinutes, constant("sleepMinutes"));
  assert.ok(demoSwift.includes(`"avg": .int(${DEMO_DAY.avgHr})`));
  assert.ok(demoSwift.includes(`"max": .int(${DEMO_DAY.maxHr})`));
  assert.ok(demoSwift.includes(`"avg": .int(${DEMO_DAY.hrvMs})`));
  assert.ok(demoSwift.includes(`"count": .int(${DEMO_DAY.workouts})`));
});

test("the workout fits inside the demo day", () => {
  assert.ok(DEMO_WORKOUT.activeKcal < DEMO_DAY.activeKcal);
  assert.ok(DEMO_WORKOUT.avgHr < DEMO_DAY.maxHr);
  assert.deepEqual(
    WORKOUT_FACTS.map((f) => f.value),
    ["5.01 km", "30m 45s", "6:08/km", "avg 142 bpm", "388 kcal"],
  );
  assert.ok(APP_CLOCK < TELEGRAM_CLOCK);
});

test("no third-party agent names, delays or advice in the copy", () => {
  const copy = [...STORE_SHOTS.map((s) => `${s.kicker} ${s.title}`), plainText(WORKOUT_REPLY), plainText(EVENING_REPLY)];
  for (const text of copy) {
    assert.ok(text.length > 0);
    for (const pattern of [/openclaw/i, /hermes/i, /claude/i, /gpt/i, /openai/i, /instant/i, /real.?time/i, /seconds? later/i, /should/i, /—/]) {
      assert.doesNotMatch(text, pattern);
    }
  }
});
