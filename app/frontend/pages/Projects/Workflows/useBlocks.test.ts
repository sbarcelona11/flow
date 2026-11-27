import { describe, expect, it, vi } from 'vitest';

import type { ModuleBlock } from '@/types/generated';
import { buildAixleBlock } from 'test/factories/aixleBlock';
import { buildCompanyBlock } from 'test/factories/companyBlock';
import { buildBlock } from 'test/factories/moduleBlock';
import { answerFetch, jsonResponse, unansweredFetch } from 'test/fetchStub';
import { act, renderHook, waitFor } from 'test/renderPage';

import { newerVersion, useBlocks } from './useBlocks';

describe('Projects/Workflows/useBlocks', () => {
  it('keeps the blocks it had when a reload fails', async () => {
    const answers = [() => jsonResponse([buildBlock()]), () => jsonResponse({ error: 'down' }, 500)];
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const answer = answers.shift();
      return answer ? answer() : unansweredFetch(input, init);
    });
    const { result } = renderHook(() => useBlocks(7, true));
    await waitFor(() => expect(result.current.status).toBe('ready'));

    act(() => {
      void result.current.reload?.();
    });

    await waitFor(() => expect(result.current.status).toBe('error'));
    expect(result.current.blocks).toHaveLength(1);
  });

  it('keeps the newer list when an older fetch answers after it', async () => {
    const pending: ((response: Response) => void)[] = [];
    vi.spyOn(globalThis, 'fetch').mockImplementation(() => new Promise<Response>((resolve) => pending.push(resolve)));
    const { result } = renderHook(() => useBlocks(7, true));
    await waitFor(() => expect(pending).toHaveLength(1));

    let fresh: Promise<ModuleBlock[]> | undefined;
    act(() => {
      fresh = result.current.reload?.();
    });
    await waitFor(() => expect(pending).toHaveLength(2));

    const newer = buildBlock({ key: 'local/newer@1' });
    await act(async () => {
      pending[1](jsonResponse([newer]));
      await fresh;
    });
    await act(async () => {
      pending[0](jsonResponse([buildBlock({ key: 'local/older@1' })]));
      await Promise.resolve();
    });

    expect(result.current.blocks.map((b) => b.key)).toEqual(['local/newer@1']);
    expect(result.current.status).toBe('ready');
  });
});

describe('Projects/Workflows/useBlocks: sources', () => {
  it('fetches the company and Aixle lists only once they are wanted', async () => {
    const spy = answerFetch({
      '/api/v1/projects/7/blocks': [buildBlock()],
      '/api/v1/projects/7/blocks/company': { blocks: [buildCompanyBlock()], truncated: true },
      '/api/v1/projects/7/blocks/aixle': { blocks: [buildAixleBlock()] },
    });
    const { result } = renderHook(() => useBlocks(7, true));
    await waitFor(() => expect(result.current.status).toBe('ready'));
    expect(spy).toHaveBeenCalledTimes(1);

    act(() => result.current.wantSource?.('company'));
    await waitFor(() => expect(result.current.companyStatus).toBe('ready'));
    expect(result.current.company).toHaveLength(1);
    expect(result.current.companyTruncated).toBe(true);
    expect(result.current.aixleStatus).toBe('idle');

    act(() => result.current.wantSource?.('aixle'));
    await waitFor(() => expect(result.current.aixleStatus).toBe('ready'));
    expect(result.current.aixle).toHaveLength(1);
  });

  it('lets a failing company list leave the project and Aixle lists alone', async () => {
    answerFetch({
      '/api/v1/projects/7/blocks': [buildBlock()],
      '/api/v1/projects/7/blocks/company': jsonResponse({ error: 'down' }, 500),
      '/api/v1/projects/7/blocks/aixle': { blocks: [buildAixleBlock()] },
    });
    const { result } = renderHook(() => useBlocks(7, true));
    act(() => {
      result.current.wantSource?.('company');
      result.current.wantSource?.('aixle');
    });

    await waitFor(() => expect(result.current.companyStatus).toBe('error'));
    await waitFor(() => expect(result.current.aixleStatus).toBe('ready'));
    expect(result.current.status).toBe('ready');
    expect(result.current.company).toEqual([]);
  });

  it('fetches nothing while the builder does not want blocks', () => {
    const spy = answerFetch({});
    const { result } = renderHook(() => useBlocks(7, false));
    act(() => result.current.wantSource?.('company'));

    expect(spy).not.toHaveBeenCalled();
  });
});

describe('Projects/Workflows/useBlocks: retry and reload', () => {
  const PROJECT = '/api/v1/projects/7/blocks';
  const COMPANY = '/api/v1/projects/7/blocks/company';
  const AIXLE = '/api/v1/projects/7/blocks/aixle';

  const countsOf = (spy: ReturnType<typeof answerFetch>) => {
    const urls = spy.mock.calls.map(([input]) => String(input));
    return (path: string) => urls.filter((url) => url === path).length;
  };

  function failThenAnswer(ok: unknown) {
    let calls = 0;
    return () => (++calls === 1 ? jsonResponse({ error: 'down' }, 500) : ok);
  }

  it.each([
    ['project', PROJECT, [buildBlock()], (r: ReturnType<typeof useBlocks>) => [r.status, r.blocks.length]],
    [
      'company',
      COMPANY,
      { blocks: [buildCompanyBlock()], truncated: false },
      (r: ReturnType<typeof useBlocks>) => [r.companyStatus, r.company.length],
    ],
    [
      'aixle',
      AIXLE,
      { blocks: [buildAixleBlock()] },
      (r: ReturnType<typeof useBlocks>) => [r.aixleStatus, r.aixle.length],
    ],
  ] as const)('retries only the %s list after it failed', async (source, path, body, read) => {
    const routes: Record<string, unknown> = {
      [PROJECT]: [buildBlock()],
      [COMPANY]: { blocks: [], truncated: false },
      [AIXLE]: { blocks: [] },
    };
    routes[path] = failThenAnswer(body);
    const spy = answerFetch(routes);
    const { result } = renderHook(() => useBlocks(7, true));
    act(() => {
      result.current.wantSource?.('company');
      result.current.wantSource?.('aixle');
    });
    const failed = () => read(result.current)[0];
    await waitFor(() => expect(failed()).toBe('error'));
    const before = countsOf(spy);
    const others = [PROJECT, COMPANY, AIXLE].filter((p) => p !== path).map((p) => [p, before(p)]);

    act(() => result.current.retry?.(source));

    await waitFor(() => expect(read(result.current)).toEqual(['ready', 1]));
    const after = countsOf(spy);
    expect(after(path)).toBe(2);
    expect(others.map(([p]) => after(p as string))).toEqual(others.map(([, n]) => n));
  });

  it('does not fetch a loaded list again when a tab asks for it again', async () => {
    const spy = answerFetch({
      [PROJECT]: [buildBlock()],
      [COMPANY]: { blocks: [], truncated: false },
      [AIXLE]: { blocks: [] },
    });
    const { result } = renderHook(() => useBlocks(7, true));
    act(() => result.current.wantSource?.('company'));
    await waitFor(() => expect(result.current.companyStatus).toBe('ready'));

    act(() => {
      result.current.wantSource?.('company');
      result.current.wantSource?.('aixle');
    });
    await waitFor(() => expect(result.current.aixleStatus).toBe('ready'));
    act(() => result.current.wantSource?.('company'));

    expect(countsOf(spy)(COMPANY)).toBe(1);
    expect(countsOf(spy)(PROJECT)).toBe(1);
  });

  it('resolves a reload with the project blocks fetched after it, and rejects when that fetch fails', async () => {
    const answers = [
      () => jsonResponse([buildBlock({ key: 'acme/one@1' })]),
      () => jsonResponse([buildBlock({ key: 'acme/one@1' }), buildBlock({ key: 'acme/two@1' })]),
      () => jsonResponse({ error: 'down' }, 500),
    ];
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const answer = answers.shift();
      return answer ? answer() : unansweredFetch(input, init);
    });
    const { result } = renderHook(() => useBlocks(7, true));
    await waitFor(() => expect(result.current.status).toBe('ready'));

    let reloading!: Promise<ModuleBlock[]>;
    act(() => {
      reloading = result.current.reload!();
    });
    expect((await reloading).map((block) => block.key)).toEqual(['acme/one@1', 'acme/two@1']);

    act(() => {
      reloading = result.current.reload!();
    });
    await expect(reloading).rejects.toBeInstanceOf(Error);
  });

  it('reloads the lists that are wanted and leaves the others alone', async () => {
    const spy = answerFetch({
      [PROJECT]: [buildBlock()],
      [COMPANY]: { blocks: [], truncated: false },
      [AIXLE]: { blocks: [] },
    });
    const { result } = renderHook(() => useBlocks(7, true));
    act(() => result.current.wantSource?.('company'));
    await waitFor(() => expect(result.current.companyStatus).toBe('ready'));

    act(() => {
      void result.current.reload?.();
    });

    await waitFor(() => expect(countsOf(spy)(COMPANY)).toBe(2));
    expect(countsOf(spy)(PROJECT)).toBe(2);
    expect(countsOf(spy)(AIXLE)).toBe(0);
  });
});

describe('Projects/Workflows/useBlocks: newerVersion', () => {
  const at = (version: number, overrides = {}) => buildBlock({ key: `acme/items@${version}`, ...overrides });

  it('answers the newest valid version of the same block, not an invalid or another block', () => {
    const blocks = [at(1), at(2), at(10), at(11, { status: 'invalid' }), buildBlock({ key: 'acme/other@12' })];

    expect(newerVersion(blocks, 'acme/items@1')?.key).toBe('acme/items@10');
    expect(newerVersion(blocks, 'acme/items@10')).toBeNull();
  });
});
