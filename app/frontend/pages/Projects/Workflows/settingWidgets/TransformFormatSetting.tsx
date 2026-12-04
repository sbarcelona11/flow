import { SegmentedControl, Text } from '@mantine/core';

import type { Step } from '@/types/generated';

import { type TransformFormatPatch, withTransformFormat } from '../builderDraft';

import { type SettingProps } from './settingProps';

const FORMATS = [
  { value: 'json', label: 'JSON' },
  { value: 'text', label: 'Text' },
];

type Props = Omit<SettingProps<Step['kindConfig']>, 'onChange'> & { onChange: (patch: TransformFormatPatch) => void };

export function TransformFormatSetting({ value: config, readOnly, onChange, labelSuffix }: Props) {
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
        onChange={(value) => onChange(withTransformFormat(config, value === 'text' ? 'text' : 'json'))}
      />
    </>
  );
}
