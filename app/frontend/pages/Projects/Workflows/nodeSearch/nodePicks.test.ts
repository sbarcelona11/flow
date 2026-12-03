import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

type Picks = typeof import('./nodePicks');

const KEY = 'aixle.nodes.3.7';
const known = (...ids: string[]) => new Set(ids);
const ALL = known(...Array.from({ length: 12 }, (_, n) => `step:${n}`), 'step:agent', 'step:wait');

let readPicks: Picks['readPicks'];
let recordPick: Picks['recordPick'];
let toggleFavourite: Picks['toggleFavourite'];

beforeEach(async () => {
  localStorage.clear();
  vi.resetModules();
  ({ readPicks, recordPick, toggleFavourite } = await import('./nodePicks'));
});
afterEach(() => vi.restoreAllMocks());

describe('node picks', () => {
  it('keeps eight recents, newest first, without duplicates', () => {
    for (let n = 0; n < 10; n += 1) recordPick(3, 7, `step:${n}`);
    recordPick(3, 7, 'step:5');

    expect(readPicks(3, 7, ALL).recents).toEqual([
      'step:5',
      'step:9',
      'step:8',
      'step:7',
      'step:6',
      'step:4',
      'step:3',
      'step:2',
    ]);
    expect(JSON.parse(localStorage.getItem(KEY)!)).toMatchObject({ recents: expect.any(Array) });
  });

  it('keeps picks apart per user and project', () => {
    recordPick(3, 7, 'step:agent');
    expect(readPicks(3, 8, ALL)).toEqual({ recents: [], favourites: [] });
    expect(readPicks(4, 7, ALL)).toEqual({ recents: [], favourites: [] });
  });

  it('toggles a favourite on and off and keeps the recents', () => {
    recordPick(3, 7, 'step:wait');
    expect(toggleFavourite(3, 7, 'step:agent')).toEqual({ recents: ['step:wait'], favourites: ['step:agent'] });
    expect(readPicks(3, 7, ALL)).toEqual({ recents: ['step:wait'], favourites: ['step:agent'] });
    expect(toggleFavourite(3, 7, 'step:agent')).toEqual({ recents: ['step:wait'], favourites: [] });
    expect(readPicks(3, 7, ALL).favourites).toEqual([]);
  });

  it('drops ids the contract no longer lists', () => {
    recordPick(3, 7, 'block:acme/gone@1');
    recordPick(3, 7, 'step:agent');
    toggleFavourite(3, 7, 'block:acme/gone@1');
    toggleFavourite(3, 7, 'step:wait');

    expect(readPicks(3, 7, known('step:agent', 'step:wait'))).toEqual({
      recents: ['step:agent'],
      favourites: ['step:wait'],
    });
  });

  it('reads nothing and writes nothing without a user or a project', () => {
    localStorage.setItem('aixle.nodes.null.7', JSON.stringify({ recents: ['step:agent'], favourites: [] }));
    localStorage.setItem('aixle.nodes.3.null', JSON.stringify({ recents: ['step:agent'], favourites: [] }));

    expect(readPicks(null, 7, ALL)).toEqual({ recents: [], favourites: [] });
    expect(readPicks(3, null, ALL)).toEqual({ recents: [], favourites: [] });

    recordPick(null, 7, 'step:wait');
    recordPick(3, null, 'step:wait');
    expect(toggleFavourite(null, 7, 'step:wait')).toEqual({ recents: [], favourites: [] });
    expect(toggleFavourite(3, null, 'step:wait')).toEqual({ recents: [], favourites: [] });
    expect(localStorage.length).toBe(2);
  });

  it('gives empty picks when localStorage throws', () => {
    recordPick(5, 9, 'step:agent');
    vi.spyOn(Storage.prototype, 'getItem').mockImplementation(() => {
      throw new DOMException('denied', 'SecurityError');
    });
    vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
      throw new DOMException('full', 'QuotaExceededError');
    });

    expect(readPicks(5, 9, ALL)).toEqual({ recents: [], favourites: [] });
    expect(() => recordPick(5, 9, 'step:wait')).not.toThrow();
    expect(toggleFavourite(5, 9, 'step:wait')).toEqual({ recents: ['step:wait'], favourites: ['step:wait'] });
  });

  it('keeps the picks for the page when localStorage refuses to save them', () => {
    toggleFavourite(6, 9, 'step:wait');
    vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
      throw new DOMException('full', 'QuotaExceededError');
    });

    expect(toggleFavourite(6, 9, 'step:agent')).toEqual({ recents: [], favourites: ['step:wait', 'step:agent'] });
    recordPick(6, 9, 'step:agent');
    expect(readPicks(6, 9, ALL)).toEqual({ recents: ['step:agent'], favourites: ['step:wait', 'step:agent'] });
    expect(toggleFavourite(6, 9, 'step:agent')).toEqual({ recents: ['step:agent'], favourites: ['step:wait'] });
    expect(readPicks(6, 9, ALL).favourites).toEqual(['step:wait']);
  });

  it('reads localStorage again once it saves', () => {
    const refuse = vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
      throw new DOMException('full', 'QuotaExceededError');
    });
    toggleFavourite(7, 9, 'step:wait');
    refuse.mockRestore();
    recordPick(7, 9, 'step:agent');
    localStorage.setItem('aixle.nodes.7.9', JSON.stringify({ recents: ['step:1'], favourites: [] }));

    expect(readPicks(7, 9, ALL)).toEqual({ recents: ['step:1'], favourites: [] });
  });

  it('gives empty picks when localStorage holds something else', () => {
    for (const junk of [
      'not json',
      'null',
      '42',
      '[]',
      '{"recents":"step:agent"}',
      '{"recents":[1,2],"favourites":{}}',
    ]) {
      localStorage.setItem(KEY, junk);
      expect(readPicks(3, 7, ALL)).toEqual({ recents: [], favourites: [] });
    }
    localStorage.setItem(KEY, 'not json');
    recordPick(3, 7, 'step:agent');
    expect(readPicks(3, 7, ALL)).toEqual({ recents: ['step:agent'], favourites: [] });
  });

  it('keeps only the ids out of a list that holds other values', () => {
    localStorage.setItem(KEY, JSON.stringify({ recents: [1, 'step:wait', null], favourites: [{}, 'step:agent'] }));
    recordPick(3, 7, 'step:agent');

    expect(JSON.parse(localStorage.getItem(KEY)!)).toEqual({
      recents: ['step:agent', 'step:wait'],
      favourites: ['step:agent'],
    });
  });
});
