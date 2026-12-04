import { describe, expect, it } from 'vitest';

import { firstLines, jsonTopKeys, PREVIEW_BYTES, readPreviewText } from './previewText';

describe('Projects/Workflows/canvas/previewText', () => {
  it('keeps the first lines of a text', () => {
    expect(firstLines('one\r\ntwo\nthree\nfour\nfive', 4)).toBe('one\ntwo\nthree\nfour');
    expect(firstLines('only', 4)).toBe('only');
  });

  it('pretty-prints the top keys of a JSON object and folds what is nested', () => {
    const text = '{"name":"Ada, \\"the\\" first","tags":["a","b"],"address":{"city":"X"},"age":3}';

    expect(jsonTopKeys(text)).toBe(
      ['{', '  "name": "Ada, \\"the\\" first",', '  "tags": […],', '  "address": {…},', '  "age": 3', '}'].join('\n'),
    );
  });

  it('pretty-prints the start of a JSON text that was cut', () => {
    expect(jsonTopKeys('[{"id":1},{"id":2},{"i')).toBe(['[', '  {…},', '  {…},', '  {…'].join('\n'));
  });

  it('reads no more than 4 KB of a larger answer', async () => {
    const text = await readPreviewText(new Response('a'.repeat(50 * 1024), { status: 200 }));

    expect(PREVIEW_BYTES).toBe(4096);
    expect(text).toBe('a'.repeat(4096));
  });

  it('shows broken UTF-8 as replacement characters and drops a character the cut split', async () => {
    const bytes = new Uint8Array([
      ...new TextEncoder().encode('f'),
      0xff,
      0x6f,
      ...new Array(4092).fill(0x61),
      0xc3,
      0xa9,
    ]);

    const text = await readPreviewText(new Response(bytes, { status: 206 }));

    expect(text.startsWith('f�o')).toBe(true);
    expect(text.endsWith('a')).toBe(true);
  });
});
