import { ActionIcon, Popover } from '@mantine/core';
import { useReducedMotion } from '@mantine/hooks';
import {
  IconBan,
  IconCircleCheck,
  IconCircleDashed,
  IconCircleX,
  IconHandStop,
  IconInfoCircle,
  IconLoader2,
  IconPlayerPause,
  IconPlayerSkipForward,
} from '@tabler/icons-react';
import type { KeyboardEvent, MouseEvent, ReactNode } from 'react';

import { STATE_WORDS, type StepRunState } from './runOverlay';
import { useStepRun, useStepStates } from './RunOverlayContext';
import classes from './WorkflowCanvas.module.css';

interface Look {
  icon: string;
  tone: 'neutral' | 'info' | 'warning' | 'success' | 'danger';
  glyph: ReactNode;
}

const LOOKS: Record<StepRunState, Look> = {
  pending: { icon: 'pending', tone: 'neutral', glyph: <IconCircleDashed size={12} /> },
  running: { icon: 'running', tone: 'info', glyph: <IconLoader2 size={12} /> },
  waiting_input: { icon: 'waiting', tone: 'warning', glyph: <IconHandStop size={12} /> },
  suspended: { icon: 'paused', tone: 'warning', glyph: <IconPlayerPause size={12} /> },
  completed: { icon: 'completed', tone: 'success', glyph: <IconCircleCheck size={12} /> },
  failed: { icon: 'failed', tone: 'danger', glyph: <IconCircleX size={12} /> },
  skipped: { icon: 'skipped', tone: 'neutral', glyph: <IconPlayerSkipForward size={12} /> },
  cancelled: { icon: 'cancelled', tone: 'neutral', glyph: <IconBan size={12} /> },
};

const ROLL_UP: StepRunState[] = [
  'failed',
  'running',
  'waiting_input',
  'suspended',
  'pending',
  'cancelled',
  'skipped',
  'completed',
];

const keepKeys = (event: KeyboardEvent<HTMLElement>) => event.stopPropagation();
const keepClicks = (event: MouseEvent<HTMLElement>) => event.stopPropagation();

function Strip({
  label,
  state,
  parts,
  descriptionId,
  children,
}: {
  label: string;
  state: StepRunState;
  /** What the strip says after the state's icon, joined with " · " on the node and with ", " in the description. */
  parts: string[];
  descriptionId?: string;
  children?: ReactNode;
}) {
  const reducedMotion = useReducedMotion();
  const look = LOOKS[state];
  const motion = state === 'running' ? (reducedMotion ? 'still' : 'pulse') : undefined;
  return (
    <>
      <div
        role="group"
        aria-label={label}
        className={classes.runStrip}
        data-state={state}
        data-tone={look.tone}
        data-motion={motion}
      >
        <span className={classes.runIcon} data-testid="run-state-icon" data-icon={look.icon} aria-hidden>
          {look.glyph}
        </span>
        <span>{parts.join(' · ')}</span>
        {children}
      </div>
      {descriptionId && <span id={descriptionId} hidden>{`${parts.join(', ')}.`}</span>}
    </>
  );
}

function ErrorButton({ stepName, message }: { stepName: string; message: string }) {
  return (
    <div className={`${classes.runError} nodrag nopan`} onKeyDown={keepKeys} onClick={keepClicks}>
      <Popover position="bottom-start" width={320} shadow="md" withinPortal trapFocus returnFocus>
        <Popover.Target>
          <ActionIcon size="xs" variant="subtle" color="red" aria-label={`Show the error of ${stepName}`}>
            <IconInfoCircle size={12} aria-hidden />
          </ActionIcon>
        </Popover.Target>
        <Popover.Dropdown className={classes.runErrorText}>{message}</Popover.Dropdown>
      </Popover>
    </div>
  );
}

/** The run state of one step: icon and word in the state's colour, its attempt after a retry, and why it stopped. */
export function RunStateStrip({
  stepId,
  stepName,
  descriptionId,
}: {
  stepId: number;
  stepName: string;
  descriptionId?: string;
}) {
  const run = useStepRun(stepId);
  if (!run) return null;
  const word = STATE_WORDS[run.state];
  const waitingFor = run.state === 'waiting_input' && run.awaitedReviewers.length > 0;
  const parts = [
    waitingFor ? `${word} for ${run.awaitedReviewers.join(', ')}` : word,
    ...(run.attempt > 1 ? [`attempt ${run.attempt}`] : []),
  ];
  return (
    <Strip label={`Run state of ${stepName}`} state={run.state} parts={parts} descriptionId={descriptionId}>
      {run.state === 'failed' && run.errorMessage && <ErrorButton stepName={stepName} message={run.errorMessage} />}
    </Strip>
  );
}

const DONE: ReadonlySet<StepRunState | undefined> = new Set(['completed', 'skipped']);

/** A collapsed group's run: its worst state, and how many of its steps are done. */
export function GroupRunStrip({
  stepIds,
  label,
  descriptionId,
}: {
  stepIds: readonly number[];
  label: string;
  descriptionId?: string;
}) {
  const states = useStepStates(stepIds);
  const worst = ROLL_UP.find((state) => states.includes(state));
  if (!worst) return null;
  const done = states.filter((state) => DONE.has(state)).length;
  const total = stepIds.length;
  const parts = [STATE_WORDS[worst], `${done} of ${total} ${total === 1 ? 'step' : 'steps'} done`];
  return <Strip label={`Run state of ${label}`} state={worst} parts={parts} descriptionId={descriptionId} />;
}
