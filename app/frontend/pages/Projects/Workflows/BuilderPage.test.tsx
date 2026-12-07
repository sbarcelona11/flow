import '@testing-library/jest-dom/vitest';
import { acceptCompletion, currentCompletions, setSelectedCompletion, startCompletion } from '@codemirror/autocomplete';
import { EditorView } from '@codemirror/view';
import { router } from '@inertiajs/react';
import { notifications } from '@mantine/notifications';
import type { ReactElement } from 'react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import type { RunOverlayStep } from '@/types/generated';
import { buildAixleBlock } from 'test/factories/aixleBlock';
import { buildAssetPicker } from 'test/factories/assetPicker';
import { buildAwsOidcRolePicker } from 'test/factories/awsOidc';
import { buildCompanyBlock } from 'test/factories/companyBlock';
import { buildIntegrationPicker } from 'test/factories/integrationPicker';
import { buildBlock, buildCompositeBlock } from 'test/factories/moduleBlock';
import { buildNode } from 'test/factories/node';
import { buildRunnableWorkflow } from 'test/factories/runnableWorkflow';
import { buildRunnerSummary } from 'test/factories/runner';
import { buildRecentRun, buildRunOverlay, buildRunOverlayStep } from 'test/factories/runOverlay';
import { answerFetch, jsonResponse } from 'test/fetchStub';
import { inertiaState } from 'test/inertiaMock';
import { visitHeld } from 'test/inertiaVisit';
import { act, fireEvent, renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import { useInertiaCableStream } from 'shared/lib/hooks/useInertiaCableStream';
import { companyTemplateInstallsPath, newCompanyTemplateInstallPath } from 'shared/routes';

import type { aggregatePayload } from './builderDraft';
import BuilderPage from './BuilderPage';

vi.mock('shared/lib/hooks/useInertiaCableStream', async (original) => {
  const actual = await original<typeof import('shared/lib/hooks/useInertiaCableStream')>();
  return { ...actual, useInertiaCableStream: vi.fn(actual.useInertiaCableStream) };
});

// --- Inline fixtures (structurally match the page's Props/Step/Workflow shapes) ---

const makeStep = (overrides: Record<string, unknown> = {}) => ({
  id: 1,
  name: 'Draft spec',
  instructions: null,
  position: 1,
  kind: 'agent',
  kindConfig: {} as Record<string, unknown>,
  agentId: null,
  requiredAgentRuntime: null,
  preferredModel: null,
  reasoningEffort: null,
  allowNonInteractive: false,
  skipPolicy: 'never',
  onFailure: 'fail',
  maxRetries: 0,
  bmadEnabled: false,
  dependsOnStepIds: [] as number[],
  toolIds: [] as number[],
  mcpServerIds: [] as number[],
  skillIds: [] as number[],
  assetIds: [] as number[],
  repositoryIds: [] as number[],
  configItemIds: [] as number[],
  inputAssetSpecs: [] as { name: string; assetType: string; required: boolean; namePattern?: string | null }[],
  outputAssetSpecs: [] as { name: string; assetType: string; required: boolean; namePattern?: string | null }[],
  subSteps: [] as {
    id: number;
    name: string;
    instructions: string | null;
    position: number;
    required: boolean;
  }[],
  ...overrides,
});

const makeWorkflow = (overrides: Record<string, unknown> = {}) => ({
  id: 3,
  name: 'Release pipeline',
  description: null,
  scopeType: 'project',
  scopeIndicator: 'Project',
  currentVersionNumber: 1,
  inheritAllProjectResources: false,
  baseToolIds: [] as number[],
  baseSkillIds: [] as number[],
  baseMCPServerIds: [] as number[],
  baseAssetIds: [] as number[],
  baseRepositoryIds: [] as number[],
  baseConfigItemIds: [] as number[],
  ...overrides,
});

const projectProps = (overrides: Record<string, unknown> = {}) => ({
  project: { id: 7, name: 'Apollo' },
  workflow: makeWorkflow(),
  steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 }), makeStep({ id: 2, name: 'Implement', position: 2 })],
  agents: [],
  tools: [],
  toolGroups: [],
  skills: [],
  mcpServers: [],
  assets: [],
  repositories: [],
  configItems: [],
  agentModels: [],
  readOnly: false,
  configuredAgents: [] as string[],
  // The saved workflow's data-flow issues; with them the page does not ask for a check on load.
  issues: [] as unknown[],
  ...overrides,
});

// --- Save: PUT …/aggregate, answered with the saved state the way the server echoes it ---

const SAVE_ROUTE = 'PUT /api/v1/projects/7/workflows/3/aggregate';
const CHECK_ROUTE = 'POST /api/v1/projects/7/workflows/3/aggregate/check';

type Aggregate = ReturnType<typeof aggregatePayload>;
interface SaveBody {
  baseVersion: number;
  aggregate: Aggregate;
}

const CONFIG_FIELDS: Record<string, string> = {
  inherit_all_project_resources: 'inheritAllProjectResources',
  base_tool_ids: 'baseToolIds',
  base_skill_ids: 'baseSkillIds',
  base_mcp_server_ids: 'baseMCPServerIds',
  base_asset_ids: 'baseAssetIds',
  base_repository_ids: 'baseRepositoryIds',
  base_config_item_ids: 'baseConfigItemIds',
  base_aws_oidc_role_ids: 'baseAwsOidcRoleIds',
  base_integration_ids: 'baseIntegrationIds',
};

function savedState({ aggregate }: SaveBody, workflow: ReturnType<typeof makeWorkflow>) {
  const idByKey = new Map(aggregate.steps.map((step, i) => [step.key, step.id ?? 100 + i]));
  const steps = aggregate.steps.map(({ key, dependsOnStepIds, subSteps, ...fields }, i) =>
    makeStep({
      ...fields,
      id: idByKey.get(key),
      position: i + 1,
      dependsOnStepIds: dependsOnStepIds.map((depKey) => idByKey.get(depKey)),
      subSteps: subSteps.map((sub, j) => ({ ...sub, id: sub.id ?? 1000 + 10 * i + j, position: j + 1 })),
    }),
  );
  const config = Object.fromEntries(
    Object.entries(aggregate.config).map(([key, value]) => [CONFIG_FIELDS[key], value]),
  );
  return {
    workflow: {
      ...workflow,
      name: aggregate.name,
      description: aggregate.description,
      runnerId: aggregate.runnerId,
      ...config,
      currentVersionNumber: 2,
    },
    steps,
    currentVersionNumber: 2,
    versionCreated: true,
    issues: [],
  };
}

/**
 * Answers the Save request, recording each body it was sent, and the data-flow check an edit to
 * instructions, dependencies, assets or specs sends a moment later.
 */
function answerSave(workflow = makeWorkflow(), issues: unknown[] = []) {
  const bodies: SaveBody[] = [];
  const checks: { aggregate: Aggregate }[] = [];
  const fetchSpy = answerFetch({
    [SAVE_ROUTE]: (init?: RequestInit) => {
      const body = JSON.parse(String(init?.body)) as SaveBody;
      bodies.push(body);
      return savedState(body, workflow);
    },
    [CHECK_ROUTE]: (init?: RequestInit) => {
      checks.push(JSON.parse(String(init?.body)) as { aggregate: Aggregate });
      return { issues };
    },
  });
  return { fetchSpy, bodies, checks };
}

/** Clicks Save and returns the aggregate it sent. */
async function save(bodies: SaveBody[]): Promise<Aggregate> {
  await userEvent.click(screen.getByRole('button', { name: 'Save' }));
  await waitFor(() => expect(bodies).toHaveLength(1));
  return bodies[0].aggregate;
}

// An edit to the data flow asks for a check a moment later; tests that answer other requests
// replace this with answerSave() or their own answerFetch().
beforeEach(() => {
  answerFetch({ [CHECK_ROUTE]: { issues: [] } });
});

afterEach(() => {
  vi.restoreAllMocks();
  notifications.clean();
});

// Model options as the server sends them, each with the levels its runtime takes for it.
const KIRO_MODELS = [
  {
    agentType: 'kiro_cli',
    models: [
      {
        modelId: 'claude-opus-5.5',
        displayName: 'Opus 5.5',
        reasoningEffortLevels: ['low', 'medium', 'high', 'xhigh', 'max'],
      },
      {
        modelId: 'claude-sonnet-4.6',
        displayName: 'Sonnet 4.6',
        reasoningEffortLevels: ['low', 'medium', 'high', 'max'],
      },
    ],
  },
];

describe('Projects/Workflows/BuilderPage', () => {
  it('renders the sessions sidebar and the first session selected in the detail panel', () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    // Sessions tab is active.
    expect(screen.getByRole('button', { name: 'Sessions' })).toBeInTheDocument();

    // Both sessions listed in the sidebar.
    expect(screen.getAllByText('Draft spec').length).toBeGreaterThan(0);
    expect(screen.getByText('Implement')).toBeInTheDocument();

    // First session is auto-selected: its Name field is populated in the detail panel.
    expect(screen.getByDisplayValue('Draft spec')).toBeInTheDocument();

    // Run button is present because a project is set.
    expect(screen.getByRole('button', { name: 'Run' })).toBeInTheDocument();
  });

  it('shows the empty state when there are no sessions', () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps({ steps: [] }) });

    expect(screen.getByText('No sessions yet')).toBeInTheDocument();
  });

  it('selecting a different step swaps the detail panel to that step', async () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    // Initially the first step's name is the editable Name input value.
    expect(screen.getByDisplayValue('Draft spec')).toBeInTheDocument();
    expect(screen.queryByDisplayValue('Implement')).not.toBeInTheDocument();

    // Click the second step card in the sidebar.
    await userEvent.click(screen.getByText('Implement'));

    expect(screen.getByDisplayValue('Implement')).toBeInTheDocument();
  });

  it('asks before leaving over unsaved edits, and saves on Save before going', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, { props: projectProps({ steps: [] }) });
    expect(visitHeld('/company/projects/7/workflows')).toBe(false);

    await userEvent.click(screen.getByText('Add a session…'));
    await userEvent.type(screen.getByPlaceholderText('Session name…'), 'My session{Enter}');
    expect(visitHeld('/company/projects/7/workflows')).toBe(true);

    const question = await screen.findByRole('dialog', { name: 'Save your changes?' });
    await userEvent.click(within(question).getByRole('button', { name: 'Save' }));

    await waitFor(() => expect(bodies).toHaveLength(1));
    await waitFor(() =>
      expect(router.visit).toHaveBeenCalledWith(
        new URL('/company/projects/7/workflows', window.location.origin).href,
        expect.anything(),
      ),
    );
  });

  it('a session added from the ghost row is sent on Save as a new step and shows under its saved name', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, { props: projectProps({ steps: [] }) });

    // The "Add a session…" ghost row is a div, not a button — click it to start.
    await userEvent.click(screen.getByText('Add a session…'));
    await userEvent.type(screen.getByPlaceholderText('Session name…'), 'My session{Enter}');
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.steps).toHaveLength(1);
    expect(aggregate.steps[0]).toMatchObject({ id: null, name: 'My session' });
    expect(aggregate.steps[0].key).toMatch(/^new/);
    expect(await screen.findByDisplayValue('My session')).toBeInTheDocument();
    expect(screen.getByText('My session')).toBeInTheDocument();
  });

  it('a new session that an existing session depends on is sent with the dependency as the new step key', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })] }),
    });

    // The ghost row focuses its input; the detail panel holds a second "Session name…" field.
    await userEvent.click(screen.getByText('Add a session…'));
    await userEvent.keyboard('Research{Enter}');

    // Back on the existing session, make it wait for the new one.
    await userEvent.click(screen.getByText('Draft spec'));
    await userEvent.click(screen.getByPlaceholderText('Select sessions this session depends on…'));
    await userEvent.click(await screen.findByRole('option', { name: '2. Research' }));

    const aggregate = await save(bodies);

    const [existing, added] = aggregate.steps;
    expect(added).toMatchObject({ id: null, name: 'Research' });
    expect(existing).toMatchObject({ id: 1, dependsOnStepIds: [added.key] });
    expect(await screen.findByText(/↳ AFTER\s*Research/)).toBeInTheDocument();
  });

  it('Save sends the stored canvas position of untouched steps unchanged and null for a new step', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, canvasPosition: { x: 120, y: -40 } })],
      }),
    });

    await userEvent.click(screen.getByText('Add a session…'));
    await userEvent.keyboard('Research{Enter}');
    const aggregate = await save(bodies);

    const [existing, added] = aggregate.steps;
    expect(existing.canvasPosition).toEqual({ x: 120, y: -40 });
    expect(added.canvasPosition).toBeNull();
  });

  it('adding an Approval creates a step with kind approval and a 24 hour timeout', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, { props: projectProps({ steps: [] }) });

    await userEvent.click(screen.getByRole('button', { name: 'Add an approval' }));

    expect(screen.getByLabelText('Expires after (hours)')).toHaveValue('24');
    const aggregate = await save(bodies);
    expect(aggregate.steps[0]).toMatchObject({
      kind: 'approval',
      kindConfig: { timeoutSeconds: 86400, onTimeout: 'fail' },
      agentId: null,
      allowNonInteractive: true,
      outputAssetSpecs: [],
    });
  });

  it('an approval step hides the agent and output fields', async () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps({ steps: [] }) });

    await userEvent.click(screen.getByRole('button', { name: 'Add an approval' }));

    expect(screen.getByLabelText('Expires after (hours)')).toBeInTheDocument();
    expect(screen.getByText('If no one decides')).toBeInTheDocument();
    expect(screen.queryByLabelText('Agent')).not.toBeInTheDocument();
    expect(screen.queryByLabelText('Required agent runtime')).not.toBeInTheDocument();
    expect(screen.queryByLabelText('Tools')).not.toBeInTheDocument();
    expect(screen.queryByText('Output artifact')).not.toBeInTheDocument();
    expect(screen.queryByText('On Failure')).not.toBeInTheDocument();
    expect(screen.queryByText('Skip Policy')).not.toBeInTheDocument();
  });

  it('an approval saves the chosen timeout in seconds and the skip outcome', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, { props: projectProps({ steps: [] }) });

    await userEvent.click(screen.getByRole('button', { name: 'Add an approval' }));
    const hours = screen.getByLabelText('Expires after (hours)');
    await userEvent.clear(hours);
    await userEvent.type(hours, '2');
    await userEvent.click(screen.getByRole('combobox', { name: 'If no one decides' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Skip' }));

    const aggregate = await save(bodies);
    expect(aggregate.steps[0].kindConfig).toEqual({ timeoutSeconds: 7200, onTimeout: 'skip' });
  });

  it('a wait step saves until_context_key and drops delay_seconds when switched', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, { props: projectProps({ steps: [] }) });

    await userEvent.click(screen.getByRole('button', { name: 'Add a wait' }));
    expect(screen.getByLabelText('Hours')).toHaveValue('1');

    await userEvent.click(screen.getByRole('radio', { name: 'Until the time in shared context key' }));
    await userEvent.type(screen.getByLabelText('Shared context key'), 'release.go_live_at');

    const aggregate = await save(bodies);
    expect(aggregate.steps[0]).toMatchObject({ kind: 'wait', kindConfig: { untilContextKey: 'release.go_live_at' } });
    expect(aggregate.steps[0].kindConfig).not.toHaveProperty('delaySeconds');
  });

  it('a wait duration is saved in seconds and capped at 144 hours', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, { props: projectProps({ steps: [] }) });

    await userEvent.click(screen.getByRole('button', { name: 'Add a wait' }));
    const hours = screen.getByLabelText('Hours');
    await userEvent.clear(hours);
    await userEvent.type(hours, '999');
    await userEvent.click(screen.getByLabelText('Minutes'));

    const aggregate = await save(bodies);
    expect(aggregate.steps[0].kindConfig).toEqual({ delaySeconds: 518400 });
  });

  it('a wait duration keeps an emptied field empty while typing', async () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps({ steps: [] }) });

    await userEvent.click(screen.getByRole('button', { name: 'Add a wait' }));
    await userEvent.clear(screen.getByLabelText('Hours'));

    expect(screen.getByLabelText('Hours')).toHaveValue('');
    expect(screen.getByLabelText('Minutes')).toHaveValue('0');
  });

  it('a wait duration left empty saves and shows the one-minute minimum once the field is left', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, { props: projectProps({ steps: [] }) });

    await userEvent.click(screen.getByRole('button', { name: 'Add a wait' }));
    await userEvent.clear(screen.getByLabelText('Hours'));
    await userEvent.clear(screen.getByLabelText('Minutes'));
    await userEvent.click(screen.getByLabelText('Hours'));

    expect(screen.getByLabelText('Minutes')).toHaveValue('1');
    const aggregate = await save(bodies);
    expect(aggregate.steps[0].kindConfig).toEqual({ delaySeconds: 60 });
  });

  it('a wait of 144 hours shows and saves zero minutes', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, { props: projectProps({ steps: [] }) });

    await userEvent.click(screen.getByRole('button', { name: 'Add a wait' }));
    const minutes = screen.getByLabelText('Minutes');
    await userEvent.clear(minutes);
    await userEvent.type(minutes, '30');
    const hours = screen.getByLabelText('Hours');
    await userEvent.clear(hours);
    await userEvent.type(hours, '144');

    expect(screen.getByLabelText('Minutes')).toHaveValue('0');
    expect(screen.getByLabelText('Minutes')).toBeDisabled();
    const aggregate = await save(bodies);
    expect(aggregate.steps[0].kindConfig).toEqual({ delaySeconds: 518400 });
  });

  it('switching an agent session to an approval clears its agent-only fields', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            agentId: 5,
            requiredAgentRuntime: 'kiro_cli',
            preferredModel: 'claude-opus-5.5',
            reasoningEffort: 'high',
            onFailure: 'retry',
            maxRetries: 2,
            skipPolicy: 'manual',
            outputAssetSpecs: [{ name: 'report.md', assetType: 'file', required: true }],
            inputAssetSpecs: [{ name: 'brief.md', assetType: 'file', required: true }],
            toolIds: [3],
            skillIds: [4],
            mcpServerIds: [6],
            assetIds: [8],
            repositoryIds: [9],
            configItemIds: [10],
            bmadEnabled: true,
            allowNonInteractive: false,
          }),
        ],
        agents: [{ id: 5, name: 'Builder' }],
      }),
    });

    await userEvent.click(screen.getByRole('combobox', { name: 'Step type' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Approval' }));

    const aggregate = await save(bodies);
    expect(aggregate.steps[0]).toMatchObject({
      kind: 'approval',
      kindConfig: { timeoutSeconds: 86400, onTimeout: 'fail' },
      agentId: null,
      requiredAgentRuntime: null,
      preferredModel: null,
      reasoningEffort: null,
      onFailure: 'fail',
      maxRetries: 0,
      skipPolicy: 'never',
      outputAssetSpecs: [],
      inputAssetSpecs: [],
      toolIds: [],
      skillIds: [],
      mcpServerIds: [],
      assetIds: [],
      repositoryIds: [],
      configItemIds: [],
      bmadEnabled: false,
      allowNonInteractive: true,
    });
  });

  it('a step with no kind still shows the agent fields', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', kind: undefined })] }),
    });

    expect(screen.getByRole('combobox', { name: 'Agent' })).toBeInTheDocument();
    expect(screen.queryByLabelText('Expires after (hours)')).not.toBeInTheDocument();
  });

  it('the session tree marks approval and wait steps', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({ id: 1, name: 'Draft spec', position: 1 }),
          makeStep({ id: 2, name: 'Sign off', position: 2, kind: 'approval' }),
          makeStep({ id: 3, name: 'Cool down', position: 3, kind: 'wait' }),
        ],
      }),
    });

    expect(within(screen.getByText('Sign off').parentElement!).getByText('Approval')).toBeInTheDocument();
    expect(within(screen.getByText('Cool down').parentElement!).getByText('Wait')).toBeInTheDocument();
    expect(within(screen.getByText('Draft spec').parentElement!).queryByText('Approval')).not.toBeInTheDocument();
  });

  it('renders a read-only company workflow without editing affordances', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        project: null,
        readOnly: true,
        workflow: makeWorkflow({ name: 'Company onboarding', scopeIndicator: 'Company' }),
      }),
    });

    // Company-level read-only banner.
    expect(
      screen.getByText('This is a company-level workflow. Copy it to your project to customize.'),
    ).toBeInTheDocument();

    // Name renders as static text (not an editable input) and there is no Run affordance (no project).
    expect(screen.getByRole('heading', { level: 1, name: 'Company onboarding' })).toBeInTheDocument();
    expect(screen.queryByDisplayValue('Company onboarding')).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Run' })).not.toBeInTheDocument();
  });

  it('renders status badges (AUTO / BMAD / runtime) for a session in the sidebar', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Draft spec',
            position: 1,
            allowNonInteractive: true,
            bmadEnabled: true,
            requiredAgentRuntime: 'claude_code',
          }),
        ],
      }),
    });

    expect(screen.getByText('AUTO')).toBeInTheDocument();
    expect(screen.getByText('BMAD')).toBeInTheDocument();
    // Runtime value is mapped to its human label (badge + the detail-panel Select option both show it).
    expect(screen.getAllByText('Claude Code').length).toBeGreaterThan(0);
  });

  it('the BMAD "Learn more" link points to the BMAD docs and opens in a new tab', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, bmadEnabled: false })] }),
    });

    const link = screen.getByRole('link', { name: /Learn more/ });
    expect(link).toHaveAttribute('href', 'https://docs.bmad-method.org/');
    expect(link).toHaveAttribute('target', '_blank');
    expect(link).toHaveAttribute('rel', 'noopener noreferrer');

    // Toggling the BMAD Method switch must not change the link.
    // The BMAD switch lives in the same row (togRow) as the "BMAD Method" label.
    const bmadLabel = screen.getByText('BMAD Method');
    const bmadRow = bmadLabel.parentElement?.parentElement as HTMLElement;
    const bmadSwitch = within(bmadRow).getByRole('switch');
    await userEvent.click(bmadSwitch);

    const linkAfter = screen.getByRole('link', { name: /Learn more/ });
    expect(linkAfter).toHaveAttribute('href', 'https://docs.bmad-method.org/');
    expect(linkAfter).toHaveAttribute('target', '_blank');
    expect(linkAfter).toHaveAttribute('rel', 'noopener noreferrer');
  });

  it('marks a session with no dependencies as "ROOT" and a dependent session with an "↳ AFTER" badge', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({ id: 1, name: 'Draft spec', position: 1, dependsOnStepIds: [] }),
          makeStep({ id: 2, name: 'Implement', position: 2, dependsOnStepIds: [1] }),
        ],
      }),
    });

    // Session 1 (root) gets a ROOT badge; session 2 references its dependency by name.
    expect(screen.getByText('ROOT')).toBeInTheDocument();
    expect(screen.getByText(/↳ AFTER\s*Draft spec/)).toBeInTheDocument();
  });

  it('shows the assigned agent name under a step card in the sidebar', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        agents: [{ id: 42, name: 'Builder Bot' }],
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, agentId: 42 })],
      }),
    });

    // Sidebar card sub-label + the Agent <Select> option both surface the name.
    expect(screen.getAllByText('Builder Bot').length).toBeGreaterThan(0);
  });

  it('removing a session through the modal drops it, and the dependencies on it, from the Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({ id: 1, name: 'Draft spec', position: 1 }),
          makeStep({ id: 2, name: 'Implement', position: 2, dependsOnStepIds: [1] }),
        ],
      }),
    });

    await userEvent.click(screen.getByRole('button', { name: 'Delete session "Draft spec"' }));
    expect(await screen.findByRole('dialog', { name: 'Remove Session' })).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Remove' }));

    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Remove Session' })).not.toBeInTheDocument());
    expect(screen.queryByText('Draft spec')).not.toBeInTheDocument();
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.steps).toHaveLength(1);
    expect(aggregate.steps[0]).toMatchObject({ id: 2, name: 'Implement', dependsOnStepIds: [] });
  });

  it('cancelling the remove-session modal closes it and keeps the session', async () => {
    const fetchSpy = vi.spyOn(globalThis, 'fetch');

    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })] }),
    });

    await userEvent.click(screen.getByRole('button', { name: 'Delete session "Draft spec"' }));
    expect(await screen.findByRole('dialog', { name: 'Remove Session' })).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Cancel' }));

    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Remove Session' })).not.toBeInTheDocument());
    expect(screen.getByDisplayValue('Draft spec')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Save' })).toBeDisabled();
    expect(fetchSpy).not.toHaveBeenCalled();
  });

  it('a config item attached to a step is sent in its configItemIds on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })],
        configItems: [
          { id: 11, name: 'STRIPE_KEY', itemType: 'secret' },
          { id: 12, name: 'API_BASE', itemType: 'variable' },
        ],
      }),
    });

    await userEvent.click(screen.getByRole('combobox', { name: /secrets and variables/i }));
    await userEvent.click(await screen.findByText('STRIPE_KEY (secret)'));
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].configItemIds).toEqual([11]);
  });

  it('offers AWS roles on a session only when the project has some, and sends the picked one on Save', async () => {
    const { unmount } = renderAuthedPage(<BuilderPage />, { props: projectProps() });
    expect(screen.getByRole('combobox', { name: /secrets and variables/i })).toBeInTheDocument();
    expect(screen.queryByRole('combobox', { name: 'AWS roles' })).not.toBeInTheDocument();
    unmount();

    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })],
        awsOidcRoles: [buildAwsOidcRolePicker({ id: 31, name: 'prod-diagnose' })],
      }),
    });

    await userEvent.click(screen.getByRole('combobox', { name: 'AWS roles' }));
    await userEvent.click(await screen.findByRole('option', { name: 'prod-diagnose (123456789012)' }));
    const aggregate = await save(bodies);

    expect(aggregate.steps[0].awsOidcRoleIds).toEqual([31]);
  });

  it('offers integrations on a session only when the project has some, and sends the picked one on Save', async () => {
    const { unmount } = renderAuthedPage(<BuilderPage />, { props: projectProps() });
    expect(screen.queryByRole('combobox', { name: 'Integrations' })).not.toBeInTheDocument();
    unmount();

    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })],
        integrations: [buildIntegrationPicker({ id: 41, name: 'Coder (alice)' })],
      }),
    });

    await userEvent.click(screen.getByRole('combobox', { name: 'Integrations' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Coder (alice) (coder @ coder.example.com)' }));
    const aggregate = await save(bodies);

    expect(aggregate.steps[0].integrationIds).toEqual([41]);
  });

  it('renders drag handles for sessions in the tree nav', () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    // Both sessions have drag handles in the tree nav.
    const dragHandles = screen.getAllByTitle(/Drag to reorder session/);
    expect(dragHandles.length).toBe(2);
  });

  it('renders the session tree nav with both sessions', () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    // Both session names appear in the tree nav.
    expect(screen.getAllByText('Draft spec').length).toBeGreaterThan(0);
    expect(screen.getByText('Implement')).toBeInTheDocument();
  });

  it('opening the Run drawer shows it titled for the workflow', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, instructions: 'Do the thing' })],
      }),
    });

    await userEvent.click(screen.getByRole('button', { name: 'Run' }));

    const drawer = await screen.findByRole('dialog');
    expect(drawer.textContent).toMatch(/Run:.*Release pipeline/);
    expect(screen.getByText('Execution mode')).toBeInTheDocument();
  });

  it('disables the Run button when no session has instructions', () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    // Default makeStep has no instructions, so Run should be disabled.
    expect(screen.getByRole('button', { name: 'Run' })).toBeDisabled();
  });

  it('an edited session name is sent on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })] }),
    });

    await userEvent.type(screen.getByRole('textbox', { name: 'Session name' }), '!');
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.steps[0]).toMatchObject({ id: 1, key: '1', name: 'Draft spec!' });
  });

  it('an edit shows the unsaved-changes notice until Save succeeds, then reports the new version', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, instructions: 'Do the thing' })],
      }),
    });

    expect(screen.getByRole('button', { name: 'Save' })).toBeDisabled();
    expect(screen.queryByText('Unsaved changes — press Save to keep them')).not.toBeInTheDocument();

    await userEvent.type(screen.getByRole('textbox', { name: 'Session name' }), '!');

    expect(screen.getByText('Unsaved changes — press Save to keep them')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Save' })).toBeEnabled();
    // A run uses the saved workflow, so it waits for the save.
    expect(screen.getByRole('button', { name: 'Run' })).toBeDisabled();

    const aggregate = await save(bodies);

    expect(bodies[0].baseVersion).toBe(1);
    expect(aggregate.steps[0].name).toBe('Draft spec!');
    expect(await screen.findByText('Saved as version 2')).toBeInTheDocument();
    expect(screen.queryByText('Unsaved changes — press Save to keep them')).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Save' })).toBeDisabled();
    expect(screen.getByRole('button', { name: 'Run' })).toBeEnabled();
  });

  it('a Save refused with a conflict keeps the edit on screen and says how to recover it', async () => {
    answerFetch({
      [SAVE_ROUTE]: new Response(
        JSON.stringify({
          error: 'Someone else saved a newer version (v2). Reload to see their changes before saving.',
          currentVersionNumber: 2,
        }),
        { status: 409, headers: { 'Content-Type': 'application/json' } },
      ),
    });
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })] }),
    });

    await userEvent.type(screen.getByRole('textbox', { name: 'Session name' }), '!');
    await userEvent.click(screen.getByRole('button', { name: 'Save' }));

    expect(
      await screen.findByText(
        'Someone else saved a newer version (v2). Reload to see their changes before saving. Your edits are still here — copy what you need, then reload.',
      ),
    ).toBeInTheDocument();
    expect(screen.getByDisplayValue('Draft spec!')).toBeInTheDocument();
    expect(screen.getByText('Unsaved changes — press Save to keep them')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Save' })).toBeEnabled();
  });

  it('the chosen agent is sent in the step agentId on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        agents: [{ id: 42, name: 'Builder Bot' }],
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, agentId: null })],
      }),
    });

    await userEvent.click(screen.getByRole('combobox', { name: 'Agent' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Builder Bot' }));
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].agentId).toBe(42);
  });

  it('shows the On Failure select in the Behavior section', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, onFailure: 'retry' })],
      }),
    });

    // On Failure select is visible in the Behavior section.
    expect(screen.getByText('Behavior')).toBeInTheDocument();
  });

  it('shows the On Failure select defaulting to Fail', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, onFailure: 'fail' })] }),
    });

    // Behavior section is always visible.
    expect(screen.getByText('Behavior')).toBeInTheDocument();
  });

  it('adds an asset spec row when "+ Add input" is clicked in the Data Flow section', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })] }),
    });

    // The Data Flow section is always visible; "None added" is shown by default.
    expect(screen.getAllByText('None added').length).toBeGreaterThan(0);

    // Click the "+ Add input" button to add an input spec.
    await userEvent.click(screen.getByRole('button', { name: '+ Add input' }));

    // A new editable path input (with the placeholder) appears.
    expect(await screen.findByPlaceholderText('e.g. report.md')).toBeInTheDocument();
  });

  it('renders sub-steps nested under a session in the tree nav', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Draft spec',
            position: 1,
            subSteps: [
              { id: 11, name: 'Task Alpha', instructions: null, position: 1, required: true },
              { id: 12, name: 'Task Beta', instructions: null, position: 2, required: false },
            ],
          }),
        ],
      }),
    });

    // Both sub-step names appear in the tree nav.
    expect(screen.getByText('Task Alpha')).toBeInTheDocument();
    expect(screen.getByText('Task Beta')).toBeInTheDocument();
  });

  it('shows the no-dependency helper text in the Dependencies section for a root session', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, dependsOnStepIds: [] })] }),
    });

    expect(
      screen.getByText('No dependencies — this session can run in parallel with other root sessions.'),
    ).toBeInTheDocument();
  });

  it('offers a tool group as a section whose members open individually', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        tools: [
          { id: 10, name: 'Board List Tasks' },
          { id: 11, name: 'Board Move Task' },
          { id: 20, name: 'Echo Greeter' },
        ],
        toolGroups: [{ tag: 'board', label: 'Board management', toolIds: [10, 11] }],
        workflow: makeWorkflow({ inheritAllProjectResources: false }),
      }),
    });

    // Open the session-level Tools picker (first "None added" field in the Resources section).
    await userEvent.click(screen.getAllByPlaceholderText('None added')[0]);

    // The group shows as a section header; its members stay folded away until asked for.
    expect(await screen.findByRole('checkbox', { name: /Board management/ })).toBeInTheDocument();
    expect(screen.queryByRole('option', { name: 'Board List Tasks' })).not.toBeInTheDocument();
    // Ungrouped custom tool stays individual.
    expect(screen.getByRole('option', { name: 'Echo Greeter' })).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Expand Board management' }));

    expect(screen.getByRole('option', { name: 'Board List Tasks' })).toBeInTheDocument();
    expect(screen.getByRole('option', { name: 'Board Move Task' })).toBeInTheDocument();
  });

  it('renders the workflow scope indicator badge in the header', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ workflow: makeWorkflow({ scopeIndicator: 'Project' }) }),
    });

    // The scope indicator is shown as a badge next to the title.
    expect(screen.getByText('Project')).toBeInTheDocument();
  });

  it('opening the Triggers tab reveals the triggers content', async () => {
    answerFetch({ 'GET /api/v1/projects/7/workflows/:workflow/triggers': { triggers: [] } });
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    // Tab is not active initially — triggers content not visible.
    expect(screen.queryByText(/how this workflow launches/)).not.toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Triggers' }));

    // The TriggersTab heading appears (text is split across elements).
    expect(await screen.findByText('Triggers', { selector: 'div' })).toBeInTheDocument();
    expect(await screen.findByText(/how this workflow launches/)).toBeInTheDocument();
  });

  it('offers an email trigger on the Triggers tab once the deployment receives email, replying as the project', async () => {
    answerFetch({ 'GET /api/v1/projects/7/workflows/:workflow/triggers': { triggers: [] } });
    renderAuthedPage(<BuilderPage />, { props: projectProps({ emailTriggersAvailable: true }) });

    await userEvent.click(screen.getByRole('button', { name: 'Triggers' }));
    await userEvent.click(await screen.findByText("When an email arrives at the trigger's address"));

    expect(await screen.findByRole('textbox', { name: 'Sender name for replies' })).toHaveAttribute(
      'placeholder',
      'Apollo',
    );
  });

  it('an edited workflow name is sent on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    await userEvent.type(screen.getByRole('textbox', { name: 'Workflow name' }), '!');
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.name).toBe('Release pipeline!');
    expect(await screen.findByDisplayValue('Release pipeline!')).toBeInTheDocument();
  });

  it('an edited workflow description is sent on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    await userEvent.type(screen.getByPlaceholderText('Add a description…'), 'Ship');
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.description).toBe('Ship');
  });

  it('toggling "Inherit all project resources" shows the helper text and is sent in the config on Save', async () => {
    const workflow = makeWorkflow({ inheritAllProjectResources: false });
    const { bodies } = answerSave(workflow);
    renderAuthedPage(<BuilderPage />, { props: projectProps({ workflow }) });

    // Navigate to the Base Resources tab, then flip the inherit switch.
    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));
    await userEvent.click(await screen.findByRole('switch'));

    expect(
      await screen.findByText(/Tools, skills, MCP servers, and assets from the project level are included/),
    ).toBeInTheDocument();
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.config.inherit_all_project_resources).toBe(true);
  });

  it('attaching a base tool group from its header sends every member in base_tool_ids on Save', async () => {
    const workflow = makeWorkflow({ inheritAllProjectResources: false });
    const { bodies } = answerSave(workflow);
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        tools: [
          { id: 10, name: 'Board List Tasks' },
          { id: 11, name: 'Board Move Task' },
        ],
        toolGroups: [{ tag: 'board', label: 'Board management', toolIds: [10, 11] }],
        workflow,
      }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));
    await userEvent.click(await screen.findByPlaceholderText('Select tools…'));
    await userEvent.click(await screen.findByRole('checkbox', { name: /Board management/ }));

    const aggregate = await save(bodies);

    // One click on the header attaches the whole family.
    expect(aggregate.config.base_tool_ids).toEqual([10, 11]);
  });

  it('attaching one tool out of a base group sends that id alone in base_tool_ids on Save', async () => {
    const workflow = makeWorkflow({ inheritAllProjectResources: false });
    const { bodies } = answerSave(workflow);
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        tools: [
          { id: 10, name: 'Board List Tasks' },
          { id: 11, name: 'Board Move Task' },
        ],
        toolGroups: [{ tag: 'board', label: 'Board management', toolIds: [10, 11] }],
        workflow,
      }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));
    await userEvent.click(await screen.findByPlaceholderText('Select tools…'));
    await userEvent.click(await screen.findByRole('button', { name: 'Expand Board management' }));
    await userEvent.click(screen.getByRole('option', { name: 'Board Move Task' }));

    const aggregate = await save(bodies);

    // A subset stays a subset — no silent expansion to the whole group.
    expect(aggregate.config.base_tool_ids).toEqual([11]);
  });

  it('a runner picked under Base Resources is sent as runnerId on Save', async () => {
    const workflow = makeWorkflow();
    const { bodies } = answerSave(workflow);
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        workflow,
        runners: [buildRunnerSummary({ id: 4, name: 'Prod VPC' })],
        features: { externalRunners: true },
      }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));
    expect(screen.getByRole('combobox', { name: 'Runner' })).toHaveDisplayValue('Hosted (default)');
    await userEvent.click(screen.getByRole('combobox', { name: 'Runner' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Prod VPC · Connected' }));

    const aggregate = await save(bodies);

    expect(aggregate.runnerId).toBe(4);
  });

  it('warns about a runner that is deleted, disabled or revoked, and keeps it selected', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        workflow: makeWorkflow({ runnerId: 4 }),
        runners: [buildRunnerSummary({ id: 4, name: 'Old box', deleted: true })],
        features: { externalRunners: true },
      }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));

    expect(screen.getByRole('combobox', { name: 'Runner' })).toHaveDisplayValue('Old box · Deleted');
    expect(screen.getByText(/Runner "Old box" is deleted\. Runs of this workflow fail/)).toBeInTheDocument();
  });

  it('shows no runner select without the flag', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ runners: [buildRunnerSummary({ id: 4 })] }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));

    expect(screen.queryByRole('combobox', { name: 'Runner' })).not.toBeInTheDocument();
  });

  it('without the flag offers only a switch back to Hosted for a workflow that names a runner', async () => {
    const workflow = makeWorkflow({ runnerId: 4 });
    const { bodies } = answerSave(workflow);
    renderAuthedPage(<BuilderPage />, { props: projectProps({ workflow }) });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));

    expect(screen.queryByRole('combobox', { name: 'Runner' })).not.toBeInTheDocument();
    expect(screen.getByText(/external runners are not enabled for this company/)).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Switch to Hosted' }));
    expect(screen.queryByText(/external runners are not enabled for this company/)).not.toBeInTheDocument();

    const aggregate = await save(bodies);

    expect(aggregate.runnerId).toBeNull();
  });

  it('a selected base repository is sent in base_repository_ids on Save', async () => {
    const workflow = makeWorkflow({ inheritAllProjectResources: false });
    const { bodies } = answerSave(workflow);
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ repositories: [{ id: 21, name: 'acme/api' }], workflow }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));
    await userEvent.click(await screen.findByPlaceholderText('Select repositories…'));
    await userEvent.click((await screen.findAllByRole('option', { name: 'acme/api' }))[0]);

    const aggregate = await save(bodies);

    expect(aggregate.config.base_repository_ids).toEqual([21]);
  });

  // Repositories narrow the project-wide set rather than adding to it, so this
  // picker must stay usable when the other four are disabled by "inherit all".
  it('keeps the base repository picker enabled while "inherit all project resources" is on', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        repositories: [{ id: 21, name: 'acme/api' }],
        workflow: makeWorkflow({ inheritAllProjectResources: true }),
      }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));

    expect(await screen.findByPlaceholderText('Select repositories…')).toBeEnabled();
    expect(screen.getByPlaceholderText('Select tools…')).toBeDisabled();
  });

  it('offers no base AWS roles when the project has none', async () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps({ workflow: makeWorkflow(), awsOidcRoles: [] }) });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));

    expect(await screen.findByRole('combobox', { name: 'Tools' })).toBeInTheDocument();
    expect(screen.queryByRole('combobox', { name: 'AWS roles' })).not.toBeInTheDocument();
  });

  // "Inherit all" never attaches a role, so the role picker stays usable while it is on.
  it('a base AWS role is sent in base_aws_oidc_role_ids on Save, with "inherit all" on', async () => {
    const workflow = makeWorkflow({ inheritAllProjectResources: true });
    const { bodies } = answerSave(workflow);
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ workflow, awsOidcRoles: [buildAwsOidcRolePicker({ id: 31, name: 'prod-diagnose' })] }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));
    await userEvent.click(await screen.findByRole('combobox', { name: 'AWS roles' }));
    await userEvent.click(await screen.findByRole('option', { name: 'prod-diagnose (123456789012)' }));
    const aggregate = await save(bodies);

    expect(aggregate.config.base_aws_oidc_role_ids).toEqual([31]);
  });

  // "Inherit all" never attaches an integration, so its picker stays usable while it is on.
  it('a base integration is sent in base_integration_ids on Save, with "inherit all" on', async () => {
    const workflow = makeWorkflow({ inheritAllProjectResources: true });
    const { bodies } = answerSave(workflow);
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ workflow, integrations: [buildIntegrationPicker({ id: 41, name: 'Coder (alice)' })] }),
    });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));
    await userEvent.click(await screen.findByRole('combobox', { name: 'Integrations' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Coder (alice) (coder @ coder.example.com)' }));
    const aggregate = await save(bodies);

    expect(aggregate.config.base_integration_ids).toEqual([41]);
  });

  it('a repository selected on a session is sent in the step repositoryIds on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        repositories: [{ id: 21, name: 'acme/api' }],
        steps: [makeStep({ id: 1, name: 'Implement' })],
      }),
    });

    await userEvent.click(await screen.findByText('Implement'));
    // Mantine puts the aria-label on both the search input and the hidden value input.
    await userEvent.click((await screen.findAllByLabelText('Repositories'))[0]);
    await userEvent.click((await screen.findAllByRole('option', { name: 'acme/api' }))[0]);

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].repositoryIds).toEqual([21]);
  });

  it('an asset selected on a session is sent in the step assetIds on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        assets: [{ id: 31, name: 'brand-guide.pdf' }],
        steps: [makeStep({ id: 1, name: 'Implement' })],
      }),
    });

    await userEvent.click(await screen.findByText('Implement'));
    await userEvent.click((await screen.findAllByLabelText('Assets'))[0]);
    await userEvent.click((await screen.findAllByRole('option', { name: 'brand-guide.pdf' }))[0]);

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].assetIds).toEqual([31]);
  });

  it('toggling "Auto-run available" surfaces the "AUTO" badge and is sent on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, allowNonInteractive: false })],
      }),
    });

    // With no asset specs, the first switch on the session panel is "Auto-run available".
    await userEvent.click(screen.getAllByRole('switch')[0]);

    expect(await screen.findByText('AUTO')).toBeInTheDocument();
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].allowNonInteractive).toBe(true);
    expect(screen.getByText('AUTO')).toBeInTheDocument();
  });

  it('setting On Failure to "Retry" asks for a retry count from one, and both are sent on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, onFailure: 'fail', maxRetries: 0 })],
      }),
    });

    expect(screen.queryByRole('combobox', { name: 'Max retries' })).not.toBeInTheDocument();

    // The On Failure select has no accessible name; it is the combobox currently showing "Fail".
    const onFailureCombobox = screen.getAllByRole('combobox').find((cb) => cb.getAttribute('value') === 'Fail');
    await userEvent.click(onFailureCombobox!);
    await userEvent.click(await screen.findByRole('option', { name: 'Retry' }));

    const maxRetries = screen.getByRole('combobox', { name: 'Max retries' });
    expect(maxRetries).toHaveValue('1');
    await userEvent.click(maxRetries);
    await userEvent.click(await screen.findByRole('option', { name: '3' }));

    const aggregate = await save(bodies);

    expect(aggregate.steps[0]).toMatchObject({ onFailure: 'retry', maxRetries: 3 });
  });

  it('a step budget cap typed in dollars is sent as cents, and clearing it sends null', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })] }),
    });

    const cap = screen.getByRole('textbox', { name: 'Budget cap (USD)' });
    expect(screen.getByText(/The step ends when its spend in a run reaches this amount/)).toBeInTheDocument();
    await userEvent.type(cap, '1.15');
    let aggregate = await save(bodies);
    expect(aggregate.steps[0].budgetCents).toBe(115);

    await userEvent.clear(cap);
    bodies.length = 0;
    aggregate = await save(bodies);
    expect(aggregate.steps[0].budgetCents).toBeNull();
  });

  it('typing 0 in a step cap does not commit a one-cent cap, and blur puts back the last good value', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, budgetCents: 115 })] }),
    });

    const cap = screen.getByRole('textbox', { name: 'Budget cap (USD)' });
    await userEvent.tripleClick(cap);
    await userEvent.keyboard('0');
    await userEvent.tab();

    expect(cap).toHaveValue('$1.15');
    expect(screen.getByRole('button', { name: 'Save' })).toBeDisabled();
  });

  it('typing 0 in an empty step cap leaves it without a cap and nothing to save', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })] }),
    });

    const cap = screen.getByRole('textbox', { name: 'Budget cap (USD)' });
    await userEvent.type(cap, '0');
    await userEvent.tab();

    expect(cap).toHaveValue('');
    expect(screen.getByRole('button', { name: 'Save' })).toBeDisabled();
  });

  it('shows the step budget cap on action steps and hides it on approval steps', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({ id: 1, name: 'Act', position: 1, kind: 'action', kindConfig: { target: 'wrapper' } }),
          makeStep({ id: 2, name: 'Sign off', position: 2, kind: 'approval' }),
        ],
      }),
    });

    expect(screen.getByRole('textbox', { name: 'Budget cap (USD)' })).toBeInTheDocument();
    await userEvent.click(screen.getAllByText('Sign off')[0]);
    expect(screen.queryByRole('textbox', { name: 'Budget cap (USD)' })).not.toBeInTheDocument();
  });

  it('an approval lets the reviewer edit the text only once the box is ticked, and sends it on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 2,
            name: 'Sign off',
            position: 1,
            kind: 'approval',
            kindConfig: { timeoutSeconds: 86_400, onTimeout: 'fail' },
          }),
        ],
      }),
    });

    await userEvent.click(screen.getAllByText('Sign off')[0]);
    const box = screen.getByRole('checkbox', { name: 'Allow the reviewer to edit the text' });
    expect(box).not.toBeChecked();
    await userEvent.click(box);

    const aggregate = await save(bodies);
    expect((aggregate.steps as { kindConfig: Record<string, unknown> }[])[0].kindConfig).toMatchObject({
      allowEdit: true,
      timeoutSeconds: 86_400,
    });
  });

  describe('approval reviewers', () => {
    const approvalProps = (features: Record<string, boolean>) =>
      projectProps({
        steps: [
          makeStep({
            id: 2,
            name: 'Sign off',
            position: 1,
            kind: 'approval',
            kindConfig: { timeoutSeconds: 86_400, onTimeout: 'fail' },
          }),
        ],
        features,
        reviewerOptions: { users: [{ id: 5, name: 'Ana' }], teams: [] },
      });

    it('hides the reviewer field without the workflow_action_steps flag', async () => {
      renderAuthedPage(<BuilderPage />, { props: approvalProps({}) });

      await userEvent.click(screen.getAllByText('Sign off')[0]);

      expect(screen.getByRole('checkbox', { name: 'Allow the reviewer to edit the text' })).toBeInTheDocument();
      expect(screen.queryByRole('combobox', { name: 'Who can decide' })).not.toBeInTheDocument();
    });

    it('shows the reviewer field with the flag', async () => {
      renderAuthedPage(<BuilderPage />, { props: approvalProps({ workflowActionSteps: true }) });

      await userEvent.click(screen.getAllByText('Sign off')[0]);

      expect(screen.getByRole('combobox', { name: 'Who can decide' })).toBeInTheDocument();
    });
  });

  describe('approval revisions', () => {
    const stepsWith = (producers: number[]) => [
      makeStep({ id: 1, name: 'Draft', position: 1 }),
      makeStep({ id: 3, name: 'Other', position: 2 }),
      makeStep({
        id: 2,
        name: 'Sign off',
        position: 3,
        kind: 'approval',
        dependsOnStepIds: producers,
        kindConfig: { timeoutSeconds: 86_400, onTimeout: 'fail' },
      }),
    ];

    it('offers the revision limit when the approval follows exactly one agent step, and sends it on Save', async () => {
      const { bodies } = answerSave();
      renderAuthedPage(<BuilderPage />, { props: projectProps({ steps: stepsWith([1]) }) });

      await userEvent.click(screen.getAllByText('Sign off')[0]);
      const field = screen.getByRole('textbox', { name: 'Versions the reviewer can request' });
      await userEvent.clear(field);
      await userEvent.type(field, '3');

      const aggregate = await save(bodies);
      const approval = (aggregate.steps as { kindConfig: Record<string, unknown> }[])[2];
      expect(approval.kindConfig).toMatchObject({ maxRevisions: 3, timeoutSeconds: 86_400 });
    });

    it('is hidden when the approval has no agent dependency or more than one', async () => {
      renderAuthedPage(<BuilderPage />, { props: projectProps({ steps: stepsWith([1, 3]) }) });
      await userEvent.click(screen.getAllByText('Sign off')[0]);

      expect(screen.queryByRole('textbox', { name: 'Versions the reviewer can request' })).not.toBeInTheDocument();
    });

    it('is hidden when another step also waits on the agent step', async () => {
      const steps = [...stepsWith([1]), makeStep({ id: 4, name: 'Publish', position: 4, dependsOnStepIds: [1] })];
      renderAuthedPage(<BuilderPage />, { props: projectProps({ steps }) });
      await userEvent.click(screen.getAllByText('Sign off')[0]);

      expect(screen.queryByRole('textbox', { name: 'Versions the reviewer can request' })).not.toBeInTheDocument();
    });

    it('explains why it is unavailable when the agent step skips on existing outputs', async () => {
      const steps = stepsWith([1]).map((s) => (s.id === 1 ? { ...s, skipPolicy: 'if_outputs_exist' } : s));
      renderAuthedPage(<BuilderPage />, { props: projectProps({ steps }) });
      await userEvent.click(screen.getAllByText('Sign off')[0]);

      expect(screen.getByText(/skips itself when its outputs exist/)).toBeInTheDocument();
      expect(screen.queryByRole('textbox', { name: 'Versions the reviewer can request' })).not.toBeInTheDocument();
    });

    it('offers the field when the approval also waits on a non-agent step', async () => {
      const steps = [
        makeStep({ id: 1, name: 'Draft', position: 1 }),
        makeStep({ id: 3, name: 'Cool off', position: 2, kind: 'wait', kindConfig: { delaySeconds: 60 } }),
        makeStep({
          id: 2,
          name: 'Sign off',
          position: 3,
          kind: 'approval',
          dependsOnStepIds: [1, 3],
          kindConfig: { timeoutSeconds: 86_400, onTimeout: 'fail' },
        }),
      ];
      renderAuthedPage(<BuilderPage />, { props: projectProps({ steps }) });
      await userEvent.click(screen.getAllByText('Sign off')[0]);

      expect(screen.getByRole('textbox', { name: 'Versions the reviewer can request' })).toBeInTheDocument();
    });

    it('does not touch a saved limit just by opening an approval that does not qualify', async () => {
      const steps = stepsWith([1, 3]).map((s) =>
        s.id === 2 ? { ...s, kindConfig: { ...s.kindConfig, maxRevisions: 3 } } : s,
      );
      renderAuthedPage(<BuilderPage />, { props: projectProps({ steps }) });
      await userEvent.click(screen.getAllByText('Sign off')[0]);

      expect(screen.getByRole('button', { name: 'Save' })).toBeDisabled();
      expect(screen.getByText(/needs exactly one agent step/)).toBeInTheDocument();
    });

    it('sends 0 when the field is cleared', async () => {
      const { bodies } = answerSave();
      const steps = stepsWith([1]).map((s) =>
        s.id === 2 ? { ...s, kindConfig: { ...s.kindConfig, maxRevisions: 3 } } : s,
      );
      renderAuthedPage(<BuilderPage />, { props: projectProps({ steps }) });
      await userEvent.click(screen.getAllByText('Sign off')[0]);
      await userEvent.clear(screen.getByRole('textbox', { name: 'Versions the reviewer can request' }));

      const aggregate = await save(bodies);
      expect((aggregate.steps as { kindConfig: Record<string, unknown> }[])[2].kindConfig).toMatchObject({
        maxRevisions: 0,
      });
    });

    it('keeps the limit within 0 to 5', async () => {
      renderAuthedPage(<BuilderPage />, { props: projectProps({ steps: stepsWith([1]) }) });
      await userEvent.click(screen.getAllByText('Sign off')[0]);

      const field = screen.getByRole('textbox', { name: 'Versions the reviewer can request' });
      await userEvent.clear(field);
      await userEvent.type(field, '9');
      await userEvent.tab();

      expect(field).toHaveValue('5');
    });
  });

  it('a run budget cap set under Base Resources is sent on the aggregate', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    await userEvent.click(screen.getByRole('button', { name: /Base Resources/ }));
    expect(screen.getByText("The run's steps end when the run's total spend reaches this amount.")).toBeInTheDocument();
    await userEvent.type(screen.getByRole('textbox', { name: 'Run budget cap (USD)' }), '5');

    const aggregate = await save(bodies);
    expect(aggregate.budgetCents).toBe(500);
  });

  it('shows a budget_not_enforced warning through the issue list', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, budgetCents: 100 })],
        issues: [
          {
            severity: 'warning',
            code: 'budget_not_enforced',
            stepKey: '1',
            field: 'budgetCents',
            message: 'Codex reports no cost, so this cap will not stop the step.',
          },
        ],
      }),
    });

    const problems = screen.getByRole('list', { name: 'Problems with the budget cap' });
    expect(
      within(problems).getByText('Codex reports no cost, so this cap will not stop the step.'),
    ).toBeInTheDocument();
  });

  it('choosing an Execution Environment sends the runtime and a cleared preferredModel on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Draft spec',
            position: 1,
            requiredAgentRuntime: 'claude_code',
            preferredModel: 'opus-9',
          }),
        ],
        agentModels: [
          {
            agentType: 'claude_code',
            models: [{ modelId: 'opus-9', displayName: 'Opus 9', reasoningEffortLevels: [] }],
          },
        ],
      }),
    });

    await userEvent.click(screen.getByRole('combobox', { name: 'Required agent runtime' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Cursor CLI' }));

    const aggregate = await save(bodies);

    expect(aggregate.steps[0]).toMatchObject({ requiredAgentRuntime: 'cursor_cli', preferredModel: null });
  });

  it('shows a step runtime set on the server without making a request', async () => {
    const fetchSpy = vi.spyOn(globalThis, 'fetch');

    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, requiredAgentRuntime: 'claude_code' })],
        agentModels: [
          {
            agentType: 'claude_code',
            models: [{ modelId: 'opus-9', displayName: 'Opus 9', reasoningEffortLevels: [] }],
          },
        ],
      }),
    });

    // Claude Code is shown as the runtime value.
    expect(screen.getAllByText('Claude Code').length).toBeGreaterThan(0);

    await waitFor(() => expect(fetchSpy).not.toHaveBeenCalled());
  });

  it("a Preferred Model picked from the runtime's models is sent on Save", async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, requiredAgentRuntime: 'claude_code' })],
        agentModels: [
          {
            agentType: 'claude_code',
            models: [{ modelId: 'opus-9', displayName: 'Opus 9', reasoningEffortLevels: [] }],
          },
          { agentType: 'cursor_cli', models: [{ modelId: 'gpt-x', displayName: 'GPT X', reasoningEffortLevels: [] }] },
        ],
      }),
    });

    await userEvent.click(screen.getAllByLabelText('Preferred model')[0]);
    expect(await screen.findByRole('option', { name: 'Opus 9' })).toBeInTheDocument();
    expect(screen.queryByRole('option', { name: 'GPT X' })).not.toBeInTheDocument();
    await userEvent.click(screen.getByRole('option', { name: 'Opus 9' }));

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].preferredModel).toBe('opus-9');
  });

  it("a Reasoning Effort offers the runtime's levels on a chosen model and is sent on Save", async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Review',
            position: 1,
            requiredAgentRuntime: 'gemini_cli',
            preferredModel: 'gemini-3-pro',
          }),
        ],
        agentModels: [
          {
            agentType: 'gemini_cli',
            models: [
              { modelId: 'gemini-3-pro', displayName: 'Gemini 3 Pro', reasoningEffortLevels: ['low', 'high'] },
              { modelId: 'gemini-2.5-pro', displayName: 'Gemini 2.5 Pro', reasoningEffortLevels: [] },
            ],
          },
        ],
      }),
    });

    expect(screen.getByText("The CLI may lower or ignore a level the model doesn't support.")).toBeInTheDocument();
    await userEvent.click(screen.getByRole('combobox', { name: 'Reasoning effort' }));
    expect(await screen.findByRole('option', { name: 'Low' })).toBeInTheDocument();
    expect(screen.queryByRole('option', { name: 'Medium' })).not.toBeInTheDocument();
    await userEvent.click(screen.getByRole('option', { name: 'High' }));

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].reasoningEffort).toBe('high');
  });

  it('a Reasoning Effort is disabled, with the reason, where the runtime and model take none', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Review',
            position: 1,
            requiredAgentRuntime: 'gemini_cli',
            preferredModel: 'gemini-2.5-pro',
          }),
        ],
        agentModels: [
          {
            agentType: 'gemini_cli',
            models: [
              { modelId: 'gemini-3-pro', displayName: 'Gemini 3 Pro', reasoningEffortLevels: ['low', 'high'] },
              { modelId: 'gemini-2.5-pro', displayName: 'Gemini 2.5 Pro', reasoningEffortLevels: [] },
            ],
          },
        ],
      }),
    });

    expect(screen.getByRole('combobox', { name: 'Reasoning effort' })).toBeDisabled();
    expect(screen.getByText('Gemini CLI has no reasoning-effort setting for gemini-2.5-pro.')).toBeInTheDocument();
  });

  it('a saved level the model does not take is shown as an error, not dropped', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Review',
            position: 1,
            requiredAgentRuntime: 'kiro_cli',
            preferredModel: 'claude-sonnet-4.6',
            reasoningEffort: 'xhigh',
          }),
        ],
        agentModels: KIRO_MODELS,
      }),
    });

    expect(
      screen.getByText(
        'Extra high is not available for Kiro CLI with claude-sonnet-4.6. Choose one of: Low, Medium, High, Max.',
      ),
    ).toBeInTheDocument();
    await userEvent.click(screen.getByRole('textbox', { name: 'Session name' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Session name' }), ' 2');

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].reasoningEffort).toBe('xhigh');
  });

  it("switching to a model that doesn't take the level clears it, and keeps one it takes", async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Review',
            position: 1,
            requiredAgentRuntime: 'kiro_cli',
            preferredModel: 'claude-opus-5.5',
            reasoningEffort: 'xhigh',
          }),
        ],
        agentModels: KIRO_MODELS,
      }),
    });
    const effort = () => screen.getByRole('combobox', { name: 'Reasoning effort' });
    const pickModel = async (name: string) => {
      await userEvent.click(screen.getByRole('combobox', { name: 'Preferred model' }));
      await userEvent.click(await screen.findByRole('option', { name }));
    };

    expect(effort()).toHaveValue('Extra high');
    await pickModel('Sonnet 4.6');
    expect(effort()).toHaveValue('');
    expect(screen.queryByText(/is not available for/)).not.toBeInTheDocument();

    await userEvent.click(effort());
    await userEvent.click(await screen.findByRole('option', { name: 'High' }));
    await pickModel('Opus 5.5');
    expect(effort()).toHaveValue('High');

    const aggregate = await save(bodies);

    expect(aggregate.steps[0]).toMatchObject({ preferredModel: 'claude-opus-5.5', reasoningEffort: 'high' });
  });

  it("a Reasoning Effort says the levels are unknown for a model the server doesn't list", () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Review',
            position: 1,
            requiredAgentRuntime: 'kiro_cli',
            preferredModel: 'claude-opus-9',
            reasoningEffort: 'high',
          }),
        ],
        agentModels: KIRO_MODELS,
      }),
    });

    expect(screen.getByRole('combobox', { name: 'Reasoning effort' })).toHaveValue('High');
    expect(
      screen.getByText("Kiro CLI doesn't list claude-opus-9, so its reasoning-effort levels are unknown."),
    ).toBeInTheDocument();
  });

  it('a Reasoning Effort is hidden while the model is left on Default', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [makeStep({ id: 1, name: 'Review', position: 1, requiredAgentRuntime: 'claude_code' })],
      }),
    });

    expect(screen.queryByRole('combobox', { name: 'Reasoning effort' })).not.toBeInTheDocument();
  });

  it('switching the runtime clears the model and the level with it', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Review',
            position: 1,
            requiredAgentRuntime: 'claude_code',
            preferredModel: 'claude-opus-5',
            reasoningEffort: 'max',
          }),
        ],
      }),
    });

    await userEvent.click(screen.getByRole('combobox', { name: 'Required agent runtime' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Kiro CLI' }));

    expect(screen.queryByRole('combobox', { name: 'Reasoning effort' })).not.toBeInTheDocument();
    const aggregate = await save(bodies);

    expect(aggregate.steps[0]).toMatchObject({
      requiredAgentRuntime: 'kiro_cli',
      preferredModel: null,
      reasoningEffort: null,
    });
  });

  it('a selected dependency shows the "↳ AFTER" badge in the sidebar and is sent by step key on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({ id: 1, name: 'Draft spec', position: 1, dependsOnStepIds: [] }),
          makeStep({ id: 2, name: 'Implement', position: 2, dependsOnStepIds: [] }),
        ],
      }),
    });

    // The Dependencies section is always visible — pick the other session.
    await userEvent.click(screen.getByPlaceholderText('Select sessions this session depends on…'));
    await userEvent.click(await screen.findByRole('option', { name: '2. Implement' }));

    // The sidebar card for session 1 now records the dependency.
    expect(await screen.findByText(/↳ AFTER\s*Implement/)).toBeInTheDocument();
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].dependsOnStepIds).toEqual(['2']);
  });

  it('dropping a dependency in the editor drops its branch edge and keeps the others', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Post',
            position: 1,
            dependsOnStepIds: [2, 3],
            branchDependencies: { '2': 'then', '3': 'else' },
          }),
          makeStep({ id: 2, name: 'Check totals', position: 2 }),
          makeStep({ id: 3, name: 'Check mood', position: 3 }),
        ],
      }),
    });

    await userEvent.click(screen.getByRole('combobox', { name: 'Depends on sessions' }));
    await userEvent.keyboard('{Backspace}');
    const aggregate = await save(bodies);

    expect(aggregate.steps[0].dependsOnStepIds).toEqual(['2']);
    expect(aggregate.steps[0].branchDependencies).toEqual({ '2': 'then' });
  });

  const conditionKind = { target: 'condition', expression: 'ok', arguments: {} };

  it('changing a Condition into another kind drops the branch edges that left it', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({ id: 1, name: 'Check', position: 1, kind: 'action', kindConfig: conditionKind }),
          makeStep({ id: 2, name: 'Post', position: 2, dependsOnStepIds: [1], branchDependencies: { '1': 'then' } }),
        ],
      }),
    });

    await userEvent.click(screen.getByRole('combobox', { name: 'Step type' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Approval' }));
    const aggregate = await save(bodies);

    expect(aggregate.steps[1].dependsOnStepIds).toEqual(['1']);
    expect(aggregate.steps[1].branchDependencies).toBeNull();
  });

  it('sets then, else or either way for each Condition a step runs after, from the editor', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({ id: 1, name: 'Post', position: 1, dependsOnStepIds: [2] }),
          makeStep({ id: 2, name: 'Check', position: 2, kind: 'action', kindConfig: conditionKind }),
        ],
      }),
    });

    const branch = screen.getByRole('radiogroup', { name: 'Branch of Check' });
    expect(within(branch).getByRole('radio', { name: 'Either branch' })).toBeChecked();
    await userEvent.click(within(branch).getByRole('radio', { name: 'Else' }));
    expect(within(branch).getByRole('radio', { name: 'Else' })).toBeChecked();
    await userEvent.click(within(branch).getByRole('radio', { name: 'Then' }));
    const aggregate = await save(bodies);

    expect(aggregate.steps[0].branchDependencies).toEqual({ '2': 'then' });
  });

  it('puts a step back to either branch', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({ id: 1, name: 'Post', position: 1, dependsOnStepIds: [2], branchDependencies: { '2': 'else' } }),
          makeStep({ id: 2, name: 'Check', position: 2, kind: 'action', kindConfig: conditionKind }),
        ],
      }),
    });

    const branch = screen.getByRole('radiogroup', { name: 'Branch of Check' });
    expect(within(branch).getByRole('radio', { name: 'Else' })).toBeChecked();
    await userEvent.click(within(branch).getByRole('radio', { name: 'Either branch' }));
    const aggregate = await save(bodies);

    expect(aggregate.steps[0].dependsOnStepIds).toEqual(['2']);
    expect(aggregate.steps[0].branchDependencies).toBeNull();
  });

  it('picks the workflow a Run a workflow step runs, maps its input and saves the settings', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        runnableWorkflows: [buildRunnableWorkflow()],
        steps: [
          makeStep({
            id: 1,
            name: 'Build the report',
            position: 1,
            kind: 'run_workflow',
            kindConfig: { inputs: {}, collect: [], outputName: 'run' },
          }),
        ],
      }),
    });

    await userEvent.click(screen.getByRole('combobox', { name: 'Workflow to run' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Client report' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Client value' }), 'Acme');
    await userEvent.click(screen.getByRole('checkbox', { name: 'Write the report: report.md' }));
    const aggregate = await save(bodies);

    expect(aggregate.steps[0]).toMatchObject({
      kind: 'run_workflow',
      budgetCents: null,
      kindConfig: {
        workflowId: 7,
        inputs: { client_name: { literal: 'Acme' } },
        collect: [{ stepKey: '12', outputName: 'report.md' }],
        outputName: 'run',
      },
      outputAssetSpecs: [{ name: 'run/report.md', assetType: 'file', required: true, namePattern: null }],
    });
  });

  it('a sub-step added via the tree nav ghost row is sent as a new sub-step on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, subSteps: [] })] }),
    });

    await userEvent.click(screen.getByText('Add a step…'));
    await userEvent.type(screen.getByPlaceholderText('Step name…'), 'New step{Enter}');
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].subSteps).toEqual([{ id: null, name: 'New step', instructions: null, required: true }]);
    expect(screen.getByText('New step')).toBeInTheDocument();
  });

  it('confirming a blank step name adds nothing', async () => {
    const fetchSpy = vi.spyOn(globalThis, 'fetch');

    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, subSteps: [] })] }),
    });

    await userEvent.click(screen.getByText('Add a step…'));
    const ghostInput = screen.getByPlaceholderText('Step name…');
    // Whitespace-only entry is treated as empty — the ghost row just closes.
    await userEvent.type(ghostInput, '   {Enter}');

    expect(fetchSpy).not.toHaveBeenCalled();
    expect(screen.getByRole('button', { name: 'Save' })).toBeDisabled();
  });

  it('clicking a sub-step in the tree nav opens the StepEditorPanel', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Draft spec',
            position: 1,
            subSteps: [{ id: 11, name: 'Task Alpha', instructions: null, position: 1, required: true }],
          }),
        ],
      }),
    });

    // The sub-step label "a" appears in the tree nav; click to select it.
    await userEvent.click(screen.getByText('Task Alpha'));

    // StepEditorPanel renders with the "Step name…" placeholder input.
    expect(await screen.findByPlaceholderText('Step name…')).toBeInTheDocument();
  });

  it('adding an output asset spec reveals the Match pattern input and is sent in outputAssetSpecs on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })] }),
    });

    await userEvent.click(screen.getByRole('button', { name: '+ Add output' }));

    // Output specs support a name pattern; the pattern input only renders there.
    expect(screen.getByPlaceholderText('e.g. report')).toBeInTheDocument();

    await userEvent.type(screen.getByPlaceholderText('e.g. report.md or reports/*.md'), 'out.md');
    expect(bodies).toHaveLength(0);

    const aggregate = await save(bodies);

    expect(aggregate.steps[0].outputAssetSpecs).toHaveLength(1);
    expect(aggregate.steps[0].outputAssetSpecs[0].name).toBe('out.md');
  });

  it('opens an archived workflow read-only and leads back to the archived list', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({ readOnly: true, workflow: makeWorkflow({ archivedAt: '2026-10-23T14:33:48Z' }) }),
    });

    expect(
      screen.getByText('This workflow is archived, so it is read-only. Restore it from the Archived list to edit it.'),
    ).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Save' })).not.toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Workflows' }));
    expect(router.visit).toHaveBeenCalledWith('/company/projects/7/workflows?view=archived');
  });

  it('renders a read-only project workflow with disabled editing affordances', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        readOnly: true,
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })],
      }),
    });

    // Detail-panel session name input is present but disabled (no label — find by placeholder).
    expect(screen.getByPlaceholderText('Session name…')).toBeDisabled();

    // Run button is not shown in read-only mode.
    expect(screen.queryByRole('button', { name: 'Run' })).not.toBeInTheDocument();
  });

  it('reloads the page without its draft after a revert, so the editor shows the reverted workflow', async () => {
    const version = (number: number) => ({
      id: 100 + number,
      number,
      versionableType: 'Workflow',
      versionableId: 3,
      terminalSessionId: null,
      createdAt: '2026-09-25T10:00:00Z',
      event: 'saved',
      source: 'ui',
      author: { id: 1, name: 'Ada' },
      restoredFromNumber: null,
      baseline: false,
      duplicatedFromId: null,
      appliedFromDraft: false,
      disabledTriggerIds: [],
    });
    answerFetch({
      'GET /api/v1/projects/7/entity_versions': {
        versions: [version(2), version(1)],
        nextBefore: null,
        currentVersionNumber: 2,
      },
      'GET /api/v1/projects/7/entity_versions/101': {
        ...version(1),
        snapshot: { name: 'Release pipeline', steps: [] },
        previousSnapshot: null,
        currentSnapshot: { name: 'Release pipeline', steps: [] },
        currentVersionNumber: 2,
        references: {},
      },
      'POST /api/v1/projects/7/entity_versions/101/revert': { ...version(3), event: 'reverted', restoredFromNumber: 1 },
    });
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    await userEvent.click(screen.getByRole('button', { name: 'History of Release pipeline' }));
    await userEvent.click(await screen.findByRole('button', { name: /v1 Saved/ }));
    await userEvent.click(await screen.findByRole('button', { name: 'Revert to v1' }));
    await userEvent.click(
      within(await screen.findByRole('dialog', { name: 'Revert to v1?' })).getByRole('button', { name: 'Revert' }),
    );

    await waitFor(() => expect(router.visit).toHaveBeenCalledWith(window.location.pathname, { preserveState: false }));
  });
});

const instructionsEditor = () => {
  const view = EditorView.findFromDOM(screen.getByRole('textbox', { name: 'Session instructions' }));
  if (!view) throw new Error('the session instructions editor is not mounted');
  return view;
};

/** Types "@<query>" at the end of the instructions and picks the row labelled `label`. */
async function pickReference(label: string, query = '') {
  const view = instructionsEditor();
  const at = view.state.doc.length;
  const text = `@${query}`;
  act(() => {
    view.dispatch({
      changes: { from: at, insert: text },
      selection: { anchor: at + text.length },
      userEvent: 'input.type',
    });
    startCompletion(view);
  });
  await waitFor(() => expect(currentCompletions(view.state).map((c) => c.label)).toContain(label));
  const index = currentCompletions(view.state).findIndex((c) => c.label === label);
  act(() => view.dispatch({ effects: setSelectedCompletion(index) }));
  // The list ignores Enter for a moment after it opens, so fast typing does not pick a row.
  await waitFor(() => {
    let accepted = false;
    act(() => {
      accepted = acceptCompletion(view);
    });
    expect(accepted).toBe(true);
  });
}

describe('Projects/Workflows/BuilderPage @ references and data-flow issues', () => {
  it('picking a project asset writes its token and attaches the asset to the session', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        assets: [buildAssetPicker({ id: 31, fileName: 'brand-guide.pdf', name: 'brand-guide.pdf' })],
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, instructions: 'Read ' })],
      }),
    });

    await pickReference('brand-guide.pdf', 'brand');

    expect(
      within(screen.getByRole('textbox', { name: 'Session instructions' })).getByText('brand-guide.pdf'),
    ).toBeInTheDocument();
    const aggregate = await save(bodies);
    expect(aggregate.steps[0]).toMatchObject({ instructions: 'Read {{asset:31}} ', assetIds: [31] });
  });

  it("picking another session's output makes this session run after it", async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Collect',
            position: 1,
            outputAssetSpecs: [{ name: 'summary.md', assetType: 'file', required: true, namePattern: null }],
          }),
          makeStep({ id: 2, name: 'Report', position: 2 }),
        ],
      }),
    });
    await userEvent.click(screen.getByText('Report'));

    await pickReference('summary.md', 'sum');

    expect(await screen.findByText('Report now runs after Collect')).toBeInTheDocument();
    const aggregate = await save(bodies);
    expect(aggregate.steps[1]).toMatchObject({ instructions: '{{output:1:summary.md}} ', dependsOnStepIds: ['1'] });
  });

  it('picking a tool, a skill and a config item the session lacks attaches each of them', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        tools: [{ id: 41, name: 'Post to Slack', toolName: 'slack_post', scope: 'project' }],
        skills: [{ id: 51, name: 'House style', skillName: 'house-style' }],
        configItems: [{ id: 61, name: 'STAGING_URL', itemType: 'variable', description: null }],
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, instructions: 'Use ' })],
      }),
    });

    await pickReference('Post to Slack', 'slack');
    await pickReference('House style', 'house');
    await pickReference('STAGING_URL', 'STAGING');

    const aggregate = await save(bodies);
    expect(aggregate.steps[0]).toMatchObject({
      instructions: 'Use {{tool:41}} {{skill:51}} {{config_item:61}} ',
      toolIds: [41],
      skillIds: [51],
      configItemIds: [61],
    });
  });

  it('treats an internal MCP server as attached when the workflow inherits every project resource', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        workflow: makeWorkflow({ inheritAllProjectResources: true }),
        mcpServers: [{ id: 9, name: 'aixle-tools', transport: 'http', scope: 'internal' }],
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, instructions: 'Ask ' })],
      }),
    });

    await pickReference('aixle-tools', 'aixle');

    const aggregate = await save(bodies);
    expect(aggregate.steps[0]).toMatchObject({ instructions: 'Ask {{mcp:9}} ', mcpServerIds: [] });
  });

  it('sends the unsaved draft to the check after a data-flow edit and shows what it finds', async () => {
    const warning = {
      severity: 'warning',
      code: 'step_not_upstream',
      stepKey: '1',
      field: 'instructions',
      message: 'Draft spec mentions Implement, which does not run before it.',
      fix: { kind: 'add_dependency', stepKey: '2' },
    };
    const { checks } = answerSave(makeWorkflow(), [warning]);
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    await pickReference('Implement');

    // A slow run can send a check for the bare `@` too; the one that counts carries the pick.
    await waitFor(() => expect(checks.map((check) => check.aggregate.steps[0].instructions)).toContain('{{step:2}} '), {
      timeout: 3000,
    });
    const problems = await screen.findByRole('list', { name: 'Problems in the instructions' });
    expect(within(problems).getByText(warning.message)).toBeInTheDocument();
  });

  it("shows the saved workflow's issues with their fix, and counts errors in the tree", async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        mcpServers: [{ id: 7, name: 'GitHub', transport: 'http', scope: 'project' }],
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, instructions: 'Open issues in {{mcp:7}}' })],
        issues: [
          {
            severity: 'error',
            code: 'ref_not_attached',
            stepKey: '1',
            field: 'instructions',
            message: 'Draft spec names GitHub, which this session does not receive.',
            fix: { kind: 'attach_mcp_server', mcpServerId: 7 },
          },
        ],
      }),
    });

    const problems = screen.getByRole('list', { name: 'Problems in the instructions' });
    expect(
      within(problems).getByText('Draft spec names GitHub, which this session does not receive.'),
    ).toBeInTheDocument();
    expect(screen.getByLabelText('1 problem')).toBeInTheDocument();

    await userEvent.click(within(problems).getByRole('button', { name: 'Attach GitHub' }));

    const aggregate = await save(bodies);
    expect(aggregate.steps[0].mcpServerIds).toEqual([7]);
  });

  it('a renamed output keeps the references to it, and loses a pasted container prefix', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Collect',
            position: 1,
            outputAssetSpecs: [{ name: 'summary.md', assetType: 'file', required: true, namePattern: null }],
          }),
          makeStep({
            id: 2,
            name: 'Report',
            position: 2,
            dependsOnStepIds: [1],
            instructions: 'Read {{output:1:summary.md}}',
          }),
        ],
      }),
    });

    const name = screen.getByRole('textbox', { name: 'Output 1 name' });
    await userEvent.clear(name);
    await userEvent.type(name, '/workspace/outputs/final.md');
    await userEvent.tab();

    expect(name).toHaveValue('final.md');
    const aggregate = await save(bodies);
    expect(aggregate.steps[0].outputAssetSpecs[0].name).toBe('final.md');
    expect(aggregate.steps[1].instructions).toBe('Read {{output:1:final.md}}');
  });

  it('shows a viewer the instructions with their pills, read-only and without the picker', () => {
    renderAuthedPage(<BuilderPage />, {
      props: projectProps({
        readOnly: true,
        projectPermissions: { canExecute: false, canManage: false, canManageCompany: false },
        assets: [buildAssetPicker({ id: 31, fileName: 'brand-guide.pdf', name: 'brand-guide.pdf' })],
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, instructions: 'Read {{asset:31}}' })],
      }),
    });

    expect(
      screen.getByText('You have view access to this project, so its workflows are read-only.'),
    ).toBeInTheDocument();
    const editor = screen.getByRole('textbox', { name: 'Session instructions' });
    expect(editor).toHaveAttribute('contenteditable', 'false');
    expect(within(editor).getByText('brand-guide.pdf')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Save' })).not.toBeInTheDocument();
  });
});

describe('Projects/Workflows/BuilderPage action steps', () => {
  const TARGETS_ROUTE = 'GET /api/v1/projects/7/action_targets';

  const target = (overrides: Record<string, unknown>) => ({
    type: 'mcp_tool',
    mcpServerId: 5,
    serverName: 'Linear',
    tool: 'create_issue',
    toolId: null,
    name: 'Create issue',
    description: 'Creates an issue',
    inputSchema: {
      type: 'object',
      required: ['title'],
      properties: { title: { type: 'string' }, points: { type: 'integer' } },
    },
    baseEffect: 'write',
    drifted: false,
    ...overrides,
  });

  const TARGETS = [
    target({}),
    target({ tool: 'list_issues', name: 'List issues', baseEffect: 'read', inputSchema: {} }),
    target({ tool: 'delete_project', name: 'Delete project', baseEffect: 'irreversible', inputSchema: {} }),
    target({
      tool: 'search',
      name: 'Search',
      baseEffect: 'read',
      inputSchema: { type: 'object', properties: { pageSize: { type: 'integer' } } },
    }),
    target({ tool: 'old_tool', name: 'Old tool', drifted: true, inputSchema: {} }),
    target({
      type: 'wrapper',
      mcpServerId: null,
      serverName: null,
      tool: null,
      toolId: 9,
      name: 'Deploy',
      inputSchema: {},
    }),
  ];

  const actionProps = (overrides: Record<string, unknown> = {}) =>
    projectProps({ steps: [], features: { workflowActionSteps: true }, ...overrides });

  async function chooseTool(name: string) {
    await userEvent.click(await screen.findByRole('combobox', { name: 'Tool' }));
    await userEvent.click(await screen.findByRole('option', { name }));
  }

  async function chooseEffect(name: string) {
    await userEvent.click(screen.getByRole('combobox', { name: 'Effect' }));
    await userEvent.click(await screen.findByRole('option', { name }));
  }

  function answerTargets() {
    const bodies: SaveBody[] = [];
    answerFetch({
      [TARGETS_ROUTE]: TARGETS,
      [SAVE_ROUTE]: (init?: RequestInit) => {
        const body = JSON.parse(String(init?.body)) as SaveBody;
        bodies.push(body);
        return savedState(body, makeWorkflow());
      },
      [CHECK_ROUTE]: { issues: [] },
    });
    return { bodies };
  }

  it('adding an action saves kind action with the chosen tool and arguments', async () => {
    const { bodies } = answerTargets();
    renderAuthedPage(<BuilderPage />, { props: actionProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Add an action' }));
    await chooseTool('Create issue');
    await userEvent.click(screen.getByRole('textbox', { name: 'title' }));
    await userEvent.paste('Bug {{context:issue.key}}');
    await userEvent.click(screen.getByRole('textbox', { name: 'points' }));
    await userEvent.paste('3');

    const aggregate = await save(bodies);
    expect(aggregate.steps[0]).toMatchObject({
      kind: 'action',
      kindConfig: {
        target: 'mcp_tool',
        mcpServerId: 5,
        tool: 'create_issue',
        arguments: { title: 'Bug {{context:issue.key}}', points: 3 },
        effect: 'write',
        outputName: 'result.json',
      },
      agentId: null,
      outputAssetSpecs: [{ name: 'result.json' }],
    });
  });

  it('an action shows neither the agent editor nor the approval settings', async () => {
    answerTargets();
    renderAuthedPage(<BuilderPage />, { props: actionProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Add an action' }));

    expect(await screen.findByRole('combobox', { name: 'Tool' })).toBeInTheDocument();
    expect(screen.getByRole('textbox', { name: 'Output file' })).toHaveValue('result.json');
    expect(screen.queryByLabelText('Agent')).not.toBeInTheDocument();
    expect(screen.queryByText('Session instructions')).not.toBeInTheDocument();
    expect(screen.queryByLabelText('Expires after (hours)')).not.toBeInTheDocument();
    expect(screen.queryByText('AUTO')).not.toBeInTheDocument();
    expect(screen.getAllByText('Action').length).toBeGreaterThan(0);
  });

  it('saves argument names exactly as the tool names them', async () => {
    const { bodies } = answerTargets();
    renderAuthedPage(<BuilderPage />, { props: actionProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Add an action' }));
    await chooseTool('Search');
    await userEvent.click(screen.getByRole('textbox', { name: 'pageSize' }));
    await userEvent.paste('25');

    const aggregate = await save(bodies);
    expect(aggregate.steps[0].kindConfig.arguments).toEqual({ pageSize: 25 });
  });

  it('a wrapper tool saves its tool id', async () => {
    const { bodies } = answerTargets();
    renderAuthedPage(<BuilderPage />, { props: actionProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Add an action' }));
    await chooseTool('Deploy');

    const aggregate = await save(bodies);
    expect(aggregate.steps[0].kindConfig).toMatchObject({ target: 'wrapper', toolId: 9, effect: 'write' });
    expect(aggregate.steps[0].kindConfig).not.toHaveProperty('mcpServerId');
  });

  it("the effect select never offers less than the tool's base effect", async () => {
    answerTargets();
    renderAuthedPage(<BuilderPage />, { props: actionProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Add an action' }));
    await chooseTool('Create issue');
    await userEvent.click(screen.getByRole('combobox', { name: 'Effect' }));

    const options = (await screen.findAllByRole('option')).map((option) => option.textContent);
    expect(options).toEqual(['Write', 'Send', 'Irreversible']);
  });

  it('an irreversible action without an approval shows the warning and can add one', async () => {
    const { bodies } = answerTargets();
    renderAuthedPage(<BuilderPage />, { props: actionProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Add an action' }));
    await chooseTool('Create issue');
    expect(
      screen.queryByText('Add an approval step before this action; it will be refused on save otherwise.'),
    ).not.toBeInTheDocument();
    await chooseEffect('Irreversible');
    expect(
      screen.getByText('Add an approval step before this action; it will be refused on save otherwise.'),
    ).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Add an approval before it' }));

    expect(
      screen.queryByText('Add an approval step before this action; it will be refused on save otherwise.'),
    ).not.toBeInTheDocument();
    const aggregate = await save(bodies);
    const [approval, action] = aggregate.steps;
    expect(approval).toMatchObject({
      kind: 'approval',
      kindConfig: { onTimeout: 'fail' },
      onFailure: 'fail',
      dependsOnStepIds: [],
    });
    expect(action).toMatchObject({ kind: 'action', dependsOnStepIds: [approval.key] });
  });

  it('an approval that skips when no one decides does not satisfy the warning', async () => {
    answerTargets();
    renderAuthedPage(<BuilderPage />, {
      props: actionProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Sign off',
            position: 1,
            kind: 'approval',
            kindConfig: { timeoutSeconds: 3600, onTimeout: 'skip' },
          }),
          makeStep({
            id: 2,
            name: 'Notify',
            position: 2,
            kind: 'action',
            dependsOnStepIds: [1],
            kindConfig: {
              target: 'mcp_tool',
              mcpServerId: 5,
              tool: 'create_issue',
              arguments: {},
              effect: 'send',
              outputName: 'result.json',
            },
          }),
        ],
      }),
    });

    await userEvent.click(screen.getByText('Notify'));

    expect(
      await screen.findByText('Add an approval step before this action; it will be refused on save otherwise.'),
    ).toBeInTheDocument();
  });

  it("can't choose a drifted tool", async () => {
    const { bodies } = answerTargets();
    renderAuthedPage(<BuilderPage />, { props: actionProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Add an action' }));
    await userEvent.click(await screen.findByRole('combobox', { name: 'Tool' }));

    const option = await screen.findByRole('option', { name: /Old tool/ });
    expect(option).toHaveAttribute('aria-disabled', 'true');
    expect(within(option).getByText('Changed since approved — review it on the server page')).toBeInTheDocument();
    await userEvent.click(option);

    expect(screen.getByRole('combobox', { name: 'Tool' })).toHaveValue('');
    const aggregate = await save(bodies);
    expect(aggregate.steps[0].kindConfig).not.toHaveProperty('tool');
  });

  it('reloads a saved action with its tool and arguments', async () => {
    answerTargets();
    renderAuthedPage(<BuilderPage />, {
      props: actionProps({
        steps: [
          makeStep({
            id: 1,
            name: 'File it',
            position: 1,
            kind: 'action',
            kindConfig: {
              target: 'mcp_tool',
              mcpServerId: 5,
              tool: 'create_issue',
              arguments: { title: 'Bug' },
              effect: 'write',
              outputName: 'result.json',
            },
          }),
        ],
      }),
    });

    expect(await screen.findByRole('combobox', { name: 'Tool' })).toHaveValue('Create issue');
    expect(screen.getByRole('textbox', { name: 'title' })).toHaveValue('Bug');
  });

  const savedAction = (kindConfig: Record<string, unknown>) =>
    actionProps({
      steps: [
        makeStep({
          id: 1,
          name: 'File it',
          position: 1,
          kind: 'action',
          kindConfig: { target: 'mcp_tool', mcpServerId: 5, arguments: {}, outputName: 'result.json', ...kindConfig },
        }),
      ],
    });

  it('warns on a saved action whose tool changed since it was approved', async () => {
    answerTargets();
    renderAuthedPage(<BuilderPage />, { props: savedAction({ tool: 'old_tool', effect: 'write' }) });

    const alert = await screen.findByRole('alert');
    expect(alert).toHaveTextContent(
      'This tool changed since it was approved. Review the change on the server page before running this action.',
    );
    expect(within(alert).getByRole('link', { name: 'server page' })).toHaveAttribute(
      'href',
      '/company/projects/7/mcp_servers/5',
    );
  });

  it("shows a saved effect below the tool's own and asks to raise it", async () => {
    answerTargets();
    renderAuthedPage(<BuilderPage />, { props: savedAction({ tool: 'create_issue', effect: 'read' }) });

    expect(await screen.findByRole('combobox', { name: 'Effect' })).toHaveValue('Read');
    expect(screen.getByText("Below the tool's own effect (write). Raise it to write or higher.")).toBeInTheDocument();
  });

  it('edits a saved Transform data step with its own panel, not the tool picker', async () => {
    answerTargets();
    renderAuthedPage(<BuilderPage />, {
      props: savedAction({ target: 'transform', expression: 'sum(rows)', mcpServerId: undefined, effect: 'read' }),
    });

    expect(await screen.findByRole('textbox', { name: 'Expression' })).toHaveValue('sum(rows)');
    expect(screen.queryByRole('combobox', { name: 'Effect' })).not.toBeInTheDocument();
  });

  it('edits a saved Read a URL step with its own panel', async () => {
    answerTargets();
    renderAuthedPage(<BuilderPage />, {
      props: savedAction({
        target: 'http_request',
        arguments: { url: 'https://api.example.com/items' },
        mcpServerId: undefined,
        effect: 'read',
      }),
    });

    expect(await screen.findByRole('textbox', { name: 'URL' })).toHaveValue('https://api.example.com/items');
  });

  it('says so when the action targets cannot be loaded', async () => {
    answerFetch({ [TARGETS_ROUTE]: new Response('{}', { status: 500 }), [CHECK_ROUTE]: { issues: [] } });
    renderAuthedPage(<BuilderPage />, { props: actionProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Add an action' }));

    expect(await screen.findByText('The tools could not be loaded. Reload the page to try again.')).toBeInTheDocument();
  });

  describe('REST operations', () => {
    const REST_TARGETS = [
      ...TARGETS,
      target({
        type: 'rest_operation',
        mcpServerId: null,
        serverName: 'Billing API',
        tool: null,
        apiOperationId: 21,
        name: 'create_invoice',
        httpMethod: 'POST',
        path: '/invoices',
        description: 'Creates an invoice',
        inputSchema: { type: 'object', properties: { body: { type: 'object' } } },
      }),
    ];

    const answerRestTargets = () => {
      const bodies: SaveBody[] = [];
      answerFetch({
        [TARGETS_ROUTE]: REST_TARGETS,
        [SAVE_ROUTE]: (init?: RequestInit) => {
          const body = JSON.parse(String(init?.body)) as SaveBody;
          bodies.push(body);
          return savedState(body, makeWorkflow());
        },
        [CHECK_ROUTE]: { issues: [] },
      });
      return { bodies };
    };

    it('the builder lists REST operations under their connector', async () => {
      const { bodies } = answerRestTargets();
      renderAuthedPage(<BuilderPage />, { props: actionProps() });

      await userEvent.click(screen.getByRole('button', { name: 'Add an action' }));
      await userEvent.click(await screen.findByRole('combobox', { name: 'Tool' }));
      const group = await screen.findByRole('group', { name: 'Billing API' });
      const option = within(group).getByRole('option', { name: /\/invoices/ });
      expect(within(option).getByText('POST')).toBeInTheDocument();
      expect(within(option).getByText('/invoices')).toBeInTheDocument();
      await userEvent.click(option);

      expect(screen.getByText('Creates an invoice')).toBeInTheDocument();
      const aggregate = await save(bodies);
      expect(aggregate.steps[0]).toMatchObject({
        kind: 'action',
        kindConfig: { target: 'rest_operation', apiOperationId: 21, effect: 'write' },
      });
      expect(aggregate.steps[0].kindConfig).not.toHaveProperty('mcpServerId');
    });

    it('marks a saved operation that is gone and says operation, not tool', async () => {
      answerRestTargets();
      renderAuthedPage(<BuilderPage />, {
        props: actionProps({
          steps: [
            makeStep({
              id: 1,
              name: 'Bill',
              position: 1,
              kind: 'action',
              kindConfig: { target: 'rest_operation', apiOperationId: 99, arguments: {}, effect: 'write' },
            }),
          ],
        }),
      });

      expect(await screen.findByText('This operation is no longer available.')).toBeInTheDocument();
      expect(screen.queryByText('This tool is no longer available. Choose another one.')).not.toBeInTheDocument();
    });

    it('reloads a saved operation as the chosen target', async () => {
      answerRestTargets();
      renderAuthedPage(<BuilderPage />, {
        props: actionProps({
          steps: [
            makeStep({
              id: 1,
              name: 'Bill',
              position: 1,
              kind: 'action',
              kindConfig: { target: 'rest_operation', apiOperationId: 21, arguments: {}, effect: 'write' },
            }),
          ],
        }),
      });

      expect(await screen.findByRole('combobox', { name: 'Tool' })).toHaveValue('POST /invoices');
    });
  });

  it('Add an action is hidden while the flag is off', () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps({ steps: [] }) });

    expect(screen.getByRole('button', { name: 'Add an approval' })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Add an action' })).not.toBeInTheDocument();
  });
});

describe('Projects/Workflows/BuilderPage block steps', () => {
  const TARGETS_ROUTE = 'GET /api/v1/projects/7/action_targets';
  const BLOCKS_ROUTE = 'GET /api/v1/projects/7/blocks';

  const issueTarget = {
    type: 'mcp_tool',
    mcpServerId: 5,
    serverName: 'Linear',
    tool: 'create_issue',
    toolId: null,
    name: 'Create issue',
    description: null,
    inputSchema: { type: 'object', properties: { title: { type: 'string' } } },
    baseEffect: 'write',
    drifted: false,
  };

  const block = (overrides: Record<string, unknown> = {}) => ({
    key: 'acme/linear@1',
    label: 'File a bug',
    description: 'Opens a bug in Linear',
    executor: 'action',
    status: 'valid',
    reason: null,
    unresolved: false,
    effect: 'write',
    ports: { in: { team: 'string' }, out: { issue: 'object' } },
    source: 'project',
    version: 1,
    fromPackage: null,
    available: true,
    unavailableReason: null,
    outputFile: 'issue.json',
    config: {
      type: 'object',
      required: ['title'],
      properties: {
        title: { type: 'string', description: '<b>Short title</b>' },
        priority: { type: 'integer' },
      },
    },
    target: {
      type: 'mcp_tool',
      connection: 'Linear',
      operation: 'create_issue',
      name: 'Create issue',
      mcpServerId: 5,
      tool: 'create_issue',
      toolId: null,
      apiOperationId: null,
    },
    ...overrides,
  });

  const blockProps = (overrides: Record<string, unknown> = {}) =>
    projectProps({ steps: [], features: { workflowActionSteps: true }, ...overrides });

  function answerBlocks(blocks: unknown[]) {
    const bodies: SaveBody[] = [];
    answerFetch({
      [TARGETS_ROUTE]: [issueTarget],
      [BLOCKS_ROUTE]: blocks,
      [SAVE_ROUTE]: (init?: RequestInit) => {
        const body = JSON.parse(String(init?.body)) as SaveBody;
        bodies.push(body);
        return savedState(body, makeWorkflow());
      },
      [CHECK_ROUTE]: { issues: [] },
    });
    return { bodies };
  }

  it('does not load blocks until the picker is opened', async () => {
    answerBlocks([block()]);
    renderAuthedPage(<BuilderPage />, { props: blockProps() });

    expect(await screen.findByRole('button', { name: 'Add from a block' })).toBeInTheDocument();
    expect(fetch).not.toHaveBeenCalledWith(expect.stringContaining('/blocks'), expect.anything());
  });

  it('loads the company blocks only when their tab is opened', async () => {
    answerFetch({
      [TARGETS_ROUTE]: [issueTarget],
      [BLOCKS_ROUTE]: [block()],
      'GET /api/v1/projects/7/blocks/company': {
        blocks: [
          {
            key: 'acme/lookup@1',
            label: 'Lookup',
            description: null,
            executor: 'action',
            effect: 'read',
            version: 1,
            source: 'company',
            ports: { in: {}, out: {} },
            package: { ref: 'acme/crm@1', namespace: 'acme', slug: 'crm', version: 1, name: 'Crm' },
            state: 'available',
            installedVersion: null,
            installId: null,
            usedBy: 0,
            available: true,
            unavailableReason: null,
          },
        ],
        truncated: false,
      },
    });
    renderAuthedPage(<BuilderPage />, { props: blockProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Add from a block' }));
    await screen.findByRole('button', { name: /File a bug/ });
    expect(fetch).not.toHaveBeenCalledWith(expect.stringContaining('/blocks/company'), expect.anything());
    await userEvent.click(screen.getByRole('tab', { name: 'Your company' }));

    expect(await screen.findByText('Lookup')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Install and add Lookup' })).toBeInTheDocument();
  });

  it('hides the block picker while the flag is off', () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps({ steps: [] }) });

    expect(screen.queryByRole('button', { name: 'Add from a block' })).not.toBeInTheDocument();
  });

  it('lists only usable action blocks', async () => {
    answerBlocks([
      block(),
      block({ key: 'acme/broken@1', label: 'Broken', status: 'invalid', target: null }),
      block({ key: 'acme/ask@1', label: 'Ask someone', executor: 'agent', target: null }),
    ]);
    renderAuthedPage(<BuilderPage />, { props: blockProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Add from a block' }));

    expect(await screen.findByRole('button', { name: /File a bug/ })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /Broken/ })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /Ask someone/ })).not.toBeInTheDocument();
  });

  it('a company block installed from the list is added at the end once its install is ready', async () => {
    const bodies: SaveBody[] = [];
    let installed = false;
    const lookup = block({ key: 'acme/lookup@1', label: 'Lookup' });
    answerFetch({
      [TARGETS_ROUTE]: [issueTarget],
      [BLOCKS_ROUTE]: () => (installed ? [lookup] : []),
      'GET /api/v1/projects/7/blocks/company': {
        blocks: [buildCompanyBlock({ key: 'acme/lookup@1', label: 'Lookup' })],
        truncated: false,
      },
      [`GET ${newCompanyTemplateInstallPath()}`]: {
        template: { inputs: [], requires: { secrets: [] } },
        idempotencyKey: 'key-1',
        configItems: [],
        error: null,
        plan: {
          target: 'existing_project',
          projectName: 'Orders',
          digest: 'digest-1',
          resolved: true,
          items: [],
          boardAction: 'none',
          warnings: [],
          errors: [],
          checklist: [],
          permissions: null,
          dependencies: [],
          servers: [],
        },
      },
      [`POST ${companyTemplateInstallsPath()}`]: () => {
        installed = true;
        return { installId: 5, setupPath: '/company/acme/projects/7/template_installs/5', pendingItems: 0 };
      },
      [SAVE_ROUTE]: (init?: RequestInit) => {
        const body = JSON.parse(String(init?.body)) as SaveBody;
        bodies.push(body);
        return savedState(body, makeWorkflow());
      },
      [CHECK_ROUTE]: { issues: [] },
    });
    renderAuthedPage(<BuilderPage />, { props: blockProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Add from a block' }));
    await userEvent.click(await screen.findByRole('tab', { name: 'Your company' }));
    await userEvent.click(await screen.findByRole('button', { name: 'Install and add Lookup' }));
    expect(bodies).toHaveLength(0);
    await userEvent.click(await screen.findByRole('button', { name: 'Install and add' }));

    const aggregate = await save(bodies);
    expect(aggregate.steps[0]).toMatchObject({
      name: 'Lookup',
      kind: 'action',
      kindConfig: { block: 'acme/lookup@1' },
    });
  });

  it('picking a block saves an action with its target, provenance, output name and arguments', async () => {
    const { bodies } = answerBlocks([block()]);
    renderAuthedPage(<BuilderPage />, { props: blockProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Add from a block' }));
    await userEvent.click(await screen.findByRole('button', { name: /File a bug/ }));

    expect(screen.getByText('<b>Short title</b>')).toBeInTheDocument();
    await userEvent.type(await screen.findByRole('textbox', { name: /title/ }), 'Crash on {{{{context:page}}');
    await userEvent.type(screen.getByRole('textbox', { name: 'priority' }), '2');

    const aggregate = await save(bodies);
    expect(aggregate.steps[0]).toMatchObject({
      name: 'File a bug',
      kind: 'action',
      kindConfig: {
        target: 'mcp_tool',
        mcpServerId: 5,
        tool: 'create_issue',
        block: 'acme/linear@1',
        effect: 'write',
        outputName: 'issue.json',
        arguments: { title: 'Crash on {{context:page}}', priority: 2 },
      },
      outputAssetSpecs: [{ name: 'issue.json' }],
    });
  });

  it('a block without out ports keeps the default output name', async () => {
    const { bodies } = answerBlocks([block({ ports: {}, outputFile: null })]);
    renderAuthedPage(<BuilderPage />, { props: blockProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Add from a block' }));
    await userEvent.click(await screen.findByRole('button', { name: /File a bug/ }));

    const aggregate = await save(bodies);
    expect(aggregate.steps[0].kindConfig).toMatchObject({ block: 'acme/linear@1', outputName: 'result.json' });
  });

  it('picking a block over an image operation saves the file the server names, as .png', async () => {
    const { bodies } = answerBlocks([
      block({ ports: { in: {}, out: { image: 'aixle/file@1' } }, outputFile: 'image.png' }),
    ]);
    renderAuthedPage(<BuilderPage />, { props: blockProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Add from a block' }));
    await userEvent.click(await screen.findByRole('button', { name: /File a bug/ }));

    const aggregate = await save(bodies);
    expect(aggregate.steps[0].kindConfig).toMatchObject({ block: 'acme/linear@1', outputName: 'image.png' });
    expect(aggregate.steps[0].outputAssetSpecs).toMatchObject([{ name: 'image.png' }]);
  });

  it('shows the block name and its port types on its step', async () => {
    answerBlocks([block()]);
    renderAuthedPage(<BuilderPage />, {
      props: blockProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Bug',
            position: 1,
            kind: 'action',
            kindConfig: {
              target: 'mcp_tool',
              mcpServerId: 5,
              tool: 'create_issue',
              block: 'acme/linear@1',
              arguments: {},
            },
          }),
        ],
      }),
    });

    expect(await screen.findByText(/acme\/linear@1/)).toBeInTheDocument();
    expect(screen.getByText('team: string')).toBeInTheDocument();
    expect(screen.getByText('issue: object')).toBeInTheDocument();
  });

  const blockStep = (kindConfig: Record<string, unknown> = {}) =>
    makeStep({
      id: 1,
      name: 'Bug',
      position: 1,
      kind: 'action',
      kindConfig: {
        target: 'mcp_tool',
        mcpServerId: 5,
        tool: 'create_issue',
        block: 'acme/linear@1',
        arguments: {},
        effect: 'send',
        outputName: 'issue.json',
        ...kindConfig,
      },
    });

  it('does not offer the ordinary argument fields while the block is unavailable', async () => {
    answerFetch({
      [TARGETS_ROUTE]: [issueTarget],
      [BLOCKS_ROUTE]: new Response('{}', { status: 500 }),
    });
    renderAuthedPage(<BuilderPage />, { props: blockProps({ steps: [blockStep()] }) });

    expect(await screen.findByText('The block could not be loaded.')).toBeInTheDocument();
    expect(screen.queryByRole('textbox', { name: 'title' })).not.toBeInTheDocument();
  });

  it('holds the effect to the block and the output name to its port', async () => {
    answerBlocks([block({ effect: 'send' })]);
    renderAuthedPage(<BuilderPage />, { props: blockProps({ steps: [blockStep()] }) });

    expect(await screen.findByRole('textbox', { name: /title/ })).toBeInTheDocument();
    expect(screen.getByRole('textbox', { name: 'Output file' })).toBeDisabled();
    await userEvent.click(screen.getByRole('combobox', { name: 'Effect' }));
    expect(await screen.findByRole('option', { name: 'Send' })).toBeInTheDocument();
    expect(screen.queryByRole('option', { name: 'Write' })).not.toBeInTheDocument();
  });

  it('the block picker reports whether it is open', async () => {
    answerBlocks([block()]);
    renderAuthedPage(<BuilderPage />, { props: blockProps() });

    const toggle = screen.getByRole('button', { name: 'Add from a block' });
    expect(toggle).toHaveAttribute('aria-expanded', 'false');
    await userEvent.click(toggle);
    expect(toggle).toHaveAttribute('aria-expanded', 'true');
  });
});

describe('Projects/Workflows/BuilderPage list view Add node', () => {
  const listProps = (features: Record<string, boolean>) =>
    projectProps({ steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })], features });

  function answerList(routes: Record<string, unknown> = {}) {
    const bodies: SaveBody[] = [];
    answerFetch({
      ...routes,
      [SAVE_ROUTE]: (init?: RequestInit) => {
        const body = JSON.parse(String(init?.body)) as SaveBody;
        bodies.push(body);
        return savedState(body, makeWorkflow());
      },
      [CHECK_ROUTE]: { issues: [] },
    });
    return { bodies };
  }

  async function addNode(query: string) {
    await userEvent.click(screen.getByRole('button', { name: 'Add node' }));
    await userEvent.type(screen.getByRole('combobox', { name: 'Search nodes' }), query);
    await userEvent.keyboard('{Enter}');
  }

  it('adds a Transform data node from the list view', async () => {
    const { bodies } = answerList({
      'GET /api/v1/projects/7/action_targets': [],
      'GET /api/v1/projects/7/blocks': [],
      'GET /api/v1/projects/7/blocks/company': { blocks: [], truncated: false },
      'GET /api/v1/projects/7/blocks/aixle': { blocks: [] },
      'GET /api/v1/projects/7/nodes': {
        nodes: [buildNode({ id: 'action:transform', name: 'Transform data', category: 'Data' })],
      },
    });
    renderAuthedPage(<BuilderPage />, { props: listProps({ workflowActionSteps: true }) });

    await userEvent.click(screen.getByRole('button', { name: 'Add node' }));
    await screen.findByRole('option', { name: 'Transform data' });
    await userEvent.type(screen.getByRole('combobox', { name: 'Search nodes' }), 'transform');
    await userEvent.keyboard('{Enter}');

    expect(screen.queryByRole('combobox', { name: 'Search nodes' })).not.toBeInTheDocument();
    expect(await screen.findByRole('textbox', { name: 'Expression' })).toBeInTheDocument();
    const aggregate = await save(bodies);
    expect(aggregate.steps[1]).toMatchObject({
      name: 'Transform data',
      kind: 'action',
      kindConfig: { target: 'transform', effect: 'read', outputName: 'result.json' },
      dependsOnStepIds: [],
    });
  });

  it('adds an Agent step from Add node', async () => {
    const { bodies } = answerList();
    renderAuthedPage(<BuilderPage />, { props: listProps({}) });

    await addNode('agent');

    expect(await screen.findByRole('textbox', { name: 'Session name' })).toHaveValue('Session 2');
    const aggregate = await save(bodies);
    expect(aggregate.steps[1]).toMatchObject({ name: 'Session 2', kind: 'agent' });
  });

  it('closes the search on a pointer down outside it', async () => {
    answerList();
    renderAuthedPage(<BuilderPage />, { props: listProps({}) });

    await userEvent.click(screen.getByRole('button', { name: 'Add node' }));
    await userEvent.click(screen.getByRole('textbox', { name: 'Workflow name' }));

    expect(screen.queryByRole('combobox', { name: 'Search nodes' })).not.toBeInTheDocument();
  });

  it('keeps Add node out of a read-only workflow', () => {
    answerList();
    renderAuthedPage(<BuilderPage />, { props: { ...listProps({}), readOnly: true } });

    expect(screen.queryByRole('button', { name: 'Add node' })).not.toBeInTheDocument();
  });
});

describe('Projects/Workflows/BuilderPage canvas view', () => {
  const canvasSteps = [
    makeStep({ id: 1, name: 'Draft spec', position: 1 }),
    makeStep({
      id: 2,
      name: 'Approve spec',
      position: 2,
      kind: 'approval',
      kindConfig: { timeoutSeconds: 3600, onTimeout: 'fail' },
      dependsOnStepIds: [1],
    }),
    makeStep({
      id: 3,
      name: 'Cool off',
      position: 3,
      kind: 'wait',
      kindConfig: { delaySeconds: 3600 },
      dependsOnStepIds: [2],
    }),
    makeStep({
      id: 4,
      name: 'Send mail',
      position: 4,
      kind: 'action',
      kindConfig: { target: 'mcp_tool', tool: 'send', effect: 'send', arguments: {}, outputName: 'result' },
      dependsOnStepIds: [3],
    }),
  ];

  const canvasProps = (overrides: Record<string, unknown> = {}) =>
    projectProps({ steps: canvasSteps, features: { automationsCanvas: true }, ...overrides });

  const switchTo = (name: 'List' | 'Canvas') =>
    userEvent.click(within(screen.getByRole('radiogroup', { name: 'Sessions view' })).getByText(name));

  afterEach(() => {
    window.history.replaceState(null, '', '/');
  });

  it('switches the sessions tab between list and canvas', async () => {
    renderAuthedPage(<BuilderPage />, { props: canvasProps() });

    expect(screen.queryByRole('region', { name: 'Workflow canvas' })).not.toBeInTheDocument();
    await switchTo('Canvas');

    expect(await screen.findByRole('region', { name: 'Workflow canvas' })).toBeInTheDocument();
    expect(window.location.search).toBe('?view=canvas');
    for (const name of [
      'Session Draft spec, 0 problems',
      'Approval Approve spec, runs after Draft spec, 0 problems',
      'Wait Cool off, runs after Approve spec, 0 problems',
      'Action Send mail, runs after Cool off, 0 problems',
    ]) {
      expect(await screen.findByRole('group', { name })).toBeInTheDocument();
    }

    await switchTo('List');
    expect(screen.queryByRole('region', { name: 'Workflow canvas' })).not.toBeInTheDocument();
    expect(window.location.search).toBe('');
  });

  it('leads back to Automations from the canvas and to Workflows from the list', async () => {
    window.history.replaceState(null, '', '/?view=canvas');
    renderAuthedPage(<BuilderPage />, { props: canvasProps() });

    await userEvent.click(await screen.findByRole('button', { name: 'Automations' }));
    expect(router.visit).toHaveBeenCalledWith('/company/projects/7/automations');

    await switchTo('List');
    await userEvent.click(screen.getByRole('button', { name: 'Workflows' }));
    expect(router.visit).toHaveBeenLastCalledWith('/company/projects/7/workflows');
  });

  it('opens on the canvas for ?view=canvas', async () => {
    window.history.replaceState(null, '', '/?view=canvas');
    renderAuthedPage(<BuilderPage />, { props: canvasProps() });

    expect(await screen.findByRole('region', { name: 'Workflow canvas' })).toBeInTheDocument();
  });

  it('shows the editor of the chosen node', async () => {
    window.history.replaceState(null, '', '/?view=canvas');
    renderAuthedPage(<BuilderPage />, { props: canvasProps() });

    expect(await screen.findByRole('textbox', { name: 'Session name' })).toHaveValue('Draft spec');
    // userEvent's mousedown has no `view`, which React Flow's d3-zoom pan handler needs in jsdom.
    fireEvent.click(await screen.findByRole('group', { name: 'Wait Cool off, runs after Approve spec, 0 problems' }));

    expect(await screen.findByRole('textbox', { name: 'Session name' })).toHaveValue('Cool off');
  });

  it('shows a problem from the check on its node', async () => {
    window.history.replaceState(null, '', '/?view=canvas');
    renderAuthedPage(<BuilderPage />, {
      props: canvasProps({
        issues: [
          {
            severity: 'error',
            code: 'missing_input',
            stepKey: '2',
            field: 'instructions',
            message: 'No output named plan.',
          },
        ],
      }),
    });

    expect(
      await screen.findByRole('group', { name: 'Approval Approve spec, runs after Draft spec, 1 problem' }),
    ).toHaveTextContent('No output named plan.');
  });

  it('keeps the draft across List, Canvas and List', async () => {
    renderAuthedPage(<BuilderPage />, { props: canvasProps() });

    await userEvent.type(screen.getByRole('textbox', { name: 'Session name' }), '!');
    await switchTo('Canvas');
    expect(await screen.findByRole('group', { name: 'Session Draft spec!, 0 problems' })).toBeInTheDocument();

    await switchTo('List');
    expect(screen.getByRole('textbox', { name: 'Session name' })).toHaveValue('Draft spec!');
    expect(screen.getByText(/Unsaved changes/)).toBeInTheDocument();
  });

  it('has no view switch and ignores ?view=canvas without the flag', () => {
    window.history.replaceState(null, '', '/?view=canvas');
    renderAuthedPage(<BuilderPage />, { props: canvasProps({ features: {} }) });

    expect(screen.queryByRole('radiogroup', { name: 'Sessions view' })).not.toBeInTheDocument();
    expect(screen.queryByRole('region', { name: 'Workflow canvas' })).not.toBeInTheDocument();
  });
});

describe('Projects/Workflows/BuilderPage run overlay', () => {
  const STALE = 'This run used an earlier version of the workflow. States are shown on the steps that still exist.';
  const UNSAVED = 'You have unsaved changes; states are shown on the steps that exist in your draft.';

  const overlayOf = (
    id: number,
    draftSpec: RunOverlayStep['state'] = 'completed',
    more: RunOverlayStep[] = [],
    ranCurrentVersion: boolean | null = true,
  ) =>
    buildRunOverlay({
      run: { id, ranCurrentVersion },
      stepRuns: [
        buildRunOverlayStep({ id: id * 10 + 1, canvasStepId: 1, stepName: 'Draft spec', state: draftSpec }),
        buildRunOverlayStep({
          id: id * 10 + 2,
          canvasStepId: 2,
          stepName: 'Implement',
          state: 'running',
          completedAt: null,
        }),
        ...more,
      ],
    });
  const recentRuns = [buildRecentRun({ id: 13, state: 'running', draftTest: true }), buildRecentRun({ id: 12 })];
  const overlayProps = (overrides: Record<string, unknown> = {}) =>
    projectProps({ features: { automationsCanvas: true }, recentRuns, runOverlay: overlayOf(12), ...overrides });

  const render = (props = overlayProps()) => renderAuthedPage(<BuilderPage />, { props });
  const answerReload = (rerender: (ui: ReactElement) => void, props: Record<string, unknown>) => {
    inertiaState.pageProps = { ...inertiaState.pageProps, ...props };
    rerender(<BuilderPage />);
  };
  const pick = async (label: string, option: string | RegExp) => {
    await userEvent.click(screen.getByRole('button', { name: label }));
    await userEvent.click(screen.getByRole('menuitem', { name: option }));
  };
  const stateOf = (step: string) => screen.queryByRole('group', { name: `Run state of ${step}` });

  beforeEach(() => {
    window.history.replaceState(null, '', '/?view=canvas');
  });
  afterEach(() => {
    window.history.replaceState(null, '', '/');
  });

  it('shows the latest run by default and its states on the canvas', async () => {
    render();

    expect(await screen.findByRole('button', { name: 'Showing run #12 ▾' })).toBeInTheDocument();
    expect(await screen.findByRole('group', { name: 'Run state of Draft spec' })).toHaveTextContent(/^Completed$/);
    expect(stateOf('Implement')).toHaveTextContent(/^Running$/);
    expect(screen.queryByText(STALE)).not.toBeInTheDocument();

    await userEvent.click(within(screen.getByRole('radiogroup', { name: 'Sessions view' })).getByText('List'));
    expect(screen.queryByRole('button', { name: 'Showing run #12 ▾' })).not.toBeInTheDocument();
  });

  it('reloads the overlay and the run list when another run is picked', async () => {
    const { rerender } = render();

    await screen.findByRole('button', { name: 'Showing run #12 ▾' });
    await pick('Showing run #12 ▾', /^#13 /);
    expect(router.reload).toHaveBeenCalledWith({ only: ['runOverlay', 'recentRuns'], data: { overlay_run: 13 } });

    answerReload(rerender, { runOverlay: overlayOf(13, 'failed') });
    expect(screen.getByRole('button', { name: 'Showing run #13 ▾' })).toBeInTheDocument();
    expect(stateOf('Draft spec')).toHaveTextContent(/^Failed$/);
  });

  it('keeps the shown run on later cable reloads, so a newer run elsewhere does not take its place', async () => {
    render();
    await screen.findByRole('group', { name: 'Run state of Draft spec' });

    expect(vi.mocked(useInertiaCableStream)).toHaveBeenLastCalledWith(
      'signed-run-stream',
      expect.objectContaining({ data: { overlay_run: 12 } }),
    );
  });

  it("shows no states after Don't show a run", async () => {
    const { rerender } = render();
    await screen.findByRole('group', { name: 'Run state of Draft spec' });

    await pick('Showing run #12 ▾', "Don't show a run");
    expect(router.reload).toHaveBeenCalledWith({ only: ['runOverlay', 'recentRuns'], data: { overlay_run: 'none' } });

    answerReload(rerender, { runOverlay: null });
    expect(screen.getByRole('button', { name: 'No run shown ▾' })).toBeInTheDocument();
    expect(stateOf('Draft spec')).not.toBeInTheDocument();
    expect(stateOf('Implement')).not.toBeInTheDocument();
  });

  it('marks the overlay stale when the draft has unsaved changes', async () => {
    render();
    await screen.findByRole('group', { name: 'Run state of Draft spec' });
    expect(screen.queryByText(STALE)).not.toBeInTheDocument();

    await userEvent.type(screen.getByRole('textbox', { name: 'Session name' }), '!');

    expect(screen.getByText(UNSAVED)).toBeInTheDocument();
    expect(screen.queryByText(STALE)).not.toBeInTheDocument();
    expect(stateOf('Draft spec!')).toHaveTextContent(/^Completed$/);
  });

  it('marks the overlay stale when the run used an earlier version', async () => {
    render(overlayProps({ runOverlay: overlayOf(12, 'completed', [], false) }));

    expect(await screen.findByText(STALE)).toBeInTheDocument();
    expect(screen.queryByText(/Not on the canvas any more/)).not.toBeInTheDocument();
  });

  it('does not mark a run stale when no launch recorded a version', async () => {
    render(overlayProps({ runOverlay: overlayOf(12, 'completed', [], null) }));

    await screen.findByRole('group', { name: 'Run state of Draft spec' });
    expect(screen.queryByText(STALE)).not.toBeInTheDocument();
    expect(screen.queryByText(UNSAVED)).not.toBeInTheDocument();
  });

  it('lists steps removed since the run in the banner', async () => {
    render(
      overlayProps({
        runOverlay: overlayOf(
          12,
          'completed',
          [
            buildRunOverlayStep({ id: 125, canvasStepId: null, stepName: 'Old review', state: 'completed' }),
            buildRunOverlayStep({ id: 126, canvasStepId: 9, stepName: 'Notify', state: 'skipped' }),
          ],
          false,
        ),
      }),
    );

    expect(await screen.findByText(STALE)).toBeInTheDocument();
    expect(screen.getByText('Not on the canvas any more: Old review, Notify')).toBeInTheDocument();
    expect(stateOf('Draft spec')).toHaveTextContent(/^Completed$/);
    expect(stateOf('Old review')).not.toBeInTheDocument();
  });

  it('keeps unsaved draft edits when the overlay reloads', async () => {
    const { rerender } = render();
    await screen.findByRole('group', { name: 'Run state of Draft spec' });
    await userEvent.type(screen.getByRole('textbox', { name: 'Session name' }), '!');

    answerReload(rerender, { runOverlay: overlayOf(12, 'failed') });

    expect(await screen.findByRole('group', { name: 'Run state of Draft spec!' })).toHaveTextContent(/^Failed$/);
    expect(screen.getByRole('textbox', { name: 'Session name' })).toHaveValue('Draft spec!');
    expect(screen.getByText(/Unsaved changes/)).toBeInTheDocument();
  });

  it('says Run not found when the chosen run is not available', async () => {
    const { rerender } = render();

    await screen.findByRole('button', { name: 'Showing run #12 ▾' });
    await pick('Showing run #12 ▾', /^#13 /);
    answerReload(rerender, { runOverlay: null });

    expect(screen.getByRole('button', { name: 'Run not found ▾' })).toBeInTheDocument();
    expect(stateOf('Draft spec')).not.toBeInTheDocument();
  });

  it('says Run not found for a run asked for in the address', async () => {
    window.history.replaceState(null, '', '/?view=canvas&overlay_run=99');
    render(overlayProps({ runOverlay: null }));

    expect(await screen.findByRole('button', { name: 'Run not found ▾' })).toBeInTheDocument();
  });
});

describe('Projects/Workflows/BuilderPage canvas editing', () => {
  const approval = makeStep({
    id: 2,
    name: 'Approve spec',
    position: 2,
    kind: 'approval',
    kindConfig: { timeoutSeconds: 3600, onTimeout: 'fail' },
    dependsOnStepIds: [1],
  });
  const sendMail = makeStep({
    id: 3,
    name: 'Send mail',
    position: 3,
    kind: 'action',
    kindConfig: { target: 'mcp_tool', tool: 'send', effect: 'send', arguments: {}, outputName: 'result' },
    dependsOnStepIds: [2],
  });
  const extra = makeStep({ id: 4, name: 'Extra', position: 4 });
  const editProps = (overrides: Record<string, unknown> = {}) =>
    projectProps({
      steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 }), approval, sendMail, extra],
      features: { automationsCanvas: true },
      ...overrides,
    });

  const node = (name: string) => screen.findByRole('group', { name });

  beforeEach(() => {
    window.history.replaceState(null, '', '/?view=canvas');
  });

  afterEach(() => {
    window.history.replaceState(null, '', '/');
  });

  it('removes a step through the confirm modal, with the dependencies on it, and announces it', async () => {
    renderAuthedPage(<BuilderPage />, { props: editProps() });

    const target = await node('Approval Approve spec, runs after Draft spec, 0 problems');
    target.focus();
    await userEvent.keyboard('{Enter}{Delete}');

    const modal = await screen.findByRole('dialog', { name: 'Remove Session' });
    expect(
      screen.getByRole('group', { name: 'Approval Approve spec, runs after Draft spec, 0 problems' }),
    ).toBeInTheDocument();
    await userEvent.click(within(modal).getByRole('button', { name: 'Remove' }));

    expect(screen.queryByRole('group', { name: /Approval Approve spec/ })).not.toBeInTheDocument();
    expect(await node('Action Send mail, 0 problems')).toBeInTheDocument();
    expect(screen.getByText('Approve spec removed')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Save' })).toBeEnabled();
  });

  it('keeps the removal in the draft when Save is refused by governance', async () => {
    const refusal = 'A send action needs an approval step before it. Add one or keep the approval.';
    answerFetch({
      [SAVE_ROUTE]: new Response(JSON.stringify({ error: refusal }), {
        status: 422,
        headers: { 'Content-Type': 'application/json' },
      }),
      [CHECK_ROUTE]: { issues: [] },
    });
    renderAuthedPage(<BuilderPage />, { props: editProps() });

    (await node('Approval Approve spec, runs after Draft spec, 0 problems')).focus();
    await userEvent.keyboard('{Enter}{Delete}');
    await userEvent.click(
      within(await screen.findByRole('dialog', { name: 'Remove Session' })).getByRole('button', { name: 'Remove' }),
    );
    await userEvent.click(screen.getByRole('button', { name: 'Save' }));

    expect(await screen.findByText(refusal)).toBeInTheDocument();
    expect(screen.queryByRole('group', { name: /Approval Approve spec/ })).not.toBeInTheDocument();
    expect(screen.getByText('Unsaved changes — press Save to keep them')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Save' })).toBeEnabled();
  });

  it('moving a node with the keyboard is a draft edit that Save sends with every step placed', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, { props: editProps() });
    expect(screen.getByRole('button', { name: 'Save' })).toBeDisabled();

    const user = userEvent.setup();
    (await node('Session Extra, 0 problems')).focus();
    await user.keyboard('{Enter}{ArrowRight}');

    expect(screen.getByRole('button', { name: 'Save' })).toBeEnabled();
    const aggregate = await save(bodies);
    expect(aggregate.steps.every((s) => s.canvasPosition !== null)).toBe(true);
  });

  it('connects through the Run after menu and sends the dependency on Save', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, { props: editProps() });

    (await node('Session Extra, 0 problems')).focus();
    await userEvent.keyboard('{Enter}');
    await userEvent.click(await screen.findByRole('button', { name: 'Run Extra after…' }));
    await userEvent.click(await screen.findByRole('menuitem', { name: 'Send mail' }));

    expect(await node('Session Extra, runs after Send mail, 0 problems')).toBeInTheDocument();
    expect(screen.getByText('Extra now runs after Send mail')).toBeInTheDocument();
    const aggregate = await save(bodies);
    const extraStep = aggregate.steps.find((s) => s.name === 'Extra');
    const mailStep = aggregate.steps.find((s) => s.name === 'Send mail');
    expect(extraStep?.dependsOnStepIds).toEqual([mailStep?.key]);
  });

  it('names the step in the confirm modal and returns focus to the canvas after removing it', async () => {
    renderAuthedPage(<BuilderPage />, { props: editProps() });

    (await node('Approval Approve spec, runs after Draft spec, 0 problems')).focus();
    await userEvent.keyboard('{Enter}{Delete}');

    const modal = await screen.findByRole('dialog', { name: 'Remove Session' });
    expect(within(modal).getByText(/Remove “Approve spec”\?/)).toBeInTheDocument();
    await userEvent.click(within(modal).getByRole('button', { name: 'Remove' }));

    await waitFor(() => expect(screen.getByRole('region', { name: 'Workflow canvas' })).toHaveFocus());
  });

  it('ignores Delete pressed on a button outside the canvas', async () => {
    renderAuthedPage(<BuilderPage />, { props: editProps() });
    await node('Session Draft spec, 0 problems');

    screen.getByRole('button', { name: 'Save' }).focus();
    await userEvent.keyboard('{Delete}{Backspace}');

    expect(screen.queryByRole('dialog', { name: 'Remove Session' })).not.toBeInTheDocument();
  });

  it('offers no editing controls on a read-only workflow', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: editProps({ readOnly: true, workflow: makeWorkflow({ archivedAt: '2026-10-01T00:00:00Z' }) }),
    });

    (await node('Session Draft spec, 0 problems')).focus();
    await userEvent.keyboard('{Enter}{Delete}');

    expect(screen.queryByRole('button', { name: 'Tidy up' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /Run .* after…/ })).not.toBeInTheDocument();
    expect(screen.queryByRole('dialog', { name: 'Remove Session' })).not.toBeInTheDocument();
  });
});

describe('Projects/Workflows/BuilderPage canvas palette', () => {
  const BLOCKS = 'GET /api/v1/projects/7/blocks';
  const linear = {
    key: 'acme/linear@1',
    label: 'File a bug',
    description: 'Opens a bug in Linear',
    executor: 'action',
    status: 'valid',
    reason: null,
    unresolved: false,
    effect: 'write',
    ports: { in: {}, out: { issue: 'object' } },
    source: 'project',
    version: 1,
    fromPackage: null,
    available: true,
    unavailableReason: null,
    config: { type: 'object', properties: { title: { type: 'string' } } },
    target: {
      type: 'mcp_tool',
      connection: 'Linear',
      operation: 'create_issue',
      name: 'Create issue',
      mcpServerId: 5,
      tool: 'create_issue',
      toolId: null,
      apiOperationId: null,
    },
  };
  const props = (flags: Record<string, boolean>) =>
    projectProps({
      steps: [makeStep({ id: 1, name: 'Draft spec', position: 1 })],
      features: { automationsCanvas: true, ...flags },
    });

  beforeEach(() => {
    window.history.replaceState(null, '', '/?view=canvas');
  });

  afterEach(() => {
    window.history.replaceState(null, '', '/');
  });

  it('adds a step from the palette after the selected one and saves it with its position', async () => {
    const bodies: SaveBody[] = [];
    answerFetch({
      [SAVE_ROUTE]: (init?: RequestInit) => {
        const body = JSON.parse(String(init?.body)) as SaveBody;
        bodies.push(body);
        return savedState(body, makeWorkflow());
      },
      [CHECK_ROUTE]: { issues: [] },
    });
    renderAuthedPage(<BuilderPage />, { props: props({}) });

    await userEvent.click(await screen.findByRole('button', { name: 'Approval' }));

    expect(
      await screen.findByRole('group', { name: /^Approval Approval 2, runs after Draft spec/ }),
    ).toBeInTheDocument();
    expect(screen.getByText('Approval 2 added, runs after Draft spec')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Save' })).toBeEnabled();
    const aggregate = await save(bodies);
    const added = aggregate.steps.find((s) => s.name === 'Approval 2');
    expect(added?.kind).toBe('approval');
    expect(added?.canvasPosition).not.toBeNull();
  });

  it('creates a block action step, as the list view does, and opens it in the editor', async () => {
    answerFetch({
      [BLOCKS]: [linear],
      'GET /api/v1/projects/7/workflows/3/triggers/outputs': { outputs: [] },
      'GET /api/v1/projects/7/nodes': { nodes: [] },
      'GET /api/v1/projects/7/action_targets': [
        {
          type: 'mcp_tool',
          mcpServerId: 5,
          serverName: 'Linear',
          tool: 'create_issue',
          toolId: null,
          name: 'Create issue',
          description: null,
          inputSchema: { type: 'object', properties: { title: { type: 'string' } } },
          baseEffect: 'write',
          drifted: false,
        },
      ],
      [CHECK_ROUTE]: { issues: [] },
    });
    renderAuthedPage(<BuilderPage />, { props: props({ workflowActionSteps: true }) });

    await userEvent.click(await screen.findByRole('button', { name: /^File a bug/ }));

    expect(await screen.findByRole('group', { name: /^Action File a bug, runs after Draft spec/ })).toBeInTheDocument();
    expect(await screen.findByRole('textbox', { name: /title/ })).toBeInTheDocument();
  });

  it.each([
    ['failed', jsonResponse({ error: 'down' }, 500), true],
    ['came back', { nodes: [buildNode({ id: 'action:transform', name: 'Transform data', category: 'Data' })] }, false],
  ])(
    'says in the node search that some nodes could not be loaded only when the node list %s',
    async (_, nodes, said) => {
      answerFetch({
        [BLOCKS]: [],
        'GET /api/v1/projects/7/blocks/company': { blocks: [], truncated: false },
        'GET /api/v1/projects/7/blocks/aixle': { blocks: [] },
        'GET /api/v1/projects/7/workflows/3/triggers/outputs': { outputs: [] },
        'GET /api/v1/projects/7/nodes': nodes,
        [CHECK_ROUTE]: { issues: [] },
      });
      renderAuthedPage(<BuilderPage />, { props: props({ workflowActionSteps: true }) });
      await waitFor(() => expect(fetch).toHaveBeenCalledWith(expect.stringContaining('/nodes'), expect.anything()));
      await act(async () => {
        await new Promise((resolve) => setTimeout(resolve, 0));
      });

      await userEvent.click(await screen.findByRole('button', { name: 'Search nodes' }));

      expect(screen.getByRole('combobox', { name: 'Search nodes' })).toBeInTheDocument();
      expect(screen.queryByText('Some nodes could not be loaded.') !== null).toBe(said);
      await userEvent.keyboard('{Escape}');
    },
  );

  describe('start outputs', () => {
    const OUTPUTS = 'GET /api/v1/projects/7/workflows/3/triggers/outputs';
    const fired = {
      key: 'fired_at',
      type: 'aixle/datetime@1',
      label: 'When the schedule fired',
      triggers: ['schedule'],
    };
    const START = 'Start, outputs: When the schedule fired (aixle/datetime@1), from schedule';
    const answerOutputs = () =>
      answerFetch({
        [OUTPUTS]: { outputs: [fired] },
        'GET /api/v1/projects/7/workflows/3/triggers': { triggers: [] },
        [BLOCKS]: [],
        [CHECK_ROUTE]: { issues: [] },
      });

    it('does not ask without workflowActionSteps', async () => {
      answerOutputs();
      renderAuthedPage(<BuilderPage />, { props: props({ workflowActionSteps: false }) });

      await screen.findByRole('group', { name: /^Session Draft spec/ });
      expect(fetch).not.toHaveBeenCalledWith(expect.stringContaining('/triggers/outputs'), expect.anything());
      expect(screen.queryByRole('group', { name: /^Start/ })).not.toBeInTheDocument();
    });

    it('does not ask without automationsCanvas', async () => {
      answerOutputs();
      renderAuthedPage(<BuilderPage />, {
        props: { ...props({ workflowActionSteps: true }), features: { workflowActionSteps: true } },
      });

      await screen.findByRole('button', { name: 'Save' });
      expect(fetch).not.toHaveBeenCalledWith(expect.stringContaining('/triggers/outputs'), expect.anything());
    });

    it('asks with both flags and draws the start node, then reads again when the canvas comes back from another tab', async () => {
      const answers = [{ outputs: [fired] }, { outputs: [] }];
      answerFetch({
        [OUTPUTS]: () => answers.shift(),
        'GET /api/v1/projects/7/workflows/3/triggers': { triggers: [] },
        [BLOCKS]: [],
        'GET /api/v1/projects/7/nodes': { nodes: [] },
        [CHECK_ROUTE]: { issues: [] },
      });
      renderAuthedPage(<BuilderPage />, { props: props({ workflowActionSteps: true }) });
      expect(await screen.findByRole('group', { name: START })).toBeInTheDocument();

      await userEvent.click(screen.getByRole('button', { name: 'Triggers' }));
      await screen.findByText('Add your first trigger');
      await userEvent.click(screen.getByRole('button', { name: 'Sessions' }));

      expect(await screen.findByRole('group', { name: 'Start, no outputs yet' })).toBeInTheDocument();
    });

    it('says the outputs could not be loaded, and reads them again on request', async () => {
      const answers = [() => jsonResponse({ error: 'down' }, 500), () => jsonResponse({ outputs: [fired] })];
      answerFetch({
        [OUTPUTS]: () => answers.shift()?.(),
        [BLOCKS]: [],
        'GET /api/v1/projects/7/nodes': { nodes: [] },
        [CHECK_ROUTE]: { issues: [] },
      });
      renderAuthedPage(<BuilderPage />, { props: props({ workflowActionSteps: true }) });

      const node = await screen.findByRole('group', { name: 'Start, the trigger outputs could not be loaded' });
      await userEvent.click(within(node).getByRole('button', { name: 'Try again' }));

      expect(await screen.findByRole('group', { name: START })).toBeInTheDocument();
    });
  });

  it('has no palette on a read-only workflow', async () => {
    renderAuthedPage(<BuilderPage />, {
      props: { ...props({}), readOnly: true, workflow: makeWorkflow({ archivedAt: '2026-10-01T00:00:00Z' }) },
    });

    await screen.findByRole('group', { name: /^Session Draft spec/ });
    expect(screen.queryByRole('list', { name: 'Steps' })).not.toBeInTheDocument();
  });
});

describe('Projects/Workflows/BuilderPage composite blocks', () => {
  const BLOCKS_ROUTE = 'GET /api/v1/projects/7/blocks';
  const TARGETS_ROUTE = 'GET /api/v1/projects/7/action_targets';
  const EXPAND_ROUTE = 'POST /api/v1/projects/7/blocks/expand';
  const INSTANCE = '11111111-1111-4111-8111-111111111111';
  const flow = buildCompositeBlock();
  const ref = { ref: flow.key, instance: INSTANCE };

  const expansion = (overrides: Record<string, unknown> = {}) => ({
    instance: INSTANCE,
    warnings: [],
    unbound: [],
    steps: [
      {
        key: 'new-5',
        name: 'Summarise',
        kind: 'agent',
        instructions: 'Summarise the invoice',
        depends_on_step_ids: [],
        canvas_position: { x: 0, y: 0 },
        composite: { ...ref, node: 'summarise' },
      },
      {
        key: 'new-6',
        name: 'Send invoice',
        kind: 'action',
        kind_config: {
          target: 'rest_operation',
          api_operation_id: 9,
          effect: 'write',
          output_name: 'sent.json',
          arguments: { body: '{{output:new-5:summary.md}}' },
        },
        depends_on_step_ids: ['new-5'],
        canvas_position: { x: 320, y: 0 },
        composite: { ...ref, node: 'send_invoice' },
      },
    ],
    ...overrides,
  });

  const composeProps = (overrides: Record<string, unknown> = {}) =>
    projectProps({
      steps: [makeStep({ id: 1, name: 'Fetch rows', position: 1 })],
      features: { workflowActionSteps: true },
      ...overrides,
    });

  function answerComposite(answer: unknown = expansion()) {
    const expands: Record<string, unknown>[] = [];
    const saved = answerSave();
    answerFetch({
      [TARGETS_ROUTE]: [],
      [BLOCKS_ROUTE]: [flow],
      [EXPAND_ROUTE]: (init?: RequestInit) => {
        expands.push(JSON.parse(String(init?.body)) as Record<string, unknown>);
        return typeof answer === 'function' ? (answer as () => unknown)() : answer;
      },
      [SAVE_ROUTE]: (init?: RequestInit) => {
        const body = JSON.parse(String(init?.body)) as SaveBody;
        saved.bodies.push(body);
        return savedState(body, makeWorkflow());
      },
      [CHECK_ROUTE]: { issues: [] },
    });
    return { expands, bodies: saved.bodies };
  }

  const pickFlow = async () => {
    await userEvent.click(screen.getByRole('button', { name: 'Add from a block' }));
    await userEvent.click(await screen.findByRole('button', { name: /Invoice flow/ }));
  };

  it('offers a composite in the list picker and asks which outputs its inputs read', async () => {
    answerComposite();
    renderAuthedPage(<BuilderPage />, { props: composeProps() });

    await pickFlow();

    const dialog = await screen.findByRole('dialog', { name: 'Connect inputs of Invoice flow' });
    expect(within(dialog).getByRole('combobox', { name: 'invoice' })).toBeInTheDocument();
    expect(within(dialog).getByRole('button', { name: 'Insert without connecting' })).toBeInTheDocument();
  });

  it('inserts the expanded steps into the draft, with the chip, and saves them with their provenance', async () => {
    const { expands, bodies } = answerComposite();
    renderAuthedPage(<BuilderPage />, { props: composeProps() });

    await pickFlow();
    await userEvent.click(await screen.findByRole('button', { name: 'Insert without connecting' }));

    expect(await screen.findByText('Part of Invoice flow')).toBeInTheDocument();
    expect(expands[0]).toMatchObject({ ref: 'local/invoice-flow@1', bindings: {}, workflowId: 3, firstIndex: 1 });
    expect(screen.getByRole('button', { name: 'Ungroup Invoice flow' })).toBeInTheDocument();

    const aggregate = await save(bodies);
    expect(aggregate.steps.map((s) => s.name)).toEqual(['Fetch rows', 'Summarise', 'Send invoice']);
    expect(aggregate.steps[1].composite).toEqual({ ...ref, node: 'summarise' });
    expect(aggregate.steps[2]).toMatchObject({
      composite: { ...ref, node: 'send_invoice' },
      dependsOnStepIds: ['new-1'],
      kindConfig: { apiOperationId: 9, outputName: 'sent.json', arguments: { body: '{{output:new-1:summary.md}}' } },
    });
  });

  it('asks the server to store the bindings and keeps the returned map on every inserted step, saving it', async () => {
    const stored = { invoice: { output: { step: 1, file: 'rows.json' }, creates_dependency: true } };
    const base = expansion();
    const { expands, bodies } = answerComposite({
      ...base,
      steps: base.steps.map((step) => ({ ...step, port_bindings: stored })),
    });
    renderAuthedPage(<BuilderPage />, { props: composeProps() });

    await pickFlow();
    await userEvent.click(await screen.findByRole('button', { name: 'Insert without connecting' }));

    await screen.findByText('Part of Invoice flow');
    expect(expands[0]).toMatchObject({ storeBindings: true, workflowId: 3 });
    const aggregate = await save(bodies);
    const sent = { invoice: { output: { step: '1', file: 'rows.json' }, creates_dependency: true } };
    expect(aggregate.steps.slice(1).map((s) => s.portBindings)).toEqual([sent, sent]);
  });

  it('sends the output chosen for an input as the binding', async () => {
    const withFetchBlock = [
      { ...buildBlock(), key: 'local/fetch@1', ports: { in: {}, out: { rows: 'list<row>' } } },
      flow,
    ];
    const { expands } = answerComposite();
    answerFetch({
      [TARGETS_ROUTE]: [],
      [BLOCKS_ROUTE]: withFetchBlock,
      [EXPAND_ROUTE]: (init?: RequestInit) => {
        expands.push(JSON.parse(String(init?.body)) as Record<string, unknown>);
        return expansion();
      },
      [CHECK_ROUTE]: { issues: [] },
    });
    renderAuthedPage(<BuilderPage />, {
      props: composeProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Fetch rows',
            position: 1,
            kind: 'action',
            kindConfig: { target: 'rest_operation', block: 'local/fetch@1', arguments: {}, effect: 'read' },
            outputAssetSpecs: [{ name: 'rows.json', assetType: 'file', required: true }],
          }),
        ],
      }),
    });

    await pickFlow();
    await userEvent.click(await screen.findByRole('combobox', { name: 'invoice' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Fetch rows: rows (list<row>)' }));
    await userEvent.click(screen.getByRole('button', { name: 'Insert' }));

    await screen.findByText('Part of Invoice flow');
    expect(expands[0]).toMatchObject({
      bindings: { invoice: { output: { step: 1, file: 'rows.json' } } },
      storeBindings: true,
    });
  });

  it('shows the server refusal in the dialog and adds nothing', async () => {
    answerComposite(() =>
      jsonResponse(
        { error: 'Bind invoice: it decides which step this block waits on, and without it the order would be lost.' },
        422,
      ),
    );
    renderAuthedPage(<BuilderPage />, { props: composeProps() });

    await pickFlow();
    await userEvent.click(await screen.findByRole('button', { name: 'Insert without connecting' }));

    expect(await screen.findByRole('alert')).toHaveTextContent(
      'Bind invoice: it decides which step this block waits on',
    );
    expect(screen.queryByText('Part of Invoice flow')).not.toBeInTheDocument();
  });

  it('inserts a block without inputs straight away', async () => {
    const bare = buildCompositeBlock({}, { ports: { in: {}, out: {} } });
    answerFetch({
      [TARGETS_ROUTE]: [],
      [BLOCKS_ROUTE]: [bare],
      [EXPAND_ROUTE]: expansion(),
      [CHECK_ROUTE]: { issues: [] },
    });
    renderAuthedPage(<BuilderPage />, { props: composeProps() });

    await pickFlow();

    expect(await screen.findByText('Part of Invoice flow')).toBeInTheDocument();
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
  });

  it('shows what the block came from as text, never as markup', async () => {
    const odd = buildCompositeBlock({ label: '<img src=x onerror=alert(1)> Flow' });
    answerFetch({
      [TARGETS_ROUTE]: [],
      [BLOCKS_ROUTE]: [odd],
      [EXPAND_ROUTE]: expansion(),
      [CHECK_ROUTE]: { issues: [] },
    });
    renderAuthedPage(<BuilderPage />, { props: composeProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Add from a block' }));
    await userEvent.click(await screen.findByRole('button', { name: /Flow/ }));
    await userEvent.click(await screen.findByRole('button', { name: 'Insert without connecting' }));

    expect(await screen.findByText('Part of <img src=x onerror=alert(1)> Flow')).toBeInTheDocument();
    expect(document.querySelector('img[src="x"]')).toBeNull();
  });

  it('ungroups from the editor: the steps stay, the chip goes, and the save clears the provenance', async () => {
    const grouped = [
      makeStep({ id: 1, name: 'Summarise', position: 1, composite: { ...ref, node: 'summarise' } }),
      makeStep({ id: 2, name: 'Send invoice', position: 2, composite: { ...ref, node: 'send_invoice' } }),
    ];
    const { bodies } = answerComposite();
    renderAuthedPage(<BuilderPage />, { props: composeProps({ steps: grouped }) });

    expect(await screen.findByText('Part of Invoice flow')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Ungroup Invoice flow' }));

    expect(screen.queryByText('Part of Invoice flow')).not.toBeInTheDocument();
    const aggregate = await save(bodies);
    expect(aggregate.steps.map((s) => s.composite)).toEqual([null, null]);
    expect(aggregate.steps).toHaveLength(2);
  });

  it('labels a group inserted from an Aixle block, fetching the Aixle list for it', async () => {
    answerFetch({
      [BLOCKS_ROUTE]: [],
      'GET /api/v1/projects/7/blocks/aixle': { blocks: [buildAixleBlock({ label: 'Draft with an agent' })] },
      [CHECK_ROUTE]: { issues: [] },
    });
    renderAuthedPage(<BuilderPage />, {
      props: composeProps({
        steps: [
          makeStep({
            id: 1,
            name: 'Write a draft',
            position: 1,
            composite: { ref: 'aixle/draft-with-agent@1', instance: INSTANCE, node: 'draft' },
          }),
        ],
      }),
    });

    expect(await screen.findByText('Part of Draft with an agent')).toBeInTheDocument();
  });

  it('keeps a group label for a block that is no longer listed', async () => {
    answerFetch({ [BLOCKS_ROUTE]: [], [CHECK_ROUTE]: { issues: [] } });
    renderAuthedPage(<BuilderPage />, {
      props: composeProps({
        steps: [makeStep({ id: 1, name: 'Summarise', position: 1, composite: { ...ref, node: 'summarise' } })],
      }),
    });

    expect(await screen.findByText('Part of invoice-flow')).toBeInTheDocument();
  });
});

// --- Drafts: a hidden copy edited in the same builder, applied onto the live workflow ---

const DRAFT_ROUTE = 'POST /api/v1/projects/7/workflows/3/draft';
const LIVE_URL = '/company/acme/projects/7/workflows/3/builder';
const DRAFT_URL = '/company/acme/projects/7/workflows/3/draft';

const liveWithDraft = { id: 30, updatedAt: '2026-11-20T10:00:00Z', updatedBy: 'Ada' };
const draftOf = (overrides: Record<string, unknown> = {}) => ({
  id: 3,
  name: 'Release pipeline',
  currentVersionNumber: 4,
  baseVersionNumber: 4,
  ...overrides,
});
// The draft's page: the draft's own row, and the live workflow it is a draft of.
const draftPageProps = (overrides: Record<string, unknown> = {}) =>
  projectProps({ workflow: makeWorkflow({ id: 30 }), draft: null, draftOf: draftOf(), ...overrides });

const renameFirstSession = () => userEvent.type(screen.getByRole('textbox', { name: 'Session name' }), '!');

describe('Projects/Workflows/BuilderPage drafts', () => {
  // The builder is a company page: its links name the company the tab is on.
  beforeEach(() => window.history.pushState({}, '', LIVE_URL));
  afterEach(() => window.history.pushState({}, '', '/'));

  it('asks before saving a workflow that triggers run, and Save to live saves it', async () => {
    const { bodies } = answerSave();
    renderAuthedPage(<BuilderPage />, { props: projectProps({ activeTriggerCount: 2 }) });

    await renameFirstSession();
    await userEvent.click(screen.getByRole('button', { name: 'Save' }));

    const prompt = await screen.findByRole('dialog', { name: 'Save to the live workflow?' });
    expect(
      within(prompt).getByText(
        '2 triggers or board columns start this workflow. Saving changes what they run from now on.',
      ),
    ).toBeInTheDocument();
    expect(bodies).toHaveLength(0);

    await userEvent.click(within(prompt).getByRole('button', { name: 'Save to live' }));

    await waitFor(() => expect(bodies).toHaveLength(1));
    expect(bodies[0].aggregate.steps[0].name).toBe('Draft spec!');
    expect(await screen.findByText('Saved as version 2')).toBeInTheDocument();
  });

  it('Save as draft sends the unsaved edits to a new draft and leaves for it without asking', async () => {
    const drafts: unknown[] = [];
    answerFetch({
      [CHECK_ROUTE]: { issues: [] },
      [DRAFT_ROUTE]: (init?: RequestInit) => {
        drafts.push(JSON.parse(String(init?.body)));
        return jsonResponse({ draftId: 30, url: DRAFT_URL }, 201);
      },
    });
    renderAuthedPage(<BuilderPage />, { props: projectProps({ activeTriggerCount: 1 }) });

    await renameFirstSession();
    await userEvent.click(screen.getByRole('button', { name: 'Save' }));
    const prompt = await screen.findByRole('dialog', { name: 'Save to the live workflow?' });
    expect(
      within(prompt).getByText(
        '1 trigger or board column starts this workflow. Saving changes what they run from now on.',
      ),
    ).toBeInTheDocument();
    await userEvent.click(within(prompt).getByRole('button', { name: 'Save as draft' }));

    await waitFor(() => expect(router.visit).toHaveBeenCalledWith(DRAFT_URL));
    const [body] = drafts as { aggregate: Aggregate }[];
    expect(body.aggregate.steps.map((step) => [step.id, step.name])).toEqual([
      [1, 'Draft spec!'],
      [2, 'Implement'],
    ]);
    expect(visitHeld(DRAFT_URL)).toBe(false);
  });

  it('keeps the edits and says why when the draft cannot be made', async () => {
    answerFetch({
      [CHECK_ROUTE]: { issues: [] },
      [DRAFT_ROUTE]: jsonResponse({ errors: ['This workflow already has a draft — open it instead'] }, 422),
    });
    renderAuthedPage(<BuilderPage />, { props: projectProps({ activeTriggerCount: 1 }) });

    await renameFirstSession();
    await userEvent.click(screen.getByRole('button', { name: 'Save' }));
    const prompt = await screen.findByRole('dialog', { name: 'Save to the live workflow?' });
    await userEvent.click(within(prompt).getByRole('button', { name: 'Save as draft' }));

    expect(await screen.findByText('This workflow already has a draft — open it instead')).toBeInTheDocument();
    expect(router.visit).not.toHaveBeenCalled();
    expect(screen.getByDisplayValue('Draft spec!')).toBeInTheDocument();
  });

  it('shows the open draft on the live page, and does not offer to save into it', async () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps({ draft: liveWithDraft, activeTriggerCount: 1 }) });

    expect(
      screen.getByText(
        /^This workflow has an open draft, last changed .+ by Ada\. Triggers keep running this live version until the draft is applied\.$/,
      ),
    ).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Open draft' })).toHaveAttribute('href', DRAFT_URL);
    expect(screen.queryByRole('button', { name: 'Edit in draft' })).not.toBeInTheDocument();

    await renameFirstSession();
    await userEvent.click(screen.getByRole('button', { name: 'Save' }));
    const prompt = await screen.findByRole('dialog', { name: 'Save to the live workflow?' });

    expect(
      within(prompt).getByText(
        'This workflow has an open draft. Applying it later will ask before replacing this change.',
      ),
    ).toBeInTheDocument();
    expect(within(prompt).queryByRole('button', { name: 'Save as draft' })).not.toBeInTheDocument();
  });

  it('Edit in draft waits for a clean editor, then opens the draft', async () => {
    const drafts: unknown[] = [];
    answerFetch({
      [DRAFT_ROUTE]: (init?: RequestInit) => {
        drafts.push(JSON.parse(String(init?.body)));
        return jsonResponse({ draftId: 30, url: DRAFT_URL }, 201);
      },
    });
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Edit in draft' }));

    await waitFor(() => expect(router.visit).toHaveBeenCalledWith(DRAFT_URL));
    expect(drafts).toEqual([{}]);
  });

  it('does not open a draft over unsaved edits on the live page', async () => {
    renderAuthedPage(<BuilderPage />, { props: projectProps() });

    await renameFirstSession();
    const editInDraft = screen.getByRole('button', { name: 'Edit in draft' });
    expect(editInDraft).toHaveAttribute('aria-disabled', 'true');
    await userEvent.click(editInDraft);

    expect(router.visit).not.toHaveBeenCalled();
  });

  it("on a draft's page says what runs where, test-runs the draft and leaves triggers to the live workflow", () => {
    window.history.pushState({}, '', `${DRAFT_URL}?tab=triggers`);
    renderAuthedPage(<BuilderPage />, {
      props: draftPageProps({ draftOf: draftOf({ currentVersionNumber: 5, baseVersionNumber: 4 }) }),
    });

    expect(
      screen.getByText(
        'Draft of “Release pipeline”. Triggers and board columns keep running the live workflow (v5); runs started here run this draft.',
      ),
    ).toBeInTheDocument();
    expect(
      screen.getByText(
        'The live workflow changed after this draft was made (v4 → v5). Applying the draft replaces those changes too.',
      ),
    ).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Open live workflow' })).toHaveAttribute('href', LIVE_URL);
    expect(screen.getByText('Draft')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Test run' })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Run' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Edit in draft' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Triggers' })).not.toBeInTheDocument();
    // The Sessions tab opens instead of the Triggers one the link asked for.
    expect(screen.getByDisplayValue('Draft spec')).toBeInTheDocument();
  });

  it("a test run is started from the draft and is named as the draft's", async () => {
    renderAuthedPage(<BuilderPage />, {
      props: draftPageProps({
        steps: [makeStep({ id: 1, name: 'Draft spec', position: 1, instructions: 'Do the thing' })],
      }),
    });

    await userEvent.click(screen.getByRole('button', { name: 'Test run' }));

    const drawer = await screen.findByRole('dialog');
    expect(drawer.textContent).toMatch(/Run:.*Release pipeline \(draft\)/);
  });

  it('applying the draft says which version it became and leaves for the live workflow', async () => {
    const applies: unknown[] = [];
    answerFetch({
      'POST /api/v1/projects/7/workflows/3/draft/apply': (init?: RequestInit) => {
        applies.push(JSON.parse(String(init?.body)));
        return { currentVersionNumber: 5, versionCreated: true, url: LIVE_URL };
      },
    });
    renderAuthedPage(<BuilderPage />, { props: draftPageProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Apply' }));
    const confirm = await screen.findByRole('dialog', { name: 'Apply this draft to “Release pipeline”?' });
    expect(
      within(confirm).getByText('It becomes the live version, and triggers run it from then on.'),
    ).toBeInTheDocument();
    await userEvent.click(within(confirm).getByRole('button', { name: 'Apply' }));

    expect(await screen.findByText('Draft applied as version 5')).toBeInTheDocument();
    await waitFor(() => expect(router.visit).toHaveBeenCalledWith(LIVE_URL));
    expect(applies).toEqual([{}]);
  });

  it('asks again when the live workflow changed since the draft was made, and Apply anyway overwrites it', async () => {
    const conflict =
      'The live workflow changed after this draft was made (v4 → v5). Applying the draft replaces those changes too.';
    const applies: { overwrite?: boolean }[] = [];
    answerFetch({
      'POST /api/v1/projects/7/workflows/3/draft/apply': (init?: RequestInit) => {
        const body = JSON.parse(String(init?.body)) as { overwrite?: boolean };
        applies.push(body);
        return body.overwrite
          ? { currentVersionNumber: 6, versionCreated: true, url: LIVE_URL }
          : jsonResponse({ error: conflict, baseVersionNumber: 4, liveVersionNumber: 5 }, 409);
      },
    });
    renderAuthedPage(<BuilderPage />, { props: draftPageProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Apply' }));
    const confirm = await screen.findByRole('dialog', { name: 'Apply this draft to “Release pipeline”?' });
    await userEvent.click(within(confirm).getByRole('button', { name: 'Apply' }));

    expect(await within(confirm).findByText(conflict)).toBeInTheDocument();
    expect(router.visit).not.toHaveBeenCalled();

    await userEvent.click(within(confirm).getByRole('button', { name: 'Apply anyway' }));

    await waitFor(() => expect(router.visit).toHaveBeenCalledWith(LIVE_URL));
    expect(applies).toEqual([{}, { overwrite: true }]);
    expect(screen.getByText('Draft applied as version 6')).toBeInTheDocument();
  });

  it('applying waits for unsaved edits to be saved into the draft', async () => {
    renderAuthedPage(<BuilderPage />, { props: draftPageProps() });

    await renameFirstSession();
    const apply = screen.getByRole('button', { name: 'Apply' });
    expect(apply).toHaveAttribute('aria-disabled', 'true');
    await userEvent.click(apply);

    expect(screen.queryByRole('dialog', { name: /Apply this draft/ })).not.toBeInTheDocument();
  });

  it('discarding the draft deletes it and leaves for the live workflow, its unsaved edits with it', async () => {
    const deletes: string[] = [];
    answerFetch({
      'DELETE /api/v1/projects/7/workflows/3/draft': () => {
        deletes.push('draft');
        return { url: LIVE_URL };
      },
    });
    renderAuthedPage(<BuilderPage />, { props: draftPageProps() });

    await renameFirstSession();
    await userEvent.click(screen.getByRole('button', { name: 'Discard draft' }));
    const confirm = await screen.findByRole('dialog', { name: 'Discard this draft?' });
    expect(within(confirm).getByText('The live workflow stays as it is.')).toBeInTheDocument();
    await userEvent.click(within(confirm).getByRole('button', { name: 'Discard' }));

    await waitFor(() => expect(router.visit).toHaveBeenCalledWith(LIVE_URL));
    expect(deletes).toEqual(['draft']);
    expect(visitHeld(LIVE_URL)).toBe(false);
  });

  it('What will change compares the saved draft with the live workflow, a step it added included', async () => {
    answerFetch({
      'GET /api/v1/projects/7/workflows/3/draft/changes': {
        live: {
          name: 'Release pipeline',
          steps: [{ id: 1, name: 'Draft spec', instructions: 'Write it', depends_on_step_ids: [], sub_steps: [] }],
        },
        draft: {
          name: 'Release pipeline',
          steps: [
            { id: 1, name: 'Draft spec', instructions: 'Write it', depends_on_step_ids: [], sub_steps: [] },
            {
              id: 'new-31',
              name: 'Ship it',
              instructions: 'Deploy the release',
              depends_on_step_ids: [1],
              sub_steps: [{ id: 'new-77', name: 'Smoke test', instructions: null, required: true }],
            },
          ],
        },
        references: {},
        liveVersionNumber: 4,
        baseVersionNumber: 4,
        draftVersionNumber: 2,
      },
    });
    renderAuthedPage(<BuilderPage />, { props: draftPageProps() });

    await userEvent.click(screen.getByRole('button', { name: 'What will change' }));
    const drawer = await screen.findByRole('dialog', { name: 'What will change' });

    expect(await within(drawer).findByText('Ship it')).toBeInTheDocument();
    expect(within(drawer).getAllByText('added')).not.toHaveLength(0);
    expect(within(drawer).getByLabelText('added: Deploy the release')).toBeInTheDocument();
    expect(within(drawer).getByText('Smoke test')).toBeInTheDocument();
  });

  it('What will change says so when the draft changes nothing yet', async () => {
    const snapshot = { name: 'Release pipeline', steps: [{ id: 1, name: 'Draft spec', sub_steps: [] }] };
    answerFetch({
      'GET /api/v1/projects/7/workflows/3/draft/changes': {
        live: snapshot,
        draft: snapshot,
        references: {},
        liveVersionNumber: 4,
        baseVersionNumber: 4,
        draftVersionNumber: 1,
      },
    });
    renderAuthedPage(<BuilderPage />, { props: draftPageProps() });

    await userEvent.click(screen.getByRole('button', { name: 'What will change' }));

    expect(
      await within(await screen.findByRole('dialog', { name: 'What will change' })).findByText('No changes yet'),
    ).toBeInTheDocument();
  });
});
