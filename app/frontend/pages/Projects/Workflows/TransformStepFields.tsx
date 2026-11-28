import { SegmentedControl, Text, Textarea, TextInput } from '@mantine/core';

import type { Step } from '@/types/generated';

import { EFFECT_LABELS, EFFECT_TEXTS } from 'shared/lib/actionEffects';

import { actionOutputSpecs } from './builderDraft';
import classes from './BuilderPage.module.css';
import { INPUT_STYLES } from './inputStyles';
import { KeyValueRows } from './KeyValueRows';

export const EXPRESSION_MAX = 4096;

const DEFAULT_NAMES = { json: 'result.json', text: 'result.txt' } as const;
const FUNCTIONS = 'sum, avg, min, max, round, diff, pct_change, format_date, to_string, join';

interface Props {
  step: Pick<Step, 'id' | 'kindConfig'>;
  readOnly: boolean;
  onFieldChange: (field: string, value: unknown) => void;
}

export function TransformStepFields({ step, readOnly, onFieldChange }: Props) {
  const config = step.kindConfig;
  const format = config.outputFormat ?? 'json';
  const expression = config.expression ?? '';
  const names = Object.keys(config.arguments ?? {});

  const update = (patch: Partial<Step['kindConfig']>) => onFieldChange('kindConfig', { ...config, ...patch });

  const changeName = (name: string) => {
    update({ outputName: name });
    onFieldChange('outputAssetSpecs', actionOutputSpecs(name.trim() || DEFAULT_NAMES[format]));
  };

  const changeFormat = (next: 'json' | 'text') => {
    const other = DEFAULT_NAMES[next === 'json' ? 'text' : 'json'];
    const current = config.outputName ?? '';
    const outputName = current === other || current === '' ? DEFAULT_NAMES[next] : current;
    update({ outputFormat: next, outputName });
    onFieldChange('outputAssetSpecs', actionOutputSpecs(outputName));
  };

  return (
    <>
      <div style={{ marginBottom: 12 }}>
        <Text size="sm" fw={500} mb={4}>
          Inputs
        </Text>
        <KeyValueRows
          key={step.id}
          noun="input"
          value={config.arguments ?? {}}
          readOnly={readOnly}
          valuePlaceholder="{{output:…}} or {{context:…}}"
          onChange={(args) => update({ arguments: args })}
        />
        <div className={classes.consequence}>
          Use an output or a start value, for example {'{{context:input.region}}'}
        </div>
      </div>

      <div style={{ marginBottom: 12 }}>
        <Textarea
          label="Expression"
          value={expression}
          disabled={readOnly}
          autosize
          minRows={3}
          maxRows={12}
          styles={{
            ...INPUT_STYLES,
            input: { ...INPUT_STYLES.input, fontFamily: 'var(--mantine-font-family-monospace)' },
          }}
          onChange={(e) => update({ expression: e.currentTarget.value })}
        />
        <Text size="xs" c={expression.length > EXPRESSION_MAX ? 'red' : 'dimmed'} ta="right">
          {`${expression.length} / ${EXPRESSION_MAX}`}
        </Text>
        <div className={classes.consequence}>
          {names.length > 0
            ? `Inputs you can use: ${names.join(', ')}. Name one in the expression to read its value.`
            : 'Add inputs above, then use each by its name in the expression.'}
        </div>
        <div className={classes.consequence}>Functions: {FUNCTIONS}, and the JMESPath built-ins.</div>
      </div>

      <div style={{ marginBottom: 12 }}>
        <Text size="sm" fw={500} mb={4}>
          Result
        </Text>
        <SegmentedControl
          size="xs"
          aria-label="Result format"
          value={format}
          disabled={readOnly}
          data={[
            { value: 'json', label: 'JSON' },
            { value: 'text', label: 'Text' },
          ]}
          onChange={(value) => changeFormat(value as 'json' | 'text')}
        />
        <TextInput
          mt={8}
          label="Output name"
          value={config.outputName ?? DEFAULT_NAMES[format]}
          disabled={readOnly}
          styles={INPUT_STYLES}
          onChange={(e) => changeName(e.currentTarget.value)}
        />
        <div className={classes.consequence}>The result is saved to this file for later steps.</div>
      </div>

      <div>
        <Text size="sm" fw={500}>
          Effect
        </Text>
        <Text size="sm">{EFFECT_LABELS.read}</Text>
        <div className={classes.consequence}>{EFFECT_TEXTS.read}</div>
      </div>
    </>
  );
}
