import { NumberInput } from '@mantine/core';

import type { Step } from '@/types/generated';

import { INPUT_STYLES } from '../inputStyles';

import { type SettingProps, suffixed } from './settingProps';

export function HttpTimeoutSetting({
  value: config,
  readOnly,
  onChange,
  labelSuffix,
}: SettingProps<Step['kindConfig']>) {
  return (
    <NumberInput
      label="Timeout (seconds)"
      aria-label={suffixed('Timeout (seconds)', labelSuffix)}
      min={1}
      max={60}
      allowDecimal={false}
      value={config.timeoutSeconds ?? ''}
      disabled={readOnly}
      styles={INPUT_STYLES}
      onChange={(value) => {
        if (typeof value === 'number') {
          onChange({ ...config, timeoutSeconds: Math.round(value) });
          return;
        }
        const rest = { ...config };
        delete rest.timeoutSeconds;
        onChange(rest);
      }}
    />
  );
}
