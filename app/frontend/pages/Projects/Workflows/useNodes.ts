import { useEffect, useState } from 'react';

import type { Node } from '@/types/generated';

import { apiRequest } from 'shared/lib/apiFetch';
import { apiV1ProjectNodesPath } from 'shared/routes';

export interface NodeList {
  nodes: Node[];
  status: 'idle' | 'loading' | 'ready' | 'error';
}

const IDLE: NodeList = { nodes: [], status: 'idle' };

/** The nodes the builder can place, fetched once when first wanted; a failure gives none. */
export function useNodes(projectId: number | null, enabled: boolean): NodeList {
  const [list, setList] = useState<NodeList>(IDLE);
  const [requested, setRequested] = useState(false);

  useEffect(() => {
    if (!enabled || requested || projectId == null) return;
    setRequested(true);
    setList({ nodes: [], status: 'loading' });
    apiRequest<{ nodes?: Node[] }>(apiV1ProjectNodesPath(projectId))
      .then((body) => setList({ nodes: Array.isArray(body?.nodes) ? body.nodes : [], status: 'ready' }))
      .catch(() => setList({ nodes: [], status: 'error' }));
  }, [enabled, requested, projectId]);

  return list;
}
