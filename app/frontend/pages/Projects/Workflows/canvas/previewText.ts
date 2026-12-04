export const PREVIEW_BYTES = 4096;
export const PREVIEW_LINES = 4;

export const firstLines = (text: string, count: number) => text.split(/\r?\n/).slice(0, count).join('\n');

/**
 * Reads the first `PREVIEW_BYTES` of a response and stops, whatever the server sent. Broken UTF-8 reads as
 * replacement characters; a character the cut splits is dropped.
 */
export async function readPreviewText(response: Response): Promise<string> {
  const bytes = new Uint8Array(PREVIEW_BYTES);
  let length = 0;
  const reader = response.body?.getReader();
  if (reader) {
    while (length < PREVIEW_BYTES) {
      const { done, value } = await reader.read();
      if (done) break;
      const take = Math.min(value.length, PREVIEW_BYTES - length);
      bytes.set(value.subarray(0, take), length);
      length += take;
    }
    reader.cancel().catch(() => {});
  }
  return new TextDecoder().decode(bytes.subarray(0, length), { stream: true });
}

/**
 * A JSON text indented two spaces, with each top-level key or item on its own line and what is nested folded to
 * `{…}` or `[…]`. It walks the characters instead of parsing, so the start of a file that was cut reads too.
 */
export function jsonTopKeys(text: string): string {
  let out = '';
  let depth = 0;
  let inString = false;
  let escaped = false;
  for (const char of text.trim()) {
    if (inString) {
      if (depth <= 1) out += char;
      if (escaped) escaped = false;
      else if (char === '\\') escaped = true;
      else if (char === '"') inString = false;
    } else if (char === '"') {
      inString = true;
      if (depth <= 1) out += char;
    } else if (char === '{' || char === '[') {
      depth += 1;
      if (depth === 1) out += `${char}\n  `;
      else if (depth === 2) out += `${char}…`;
    } else if (char === '}' || char === ']') {
      depth -= 1;
      if (depth === 0) out = `${out.trimEnd()}\n${char}`;
      else if (depth === 1) out += char;
    } else if (depth <= 1 && !/\s/.test(char)) {
      if (char === ',') out += depth === 1 ? ',\n  ' : ',';
      else if (char === ':') out += ': ';
      else out += char;
    }
  }
  return out;
}
