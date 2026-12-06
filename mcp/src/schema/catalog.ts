export type ValueType = 'number' | 'string' | 'timestamp';
export type Aggregation = 'sum' | 'mean' | 'max' | 'min' | 'last' | 'none';

export interface KeySpec {
  unit: string | null;
  type: ValueType;
  aggregation: Aggregation;
}

export interface CategorySpec {
  unit: string | null;
  exportedUnit: string;
  wakeDated?: boolean;
  keys: Record<string, KeySpec>;
}

const sum = (unit: string): KeySpec => ({ unit, type: 'number', aggregation: 'sum' });
const mean = (unit: string): KeySpec => ({ unit, type: 'number', aggregation: 'mean' });
const max = (unit: string): KeySpec => ({ unit, type: 'number', aggregation: 'max' });
const min = (unit: string): KeySpec => ({ unit, type: 'number', aggregation: 'min' });
const last = (unit: string): KeySpec => ({ unit, type: 'number', aggregation: 'last' });
const flag: KeySpec = { unit: null, type: 'number', aggregation: 'max' };
const text: KeySpec = { unit: null, type: 'string', aggregation: 'none' };
const timestamp: KeySpec = { unit: null, type: 'timestamp', aggregation: 'none' };

function baseline(unit: string): Record<string, KeySpec> {
  return {
    [`baseline_${unit}`]: mean(unit),
    [`deviation_${unit}`]: mean(unit),
    baseline_days: mean('days'),
    baseline_window_days: mean('days'),
    baseline_minimum_days: mean('days'),
    baseline_method: text,
    baseline_history_limited: flag,
  };
}

export const CATALOG: Record<string, CategorySpec> = {
  steps: { unit: 'count', exportedUnit: 'count', keys: { total: sum('count') } },
  active_energy: { unit: 'kcal', exportedUnit: 'kcal', keys: { total: sum('kcal') } },
  basal_energy: { unit: 'kcal', exportedUnit: 'kcal', keys: { total: sum('kcal') } },
  time_in_daylight: { unit: 'min', exportedUnit: 'min', keys: { total: sum('min') } },
  distance_walking_running: { unit: 'km', exportedUnit: 'km', keys: { total: sum('km') } },
  activity_rings: {
    unit: null,
    exportedUnit: 'mixed',
    keys: { stand_hours: sum('h'), exercise_minutes: sum('min') },
  },
  heart_rate: { unit: 'bpm', exportedUnit: 'count/min', keys: { avg: mean('bpm'), max: max('bpm') } },
  resting_heart_rate: { unit: 'bpm', exportedUnit: 'bpm', keys: { value: mean('bpm'), ...baseline('bpm') } },
  hrv_sdnn: { unit: 'ms', exportedUnit: 'ms', keys: { avg: mean('ms'), sample_count: mean('count'), ...baseline('ms') } },
  vo2_max: {
    unit: 'ml/kg·min',
    exportedUnit: 'ml/kg·min',
    keys: {
      value: mean('ml/kg·min'),
      latest_value: last('ml/kg·min'),
      latest_measured_at: timestamp,
      latest_age_days: last('days'),
      latest_history_limited: flag,
    },
  },
  sleep_heart_rate: {
    unit: 'bpm',
    exportedUnit: 'bpm',
    wakeDated: true,
    keys: { min: min('bpm'), avg: mean('bpm'), sample_count: mean('count'), min_at: timestamp },
  },
  respiratory_rate: {
    unit: 'breaths/min',
    exportedUnit: 'breaths/min',
    wakeDated: true,
    keys: { sleep_avg: mean('breaths/min'), sample_count: mean('count') },
  },
  sleep: {
    unit: 'min',
    exportedUnit: 'min',
    wakeDated: true,
    keys: {
      duration_minutes: mean('min'),
      stage_deep: mean('min'),
      stage_rem: mean('min'),
      stage_core: mean('min'),
      stage_awake: mean('min'),
      sleep_start: timestamp,
      sleep_end: timestamp,
    },
  },
  body_mass: { unit: 'kg', exportedUnit: 'kg', keys: { value: mean('kg'), measured_at: timestamp, ...baseline('kg') } },
  body_composition: {
    unit: null,
    exportedUnit: 'mixed',
    keys: {
      body_fat_percent: mean('%'),
      body_fat_measured_at: timestamp,
      lean_mass_kg: mean('kg'),
      lean_mass_measured_at: timestamp,
    },
  },
  wrist_temperature: {
    unit: 'degC',
    exportedUnit: 'degC',
    wakeDated: true,
    keys: {
      avg_c: mean('degC'),
      baseline_c: mean('degC'),
      deviation_c: mean('degC'),
      sample_count: mean('count'),
      baseline_nights: mean('nights'),
      baseline_window_days: mean('days'),
      baseline_minimum_nights: mean('nights'),
      baseline_method: text,
      source_name: text,
      source_bundle_id: text,
    },
  },
  nutrition: {
    unit: null,
    exportedUnit: 'mixed',
    keys: {
      energy_kcal: sum('kcal'),
      protein_g: sum('g'),
      carbs_g: sum('g'),
      fat_g: sum('g'),
      fiber_g: sum('g'),
      sugar_g: sum('g'),
      water_ml: sum('mL'),
      caffeine_mg: sum('mg'),
    },
  },
  state_of_mind: {
    unit: null,
    exportedUnit: 'entries',
    keys: { count: sum('entries'), avg_valence: mean('valence') },
  },
  workouts: { unit: 'workouts', exportedUnit: 'workouts', keys: { count: sum('workouts') } },
};

export interface MetricInfo extends KeySpec {
  known: boolean;
}

const ISO_UTC = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$/;

export function inferType(value: unknown): ValueType {
  if (typeof value === 'number') return 'number';
  if (typeof value === 'string' && ISO_UTC.test(value)) return 'timestamp';
  return 'string';
}

export function metricInfo(category: string, key: string, exportedUnit?: unknown, sample?: unknown): MetricInfo {
  const spec = CATALOG[category];
  const keySpec = spec?.keys[key];
  if (keySpec) return { ...keySpec, known: true };
  const type = inferType(sample);
  let unit: string | null = null;
  if (type === 'number') {
    if (spec) unit = spec.unit;
    else if (typeof exportedUnit === 'string' && exportedUnit !== 'mixed') unit = exportedUnit;
  }
  return { unit, type, aggregation: type === 'number' ? 'mean' : 'none', known: false };
}

export function catalogMetricNames(): string[] {
  return Object.entries(CATALOG).flatMap(([category, spec]) =>
    Object.keys(spec.keys).map((key) => `${category}.${key}`),
  );
}

export const WORKOUT_COLUMNS = {
  columns: ['id', 'type', 'start', 'duration_min', 'distance_km', 'active_energy_kcal', 'avg_hr', 'max_hr', 'has_route', 'source_name', 'moving_min'],
  units: [null, null, null, 'min', 'km', 'kcal', 'bpm', 'bpm', null, null, 'min'],
} as const;

export const SOURCE_TOTALS_MEANING = 'Per-source totals as HealthKit reports them; they may not add up to total. Use total for energy balance.';

export function movingMinutes(value: unknown): number | null {
  return typeof value === 'number' && Number.isFinite(value) ? Math.round(value / 60) : null;
}

export interface SampleSpec {
  unit: string | null;
  additive: boolean;
  subUnits?: Record<string, string>;
}

export const SAMPLE_CATALOG: Record<string, SampleSpec> = {
  steps: { unit: 'count', additive: true },
  active_energy: { unit: 'kcal', additive: true },
  basal_energy: { unit: 'kcal', additive: true },
  time_in_daylight: { unit: 'min', additive: true },
  distance_walking_running: { unit: 'km', additive: true },
  activity_rings: { unit: null, additive: true, subUnits: { stand: 'min', exercise: 'min' } },
  heart_rate: { unit: 'bpm', additive: false },
  resting_heart_rate: { unit: 'bpm', additive: false },
  hrv_sdnn: { unit: 'ms', additive: false },
  vo2_max: { unit: 'ml/kg·min', additive: false },
  respiratory_rate: { unit: 'breaths/min', additive: false },
  body_mass: { unit: 'kg', additive: false },
  body_composition: { unit: null, additive: false, subUnits: { body_fat: 'fraction', lean_mass: 'kg' } },
  wrist_temperature: { unit: 'degC', additive: false },
  nutrition: {
    unit: null,
    additive: true,
    subUnits: { energy: 'kcal', protein: 'g', carbs: 'g', fat: 'g', fiber: 'g', sugar: 'g', water: 'mL', caffeine: 'mg' },
  },
  sleep: { unit: 'min', additive: false },
  state_of_mind: { unit: 'valence', additive: false },
};

export const WORKOUT_TYPES: readonly string[] = [
  'outdoor_run',
  'indoor_run',
  'outdoor_cycling',
  'indoor_cycling',
  'functional_strength_training',
  'traditional_strength_training',
  'walking',
  'hiking',
  'yoga',
  'swimming',
  'american_football',
  'archery',
  'australian_football',
  'badminton',
  'baseball',
  'basketball',
  'bowling',
  'boxing',
  'climbing',
  'cricket',
  'cross_training',
  'curling',
  'elliptical',
  'equestrian_sports',
  'fencing',
  'fishing',
  'golf',
  'gymnastics',
  'handball',
  'hockey',
  'hunting',
  'lacrosse',
  'martial_arts',
  'mind_and_body',
  'paddle_sports',
  'play',
  'preparation_and_recovery',
  'racquetball',
  'rowing',
  'rugby',
  'sailing',
  'skating_sports',
  'snow_sports',
  'soccer',
  'softball',
  'squash',
  'stair_climbing',
  'surfing_sports',
  'table_tennis',
  'tennis',
  'track_and_field',
  'volleyball',
  'water_fitness',
  'water_polo',
  'water_sports',
  'wrestling',
  'barre',
  'core_training',
  'cross_country_skiing',
  'downhill_skiing',
  'flexibility',
  'high_intensity_interval_training',
  'jump_rope',
  'kickboxing',
  'pilates',
  'snowboarding',
  'stairs',
  'step_training',
  'wheelchair_walk_pace',
  'wheelchair_run_pace',
  'tai_chi',
  'mixed_cardio',
  'hand_cycling',
  'disc_sports',
  'fitness_gaming',
  'cardio_dance',
  'social_dance',
  'pickleball',
  'cooldown',
  'swim_bike_run',
  'transition',
  'underwater_diving',
  'other',
];
