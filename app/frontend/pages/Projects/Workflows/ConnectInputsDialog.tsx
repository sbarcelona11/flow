import { Alert, Button, Group, Modal, Select, Stack, Text, TextInput } from '@mantine/core';
import { useState } from 'react';

import type { ModuleBlock, Step } from '@/types/generated';

import { plainLine } from 'shared/resources/connectors/reviewText';

import { agentFileOptions, type BindingOption } from './canvas/connections';
import type { StartOutput } from './canvas/useStartOutputs';
import { type PortSource, producerRef } from './portBindings';

/** The server caps a typed value at 4 KB of bytes, not characters. */
const LITERAL_MAX_BYTES = 4096;
const encoder = new TextEncoder();

function clipToBytes(value: string): string {
  if (encoder.encode(value).length <= LITERAL_MAX_BYTES) return value;
  let clipped = '';
  let used = 0;
  for (const char of value) {
    used += encoder.encode(char).length;
    if (used > LITERAL_MAX_BYTES) break;
    clipped += char;
  }
  return clipped;
}

const outputValue = (option: BindingOption) => `out:${option.stepId}:${option.port}`;
const contextValue = (output: StartOutput) => `ctx:${output.key}`;

interface DialogProps {
  block: ModuleBlock;
  options: BindingOption[];
  /** The workflow's steps: the files plain agent steps declare are offered next to the block outputs. */
  steps: Step[];
  startOutputs: StartOutput[];
  busy: boolean;
  problem: string | null;
  onConnect: (bindings: Record<string, PortSource>) => void;
  onClose: () => void;
}

/**
 * Asks where each input of the block comes from: an earlier output, a value the workflow's triggers provide, or a
 * value typed here. Every one may be left open, or all skipped; an open input stays unbound.
 */
export function ConnectInputsDialog({
  block,
  options,
  steps,
  startOutputs,
  busy,
  problem,
  onConnect,
  onClose,
}: DialogProps) {
  const ports = Object.entries(block.composite?.ports.in ?? {});
  const sources = [...options, ...agentFileOptions(steps)];
  const [chosen, setChosen] = useState<Record<string, string | null>>({});
  const [typed, setTyped] = useState<Record<string, string>>({});

  const sourceOf = (name: string): PortSource | null => {
    const value = chosen[name];
    const option = sources.find((o) => outputValue(o) === value);
    if (option) return { output: { step: producerRef(option.stepId), file: option.file ?? `${option.port}.json` } };
    const start = startOutputs.find((o) => contextValue(o) === value);
    if (start) return { context: start.key };
    const literal = typed[name] ?? '';
    return literal === '' ? null : { literal };
  };
  const bindings = () =>
    Object.fromEntries(
      ports.flatMap(([name]) => {
        const source = sourceOf(name);
        return source ? [[name, source]] : [];
      }),
    );
  const data = [
    ...(sources.length > 0
      ? [
          {
            group: 'Earlier steps',
            items: sources.map((option) => ({
              value: outputValue(option),
              label: `${plainLine(option.stepName, 80)}: ${plainLine(option.port, 60)} (${option.type ?? 'any'})`,
            })),
          },
        ]
      : []),
    ...(startOutputs.length > 0
      ? [
          {
            group: 'Start',
            items: startOutputs.map((output) => ({
              value: contextValue(output),
              label: `Start: ${plainLine(output.label, 80)} (${output.type ?? 'any'})`,
            })),
          },
        ]
      : []),
  ];

  return (
    <Modal opened onClose={onClose} title={`Connect inputs of ${plainLine(block.label, 80)}`} size="lg">
      <Stack gap="md">
        <Text size="sm">
          Pick where each input comes from, or type a value. You can connect an input later from the group, or leave it
          open.
        </Text>
        {problem && (
          <Alert color="red" role="alert" title="The block was not inserted">
            {problem}
          </Alert>
        )}
        {ports.map(([name, port]) => (
          <Stack key={name} gap={6}>
            <Select
              label={name}
              description={[
                port.type ? `Type ${plainLine(port.type, 60)}` : null,
                plainLine(port.description, 200) || null,
              ]
                .filter(Boolean)
                .join('. ')}
              placeholder="Not connected"
              data={data}
              value={chosen[name] ?? null}
              onChange={(value) => setChosen((was) => ({ ...was, [name]: value }))}
              clearable
              comboboxProps={{ withinPortal: true }}
              nothingFoundMessage="No earlier step has an output port"
            />
            <TextInput
              aria-label={`${name} value`}
              placeholder="Or type a value"
              size="xs"
              disabled={chosen[name] != null}
              value={typed[name] ?? ''}
              onChange={(event) => {
                const { value } = event.currentTarget;
                setTyped((was) => ({ ...was, [name]: clipToBytes(value) }));
              }}
            />
          </Stack>
        ))}
        <Group justify="flex-end">
          <Button variant="default" disabled={busy} onClick={() => onConnect({})}>
            Insert without connecting
          </Button>
          <Button loading={busy} onClick={() => onConnect(bindings())}>
            Insert
          </Button>
        </Group>
      </Stack>
    </Modal>
  );
}
