import { NumberInput, Select } from '@mantine/core';
import { useId, useState } from 'react';

import type { Step } from '@/types/generated';

import { CONTROL_STEP_MAX_SECONDS } from '../builderDraft';
import classes from '../BuilderPage.module.css';
import { INPUT_STYLES } from '../inputStyles';

import { type SettingProps, suffixed } from './settingProps';

const MAX_HOURS = CONTROL_STEP_MAX_SECONDS / 3600;

const ON_TIMEOUT_OPTIONS = [
  { value: 'fail', label: 'Fail' },
  { value: 'skip', label: 'Skip' },
];

export function ApprovalTimeoutSetting({
  stepId,
  value: config,
  readOnly,
  onChange,
  labelSuffix,
  compact = false,
}: SettingProps<Step['kindConfig']>) {
  const id = `approval-hours-${stepId}-${useId()}`;
  const seconds = config.timeoutSeconds ?? 0;
  const [hours, setHours] = useState<string | number>(seconds / 3600);
  const [shownSeconds, setShownSeconds] = useState(seconds);
  if (seconds !== shownSeconds) {
    setShownSeconds(seconds);
    if (hours !== seconds / 3600) setHours(seconds / 3600);
  }

  return (
    <>
      <label className={classes.fieldLabel} htmlFor={id}>
        Expires after (hours)
      </label>
      <NumberInput
        id={id}
        aria-label={suffixed('Expires after (hours)', labelSuffix)}
        value={hours}
        min={1}
        max={MAX_HOURS}
        allowDecimal={false}
        allowNegative={false}
        clampBehavior="blur"
        disabled={readOnly}
        onChange={(next) => {
          setHours(next);
          if (typeof next === 'number') onChange({ ...config, timeoutSeconds: next * 3600 });
        }}
        styles={INPUT_STYLES}
      />
      <div style={{ marginTop: 10 }}>
        <label className={classes.fieldLabel}>If no one decides</label>
        <Select
          data={ON_TIMEOUT_OPTIONS}
          value={config.onTimeout ?? 'fail'}
          onChange={(v) => onChange({ ...config, onTimeout: v === 'skip' ? 'skip' : 'fail' })}
          disabled={readOnly}
          allowDeselect={false}
          aria-label={`If no one decides${labelSuffix ?? ''}`}
          styles={INPUT_STYLES}
        />
        {!compact && (
          <div className={classes.consequence}>
            {config.onTimeout === 'skip'
              ? 'The workflow continues without this step when the time runs out.'
              : 'The workflow run stops when the time runs out.'}
          </div>
        )}
      </div>
    </>
  );
}
