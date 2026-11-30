import type WorkflowRunAsset from 'types/generated/WorkflowRunAsset';

const PREVIEWABLE = new Set(['image/png', 'image/jpeg', 'image/webp']);

// A file can declare any pixel size, so the preview is always boxed in and never drawn at its natural size.
export function AssetImagePreview({
  asset,
}: {
  asset: Pick<WorkflowRunAsset, 'name' | 'contentType' | 'downloadUrl'>;
}) {
  if (!asset.downloadUrl || !asset.contentType || !PREVIEWABLE.has(asset.contentType)) return null;

  return (
    <img
      src={asset.downloadUrl}
      alt={asset.name}
      loading="lazy"
      style={{ display: 'block', maxWidth: 240, maxHeight: 160, objectFit: 'contain' }}
    />
  );
}
