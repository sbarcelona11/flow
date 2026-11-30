import { useState } from 'react';

import type WorkflowRunAsset from 'types/generated/WorkflowRunAsset';

const PREVIEWABLE = new Set(['image/png', 'image/jpeg', 'image/webp']);

// A file can declare any pixel size, so the preview is always boxed in and never drawn at its natural size.
export function AssetImagePreview({
  asset,
}: {
  asset: Pick<WorkflowRunAsset, 'name' | 'contentType' | 'downloadUrl'>;
}) {
  const [failed, setFailed] = useState(false);

  if (!asset.downloadUrl || !asset.contentType || !PREVIEWABLE.has(asset.contentType)) return null;

  if (failed) return <a href={asset.downloadUrl}>{asset.name}</a>;

  return (
    <img
      src={asset.downloadUrl}
      alt={asset.name}
      loading="lazy"
      onError={() => setFailed(true)}
      style={{ display: 'block', maxWidth: 240, maxHeight: 160, objectFit: 'contain' }}
    />
  );
}
