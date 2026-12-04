import { SegmentedControl, Text } from '@mantine/core';

import type { Step } from '@/types/generated';

import { TRANSFORM_DEFAULT_NAMES } from '../builderDraft';

import { type SettingProps } from './settingProps';

const FORMATS = [
  { value: 'json', label: 'JSON' },
  { value: 'text', label: 'Text' },
];

export function TransformFormatSetting({
  value: config,
  readOnly,
  onChange,
  labelSuffix,
}: SettingProps<Step['kindConfig']>) {
  const changeFormat = (next: 'json' | 'text') => {
    const other = TRANSFORM_DEFAULT_NAMES[next === 'json' ? 'text' : 'json'];
    const current = config.outputName ?? '';
    const outputName = current === other || current === '' ? TRANSFORM_DEFAULT_NAMES[next] : current;
    onChange({ ...config, outputFormat: next, outputName });
  };

  return (
    <>
      <Text size="sm" fw={500} mb={4}>
        Result
      </Text>
      <SegmentedControl
        size="xs"
        aria-label={`Result format${labelSuffix ?? ''}`}
        value={config.outputFormat ?? 'json'}
        disabled={readOnly}
        data={FORMATS}
        onChange={(value) => changeFormat(value === 'text' ? 'text' : 'json')}
      />
    </>
  );
}
