import { PREVIEW_BYTES, readPreviewText } from './previewText';

const MAX_IN_FLIGHT = 4;

/** Each output's start is read once a page: nodes unmount on zoom-out and off screen, and come back. */
const reads = new Map<string, Promise<string | null>>();
const texts = new Map<string, string | null>();

let active = 0;
const waiting: (() => void)[] = [];

// A canvas of many nodes at a readable zoom would otherwise start every read at once. A finished read hands its
// slot straight to the next one waiting.
async function inSlot<T>(task: () => Promise<T>): Promise<T> {
  if (active >= MAX_IN_FLIGHT) await new Promise<void>((resolve) => waiting.push(resolve));
  else active += 1;
  try {
    return await task();
  } finally {
    const next = waiting.shift();
    if (next) next();
    else active -= 1;
  }
}

/** The start of the file; `undefined` when the request failed, `null` when the server holds nothing to read. */
async function tryRead(url: string, ranged: boolean): Promise<string | null | undefined> {
  try {
    const response = await fetch(url, ranged ? { headers: { Range: `bytes=0-${PREVIEW_BYTES - 1}` } } : undefined);
    if (response.status === 416) return null;
    return response.ok ? await readPreviewText(response) : undefined;
  } catch {
    return undefined;
  }
}

// The download path redirects to storage, and nothing guarantees its CORS rules allow a Range header: a request the
// browser refuses fails like a network error, so a failed ranged read is tried once more without it. The stream
// cut in `readPreviewText` bounds what is read either way.
async function load(url: string): Promise<string | null | undefined> {
  const ranged = await tryRead(url, true);
  return ranged === undefined ? tryRead(url, false) : ranged;
}

/** The text read so far for `url`; `undefined` if it has not been read, `null` if it was read and held nothing. */
export const readTextOf = (url: string) => texts.get(url);

/** The start of the file at `url`, `null` when it could not be read. A failure is not remembered: the next call retries. */
export function readStart(url: string): Promise<string | null> {
  let pending = reads.get(url);
  if (!pending) {
    pending = inSlot(() => load(url)).then((text) => {
      if (text === undefined) {
        reads.delete(url);
        return null;
      }
      texts.set(url, text);
      return text;
    });
    reads.set(url, pending);
  }
  return pending;
}
