import { afterAll, beforeAll, describe, expect, test } from 'vitest';
import { INSTRUCTIONS } from '../src/server.js';
import { connect, EXPORT_V1, type Harness } from './helpers.js';

let h: Harness;

beforeAll(async () => {
  h = await connect(EXPORT_V1);
});

afterAll(async () => {
  await h.close();
});

describe('in-memory protocol', () => {
  test('tools/list returns exactly the six tools with read-only annotations', async () => {
    const { tools } = await h.client.listTools();
    expect(tools.map((t) => t.name)).toEqual(['get_overview', 'get_day', 'get_daily_metrics', 'list_workouts', 'get_workout', 'get_samples']);
    for (const tool of tools) {
      expect(tool.annotations).toEqual({ readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false });
      expect(tool.description!.length).toBeLessThan(400);
      expect(tool.inputSchema.additionalProperties).toBe(false);
      expect(tool).not.toHaveProperty('outputSchema');
    }
    expect(JSON.stringify({ tools }).length).toBeLessThan(6000);
  });

  test('instructions are sent and short', () => {
    expect(h.client.getInstructions()).toBe(INSTRUCTIONS);
    expect(INSTRUCTIONS.length).toBeLessThan(600);
  });

  test('every tool is callable and returns one text block of JSON', async () => {
    for (const [name, args] of [
      ['get_overview', {}],
      ['get_day', { date: 'latest' }],
      ['get_daily_metrics', { metrics: ['steps.total'] }],
      ['list_workouts', {}],
      ['get_workout', { id: '00000000-0000-4000-8000-0000000000A1' }],
      ['get_samples', { category: 'heart_rate', date: 'latest' }],
    ] as const) {
      const result = await h.client.callTool({ name, arguments: args });
      const content = result.content as { type: string; text: string }[];
      expect(content).toHaveLength(1);
      expect(content[0]?.type).toBe('text');
      expect(() => JSON.parse(content[0]!.text)).not.toThrow();
      expect(result).not.toHaveProperty('structuredContent');
      expect(result.isError).toBeFalsy();
    }
  });

  test('resources/list has only the schema resource and prompts are not offered', async () => {
    const { resources } = await h.client.listResources();
    expect(resources.map((r) => r.uri)).toEqual(['pulsecommit://schema']);
    const read = await h.client.readResource({ uri: 'pulsecommit://schema' });
    expect(read.contents[0]).toMatchObject({ mimeType: 'text/markdown' });
    expect(h.client.getServerCapabilities()?.prompts).toBeUndefined();
  });
});
