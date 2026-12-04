import { ActionIcon, Button, Menu, Popover, TextInput, Tooltip } from '@mantine/core';
import { IconAlertCircle, IconAlertTriangle, IconPlugConnected } from '@tabler/icons-react';
import { Handle, type NodeProps, Position, type ReactFlowState, useStore } from '@xyflow/react';
import {
  type CSSProperties,
  type FormEvent,
  type KeyboardEvent,
  type MouseEvent,
  memo,
  useEffect,
  useRef,
  useState,
} from 'react';

import { formatCapCents } from 'shared/lib/budgetCap';

import type { GroupPort } from '../composites';
import { IssueList } from '../IssueList';
import { bindingsOf, type PortSource } from '../portBindings';

import { useCanStartFromPort, useCanvasActions } from './CanvasActions';
import type { CompositeNode as CompositeNodeType, CompositeNodeData } from './graph';
import { COMPOSITE_HEIGHT } from './graph';
import { NODE_WIDTH } from './layout';
import { LiteralField } from './LiteralField';
import { portChipText, portHandleLook } from './portFamily';
import { NEW_NODE_FROM_PORT, PortMenu } from './PortMenu';
import { runStateDescriptionId } from './runOverlay';
import { GroupRunStrip } from './RunStateStrip';
import { useInlineFields } from './useDetail';
import { useRemeasureHandles } from './useRemeasureHandles';
import classes from './WorkflowCanvas.module.css';

const keepKeys = (event: KeyboardEvent<HTMLElement>) => event.stopPropagation();
const keepClicks = (event: MouseEvent<HTMLElement>) => event.stopPropagation();
const plural = (count: number, word: string) => `${count} ${word}${count === 1 ? '' : 's'}`;
const typeText = (port: GroupPort) => port.type || 'any';

/** Every problem of the inner steps, however the group is drawn: a count that opens the list, each step's own. */
function GroupProblems({ problems }: { problems: CompositeNodeData['problems'] }) {
  const { fixLabel, applyFix } = useCanvasActions();
  const all = problems.flatMap((p) => p.issues);
  if (all.length === 0) return null;
  const errors = all.filter((i) => i.severity === 'error').length;
  const warnings = all.length - errors;
  return (
    <div className={`${classes.problemsSlot} nodrag nopan`} onKeyDown={keepKeys} onClick={keepClicks}>
      <Popover position="bottom-end" width={340} shadow="md" withinPortal trapFocus returnFocus>
        <Popover.Target>
          <button type="button" className={classes.problems}>
            {errors > 0 && (
              <span className={classes.problemCount}>
                <IconAlertCircle size={12} aria-hidden />
                {plural(errors, 'error')}
              </span>
            )}
            {warnings > 0 && (
              <span className={classes.problemCount}>
                <IconAlertTriangle size={12} aria-hidden />
                {plural(warnings, 'warning')}
              </span>
            )}
            <span className="app-visually-hidden">{`: ${all[0].message}`}</span>
          </button>
        </Popover.Target>
        <Popover.Dropdown>
          {problems.map(({ step, issues }) => (
            <div key={step.id}>
              <strong>{step.name}</strong>
              <IssueList
                issues={issues}
                label={`Problems with ${step.name}`}
                fixLabel={fixLabel}
                onFix={(fix) => applyFix(step.id, fix)}
              />
            </div>
          ))}
        </Popover.Dropdown>
      </Popover>
    </div>
  );
}

function PortBindMenu({ instance, port, label }: { instance: string; port: GroupPort; label: string }) {
  const { groupBindingOptions, bindGroupPort, unbindGroupPort } = useCanvasActions();
  const options = groupBindingOptions(instance, port.name);
  return (
    <div className="nodrag nopan" onKeyDown={keepKeys} onClick={keepClicks}>
      <Menu position="bottom-start" withinPortal>
        <Menu.Target>
          <ActionIcon size="xs" variant="subtle" aria-label={`Bind ${port.name} of ${label} to…`}>
            <IconPlugConnected size={12} aria-hidden />
          </ActionIcon>
        </Menu.Target>
        <Menu.Dropdown>
          <Menu.Label>{`Bind ${port.name} to…`}</Menu.Label>
          {options.length === 0 && <Menu.Label>No earlier step has an output port</Menu.Label>}
          {options.map((option) => (
            <Menu.Item
              key={`${option.stepId}:${option.port}`}
              onClick={() => bindGroupPort(instance, port.name, option)}
            >
              {`${option.stepName}: ${option.port} (${option.type ?? 'any'})`}
            </Menu.Item>
          ))}
          {port.connected && (
            <>
              <Menu.Divider />
              <Menu.Item onClick={() => unbindGroupPort(instance, port.name)}>Remove binding</Menu.Item>
            </>
          )}
        </Menu.Dropdown>
      </Menu>
    </div>
  );
}

/** An instance that stores its bindings: the options are the same ones a drag onto the port offers, plus a typed value. */
function StoredBindMenu({
  nodeId,
  instance,
  port,
  label,
  literal,
}: {
  nodeId: string;
  instance: string;
  port: GroupPort;
  label: string;
  /** The typed value the port reads, shown in a field; absent when the port shows none. */
  literal?: { value: string | undefined };
}) {
  const {
    newNodeFromPort,
    storedBindingOptions,
    bindStoredPort,
    startBindingOptions,
    bindStartOutput,
    setStoredLiteral,
    typeStoredLiteral,
    unbindStoredPort,
  } = useCanvasActions();
  const canStartFromPort = useCanStartFromPort();
  const [typing, setTyping] = useState(false);
  const [value, setValue] = useState('');
  const field = useRef<HTMLInputElement>(null);
  const trigger = useRef<HTMLButtonElement>(null);
  const returnFocus = useRef(false);
  useEffect(() => {
    if (typing) field.current?.focus();
    else if (returnFocus.current) {
      returnFocus.current = false;
      trigger.current?.focus();
    }
  }, [typing]);
  const stopTyping = () => {
    returnFocus.current = true;
    setTyping(false);
  };

  const finish = (event: FormEvent) => {
    event.preventDefault();
    if (value.trim() === '') return;
    setStoredLiteral(instance, port.name, value);
    stopTyping();
  };

  if (typing) {
    return (
      <form
        className={`${classes.literalForm} nodrag nopan nowheel`}
        onSubmit={finish}
        onKeyDown={(event) => {
          event.stopPropagation();
          if (event.key === 'Escape') stopTyping();
        }}
        onClick={keepClicks}
      >
        <TextInput
          ref={field}
          size="xs"
          maxLength={4096}
          value={value}
          onChange={(event) => setValue(event.currentTarget.value)}
          aria-label={`Value for ${port.name} of ${label}`}
        />
        <Button size="compact-xs" type="submit" disabled={value.trim() === ''}>
          Use value
        </Button>
        <Button size="compact-xs" variant="default" onClick={stopTyping}>
          Cancel
        </Button>
      </form>
    );
  }

  const options = storedBindingOptions(instance, port.name);
  const startOptions = startBindingOptions();
  return (
    <>
      {literal && (
        <div className={`${classes.literal} nodrag nopan nowheel`} onKeyDown={keepKeys} onClick={keepClicks}>
          <LiteralField
            type={port.type}
            value={literal.value}
            label={`Value for ${port.name} of ${label}`}
            readOnly={false}
            hint="Connect or set from the input's menu"
            onCommit={(next) => typeStoredLiteral(instance, port.name, next === undefined ? undefined : String(next))}
          />
        </div>
      )}
      <div className="nodrag nopan" onKeyDown={keepKeys} onClick={keepClicks}>
        <Menu position="bottom-start" withinPortal>
          <Menu.Target>
            <ActionIcon ref={trigger} size="xs" variant="subtle" aria-label={`Bind ${port.name} of ${label} to…`}>
              <IconPlugConnected size={12} aria-hidden />
            </ActionIcon>
          </Menu.Target>
          <Menu.Dropdown>
            <Menu.Label>{`Bind ${port.name} to…`}</Menu.Label>
            {options.length === 0 && startOptions.length === 0 && (
              <Menu.Label>No other step has an output port</Menu.Label>
            )}
            {options.map((option) => (
              <Menu.Item
                key={`${option.stepId}:${option.port}`}
                onClick={() => bindStoredPort(instance, port.name, option)}
              >
                {`${option.stepName}: ${option.port} (${option.type ?? 'any'})`}
              </Menu.Item>
            ))}
            {startOptions.map((output) => (
              <Menu.Item key={`start:${output.key}`} onClick={() => bindStartOutput(instance, port.name, output)}>
                {`Start: ${output.label} (${output.type ?? 'any'})`}
              </Menu.Item>
            ))}
            <Menu.Divider />
            <Menu.Item
              onClick={() => {
                setValue('');
                setTyping(true);
              }}
            >
              Set a value…
            </Menu.Item>
            {canStartFromPort(nodeId, `in:${port.name}`) && (
              <Menu.Item onClick={() => newNodeFromPort(nodeId, `in:${port.name}`, trigger.current)}>
                {NEW_NODE_FROM_PORT}
              </Menu.Item>
            )}
            {port.connected && (
              <Menu.Item onClick={() => unbindStoredPort(instance, port.name)}>Remove binding</Menu.Item>
            )}
          </Menu.Dropdown>
        </Menu>
      </div>
    </>
  );
}

/** The handle of a group's port. Edges and drags meet it, so it is not hidden from pointers, only from assistive tech. */
function PortHandle({
  side,
  port: { name, type },
  instance,
  connectable,
  style,
}: {
  side: 'in' | 'out';
  port: GroupPort;
  instance: string;
  connectable: boolean;
  style?: CSSProperties;
}) {
  return (
    <Handle
      type={side === 'in' ? 'target' : 'source'}
      position={side === 'in' ? Position.Left : Position.Right}
      id={`${side}:${name}`}
      isConnectable={connectable}
      className={classes.portHandle}
      title={`${side === 'in' ? 'Input' : 'Output'} ${name}`}
      data-testid={`handle:${instance}:${side}:${name}`}
      aria-hidden
      {...portHandleLook(type, style)}
    />
  );
}

function PortRow({
  nodeId,
  side,
  port,
  instance,
  label,
  withHandle,
  connectable,
  menus,
  source,
  fields,
}: {
  nodeId: string;
  side: 'in' | 'out';
  port: GroupPort;
  instance: string;
  label: string;
  source: PortSource | undefined;
  fields: boolean;
  /** False on the expanded frame, whose handles sit on its edge, outside the scrolling row of chips. */
  withHandle: boolean;
  connectable: boolean;
  /** Whether the out port shows its menu: on a selected group, and always on the expanded frame, which cannot be selected. */
  menus: boolean;
}) {
  const { editable, wiring, groupPortBindable } = useCanvasActions();
  const unconnected = side === 'in' && port.connected === false;
  return (
    <div className={classes.portRow} data-side={side}>
      {withHandle && <PortHandle side={side} port={port} instance={instance} connectable={connectable} />}
      <span
        role="group"
        aria-label={`${side === 'in' ? 'Input' : 'Output'} ${port.name}, type ${typeText(port)}${unconnected ? ', not connected' : ''}`}
        className={classes.chip}
        title={typeText(port)}
      >
        {portChipText(port.name, port.type)}
        {unconnected && <span className={classes.notConnected}> not connected</span>}
      </span>
      {side === 'in' && port.rebindable && wiring && (
        <StoredBindMenu
          nodeId={nodeId}
          instance={instance}
          port={port}
          label={label}
          literal={fields && (!source || source.literal !== undefined) ? { value: source?.literal } : undefined}
        />
      )}
      {side === 'out' && connectable && menus && (
        <PortMenu nodeId={nodeId} handleId={`out:${port.name}`} label={`Port menu of ${port.name} on ${label}`} />
      )}
      {side === 'in' && !port.rebindable && editable && groupPortBindable(instance, port.name) && (
        <PortBindMenu instance={instance} port={port} label={label} />
      )}
    </div>
  );
}

function Chips({ data }: { data: CompositeNodeData }) {
  const { summary, problems } = data;
  return (
    <>
      <span className={classes.kind}>Group</span>
      <span className={classes.count}>{plural(summary.steps.length, 'step')}</span>
      {summary.capCents != null && (
        <span
          role="group"
          aria-label={`Group budget caps up to ${formatCapCents(summary.capCents)}`}
          className={classes.count}
        >
          {`caps up to ${formatCapCents(summary.capCents)}`}
        </span>
      )}
      {summary.newerVersion != null && <span className={classes.count}>{`v${summary.newerVersion} available`}</span>}
      {!summary.known && <span className={classes.count}>block not available</span>}
      {summary.legacy && summary.known && (
        <Tooltip
          multiline
          w={240}
          label="This block was inserted before inputs could be reconnected: the values were pasted in when the block was inserted, so they can't be changed here. Insert the block again to connect its inputs."
        >
          <span
            role="group"
            tabIndex={0}
            aria-label={`Inputs of ${summary.label} were fixed when it was inserted and can't be reconnected`}
            className={classes.count}
          >
            Inputs fixed when inserted
          </span>
        </Tooltip>
      )}
      <GroupProblems problems={problems} />
    </>
  );
}

function Actions({ data }: { data: CompositeNodeData }) {
  const { editable, toggleGroup, ungroup } = useCanvasActions();
  const { instance, expanded, summary } = data;
  return (
    <div className={`${classes.groupActions} nodrag nopan`} onKeyDown={keepKeys} onClick={keepClicks}>
      <button
        type="button"
        className={classes.groupButton}
        aria-expanded={expanded}
        onClick={() => toggleGroup(instance)}
      >
        <span className="app-visually-hidden">{`${expanded ? 'Collapse' : 'Expand'} ${summary.label}`}</span>
        <span aria-hidden>{expanded ? 'Collapse' : 'Expand'}</span>
      </button>
      {editable && (
        <button type="button" className={classes.groupButton} onClick={() => ungroup(instance)}>
          <span className="app-visually-hidden">{`Ungroup ${summary.label}`}</span>
          <span aria-hidden>Ungroup</span>
        </button>
      )}
    </div>
  );
}

function PortRows({
  nodeId,
  data,
  withHandles,
  menus,
  fields,
}: {
  nodeId: string;
  data: CompositeNodeData;
  withHandles: boolean;
  menus: boolean;
  fields: boolean;
}) {
  const { wiring } = useCanvasActions();
  const { summary, instance } = data;
  const bindings = bindingsOf(summary.steps);
  return (
    <>
      {summary.ports.in.map((port) => (
        <PortRow
          key={`in:${port.name}`}
          nodeId={nodeId}
          side="in"
          port={port}
          instance={instance}
          label={summary.label}
          withHandle={withHandles}
          connectable={wiring && port.rebindable}
          menus={menus}
          source={bindings?.[port.name]}
          fields={fields}
        />
      ))}
      {summary.ports.out.map((port) => (
        <PortRow
          key={`out:${port.name}`}
          nodeId={nodeId}
          side="out"
          port={port}
          instance={instance}
          label={summary.label}
          withHandle={withHandles}
          connectable={wiring && !summary.legacy}
          menus={menus}
          source={undefined}
          fields={false}
        />
      ))}
    </>
  );
}

const FRAME_HANDLE_TOP = 14;
const FRAME_HANDLE_STEP = 14;

/** The expanded frame's handles stand on its left (in) and right (out) edge, one under another, in port order. */
function FrameHandles({ data }: { data: CompositeNodeData }) {
  const { wiring } = useCanvasActions();
  const { summary, instance } = data;
  return (
    <>
      {summary.ports.in.map((port, index) => (
        <PortHandle
          key={`in:${port.name}`}
          side="in"
          port={port}
          instance={instance}
          connectable={wiring && port.rebindable}
          style={{ top: FRAME_HANDLE_TOP + index * FRAME_HANDLE_STEP }}
        />
      ))}
      {summary.ports.out.map((port, index) => (
        <PortHandle
          key={`out:${port.name}`}
          side="out"
          port={port}
          instance={instance}
          connectable={wiring && !summary.legacy}
          style={{ top: FRAME_HANDLE_TOP + index * FRAME_HANDLE_STEP }}
        />
      ))}
    </>
  );
}

const selectRfId = (state: ReactFlowState) => state.rfId;

function CompositeNodeView({ id, data, selected }: NodeProps<CompositeNodeType>) {
  const { summary, expanded } = data;
  const { shown, handlers } = useInlineFields(selected);
  const rfId = useStore(selectRfId);
  useRemeasureHandles(
    id,
    `${expanded}:${[...summary.ports.in, ...summary.ports.out].map((port) => port.name).join('|')}`,
  );

  if (expanded) {
    return (
      <div className={classes.frame} {...handlers}>
        <FrameHandles data={data} />
        <div className={classes.frameHead}>
          <span className={classes.nodeName}>{summary.label}</span>
          <Chips data={data} />
          <Actions data={data} />
          <div className={classes.framePorts}>
            <PortRows nodeId={id} data={data} withHandles={false} menus fields={shown} />
          </div>
        </div>
      </div>
    );
  }

  return (
    <div
      className={classes.composite}
      style={{ width: NODE_WIDTH, minHeight: COMPOSITE_HEIGHT }}
      data-fields={shown || undefined}
      {...handlers}
    >
      <Handle type="target" position={Position.Left} id="in" isConnectable={false} className={classes.handle} />
      <Handle type="source" position={Position.Right} id="out" isConnectable={false} className={classes.handle} />
      <div className={classes.nodeHead}>
        <Chips data={data} />
      </div>
      <GroupRunStrip
        stepIds={summary.steps.map((step) => step.id)}
        label={summary.label}
        descriptionId={runStateDescriptionId(rfId, id)}
      />
      <div className={classes.nodeName}>{summary.label}</div>
      <div className={classes.ports}>
        <PortRows nodeId={id} data={data} withHandles menus={selected} fields={shown} />
      </div>
      <Actions data={data} />
    </div>
  );
}

export const CompositeNodeComponent = memo(CompositeNodeView);
