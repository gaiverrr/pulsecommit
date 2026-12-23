
export const DEMO_DAY = {
  steps: 12483,
  activeKcal: 642,
  avgHr: 68,
  maxHr: 164,
  hrvMs: 47,
  sleepMinutes: 451,
  workouts: 1,
};

export const DEMO_WORKOUT = {
  type: "Outdoor Run",
  distanceKm: 5.01,
  durationSeconds: 1845,
  activeKcal: 388,
  avgHr: 142,
};

export const APP_CLOCK = "20:45";
export const TELEGRAM_CLOCK = "21:02";

export function minutesSeconds(seconds: number): string {
  return `${Math.floor(seconds / 60)}m ${String(Math.round(seconds % 60)).padStart(2, "0")}s`;
}

export function pace(seconds: number, km: number): string {
  const perKm = Math.round(seconds / km);
  return `${Math.floor(perKm / 60)}:${String(perKm % 60).padStart(2, "0")}/km`;
}

export function hoursMinutes(minutes: number): string {
  return `${Math.floor(minutes / 60)}h ${String(minutes % 60).padStart(2, "0")}m`;
}

export const WORKOUT_FACTS: { label: string; value: string }[] = [
  { label: "Distance", value: `${DEMO_WORKOUT.distanceKm} km` },
  { label: "Duration", value: minutesSeconds(DEMO_WORKOUT.durationSeconds) },
  { label: "Avg pace", value: pace(DEMO_WORKOUT.durationSeconds, DEMO_WORKOUT.distanceKm) },
  { label: "Heart rate", value: `avg ${DEMO_WORKOUT.avgHr} bpm` },
  { label: "Energy", value: `${DEMO_WORKOUT.activeKcal} kcal` },
];

export type ReplyPart = { text: string; mono?: boolean };

export const WORKOUT_REPLY: ReplyPart[][] = [
  [
    { text: "Logged your run: " },
    { text: `${DEMO_WORKOUT.distanceKm} km`, mono: true },
    { text: " in " },
    { text: minutesSeconds(DEMO_WORKOUT.durationSeconds), mono: true },
    { text: "." },
  ],
  [{ text: "Pace is " }, { text: "9 s/km", mono: true }, { text: " faster than your last 5 km." }],
  [{ text: "This week: " }, { text: "3 runs, 16.4 km", mono: true }, { text: "." }],
];

export const EVENING_REPLY: ReplyPart[][] = [
  [{ text: "Steps " }, { text: "18%", mono: true }, { text: " above your average." }],
  [
    { text: "Sleep " },
    { text: hoursMinutes(DEMO_DAY.sleepMinutes), mono: true },
    { text: ", " },
    { text: "12 min", mono: true },
    { text: " longer." },
  ],
  [{ text: "One run: " }, { text: `${DEMO_WORKOUT.distanceKm} km`, mono: true }, { text: "." }],
];

export function plainText(parts: ReplyPart[][]): string {
  return parts.map((line) => line.map((p) => p.text).join("")).join("\n");
}

