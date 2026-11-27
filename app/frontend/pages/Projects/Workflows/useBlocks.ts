import { useCallback, useEffect, useMemo, useRef, useState } from 'react';

import type { AixleBlock, CompanyBlock, ModuleBlock } from '@/types/generated';

import { apiRequest } from 'shared/lib/apiFetch';
import { aixleApiV1ProjectBlocksPath, apiV1ProjectBlocksPath, companyApiV1ProjectBlocksPath } from 'shared/routes';

type Status = 'idle' | 'loading' | 'ready' | 'error';

export type BlockSource = 'company' | 'aixle';

export interface Blocks {
  status: Status;
  /** The project's own blocks. */
  blocks: ModuleBlock[];
  aixleStatus: Status;
  aixle: AixleBlock[];
  companyStatus: Status;
  company: CompanyBlock[];
  /** The company list stops at a fixed size. */
  companyTruncated: boolean;
  /** Fetches the lists again, for after a block was made; resolves with the project's blocks once they are fresh. */
  reload?: () => Promise<ModuleBlock[]>;
  /** Asks for the company or Aixle list, which are fetched only once a tab shows them. */
  wantSource?: (source: BlockSource) => void;
  /** Fetches one list again after it failed. */
  retry?: (source: 'project' | BlockSource) => void;
}

/** The project's blocks alone, for a caller that has no company or Aixle list. */
export const projectBlocks = (status: Status, blocks: ModuleBlock[]): Blocks => ({
  status,
  blocks,
  aixleStatus: 'idle',
  aixle: [],
  companyStatus: 'idle',
  company: [],
  companyTruncated: false,
});

interface Source<T> {
  status: Status;
  value: T;
}

function useSource<T>(
  path: string | null,
  wanted: boolean,
  round: number,
  initial: T,
  read: (body: never) => T,
  onSettled?: (round: number, outcome: { value: T } | { error: unknown }) => void,
) {
  const [state, setState] = useState<Source<T>>({ status: 'idle', value: initial });
  const [attempt, setAttempt] = useState(0);
  const fetched = useRef<string | null>(null);
  const latest = useRef(0);

  useEffect(() => {
    const turn = `${round}:${attempt}`;
    if (!wanted || path == null || fetched.current === turn) return;
    fetched.current = turn;
    const request = ++latest.current;
    const current = () => request === latest.current;
    setState((was) => ({ status: 'loading', value: was.value }));
    apiRequest<never>(path)
      .then((body) => {
        const value = read(body);
        if (current()) setState({ status: 'ready', value });
        onSettled?.(round, { value });
      })
      .catch((error: unknown) => {
        if (current()) setState((was) => ({ status: 'error', value: was.value }));
        onSettled?.(round, { error });
      });
  }, [wanted, path, round, attempt, read, onSettled]);

  const retry = useCallback(() => setAttempt((n) => n + 1), []);
  return [state, retry] as const;
}

interface CompanyList {
  blocks: CompanyBlock[];
  truncated: boolean;
}

const readProject = (body: ModuleBlock[]) => body;
const readAixle = (body: { blocks: AixleBlock[] }) => body.blocks;
const readCompany = (body: CompanyList) => body;
const NO_PROJECT: ModuleBlock[] = [];
const NO_AIXLE: AixleBlock[] = [];
const NO_COMPANY: CompanyList = { blocks: [], truncated: false };

/**
 * The reusable blocks, fetched once something in the builder needs them. The project's come first; the company's and
 * Aixle's follow when their tab is opened, and each fails on its own.
 */
export function useBlocks(projectId: number | null, wanted: boolean): Blocks {
  const [round, setRound] = useState(0);
  const [sources, setSources] = useState<ReadonlySet<BlockSource>>(new Set());
  const roundRef = useRef(0);
  const waiters = useRef<
    { round: number; resolve: (blocks: ModuleBlock[]) => void; reject: (error: unknown) => void }[]
  >([]);
  const settleProject = useCallback((settled: number, outcome: { value: ModuleBlock[] } | { error: unknown }) => {
    const [done, waiting] = [
      waiters.current.filter((w) => w.round <= settled),
      waiters.current.filter((w) => w.round > settled),
    ];
    waiters.current = waiting;
    for (const waiter of done) {
      if ('value' in outcome) waiter.resolve(outcome.value);
      else waiter.reject(outcome.error);
    }
  }, []);
  const [project, projectRetry] = useSource(
    projectId == null ? null : apiV1ProjectBlocksPath(projectId),
    wanted,
    round,
    NO_PROJECT,
    readProject,
    settleProject,
  );
  const [aixle, aixleRetry] = useSource(
    projectId == null ? null : aixleApiV1ProjectBlocksPath(projectId),
    wanted && sources.has('aixle'),
    round,
    NO_AIXLE,
    readAixle,
  );
  const [company, companyRetry] = useSource(
    projectId == null ? null : companyApiV1ProjectBlocksPath(projectId),
    wanted && sources.has('company'),
    round,
    NO_COMPANY,
    readCompany,
  );

  const reload = useCallback(() => {
    const fresh = new Promise<ModuleBlock[]>((resolve, reject) => {
      const next = ++roundRef.current;
      waiters.current.push({ round: next, resolve, reject });
      setRound(next);
    });
    fresh.catch(() => {});
    return fresh;
  }, []);
  const wantSource = useCallback(
    (source: BlockSource) => setSources((was) => (was.has(source) ? was : new Set(was).add(source))),
    [],
  );

  const retry = useCallback(
    (source: 'project' | BlockSource) =>
      ({ project: projectRetry, aixle: aixleRetry, company: companyRetry })[source](),
    [projectRetry, aixleRetry, companyRetry],
  );

  return useMemo(
    () => ({
      status: project.status,
      blocks: project.value,
      aixleStatus: aixle.status,
      aixle: aixle.value,
      companyStatus: company.status,
      company: company.value.blocks,
      companyTruncated: company.value.truncated,
      reload,
      wantSource,
      retry,
    }),
    [project, aixle, company, reload, wantSource, retry],
  );
}

/** A block an action step can be created from: a valid one that wraps an operation. */
export const isActionBlock = (block: ModuleBlock) =>
  block.executor === 'action' && block.status === 'valid' && block.target !== null;

/** A block that inserts as a group of steps: a valid composite. */
export const isCompositeBlock = (block: ModuleBlock) =>
  block.executor === 'composite' && block.status === 'valid' && block.composite !== null;

const REF = /^(.+)@(\d+)$/;

/** The version number a block key ends in, or null for a key that is not `namespace/slug@version`. */
export const versionOf = (key: string): number | null => {
  const match = REF.exec(key);
  return match ? Number(match[2]) : null;
};

/** The newest usable action block of the same namespace/slug as `key`, when it is newer than `key`. */
export function newerVersion(blocks: ModuleBlock[], key: string): ModuleBlock | null {
  const current = versionOf(key);
  if (current === null) return null;
  const name = REF.exec(key)![1];
  let newest: ModuleBlock | null = null;
  for (const block of blocks) {
    const version = versionOf(block.key);
    if (version === null || REF.exec(block.key)![1] !== name || !isActionBlock(block)) continue;
    if (version > current && version > (newest ? versionOf(newest.key)! : 0)) newest = block;
  }
  return newest;
}
