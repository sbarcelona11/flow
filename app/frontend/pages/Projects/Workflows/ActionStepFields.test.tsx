import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import type { ActionTarget, ModuleBlock } from '@/types/generated';
import { answerFetch } from 'test/fetchStub';
import { renderPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import { ActionStepFields } from './ActionStepFields';
import { projectBlocks } from './useBlocks';

const target: ActionTarget = {
  type: 'rest_operation',
  name: 'list_invoices',
  serverName: 'billing',
  description: null,
  inputSchema: {},
  baseEffect: 'read',
  drifted: false,
  mcpServerId: null,
  tool: null,
  toolId: null,
  apiOperationId: 11,
  httpMethod: 'GET',
  path: '/invoices',
} as ActionTarget;

const block = (overrides: Partial<ModuleBlock> = {}): ModuleBlock => ({
  key: 'local/list-invoices@1',
  label: 'List invoices',
  executor: 'action',
  config: { type: 'object', properties: {} },
  status: 'valid',
  reason: null,
  unresolved: false,
  effect: 'read',
  origin: 'web',
  reviewState: 'reviewed',
  description: null,
  ports: { in: {}, out: { result: 'aixle/record@1' } },
  target: null,
  composite: null,
  source: 'project',
  version: 1,
  fromPackage: null,
  available: true,
  unavailableReason: null,
  outputFile: null,
  ...overrides,
});

const config = {
  target: 'rest_operation' as const,
  apiOperationId: 11,
  arguments: { query: { limit: '5' } },
  effect: 'read' as const,
  outputName: 'result.json',
  block: 'local/list-invoices@1',
};

function renderFields({
  readOnly = false,
  blocks = [block()],
  kindConfig = config,
  dirty = false,
  upgradable = true,
  actionTarget = target,
} = {}) {
  const onFieldChange = vi.fn();
  renderPage(
    <ActionStepFields
      step={{ id: 1, kindConfig } as never}
      targets={{ status: 'ready', targets: [actionTarget] } as never}
      blocks={projectBlocks('ready', blocks)}
      projectId={7}
      readOnly={readOnly}
      hasApproval={false}
      onFieldChange={onFieldChange}
      onAddApproval={vi.fn()}
      stepUpgrade={
        upgradable
          ? {
              workflowId: 3,
              baseVersion: 2,
              steps: [{ id: 1, kind: 'action', name: 'List', kindConfig } as never],
              dirty,
              onMoved: vi.fn(),
            }
          : undefined
      }
    />,
  );
  return { onFieldChange };
}

describe('Projects/Workflows/ActionStepFields: Detach from block', () => {
  it('drops kindConfig.block after a confirmation and keeps the rest of the call', async () => {
    const { onFieldChange } = renderFields();

    await userEvent.click(screen.getByRole('button', { name: 'Detach from block' }));
    const confirm = await screen.findByRole('dialog', { name: 'Detach from block' });
    expect(
      within(confirm).getByText("This step will keep calling the same operation but won't follow the block any more."),
    ).toBeInTheDocument();
    expect(onFieldChange).not.toHaveBeenCalled();

    await userEvent.click(within(confirm).getByRole('button', { name: 'Detach' }));

    await waitFor(() => expect(onFieldChange).toHaveBeenCalledTimes(1));
    const [field, value] = onFieldChange.mock.calls[0] as [string, Record<string, unknown>];
    expect(field).toBe('kindConfig');
    expect(value).not.toHaveProperty('block');
    expect(value).toMatchObject({ target: 'rest_operation', apiOperationId: 11, outputName: 'result.json' });
  });

  it('does nothing when the confirmation is cancelled', async () => {
    const { onFieldChange } = renderFields();

    await userEvent.click(screen.getByRole('button', { name: 'Detach from block' }));
    await userEvent.click(
      within(await screen.findByRole('dialog', { name: 'Detach from block' })).getByRole('button', { name: 'Cancel' }),
    );

    expect(onFieldChange).not.toHaveBeenCalled();
  });

  it('is the way out of an archived or invalid block', () => {
    renderFields({ blocks: [] });

    expect(screen.getByRole('alert')).toHaveTextContent(/invalid or archived/);
    expect(screen.getByRole('button', { name: 'Detach from block' })).toBeInTheDocument();
  });

  it('says why an invalid block cannot be used', () => {
    renderFields({ blocks: [block({ status: 'invalid', reason: 'Its connector was archived.' })] });

    expect(screen.getByRole('alert')).toHaveTextContent('Its connector was archived.');
  });

  it('is not offered for a step without a block, nor to a viewer', () => {
    renderFields({ kindConfig: { ...config, block: undefined } as never });
    expect(screen.queryByRole('button', { name: 'Detach from block' })).not.toBeInTheDocument();
  });

  it('is hidden when the step is read-only', () => {
    renderFields({ readOnly: true });
    expect(screen.queryByRole('button', { name: 'Detach from block' })).not.toBeInTheDocument();
  });
});

describe('Projects/Workflows/ActionStepFields: newer block version', () => {
  const withTarget = { target: { type: 'rest_operation', apiOperationId: 11 } as ModuleBlock['target'] };
  const blocks = [block(withTarget), block({ key: 'local/list-invoices@3', ...withTarget })];

  it('says which version is available and opens the upgrade dialog', async () => {
    answerFetch({ 'GET /api/v1/projects/7/blocks/diff': { breaking: false, changes: [] } });
    renderFields({ blocks });

    expect(screen.getByText('v3 available')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Upgrade' }));

    expect(await screen.findByRole('dialog', { name: 'Upgrade steps to a newer block version' })).toBeInTheDocument();
  });

  it('asks for a save first while the workflow has unsaved edits', () => {
    renderFields({ blocks, dirty: true });

    expect(screen.getByRole('button', { name: 'Upgrade' })).toBeDisabled();
    expect(screen.getByText('Save your changes before upgrading.')).toBeInTheDocument();
  });

  it('says nothing when the step already uses the newest version', () => {
    renderFields({ blocks: [block(withTarget)] });
    expect(screen.queryByText(/available/)).not.toBeInTheDocument();
  });

  it('offers no upgrade to a read-only builder', () => {
    renderFields({ blocks, readOnly: true });
    expect(screen.queryByRole('button', { name: 'Upgrade' })).not.toBeInTheDocument();
  });
});

describe('Projects/Workflows/ActionStepFields: an asynchronous target', () => {
  const video = {
    ...target,
    name: 'generate_video',
    apiOperationId: 12,
    httpMethod: 'POST',
    path: '/videos',
    baseEffect: 'write',
    unitCostCents: 10,
    quantityPath: 'body.duration_seconds',
    async: { deadlineSeconds: 3600, resultHosts: [], resultKind: 'file', contentTypes: ['video/mp4'] },
  } as ActionTarget;
  const videoConfig = {
    target: 'rest_operation' as const,
    apiOperationId: 12,
    arguments: {},
    effect: 'write' as const,
    outputName: 'result.mp4',
  };

  it('shows the estimate and the wait', () => {
    renderFields({ actionTarget: video, kindConfig: videoConfig as never, upgradable: false });

    expect(screen.getByText('$0.10 × duration_seconds')).toBeInTheDocument();
    expect(screen.getByText('Runs in the background: waits up to 60 minutes')).toBeInTheDocument();
  });

  it('proposes result.mp4 for a video/mp4 result when the target is chosen', async () => {
    const { onFieldChange } = renderFields({
      actionTarget: video,
      kindConfig: { arguments: {}, effect: 'write', outputName: 'result.json' } as never,
      upgradable: false,
    });

    await userEvent.click(screen.getByRole('combobox', { name: 'Tool' }));
    await userEvent.click(await screen.findByRole('option', { name: /\/videos/ }));

    expect(onFieldChange).toHaveBeenCalledWith('kindConfig', expect.objectContaining({ outputName: 'result.mp4' }));
    expect(onFieldChange).toHaveBeenCalledWith('outputAssetSpecs', [
      { name: 'result.mp4', assetType: 'file', required: true, namePattern: null },
    ]);
  });

  it('keeps an output name the author typed', async () => {
    const { onFieldChange } = renderFields({
      actionTarget: video,
      kindConfig: { arguments: {}, effect: 'write', outputName: 'clip.mp4' } as never,
      upgradable: false,
    });

    await userEvent.click(screen.getByRole('combobox', { name: 'Tool' }));
    await userEvent.click(await screen.findByRole('option', { name: /\/videos/ }));

    expect(onFieldChange).toHaveBeenCalledWith('kindConfig', expect.objectContaining({ outputName: 'clip.mp4' }));
  });

  it('shows no wait for a synchronous target', () => {
    renderFields({ upgradable: false });
    expect(screen.queryByText(/Runs in the background/)).not.toBeInTheDocument();
  });
});

describe('Projects/Workflows/ActionStepFields: a file link argument', () => {
  const post = {
    ...target,
    name: 'publish',
    apiOperationId: 13,
    httpMethod: 'POST',
    path: '/posts',
    baseEffect: 'write',
    inputSchema: { type: 'object', properties: { media_url: { type: 'string' } } },
  } as ActionTarget;
  const postConfig = {
    target: 'rest_operation' as const,
    apiOperationId: 13,
    arguments: {},
    effect: 'write' as const,
    outputName: 'result.json',
  };
  const sources = [{ value: '{{output:12:image.png}}', label: 'image.png' }];

  function renderPost({ kindConfig = postConfig, readOnly = false, fileSources = sources } = {}) {
    const onFieldChange = vi.fn();
    renderPage(
      <ActionStepFields
        step={{ id: 1, kindConfig } as never}
        targets={{ status: 'ready', targets: [post] } as never}
        blocks={projectBlocks('ready', [])}
        projectId={7}
        readOnly={readOnly}
        hasApproval
        onFieldChange={onFieldChange}
        onAddApproval={vi.fn()}
        fileSources={fileSources}
      />,
    );
    return { onFieldChange };
  }

  it('Use a file link inserts the reference with a one hour lifetime and shows it as a link', async () => {
    const { onFieldChange } = renderPost();

    await userEvent.click(screen.getByRole('button', { name: 'Use a file link' }));
    await userEvent.click(screen.getByRole('combobox', { name: 'File to link for media_url' }));
    await userEvent.click(await screen.findByRole('option', { name: 'image.png' }));

    expect(onFieldChange).toHaveBeenLastCalledWith('kindConfig', {
      ...postConfig,
      arguments: { media_url: { $link: '{{output:12:image.png}}', ttl_seconds: 3600 } },
    });
    expect(screen.getByText('Link to image.png (1 hour)')).toBeInTheDocument();
  });

  it('shows a saved link and removes it', async () => {
    const saved = {
      ...postConfig,
      arguments: { media_url: { $link: '{{output:12:image.png}}', ttl_seconds: 86_400 } },
    };
    const { onFieldChange } = renderPost({ kindConfig: saved });

    expect(screen.getByText('Link to image.png (1 day)')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Remove link' }));

    expect(onFieldChange).toHaveBeenLastCalledWith('kindConfig', { ...postConfig, arguments: {} });
  });

  it('is not offered without files to link or to a viewer', () => {
    renderPost({ fileSources: [] });
    expect(screen.queryByRole('button', { name: 'Use a file link' })).not.toBeInTheDocument();
  });

  it('is hidden when the builder is read-only', () => {
    renderPost({ readOnly: true });
    expect(screen.queryByRole('button', { name: 'Use a file link' })).not.toBeInTheDocument();
  });
});

describe('Projects/Workflows/ActionStepFields: connection', () => {
  const NOT_CONNECTED =
    'This connector is not connected yet. The workflow can be published, but the step fails until someone connects it.';

  it('a target that needs a connection shows the warning', () => {
    renderFields({
      blocks: [],
      kindConfig: { ...config, block: undefined } as never,
      actionTarget: { ...target, needsConnection: true },
    });

    expect(screen.getByRole('alert')).toHaveTextContent(NOT_CONNECTED);
  });

  it('a connected target shows no warning', () => {
    renderFields({
      blocks: [],
      kindConfig: { ...config, block: undefined } as never,
      actionTarget: { ...target, needsConnection: false },
    });

    expect(screen.queryByText(NOT_CONNECTED)).not.toBeInTheDocument();
  });
});
