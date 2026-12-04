import { NumberInput, SegmentedControl, TextInput } from '@mantine/core';
import { useState } from 'react';

import type { Step } from '@/types/generated';

import { CONTROL_STEP_MAX_SECONDS } from '../builderDraft';
import classes from '../BuilderPage.module.css';
import { INPUT_STYLES } from '../inputStyles';

import { type SettingProps, suffixed } from './settingProps';

const MAX_HOURS = CONTROL_STEP_MAX_SECONDS / 3600;

const WAIT_MODES = [
  { value: 'for', label: 'For' },
  { value: 'until', label: 'Until the time in shared context key' },
];

type KindConfig = Step['kindConfig'];

const asNumber = (value: string | number) => (typeof value === 'number' ? value : 0);

function WaitDuration({
  seconds,
  readOnly,
  onChange,
  labelSuffix,
}: {
  seconds: number;
  readOnly: boolean;
  onChange: (next: KindConfig) => void;
  labelSuffix?: string;
}) {
  const [hours, setHours] = useState<string | number>(Math.floor(seconds / 3600));
  const [minutes, setMinutes] = useState<string | number>(Math.floor((seconds % 3600) / 60));
  const [shownSeconds, setShownSeconds] = useState(seconds);
  const atMax = typeof hours === 'number' && hours >= MAX_HOURS;
  const shownMinutes = atMax ? 0 : minutes;

  if (seconds !== shownSeconds) {
    setShownSeconds(seconds);
    if (asNumber(hours) * 3600 + asNumber(shownMinutes) * 60 !== seconds) {
      setHours(Math.floor(seconds / 3600));
      setMinutes(Math.floor((seconds % 3600) / 60));
    }
  }

  const commitIfValid = (nextHours: string | number, nextMinutes: string | number) => {
    if (typeof nextHours !== 'number' || typeof nextMinutes !== 'number') return;
    const total = nextHours * 3600 + nextMinutes * 60;
    if (total >= 60 && total <= CONTROL_STEP_MAX_SECONDS) onChange({ delaySeconds: total });
  };

  const commitOnBlur = () => {
    const raw = asNumber(hours) * 3600 + asNumber(shownMinutes) * 60;
    const total = Math.min(CONTROL_STEP_MAX_SECONDS, Math.max(60, raw));
    setHours(Math.floor(total / 3600));
    setMinutes(Math.floor((total % 3600) / 60));
    onChange({ delaySeconds: total });
  };

  return (
    <div className={classes.field2Col} style={{ marginTop: 10 }}>
      <NumberInput
        label="Hours"
        aria-label={suffixed('Hours', labelSuffix)}
        value={hours}
        min={0}
        max={MAX_HOURS}
        allowDecimal={false}
        allowNegative={false}
        clampBehavior="blur"
        disabled={readOnly}
        onChange={(value) => {
          setHours(value);
          commitIfValid(value, typeof value === 'number' && value >= MAX_HOURS ? 0 : minutes);
        }}
        onBlur={commitOnBlur}
        styles={INPUT_STYLES}
      />
      <NumberInput
        label="Minutes"
        aria-label={suffixed('Minutes', labelSuffix)}
        value={shownMinutes}
        min={0}
        max={59}
        allowDecimal={false}
        allowNegative={false}
        clampBehavior="blur"
        disabled={readOnly || atMax}
        onChange={(value) => {
          setMinutes(value);
          commitIfValid(hours, value);
        }}
        onBlur={commitOnBlur}
        styles={INPUT_STYLES}
      />
    </div>
  );
}

export function WaitSetting({
  value: config,
  readOnly,
  onChange,
  labelSuffix,
  compact = false,
}: SettingProps<KindConfig>) {
  const mode = config.untilContextKey === undefined ? 'for' : 'until';

  return (
    <>
      <SegmentedControl
        data={WAIT_MODES}
        value={mode}
        disabled={readOnly}
        aria-label={suffixed('Wait', labelSuffix)}
        onChange={(next) => onChange(next === 'for' ? { delaySeconds: 3600 } : { untilContextKey: '' })}
      />
      {mode === 'for' ? (
        <WaitDuration
          seconds={config.delaySeconds ?? 3600}
          readOnly={readOnly}
          onChange={onChange}
          labelSuffix={labelSuffix}
        />
      ) : (
        <div style={{ marginTop: 10 }}>
          <TextInput
            label="Shared context key"
            aria-label={suffixed('Shared context key', labelSuffix)}
            placeholder="e.g. release.go_live_at"
            value={config.untilContextKey ?? ''}
            disabled={readOnly}
            onChange={(e) => onChange({ untilContextKey: e.currentTarget.value })}
            styles={INPUT_STYLES}
          />
          {!compact && (
            <div className={classes.consequence}>
              The run resumes at the time stored under this key. A time already past resumes at once.
            </div>
          )}
        </div>
      )}
    </>
  );
}
