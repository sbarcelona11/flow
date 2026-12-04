import { ActionIcon, Button, Menu } from '@mantine/core';
import {
  IconClockHour4,
  IconGitBranch,
  IconHandStop,
  IconLink,
  IconPlayerPlay,
  IconPlugConnected,
  IconSparkles,
} from '@tabler/icons-react';
import { Handle, type NodeProps, Position, type ReactFlowState, useStore } from '@xyflow/react';
import { type KeyboardEvent, type MouseEvent, memo, type ReactNode, useRef } from 'react';

import type { Step } from '@/types/generated';

import { EFFECT_LABELS } from 'shared/lib/actionEffects';
import { formatCapCents } from 'shared/lib/budgetCap';
import { postNavigate } from 'shared/lib/postNavigate';

import { reviewerLabel, type ReviewerOptions } from '../ApprovalReviewersField';
import { isCondition, readsReference } from '../builderDraft';
import { overLiteralCap } from '../portBindings';
import { ApprovalTimeoutSetting } from '../settingWidgets/ApprovalTimeoutSetting';
import { HttpTimeoutSetting } from '../settingWidgets/HttpTimeoutSetting';
import { TransformFormatSetting } from '../settingWidgets/TransformFormatSetting';
import { WaitSetting } from '../settingWidgets/WaitSetting';

import { useCanStartFromPort, useCanvasActions } from './CanvasActions';
import type { NodeConnection, PortChip, StepNode as StepNodeType, StepNodeData } from './graph';
import { firstExpressionLine, inlineSettingsFor } from './inlineSettings';
import { NODE_HEIGHT, NODE_WIDTH } from './layout';
import { LiteralField, LiteralHint, PANEL_HINT } from './LiteralField';
import { NodeProblems } from './NodeProblems';
import { OutputPreview } from './OutputPreview';
import { portChipText, portHandleLook } from './portFamily';
import { NEW_NODE_FROM_PORT, PortMenu } from './PortMenu';
import { runStateDescriptionId } from './runOverlay';
import { RunStateStrip } from './RunStateStrip';
import { useInlineFields } from './useDetail';
import { useRemeasureHandles } from './useRemeasureHandles';
import classes from './WorkflowCanvas.module.css';

const ICONS: Record<Step['kind'], ReactNode> = {
  agent: <IconSparkles size={14} aria-hidden />,
  approval: <IconHandStop size={14} aria-hidden />,
  wait: <IconClockHour4 size={14} aria-hidden />,
  action: <IconPlayerPlay size={14} aria-hidden />,
  run_workflow: <IconPlayerPlay size={14} aria-hidden />,
};

function duration(seconds: number): string {
  if (seconds % 3600 === 0) return `${seconds / 3600} h`;
  if (seconds % 60 === 0) return `${seconds / 60} min`;
  return `${seconds} s`;
}

const SUMMARY_MAX = 60;

const clip = (text: string) => (text.length > SUMMARY_MAX ? `${text.slice(0, SUMMARY_MAX - 1)}…` : text);

function dataSummary(config: StepNodeData['step']['kindConfig']): string | null {
  if (config.target === 'transform') {
    const first = firstExpressionLine(config.expression);
    return first ? clip(first) : 'JMESPath transform';
  }
  if (config.target === 'http_request') {
    const url = (config.arguments as { url?: unknown } | undefined)?.url;
    if (typeof url !== 'string') return 'No URL yet';
    try {
      const { host, pathname } = new URL(url);
      return host ? clip(`GET ${host}${pathname === '/' ? '' : pathname}`) : 'No URL yet';
    } catch {
      return url.includes('{{') ? clip(url) : 'No URL yet';
    }
  }
  if (config.target === 'condition') {
    const first = firstExpressionLine(config.expression);
    return first ? clip(first) : 'No expression yet';
  }
  return null;
}

const BRANCHES = [
  { branch: 'then', label: 'Then', top: '28%' },
  { branch: 'else', label: 'Else', top: '72%' },
] as const;

function summary({ step, blockLabel, loopLine }: StepNodeData, reviewerOptions: ReviewerOptions | undefined): string {
  const config = step.kindConfig;
  if (step.kind === 'approval') {
    const after = config.timeoutSeconds ? `Times out after ${duration(config.timeoutSeconds)}` : 'No timeout';
    const timeout = `${after}, then ${config.onTimeout === 'skip' ? 'skips' : 'fails'}`;
    const reviewers = config.reviewers ?? [];
    if (reviewers.length === 0) return timeout;
    return `${timeout} · Reviewers: ${reviewers.map((r) => reviewerLabel(r, reviewerOptions)).join(', ')}`;
  }
  if (step.kind === 'wait') {
    return config.untilContextKey
      ? `Waits until ${config.untilContextKey}`
      : `Waits ${duration(config.delaySeconds ?? 0)}`;
  }
  if (step.kind === 'action')
    return blockLabel ?? config.block ?? config.tool ?? dataSummary(config) ?? 'No target yet';
  if (step.kind === 'run_workflow' && loopLine) return config.workflowId == null ? 'No workflow yet' : loopLine;
  if (step.kind === 'run_workflow')
    return config.workflowId == null ? 'No workflow yet' : (blockLabel ?? `Workflow ${config.workflowId}`);
  const firstLine = (step.instructions ?? '').split('\n').find((line) => line.trim());
  return step.requiredAgentRuntime ?? firstLine?.trim() ?? 'No instructions yet';
}

function RunAfterItems({ stepId }: { stepId: number }) {
  const { eligible, runAfter } = useCanvasActions();
  const options = eligible(stepId);
  if (options.length === 0) return <Menu.Item closeMenuOnClick>No other step can come first</Menu.Item>;
  return options.map((option) => (
    <Menu.Item key={option.id} onClick={() => runAfter(stepId, option.id)}>
      {option.name}
    </Menu.Item>
  ));
}

// React Flow moves a node on arrow keys and selects it on Enter; the menu keeps those keys for itself.
const keepKeys = (event: KeyboardEvent<HTMLElement>) => event.stopPropagation();
// The dropdown is a portal, but its clicks still bubble through React to the node, which would re-select this step after a menu action selected another.
const keepClicks = (event: MouseEvent<HTMLElement>) => event.stopPropagation();

const CONNECTION_LABELS: Record<NodeConnection['state'], string> = {
  connected: 'Connected',
  needs_connection: 'Needs connecting',
  needs_secret: 'Needs a secret',
  waiting_review: 'Waiting for review',
};

/** The state of the app behind a REST block, in words, with Connect for the people who may connect it. */
function ConnectionLine({ connection }: { connection: NodeConnection }) {
  const { connectPath } = connection;
  return (
    <div className={`${classes.connection} nodrag nopan`} onKeyDown={keepKeys} onClick={keepClicks}>
      <span role="status">{`${connection.connectorName}: ${CONNECTION_LABELS[connection.state]}`}</span>
      {connectPath && (
        <Button
          size="compact-xs"
          variant="light"
          aria-label={`Connect ${connection.connectorName}`}
          onClick={() =>
            postNavigate(connectPath, { return_to: `${window.location.pathname}${window.location.search}` })
          }
        >
          Connect
        </Button>
      )}
    </div>
  );
}

const typeText = (port: PortChip) => port.type || 'any';

function BindMenu({ step, port, bound }: { step: Step; port: PortChip; bound: boolean }) {
  const { bindingOptions, bind, unbind, newNodeFromPort } = useCanvasActions();
  const trigger = useRef<HTMLButtonElement>(null);
  const options = bindingOptions(step.id);
  const startable = useCanStartFromPort()(String(step.id), `in:${port.name}`);
  return (
    <div className="nodrag nopan" onKeyDown={keepKeys} onClick={keepClicks}>
      <Menu position="bottom-start" withinPortal>
        <Menu.Target>
          <ActionIcon ref={trigger} size="xs" variant="subtle" aria-label={`Bind ${port.name} of ${step.name} to…`}>
            <IconPlugConnected size={12} aria-hidden />
          </ActionIcon>
        </Menu.Target>
        <Menu.Dropdown>
          <Menu.Label>{`Bind ${port.name} to…`}</Menu.Label>
          {options.length === 0 && <Menu.Label>No earlier step has an output port</Menu.Label>}
          {options.map((option) => (
            <Menu.Item key={`${option.stepId}:${option.port}`} onClick={() => bind(step.id, port.name, option)}>
              {`${option.stepName}: ${option.port} (${option.type ?? 'any'})`}
            </Menu.Item>
          ))}
          {(startable || bound) && <Menu.Divider />}
          {startable && (
            <Menu.Item onClick={() => newNodeFromPort(String(step.id), `in:${port.name}`, trigger.current)}>
              {NEW_NODE_FROM_PORT}
            </Menu.Item>
          )}
          {bound && <Menu.Item onClick={() => unbind(step.id, port.name)}>Remove binding</Menu.Item>}
        </Menu.Dropdown>
      </Menu>
    </div>
  );
}

interface PortRowProps {
  side: 'in' | 'out';
  port: PortChip;
  bound: boolean;
  step: Step;
  bindable: boolean;
  /** Whether a drag may start or end on the port's handle. */
  connectable: boolean;
  selected: boolean | undefined;
  literal: 'field' | 'hint' | null;
}

/** One port: a visible name and type, its handle (so edges meet it), and its menu: "Bind to…" for an in port. */
function PortRow({ side, port, bound, step, bindable, connectable, selected, literal }: PortRowProps) {
  const { editable, setArgumentLiteral } = useCanvasActions();
  return (
    <div className={classes.portRow} data-side={side}>
      <Handle
        type={side === 'in' ? 'target' : 'source'}
        position={side === 'in' ? Position.Left : Position.Right}
        id={`${side}:${port.name}`}
        isConnectable={connectable}
        className={classes.portHandle}
        data-testid={`handle:${step.id}:${side}:${port.name}`}
        {...portHandleLook(port.type)}
      />
      <span
        role="group"
        aria-label={`${side === 'in' ? 'Input' : 'Output'} ${port.name}, type ${typeText(port)}${bound ? ', bound' : ''}${port.invalid ? ', type mismatch' : ''}`}
        className={classes.chip}
        title={typeText(port)}
        data-invalid={port.invalid || undefined}
      >
        {portChipText(port.name, port.type)}
        {bound ? ' (bound)' : ''}
        {port.invalid ? ' (mismatch)' : ''}
      </span>
      {literal === 'hint' && <LiteralHint text={PANEL_HINT} />}
      {literal === 'field' && (
        <div className={`${classes.literal} nodrag nopan nowheel`} onKeyDown={keepKeys} onClick={keepClicks}>
          <LiteralField
            type={port.type}
            value={step.kindConfig.arguments?.[port.name]}
            label={`Value for ${port.name} of ${step.name}`}
            readOnly={false}
            onCommit={(value) => setArgumentLiteral(step.id, port.name, value)}
          />
        </div>
      )}
      {side === 'in' && bindable && editable && selected && <BindMenu step={step} port={port} bound={bound} />}
      {side === 'out' && connectable && selected && (
        <PortMenu
          nodeId={String(step.id)}
          handleId={`out:${port.name}`}
          label={`Port menu of ${port.name} on ${step.name}`}
        />
      )}
    </div>
  );
}

type Inline = ReturnType<typeof inlineSettingsFor>;

const hasInline = ({ settings, extras }: Inline) =>
  settings.length > 0 || Boolean(extras.expressionLine || extras.reviewersSummary);

/** The node's short settings, edited with the side panel's own widgets, and the lines that open the panel. */
function InlineSettings({ step, inline: { settings, extras } }: { step: Step; inline: Inline }) {
  const { updateStepField, openStep, reviewerOptions } = useCanvasActions();
  const props = {
    stepId: step.id,
    value: step.kindConfig,
    readOnly: false,
    compact: true,
    labelSuffix: ` of ${step.name}`,
    onChange: (next: Step['kindConfig']) => updateStepField(step.id, 'kindConfig', next),
  };
  const reviewerNames = (step.kindConfig.reviewers ?? []).map((r) => reviewerLabel(r, reviewerOptions)).join(', ');
  const expressionLine = extras.expressionLine && clip(extras.expressionLine);

  return (
    <div className={`${classes.inlineSettings} nodrag nopan nowheel`} onKeyDown={keepKeys} onClick={keepClicks}>
      {settings.includes('wait') && <WaitSetting {...props} />}
      {settings.includes('approvalTimeout') && <ApprovalTimeoutSetting {...props} />}
      {settings.includes('transformFormat') && (
        <TransformFormatSetting
          {...props}
          onChange={({ kindConfig, outputAssetSpecs }) => {
            updateStepField(step.id, 'kindConfig', kindConfig);
            updateStepField(step.id, 'outputAssetSpecs', outputAssetSpecs);
          }}
        />
      )}
      {settings.includes('httpTimeout') && <HttpTimeoutSetting {...props} />}
      {expressionLine && (
        <button
          type="button"
          className={classes.inlineLink}
          aria-label={`Expression of ${step.name}: ${expressionLine}`}
          onClick={() => openStep(step.id)}
        >
          {expressionLine}
        </button>
      )}
      {extras.reviewersSummary && (
        <button
          type="button"
          className={classes.inlineLink}
          aria-label={`Reviewers of ${step.name}: ${reviewerNames || extras.reviewersSummary}`}
          onClick={() => openStep(step.id)}
        >
          {reviewerNames ? `Reviewers: ${reviewerNames}` : extras.reviewersSummary}
        </button>
      )}
    </div>
  );
}

const selectRfId = (state: ReactFlowState) => state.rfId;

function StepNodeView({ id, data, selected }: NodeProps<StepNodeType>) {
  const { editable, addApprovalBefore, reviewerOptions, toggleLoop } = useCanvasActions();
  const { step, kindLabel, problems, ports, binding, connection, bodyEffect, loopToggle } = data;
  useRemeasureHandles(id, ports ? [...ports.in, ...ports.out].map((port) => port.name).join('|') : '');
  const effect = step.kind === 'action' ? step.kindConfig.effect : undefined;
  const risky = effect === 'send' || effect === 'irreversible';
  const condition = isCondition(step);
  const capped = step.kind === 'agent' || step.kind === 'action';
  const capCents = capped ? step.budgetCents : null;
  const subSteps = step.kind === 'agent' ? step.subSteps.length : 0;
  const { detailed, shown, handlers } = useInlineFields(selected);
  const inline = inlineSettingsFor(step);
  // An inner step of a legacy instance had its inputs pasted in; a Wrapper or a storing instance is not bindable.
  const literalStep = (binding?.bindable ?? false) && !step.composite;
  const literalOf = (port: PortChip): 'field' | 'hint' | null => {
    if (!literalStep || (binding?.bound ?? []).includes(port.name)) return null;
    const argument = step.kindConfig.arguments?.[port.name];
    return readsReference(argument) || overLiteralCap(argument) ? 'hint' : 'field';
  };
  const literals = (ports?.in ?? []).some((port) => literalOf(port) !== null);
  const fieldsShown = shown && (hasInline(inline) || literals);
  const rfId = useStore(selectRfId);

  return (
    <div
      className={classes.node}
      data-kind={step.kind}
      style={{ width: NODE_WIDTH, minHeight: NODE_HEIGHT }}
      data-fields={fieldsShown || undefined}
      {...handlers}
    >
      <Handle
        type="target"
        position={Position.Left}
        id="in"
        isConnectable={editable}
        className={classes.handle}
        data-testid={`handle:${step.id}:in`}
      />
      <Handle
        type="source"
        position={Position.Right}
        id="out"
        isConnectable={editable}
        className={classes.handle}
        data-testid={`handle:${step.id}:out`}
      />
      {condition &&
        BRANCHES.map(({ branch, label, top }) => (
          <Handle
            key={branch}
            type="source"
            position={Position.Right}
            id={`branch:${branch}`}
            isConnectable={editable}
            className={classes.handle}
            style={{ top }}
            aria-label={`${label} branch of ${step.name}`}
            data-testid={`handle:${step.id}:branch:${branch}`}
          />
        ))}
      {condition &&
        BRANCHES.map(({ branch, top }) => (
          <span key={branch} className={classes.branchTag} style={{ top }} aria-hidden>
            {branch}
          </span>
        ))}
      <div className={classes.nodeHead}>
        <span className={classes.kind}>
          {condition ? <IconGitBranch size={14} aria-hidden /> : ICONS[step.kind]}
          {kindLabel}
        </span>
        {risky && effect && <span className={classes.effect}>{EFFECT_LABELS[effect]}</span>}
        {bodyEffect && (
          <span
            className={classes.effect}
            role="group"
            aria-label={`Effect of the workflow it runs: ${EFFECT_LABELS[bodyEffect]}`}
          >
            {EFFECT_LABELS[bodyEffect]}
          </span>
        )}
        {subSteps > 0 && (
          <span className={classes.count}>
            {subSteps} {subSteps === 1 ? 'step' : 'steps'}
          </span>
        )}
        {capCents != null && (
          <span role="group" aria-label={`Budget cap ${formatCapCents(capCents)}`} className={classes.count}>
            Cap {formatCapCents(capCents)}
          </span>
        )}
        {editable && selected && (
          <div className="nodrag nopan" onKeyDown={keepKeys} onClick={keepClicks}>
            <Menu position="bottom-start" withinPortal>
              <Menu.Target>
                <ActionIcon size="xs" variant="subtle" aria-label={`Run ${step.name} after…`}>
                  <IconLink size={12} aria-hidden />
                </ActionIcon>
              </Menu.Target>
              <Menu.Dropdown>
                <Menu.Label>Run after…</Menu.Label>
                <RunAfterItems stepId={step.id} />
                {risky && (
                  <>
                    <Menu.Divider />
                    <Menu.Item onClick={() => addApprovalBefore(step.id)}>Add approval before</Menu.Item>
                  </>
                )}
              </Menu.Dropdown>
            </Menu>
          </div>
        )}
        {loopToggle && (
          <div className="nodrag nopan" onKeyDown={keepKeys} onClick={keepClicks}>
            <button
              type="button"
              className={`${classes.groupButton} ${classes.loopToggle}`}
              aria-expanded={loopToggle.open}
              aria-label={`${loopToggle.open ? 'Hide' : 'Show'} the body of ${step.name}`}
              onClick={() => toggleLoop(step.id)}
            >
              <span aria-hidden>{loopToggle.open ? 'Hide body' : 'Show body'}</span>
            </button>
          </div>
        )}
        {problems.length > 0 && <NodeProblems stepId={step.id} name={step.name} problems={problems} />}
      </div>
      <RunStateStrip stepId={step.id} stepName={step.name} descriptionId={runStateDescriptionId(rfId, id)} />
      <OutputPreview stepId={step.id} stepName={step.name} />
      <div className={classes.nodeName}>{step.name}</div>
      {detailed && !fieldsShown && <div className={classes.nodeSummary}>{summary(data, reviewerOptions)}</div>}
      {shown && hasInline(inline) && <InlineSettings step={step} inline={inline} />}
      {connection && <ConnectionLine connection={connection} />}
      {ports && (
        <div className={classes.ports}>
          {ports.in.map((port) => (
            <PortRow
              key={`in:${port.name}`}
              side="in"
              port={port}
              bound={(binding?.bound ?? []).includes(port.name)}
              step={step}
              bindable={binding?.bindable ?? false}
              connectable={editable && (binding?.bindable ?? false)}
              selected={selected}
              literal={shown ? literalOf(port) : null}
            />
          ))}
          {ports.out.map((port) => (
            <PortRow
              key={`out:${port.name}`}
              side="out"
              port={port}
              bound={false}
              step={step}
              bindable={false}
              connectable={editable && step.kind !== 'run_workflow'}
              selected={selected}
              literal={null}
            />
          ))}
        </div>
      )}
    </div>
  );
}

export const StepNodeComponent = memo(StepNodeView);
