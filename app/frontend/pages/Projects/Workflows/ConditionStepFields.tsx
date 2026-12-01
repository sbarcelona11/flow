import { Text, Textarea } from '@mantine/core';

import type { Step } from '@/types/generated';

import classes from './BuilderPage.module.css';
import { INPUT_STYLES } from './inputStyles';
import { KeyValueRows } from './KeyValueRows';
import { EXPRESSION_MAX } from './TransformStepFields';

const FUNCTIONS = 'sum, avg, min, max, round, diff, pct_change, format_date, to_string, join';

interface Props {
  step: Pick<Step, 'id' | 'kindConfig'>;
  readOnly: boolean;
  onFieldChange: (field: string, value: unknown) => void;
}

export function ConditionStepFields({ step, readOnly, onFieldChange }: Props) {
  const config = step.kindConfig;
  const expression = config.expression ?? '';
  const names = Object.keys(config.arguments ?? {});

  const update = (patch: Partial<Step['kindConfig']>) => onFieldChange('kindConfig', { ...config, ...patch });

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
          label="Condition"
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
        <div className={classes.consequence}>Gives true or false. Steps on the other branch are skipped.</div>
        <div className={classes.consequence}>
          {names.length > 0
            ? `Inputs you can use: ${names.join(', ')}. Name one in the expression to read its value.`
            : 'Add inputs above, then use each by its name in the expression.'}
        </div>
        <div className={classes.consequence}>Functions: {FUNCTIONS}, and the JMESPath built-ins.</div>
      </div>

      <div>
        <Text size="sm" fw={500}>
          Branches
        </Text>
        <div className={classes.consequence}>
          Connect the then and else handles on the canvas to the steps that run on each branch.
        </div>
      </div>
    </>
  );
}
