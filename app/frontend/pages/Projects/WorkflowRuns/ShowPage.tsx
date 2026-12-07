import { Head, Link, router, usePage } from '@inertiajs/react';
import { Alert, Anchor, Button, Group, Loader, Modal, Stack, Text, Textarea, TextInput } from '@mantine/core';
import {
  IconAlertTriangle,
  IconDownload,
  IconEyeOff,
  IconFile,
  IconPlayerStop,
  IconUpload,
  IconWorld,
  IconWorldOff,
} from '@tabler/icons-react';
import { formatDistanceToNow } from 'date-fns';
import { useCallback, useMemo, useState } from 'react';

import type StepRun from 'types/generated/StepRun';
import type WorkflowRun from 'types/generated/WorkflowRun';
import type WorkflowRunAsset from 'types/generated/WorkflowRunAsset';

import { apiMutate } from 'shared/lib/apiFetch';
import { formatCapCents } from 'shared/lib/budgetCap';
import { useCanWrite } from 'shared/lib/hooks/useCanWrite';
import { useElapsedTimer } from 'shared/lib/hooks/useElapsedTimer';
import { useFeatureFlag } from 'shared/lib/hooks/useFeatureFlag';
import { useInertiaCableStream } from 'shared/lib/hooks/useInertiaCableStream';
import { runOwnerLabel } from 'shared/lib/runOwner';
import { costColor, formatCost, formatDuration, formatFileSize, formatTokens } from 'shared/lib/sessionFormat';
import { restoreDaysLeft, restoreSession } from 'shared/lib/sessionRestore';
import { AiGeneratedBadge } from 'shared/resources/assets/AiGeneratedBadge';
import { AssetImagePreview } from 'shared/resources/assets/AssetImagePreview';
import { RunsOnBadge } from 'shared/resources/runners/runnerChoice';
import { useRunsOnMeta } from 'shared/resources/runners/useRunsOnMeta';
import {
  companyProjectPath,
  companyProjectTaskPath,
  editOutputCompanyProjectWorkflowRunPath,
  reviseStepCompanyProjectWorkflowRunPath,
  approveItemsCompanyProjectWorkflowRunPath,
  exportAllApiV1ProjectWorkflowRunWorkflowRunAssetsPath,
  exportApiV1ProjectWorkflowRunWorkflowRunAssetPath,
  finishApiV1TerminalSessionPath,
  suspendApiV1TerminalSessionPath,
  shareApiV1ProjectWorkflowRunWorkflowRunAssetPath,
} from 'shared/routes';
import { ResendConfirmModal } from 'shared/ui/ResendConfirmModal';
import {
  agentLabel,
  ConsoleFrame,
  DetailHeader,
  LiveTerminal,
  SessionCard,
  TabBar,
  type SessionCardData,
} from 'shared/ui/sessions';

import { persistentProjectLayoutNoPadding, setPageLayout } from '../ProjectLayout';

import { ActionStepPanel } from './ActionStepPanel';
import type { ApprovalReview } from './ApprovalReviewSection';
import { ChildRunBreadcrumb } from './ChildRunBreadcrumb';
import { ApprovalPanel, type EditableAsset } from './ControlStepPanels';
import { RunCanvas, type RunCanvasProps } from './RunCanvas';
import { RunWorkflowPanel } from './RunWorkflowPanel';
import classes from './ShowPage.module.css';
import { SkippedSessions } from './SkippedSessions';
import { waitLabel } from './waitLabel';

// ── Types ──────────────────────────────────────────

interface Props {
  project: { id: number; name: string };
  run: WorkflowRun;
  assets: WorkflowRunAsset[];
  editableAssets?: EditableAsset[];
  /** By For each step run id; sent only on a full load or when a reload asks for it. */
  approvalReviews?: Record<number, ApprovalReview[]>;
  cableStream: string;
  /** Deferred: the run's workflow as it is now, for the Canvas tab. */
  canvas?: RunCanvasProps;
}

const ACTIVE_STATES = new Set(['pending', 'queued', 'running', 'paused', 'waiting_input']);

const RUN_STATE_LABELS: Record<string, string> = {
  completed: 'Completed',
  queued: 'Queued',
  running: 'Running',
  paused: 'Paused',
  failed: 'Failed',
  cancelled: 'Cancelled',
  pending: 'Pending',
};

function stepTitle(stepRun: StepRun, index: number) {
  return stepRun.stepName ?? `Step ${stepRun.stepPosition ?? index + 1}`;
}

// A run-cap stop marks a step that has no cap of its own, so "stopped" does not depend on the step's cap.
function toBudget(stepRun: StepRun): SessionCardData['budget'] {
  const stopped = stepRun.state === 'failed' && stepRun.errorCategory === 'budget_exceeded';
  if (stepRun.budgetCents === null && !stopped) return undefined;
  return {
    capCents: stepRun.budgetCents,
    spentCents: stepRun.budgetSpentCents ?? 0,
    stopped,
  };
}

/** A draft numbers its versions on its own, so its v2 is not the live workflow's v2. */
function versionLabel(number: number, draftTest: boolean) {
  return draftTest ? `draft v${number}` : `v${number}`;
}

/** Sessions inside a run are numbered; their checklist items are the steps. */
function toCardData(stepRun: StepRun, index: number, draftTest: boolean): SessionCardData {
  const revisionSuffix = stepRun.revisionOfStepRunId === null ? '' : ' · Revision';
  return {
    id: stepRun.id,
    ordinal:
      stepRun.workflowVersionNumber === null
        ? `Session ${index + 1}${revisionSuffix}`
        : `Session ${index + 1} · ${versionLabel(stepRun.workflowVersionNumber, draftTest)}${revisionSuffix}`,
    title: stepTitle(stepRun, index),
    state: stepRun.terminalSessionState === 'queued' ? 'queued' : stepRun.state,
    terminalSessionId: stepRun.terminalSessionId,
    agentType: stepRun.agentType ?? null,
    totalTokens: stepRun.totalTokens,
    costCents: stepRun.costCents,
    startedAt: stepRun.executionStartedAt,
    completedAt: stepRun.completedAt,
    excerpt: stepRun.stepNote ?? stepRun.initialPrompt ?? null,
    prompt: stepRun.initialPrompt ?? null,
    note: stepRun.stepNote,
    errorMessage: stepRun.errorMessage,
    skipReason: stepRun.skipReason,
    budget: toBudget(stepRun),
    steps: stepRun.subStepRuns.map((ss) => ({
      id: ss.id,
      label: ss.subStepName ?? `Step #${ss.id}`,
      state: ss.state ?? 'pending',
    })),
  };
}

type SessionListEntry =
  { kind: 'card'; step: StepRun; index: number } | { kind: 'skipped'; steps: { step: StepRun; index: number }[] };

// A step skipped before it opened a session has nothing to show but its reason.
function groupSkippedSessions(steps: StepRun[]): SessionListEntry[] {
  const entries: SessionListEntry[] = [];
  steps.forEach((step, index) => {
    if (step.state !== 'skipped' || step.terminalSessionId !== null) {
      entries.push({ kind: 'card', step, index });
      return;
    }
    const last = entries[entries.length - 1];
    if (last?.kind === 'skipped') last.steps.push({ step, index });
    else entries.push({ kind: 'skipped', steps: [{ step, index }] });
  });
  return entries;
}

// The step stays running until the workflow advances past it, so its console
// outlives the session it shows.
const ENDING_SESSION_STATES = new Set(['finishing', 'finished', 'failed', 'cancelled']);

function isSessionEnding(step: StepRun) {
  return step.terminalSessionState !== undefined && ENDING_SESSION_STATES.has(step.terminalSessionState);
}

/** One live step's terminal; it shows its own "connecting…" state, so several load independently. */
function StepConsole({ step, label, ownerName }: { step: StepRun; label: string; ownerName: string | null }) {
  return (
    <ConsoleFrame className={classes.console} label={label} live>
      {step.websocketUrl ? (
        <LiveTerminal url={step.websocketUrl} uploadUrl={step.uploadUrl} />
      ) : step.liveViewPrivate ? (
        <div className={classes.terminalPlaceholder}>
          <IconEyeOff size={28} />
          <Text size="sm" fw={500}>
            Live view is private
          </Text>
          <Text size="sm" c="dimmed" ta="center" maw={360}>
            {ownerName ?? 'The owner of this session'} doesn&apos;t show running sessions to project members. They can
            turn on &ldquo;Show my active sessions&rdquo; in their profile.
          </Text>
        </div>
      ) : (
        <div className={classes.terminalPlaceholder}>
          <Loader size="md" />
          <Text size="sm" c="dimmed">
            {isSessionEnding(step) ? 'Session finishing…' : 'Session starting…'}
          </Text>
        </div>
      )}
    </ConsoleFrame>
  );
}

const SKIP_LABELS: Record<StepRun['stepKind'], string> = {
  agent: 'Skip session',
  wait: 'Skip wait',
  approval: 'Skip step',
  action: 'Skip action',
  run_workflow: 'Skip workflow',
};

const WorkflowRunShowPage = () => {
  const {
    project,
    run,
    assets,
    editableAssets = [],
    approvalReviews = {},
    cableStream,
    canvas,
  } = usePage<{ props: Props }>().props as unknown as Props;

  const isActive = ACTIVE_STATES.has(run.state);
  const isTerminal = run.state === 'completed' || run.state === 'failed' || run.state === 'cancelled';
  // Steering a run — cancel it, approve / retry / skip a step — belongs to
  // whoever started it, plus company admins (WorkflowRunsPolicy). Everyone else
  // still watches the whole run; they get told whose it is instead of buttons
  // that would bounce them straight back with a flash.
  const canControl = run.controllableByViewer;
  const notYoursNote = `Started by ${run.userName ?? 'someone else'} — only they or a company admin can control this run.`;
  const now = useElapsedTimer(isActive);
  const canWrite = useCanWrite();
  const runsOnMeta = useRunsOnMeta(run.runner, run.runnerId, project.id);

  const canvasEnabled = useFeatureFlag('automationsCanvas');
  const [tab, setTab] = useState<'sessions' | 'assets' | 'canvas'>('sessions');
  const [skipStepId, setSkipStepId] = useState<number | null>(null);
  const [skipReason, setSkipReason] = useState('');
  const [retryStepId, setRetryStepId] = useState<number | null>(null);
  const [actionLoading, setActionLoading] = useState(false);
  const [promoteOpen, setPromoteOpen] = useState<{ assetId: number | null; name: string } | null>(null);
  const [promoteFolder, setPromoteFolder] = useState('');
  const [promoteLoading, setPromoteLoading] = useState(false);

  // approvalReviews is left out of a reload unless asked for, so a run with a For each asks for it each time or the
  // list of approvals to review would go stale (or never appear) while the run changes.
  const runProps = useMemo(
    () => (run.stepRuns.some((s) => s.loopSummary) ? ['run', 'approvalReviews'] : ['run']),
    [run.stepRuns],
  );

  useInertiaCableStream(cableStream, { only: [...runProps, 'assets'], enabled: !isTerminal });

  const basePath = companyProjectPath(project.id);
  const workflowName = run.workflowName ?? 'Workflow run';
  const runPath = `${basePath}/workflow_runs/${run.id}`;

  const sortedSteps = useMemo(
    () => [...run.stepRuns].sort((a, b) => (a.stepPosition ?? 0) - (b.stepPosition ?? 0)),
    [run.stepRuns],
  );

  // A DAG run can have several steps producing output or waiting on approval
  // at once — every one of them gets its own console and action bar, not just
  // whichever the old single-"current step" model happened to pick.
  const liveSteps = useMemo(
    () => sortedSteps.filter((s) => s.stepKind === 'agent' && (s.state === 'running' || s.state === 'waiting_input')),
    [sortedSteps],
  );
  const pendingApprovals = sortedSteps.filter((s) => s.stepKind === 'approval' && s.state === 'waiting_input');
  const runningActions = sortedSteps.filter((s) => s.stepKind === 'action' && s.state === 'running');
  const runningWaits = sortedSteps.filter((s) => s.stepKind === 'wait' && s.state === 'running');
  const skipKind = sortedSteps.find((s) => s.id === skipStepId)?.stepKind ?? 'agent';
  const skipLabel = SKIP_LABELS[skipKind];

  const failedSteps = useMemo(() => sortedSteps.filter((s) => s.state === 'failed'), [sortedSteps]);
  // The run waits on a suspended step until someone restores its session, or skips it.
  const suspendedSteps = useMemo(() => sortedSteps.filter((s) => s.state === 'suspended'), [sortedSteps]);
  const failedStep = failedSteps[0] ?? null;
  const skippedCount = sortedSteps.filter((s) => s.state === 'skipped').length;

  const post = useCallback((path: string, data: Parameters<typeof router.post>[1] = {}) => {
    setActionLoading(true);
    router.post(path, data, { preserveScroll: true, onFinish: () => setActionLoading(false) });
  }, []);

  // Only a failed run's retry starts a new run that re-sends every action; any
  // other retry re-runs just that step inside the open execution.
  const resentBy = useCallback(
    (stepRunId: number) => {
      if (run.state === 'failed') return run.resendableActions;
      const stepId = run.stepRuns.find((stepRun) => stepRun.id === stepRunId)?.stepId;
      return run.resendableActions.filter((action) => action.stepId === stepId);
    },
    [run.state, run.resendableActions, run.stepRuns],
  );

  const requestRetry = useCallback(
    (stepRunId: number) => {
      if (resentBy(stepRunId).length > 0) setRetryStepId(stepRunId);
      else post(`${runPath}/retry_step`, { step_run_id: stepRunId });
    },
    [resentBy, post, runPath],
  );

  const handleFinishSession = useCallback(
    async (sessionId: number) => {
      setActionLoading(true);
      try {
        if (await apiMutate(finishApiV1TerminalSessionPath(sessionId), { method: 'POST' }))
          router.reload({ only: runProps });
      } finally {
        setActionLoading(false);
      }
    },
    [runProps],
  );

  const handleSuspendSession = useCallback(
    async (sessionId: number) => {
      setActionLoading(true);
      try {
        const suspended = await apiMutate(
          suspendApiV1TerminalSessionPath(sessionId),
          { method: 'POST' },
          'The session could not be suspended',
        );
        if (suspended) router.reload({ only: runProps });
      } finally {
        setActionLoading(false);
      }
    },
    [runProps],
  );

  const handleRestoreStep = useCallback(
    async (sessionId: number) => {
      setActionLoading(true);
      if (!(await restoreSession(sessionId, () => runPath))) setActionLoading(false);
    },
    [runPath],
  );

  const handlePromote = useCallback(async () => {
    if (!promoteOpen) return;
    setPromoteLoading(true);
    try {
      const url = promoteOpen.assetId
        ? exportApiV1ProjectWorkflowRunWorkflowRunAssetPath(project.id, run.id, promoteOpen.assetId)
        : exportAllApiV1ProjectWorkflowRunWorkflowRunAssetsPath(project.id, run.id);
      const exported = await apiMutate(url, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ folder: promoteFolder || null }),
      });
      if (exported) router.reload({ only: ['assets'] });
    } finally {
      setPromoteLoading(false);
      setPromoteOpen(null);
      setPromoteFolder('');
    }
  }, [project.id, run.id, promoteOpen, promoteFolder]);

  const handleUnshare = useCallback(
    async (assetId: number) => {
      const unshared = await apiMutate(shareApiV1ProjectWorkflowRunWorkflowRunAssetPath(project.id, run.id, assetId), {
        method: 'DELETE',
      });
      if (unshared) router.reload({ only: ['assets'] });
    },
    [project.id, run.id],
  );

  const stepIsInteractive = useCallback(
    (step: StepRun) => run.mode === 'interactive' || (run.mode === 'mixed' && !step.allowNonInteractive),
    [run.mode],
  );
  const canFinishSession = useCallback(
    (step: StepRun) => step.state === 'running' && !!step.terminalSessionId && stepIsInteractive(step),
    [stepIsInteractive],
  );

  // Failed runs swap "Started" for where they stopped — the one fact you open a
  // failed run to learn.
  const stats = [
    {
      label: 'Sessions',
      value: `${run.stepsCompleted}/${run.stepsTotal}${skippedCount > 0 ? ` · ${skippedCount} skipped` : ''}`,
    },
    { label: 'Duration', value: formatDuration(run.executionStartedAt, run.completedAt, run.state, now) },
    { label: 'Cost', value: formatCost(run.costCents), color: costColor(run.costCents) },
    ...(run.budgetCents !== null
      ? [
          {
            label: 'Run spend',
            value: `${formatCapCents(run.budgetSpentCents ?? 0)} of ${formatCapCents(run.budgetCents)} run budget`,
          },
        ]
      : []),
    ...(run.workflowVersionNumbers.length > 0
      ? [
          {
            label: run.draftTest ? 'Draft version' : 'Workflow version',
            value: run.workflowVersionNumbers.map((n) => versionLabel(n, run.draftTest)).join(' → '),
          },
        ]
      : []),
    run.state === 'failed' && failedStep
      ? {
          label: 'Failed at',
          value:
            failedSteps.length > 1
              ? `${failedSteps.length} sessions`
              : `${failedStep.stepName ?? `Session ${failedStep.stepPosition}`}`,
          sans: true,
        }
      : {
          label: 'Started',
          value: formatDistanceToNow(new Date(run.startedAt ?? run.createdAt), { addSuffix: true }),
          sans: true,
        },
  ];

  const liveStepIds = useMemo(() => new Set(liveSteps.map((s) => s.id)), [liveSteps]);

  // Every step runs on the run's runner (DESIGN.md §3.3): there is no step-level runner.
  const sessionCards = groupSkippedSessions(sortedSteps).map((entry) =>
    entry.kind === 'skipped' ? (
      <SkippedSessions
        key={`skipped-${entry.steps[0].step.id}`}
        sessions={entry.steps.map(({ step, index }) => ({
          id: step.id,
          number: index + 1,
          title: stepTitle(step, index),
          reason: step.skipReason,
        }))}
      />
    ) : entry.step.stepKind === 'action' ? (
      <ActionStepPanel key={entry.step.id} step={entry.step} assets={assets} />
    ) : entry.step.stepKind === 'run_workflow' ? (
      <RunWorkflowPanel
        key={entry.step.id}
        step={entry.step}
        basePath={basePath}
        reviews={approvalReviews[entry.step.id]}
        approveItemsPath={approveItemsCompanyProjectWorkflowRunPath(project.id, run.id)}
      />
    ) : (
      <SessionCard
        key={entry.step.id}
        runsOn={<RunsOnBadge runner={run.runner} runnerId={run.runnerId} projectId={project.id} />}
        data={toCardData(entry.step, entry.index, run.draftTest)}
        live={isActive && liveStepIds.has(entry.step.id)}
        defaultOpen={isActive ? liveStepIds.has(entry.step.id) : isTerminal || entry.step.state === 'failed'}
        sessionHref={entry.step.terminalSessionId ? `${basePath}/sessions/${entry.step.terminalSessionId}` : null}
        earlierSessions={entry.step.sessionIds
          .filter((id) => id !== entry.step.terminalSessionId)
          .reverse()
          .map((id) => ({ id, href: `${basePath}/sessions/${id}` }))}
      />
    ),
  );

  const renderConsoles = () => {
    if (liveSteps.length === 0) return null;

    return (
      <div className={classes.consoleStack} data-tour="run-console">
        {liveSteps.map((step) => (
          <StepConsole
            key={step.id}
            step={step}
            label={`Session ${sortedSteps.indexOf(step) + 1} · ${step.stepName ?? 'Step'}`}
            ownerName={run.userName ?? null}
          />
        ))}
      </div>
    );
  };

  const renderAssets = () => {
    if (assets.length === 0) {
      return <div className={classes.empty}>No assets yet — they&apos;ll appear here as sessions produce them.</div>;
    }

    return (
      <>
        <div className={classes.paneHead}>
          <span className={classes.paneCount}>
            {assets.length} {assets.length === 1 ? 'file' : 'files'}
          </span>
          <Button
            size="xs"
            variant="light"
            leftSection={<IconUpload size={14} />}
            onClick={() => setPromoteOpen({ assetId: null, name: 'All artifacts' })}
          >
            Promote all to project
          </Button>
        </div>
        {assets.map((asset) => (
          <div className={classes.assetRow} key={asset.id}>
            <IconFile size={17} color="var(--app-text-tertiary)" />
            <div className={classes.assetMeta}>
              <div className={classes.assetName}>
                {asset.name} <AiGeneratedBadge provenance={asset.provenance} />
              </div>
              <AssetImagePreview asset={asset} />
              <div className={classes.assetSub}>
                {asset.contentType ?? 'unknown type'}
                {asset.fileSize ? ` · ${formatFileSize(asset.fileSize)}` : ''}
                {asset.stepName ? ` · ${asset.stepName}` : ''}
              </div>
            </div>
            <div className={classes.assetActions}>
              {asset.shareUrl && (
                <Button
                  size="xs"
                  variant="default"
                  component="a"
                  href={asset.shareUrl}
                  target="_blank"
                  rel="noreferrer"
                  leftSection={<IconWorld size={12} />}
                >
                  Public link
                </Button>
              )}
              {asset.shareUrl && canWrite && (
                <Button
                  size="xs"
                  variant="default"
                  leftSection={<IconWorldOff size={12} />}
                  onClick={() => void handleUnshare(asset.id)}
                >
                  Stop sharing
                </Button>
              )}
              {asset.downloadUrl && (
                <Button
                  size="xs"
                  variant="default"
                  component="a"
                  href={asset.downloadUrl}
                  target="_blank"
                  leftSection={<IconDownload size={12} />}
                >
                  Download
                </Button>
              )}
              <Button
                size="xs"
                variant="default"
                onClick={() => setPromoteOpen({ assetId: asset.id, name: asset.name })}
              >
                Promote
              </Button>
            </div>
          </div>
        ))}
      </>
    );
  };

  return (
    <>
      <Head title={`Run #${run.id} — ${project.name}`} />
      <div className={tab === 'canvas' ? `${classes.root} ${classes.rootFill}` : classes.root}>
        {run.parent && <ChildRunBreadcrumb parent={run.parent} basePath={basePath} />}
        <DetailHeader
          crumbs={[
            { label: 'Sessions & Runs', href: `${basePath}/sessions` },
            { label: `${workflowName} · Run #${run.id}` },
          ]}
          title={workflowName}
          state={run.state}
          statusLabel={RUN_STATE_LABELS[run.state]}
          identifier={`Run #${run.id}`}
          description={run.workflowDescription}
          agentType={run.agentType}
          userName={runOwnerLabel(run.teamName, run.userName)}
          mode={run.mode}
          extraMeta={[
            ...taskMeta(run.task, project.id),
            ...draftTestMeta(run.draftTest),
            ...chatOriginMeta(run.chatOrigin),
            ...runsOnMeta,
          ]}
          stats={stats}
          formatTokenValue={formatTokens}
          actions={
            !isTerminal &&
            (canControl ? (
              <Button
                variant="default"
                leftSection={<IconPlayerStop size={14} />}
                loading={actionLoading}
                onClick={() => post(`${runPath}/cancel`)}
              >
                Cancel run
              </Button>
            ) : (
              <Text size="xs" c="dimmed" maw={280}>
                {notYoursNote}
              </Text>
            ))
          }
          tabs={
            <TabBar
              inline
              aria-label="Run detail"
              value={tab}
              onChange={setTab}
              tabs={[
                { value: 'sessions', label: 'Sessions', count: run.stepsTotal },
                { value: 'assets', label: 'Assets', count: assets.length, dataTour: 'run-assets-tab' },
                ...(canvasEnabled ? [{ value: 'canvas' as const, label: 'Canvas' }] : []),
              ]}
            />
          }
        />

        {run.workflowVersionNumbers.length > 1 && (
          <Alert
            icon={<IconAlertTriangle size={16} />}
            color="yellow"
            title={`The ${run.draftTest ? 'draft' : 'workflow'} was saved while this run was in progress`}
            radius={0}
          >
            <Text size="sm">
              Its sessions launched with different versions (
              {run.workflowVersionNumbers.map((n) => versionLabel(n, run.draftTest)).join(' → ')}): each session ran the
              version saved when it started. Each session card names its version.
            </Text>
          </Alert>
        )}

        {run.authPause && (
          <Alert
            icon={<IconAlertTriangle size={16} />}
            color="yellow"
            title={`Paused: the ${agentLabel(run.authPause.agentType)} login needs renewing`}
            radius={0}
          >
            <Stack gap="xs">
              <Text size="sm">
                A step stopped because its agent&apos;s login was refused. Its session and its work are kept. Sign in
                again and the step continues where it stopped.
              </Text>
              <Group gap="xs">
                <Anchor size="xs" href={`/profile?authenticate=${encodeURIComponent(run.authPause.agentType)}`}>
                  Sign in again
                </Anchor>
              </Group>
            </Stack>
          </Alert>
        )}

        {run.state === 'failed' && run.failureReason === 'budget_exceeded' && (
          <Alert icon={<IconAlertTriangle size={16} />} color="red" title="Run stopped: budget cap reached" radius={0}>
            <Stack gap="xs">
              {run.budgetCents !== null && (
                <Text size="sm">
                  This run spent {formatCapCents(run.budgetSpentCents ?? 0)} of its {formatCapCents(run.budgetCents)}{' '}
                  cap.
                </Text>
              )}
              <Text size="sm">
                Raise the cap in the workflow and run it again. Retry on a finished run starts a new run with fresh
                spend; retrying a step in place keeps what its earlier attempts spent, and that still counts against its
                cap.
              </Text>
            </Stack>
          </Alert>
        )}

        {run.failureReason === 'quota_exceeded' && (
          <Alert
            icon={<IconAlertTriangle size={16} />}
            color="orange"
            title="Workflow stopped: account ran out of credits"
            radius={0}
          >
            <Stack gap="xs">
              <Text size="sm">
                <strong>{run.failedAccountName ?? 'A connected account'}</strong> hit its quota limit. Top up the
                account and re-run, or switch to a different connected account.
              </Text>
              <Group gap="xs">
                <Button
                  size="xs"
                  variant="light"
                  color="orange"
                  loading={actionLoading}
                  onClick={() =>
                    post(`${basePath}/workflow_runs`, {
                      workflowRun: { workflowId: run.workflowId, mode: run.mode },
                    })
                  }
                >
                  Re-run workflow
                </Button>
                <Anchor size="xs" href="/profile">
                  Manage accounts
                </Anchor>
              </Group>
            </Stack>
          </Alert>
        )}

        <div
          className={
            tab === 'canvas'
              ? classes.canvasBody
              : isActive && tab === 'sessions'
                ? `${classes.body} ${classes.bodyWide}`
                : classes.body
          }
          role="tabpanel"
        >
          {tab === 'canvas' ? (
            <RunCanvas projectId={project.id} run={run} assets={assets} canvas={canvas} live={!isTerminal} />
          ) : tab === 'assets' ? (
            renderAssets()
          ) : sortedSteps.length === 0 ? (
            <div className={classes.empty}>This run has no sessions yet.</div>
          ) : (
            <>
              {/* Every step that needs a human decision gets its own bar — a
                  parallel run can have more than one waiting at once. */}
              {isActive &&
                pendingApprovals.map((step) => (
                  <ApprovalPanel
                    key={step.id}
                    step={step}
                    now={now}
                    canControl={step.canDecide}
                    notYoursNote={notYoursNote}
                    loading={actionLoading}
                    onDecide={(decision, note) => post(`${runPath}/${decision}_step`, { step_run_id: step.id, note })}
                    editableAssets={editableAssets.filter((asset) => asset.stepRunId === step.id)}
                    revisionsUsed={
                      sortedSteps.filter((s) => s.stepId === step.stepId && s.decision === 'revised').length
                    }
                    onRevise={(instruction, handlers) =>
                      router.post(
                        reviseStepCompanyProjectWorkflowRunPath(project.id, run.id),
                        { step_run_id: step.id, instruction },
                        { preserveScroll: true, ...handlers },
                      )
                    }
                    onSaveEdit={(assetId, content, handlers) =>
                      router.post(
                        editOutputCompanyProjectWorkflowRunPath(project.id, run.id),
                        { step_run_id: step.id, asset_id: assetId, content },
                        { preserveScroll: true, ...handlers },
                      )
                    }
                  />
                ))}

              {isActive &&
                runningActions.map((step) => (
                  <div className={classes.actionBar} key={step.id}>
                    <span className={classes.actionBarText}>{step.stepName ?? 'This action'}</span>
                    <span className={classes.actionBarText}>Running…</span>
                    {canControl && (
                      <Button variant="subtle" color="gray" onClick={() => setSkipStepId(step.id)}>
                        Skip
                      </Button>
                    )}
                  </div>
                ))}

              {isActive &&
                runningWaits.map((step) => (
                  <div className={classes.actionBar} key={step.id}>
                    <span className={classes.actionBarText}>{step.stepName ?? 'This step'}</span>
                    <span className={classes.actionBarText}>{waitLabel(step) ?? 'Waiting'}</span>
                    {canControl && (
                      <Button variant="subtle" color="gray" onClick={() => setSkipStepId(step.id)}>
                        Skip
                      </Button>
                    )}
                  </div>
                ))}

              {isActive &&
                liveSteps
                  .filter((step) => step.state === 'waiting_input' || canFinishSession(step))
                  .map((step) => (
                    <div className={classes.actionBar} key={step.id}>
                      <span className={classes.actionBarText}>
                        {step.state === 'waiting_input'
                          ? `"${step.stepName ?? 'This session'}" is waiting for your approval.`
                          : `"${step.stepName ?? 'This session'}" is running interactively.`}
                      </span>
                      {!canControl && <span className={classes.actionBarText}>{notYoursNote}</span>}
                      {canControl && step.state === 'waiting_input' && (
                        <>
                          <Button
                            loading={actionLoading}
                            onClick={() => post(`${runPath}/approve_step`, { step_run_id: step.id })}
                          >
                            Approve &amp; continue
                          </Button>
                          <Button variant="subtle" color="gray" onClick={() => setSkipStepId(step.id)}>
                            Skip
                          </Button>
                          <Button
                            variant="subtle"
                            color="gray"
                            loading={actionLoading}
                            onClick={() => requestRetry(step.id)}
                          >
                            Retry
                          </Button>
                        </>
                      )}
                      {step.suspendable && step.state !== 'waiting_input' && (
                        <Button
                          variant="default"
                          loading={actionLoading}
                          onClick={() => handleSuspendSession(step.terminalSessionId!)}
                        >
                          Suspend
                        </Button>
                      )}
                      {canControl && canFinishSession(step) && step.state !== 'waiting_input' && (
                        <Button loading={actionLoading} onClick={() => handleFinishSession(step.terminalSessionId!)}>
                          Finish session
                        </Button>
                      )}
                    </div>
                  ))}

              {isActive &&
                suspendedSteps.map((step) => {
                  const days = restoreDaysLeft(step.restoreExpiresAt);
                  return (
                    <div className={classes.actionBar} key={step.id}>
                      <span className={classes.actionBarText}>
                        &quot;{step.stepName ?? 'This session'}&quot; is suspended
                        {days === null ? '' : ` · ${days} ${days === 1 ? 'day' : 'days'} left to restore`}. The run
                        continues once it is restored and finished.
                      </span>
                      {step.restorable && (
                        <Button loading={actionLoading} onClick={() => handleRestoreStep(step.terminalSessionId!)}>
                          Restore
                        </Button>
                      )}
                      {canControl && (
                        <Button variant="subtle" color="gray" onClick={() => setSkipStepId(step.id)}>
                          Skip
                        </Button>
                      )}
                      {!step.restorable && !canControl && <span className={classes.actionBarText}>{notYoursNote}</span>}
                    </div>
                  );
                })}

              {!isActive &&
                failedSteps.map((step) => (
                  <div className={classes.actionBar} key={step.id}>
                    <span className={classes.actionBarText}>&quot;{step.stepName ?? 'A session'}&quot; failed.</span>
                    {canControl ? (
                      <Button variant="default" loading={actionLoading} onClick={() => requestRetry(step.id)}>
                        Retry session
                      </Button>
                    ) : (
                      <span className={classes.actionBarText}>{notYoursNote}</span>
                    )}
                  </div>
                ))}

              {isActive && liveSteps.length > 0 ? (
                <div className={classes.split}>
                  <div className={classes.list} data-tour="run-sessions">
                    {sessionCards}
                  </div>
                  {renderConsoles()}
                </div>
              ) : (
                <div className={classes.list} data-tour="run-sessions">
                  {sessionCards}
                </div>
              )}
            </>
          )}
        </div>
      </div>

      <Modal opened={skipStepId != null} onClose={() => setSkipStepId(null)} title={skipLabel} centered size="sm">
        {skipKind === 'action' && (
          <Text size="sm" mb="sm">
            Skipping stops waiting for this action. A call or Wrapper it already started may still complete.
          </Text>
        )}
        <Textarea
          label="Reason (optional)"
          value={skipReason}
          onChange={(e) => setSkipReason(e.currentTarget.value)}
          autosize
          minRows={3}
          mb="md"
        />
        <Group justify="flex-end">
          <Button variant="default" onClick={() => setSkipStepId(null)}>
            Cancel
          </Button>
          <Button
            loading={actionLoading}
            onClick={() => {
              post(`${runPath}/skip_step`, { reason: skipReason || null, step_run_id: skipStepId });
              setSkipStepId(null);
              setSkipReason('');
            }}
          >
            {skipLabel}
          </Button>
        </Group>
      </Modal>

      <ResendConfirmModal
        opened={retryStepId != null}
        actions={retryStepId == null ? [] : resentBy(retryStepId)}
        loading={actionLoading}
        onClose={() => setRetryStepId(null)}
        onConfirm={() => {
          post(`${runPath}/retry_step`, { step_run_id: retryStepId, confirm_resend: true });
          setRetryStepId(null);
        }}
      />

      <Modal
        opened={!!promoteOpen}
        onClose={() => setPromoteOpen(null)}
        title={promoteOpen?.assetId ? `Promote "${promoteOpen.name}"` : 'Promote all artifacts'}
        centered
        size="sm"
      >
        <Text size="sm" mb="md">
          This will create project-level assets from workflow artifacts.
        </Text>
        <TextInput
          label="Folder (optional)"
          placeholder="Leave empty for root"
          value={promoteFolder}
          onChange={(e) => setPromoteFolder(e.currentTarget.value)}
          mb="md"
        />
        <Group justify="flex-end">
          <Button variant="default" onClick={() => setPromoteOpen(null)}>
            Cancel
          </Button>
          <Button onClick={handlePromote} loading={promoteLoading}>
            Promote
          </Button>
        </Group>
      </Modal>
    </>
  );
};

setPageLayout(WorkflowRunShowPage, persistentProjectLayoutNoPadding);

export default WorkflowRunShowPage;

function taskMeta(task: WorkflowRun['task'], projectId: number) {
  if (!task) return [];
  return [
    {
      label: 'Task',
      value: (
        <Anchor component={Link} href={companyProjectTaskPath(projectId, task.number)} size="xs">
          #{task.number} {task.title}
        </Anchor>
      ),
    },
  ];
}

function draftTestMeta(draftTest: boolean) {
  return draftTest ? [{ label: 'Runs', value: 'the draft — a test run' }] : [];
}

// Where a chat-started run's request came from: the messenger, the conversation,
// who asked, and a link back to their message when the messenger has one.
function chatOriginMeta(origin: WorkflowRun['chatOrigin']) {
  if (!origin) return [];
  const where = [origin.provider, origin.conversation, origin.sender].filter(Boolean).join(' · ');
  return [
    {
      label: 'From',
      value: origin.url ? (
        <Anchor href={origin.url} target="_blank" rel="noreferrer" size="xs">
          {where}
        </Anchor>
      ) : (
        where
      ),
    },
  ];
}
