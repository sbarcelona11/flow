import { useEffect, useState } from 'react';

import type { Node } from '@/types/generated';

import { apiRequest } from 'shared/lib/apiFetch';
import { apiV1ProjectNodesPath } from 'shared/routes';

/** The nodes the builder can place, fetched once when first wanted; a failure gives none. */
export function useNodes(projectId: number | null, enabled: boolean): Node[] {
  const [nodes, setNodes] = useState<Node[]>([]);
  const [requested, setRequested] = useState(false);

  useEffect(() => {
    if (!enabled || requested || projectId == null) return;
    setRequested(true);
    apiRequest<{ nodes?: Node[] }>(apiV1ProjectNodesPath(projectId))
      .then((body) => setNodes(Array.isArray(body?.nodes) ? body.nodes : []))
      .catch(() => setNodes([]));
  }, [enabled, requested, projectId]);

  return nodes;
}
