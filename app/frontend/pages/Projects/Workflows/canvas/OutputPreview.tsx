import { IconFile, IconFileText, IconFileTypePdf, IconMusic, IconPhoto, IconVideo } from '@tabler/icons-react';
import { type KeyboardEvent, type MouseEvent, type ReactNode, useEffect, useState } from 'react';

import type { WorkflowRunAsset } from '@/types/generated';

import { formatFileSize } from 'shared/lib/formatFileSize';
import { extensionFromName, getPreviewType, type PreviewType } from 'shared/resources/assets/previewType';

import { useCanvasActions } from './CanvasActions';
import { firstLines, jsonTopKeys, PREVIEW_BYTES, PREVIEW_LINES, readPreviewText } from './previewText';
import { useStepRun } from './RunOverlayContext';
import { useDetail } from './useDetail';
import classes from './WorkflowCanvas.module.css';

const keepKeys = (event: KeyboardEvent<HTMLElement>) => event.stopPropagation();
const keepClicks = (event: MouseEvent<HTMLElement>) => event.stopPropagation();

/** Each output's start is read once a page: nodes unmount on zoom-out and off screen, and come back. */
const reads = new Map<string, Promise<string | null>>();
const texts = new Map<string, string | null>();

function readStart(url: string): Promise<string | null> {
  let pending = reads.get(url);
  if (!pending) {
    pending = fetch(url, { headers: { Range: `bytes=0-${PREVIEW_BYTES - 1}` } })
      .then((response) => (response.ok ? readPreviewText(response) : null))
      .catch(() => null)
      .then((text) => {
        texts.set(url, text);
        return text;
      });
    reads.set(url, pending);
  }
  return pending;
}

/** The start of the file at `url`: `undefined` while it loads or with no url, `null` when it could not be read. */
function useStartOf(url: string | null): string | null | undefined {
  const [read, setRead] = useState(() => ({ url, text: url === null ? undefined : texts.get(url) }));
  useEffect(() => {
    if (url === null) return;
    let mounted = true;
    void readStart(url).then((text) => {
      if (mounted) setRead({ url, text });
    });
    return () => {
      mounted = false;
    };
  }, [url]);
  if (url === null) return undefined;
  return read.url === url ? read.text : texts.get(url);
}

const TYPE_ICONS: Record<PreviewType, ReactNode> = {
  image: <IconPhoto size={14} />,
  svg: <IconPhoto size={14} />,
  video: <IconVideo size={14} />,
  audio: <IconMusic size={14} />,
  pdf: <IconFileTypePdf size={14} />,
  text: <IconFileText size={14} />,
  markdown: <IconFileText size={14} />,
  unsupported: <IconFile size={14} />,
};

function FileLine({ asset }: { asset: WorkflowRunAsset }) {
  const type = getPreviewType(asset.contentType, asset.name);
  return (
    <span className={classes.outputFile}>
      <span className={classes.outputIcon} data-testid="output-type-icon" data-type={type} aria-hidden>
        {TYPE_ICONS[type]}
      </span>
      <span className={classes.outputName}>{asset.name}</span>
      <span className={classes.outputSize}>{formatFileSize(asset.fileSize)}</span>
    </span>
  );
}

const isJson = (asset: WorkflowRunAsset) =>
  Boolean(asset.contentType?.toLowerCase().includes('json')) || extensionFromName(asset.name) === 'json';

type Look = 'image' | 'text' | 'file';

function lookOf(asset: WorkflowRunAsset): Look {
  if (!asset.downloadUrl) return 'file';
  const type = getPreviewType(asset.contentType, asset.name);
  if (type === 'image' || type === 'svg') return 'image';
  if (type === 'text' || type === 'markdown' || isJson(asset)) return 'text';
  return 'file';
}

/** What a step produced in the shown run: the first output and how many more, or only the count when zoomed out. */
export function OutputPreview({ stepId, stepName }: { stepId: number; stepName: string }) {
  const outputs = useStepRun(stepId)?.outputs ?? [];
  const { detailed } = useDetail();
  const { openOutputs } = useCanvasActions();
  const first = outputs.at(0);
  const look = first ? lookOf(first) : 'file';
  const text = useStartOf(detailed && first && look === 'text' ? (first.downloadUrl ?? null) : null);
  if (!first) return null;
  if (!detailed)
    return (
      <div className={classes.outputCount}>{`${outputs.length} ${outputs.length === 1 ? 'output' : 'outputs'}`}</div>
    );

  const lines = typeof text === 'string' ? firstLines(isJson(first) ? jsonTopKeys(text) : text, PREVIEW_LINES) : null;
  let shown: 'image' | 'text' | 'loading' | 'file' = look;
  if (look === 'text') shown = text === undefined ? 'loading' : lines === null ? 'file' : 'text';
  return (
    <div className={`${classes.outputs} nodrag nopan`} onKeyDown={keepKeys} onClick={keepClicks}>
      <button
        type="button"
        className={classes.outputButton}
        aria-label={`Open outputs of ${stepName}`}
        data-preview={shown}
        onClick={() => openOutputs(stepId)}
      >
        {shown === 'image' && (
          <img src={first.downloadUrl} alt={first.name} width={96} loading="lazy" className={classes.outputImage} />
        )}
        {shown === 'text' && <pre className={classes.outputText}>{lines}</pre>}
        {(shown === 'loading' || shown === 'file') && <FileLine asset={first} />}
        {outputs.length > 1 && <span className={classes.outputMore}>{`+${outputs.length - 1}`}</span>}
      </button>
    </div>
  );
}
