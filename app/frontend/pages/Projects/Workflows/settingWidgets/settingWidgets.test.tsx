import '@testing-library/jest-dom/vitest';
import { type ComponentType, useState } from 'react';
import { describe, expect, it, vi } from 'vitest';

import type { Step } from '@/types/generated';
import { renderPage, screen, userEvent } from 'test/renderPage';

import { draftDataStep } from '../builderDraft';

import { ApprovalTimeoutSetting } from './ApprovalTimeoutSetting';
import { HttpTimeoutSetting } from './HttpTimeoutSetting';
import type { SettingProps } from './settingProps';
import { TransformFormatSetting } from './TransformFormatSetting';
import { WaitSetting } from './WaitSetting';

type KindConfig = Step['kindConfig'];

function Harness({
  widget: Widget,
  initial,
  onChange,
  labelSuffix,
  compact,
}: {
  widget: ComponentType<SettingProps<KindConfig>>;
  initial: KindConfig;
  onChange: (next: KindConfig) => void;
  labelSuffix?: string;
  compact?: boolean;
}) {
  const [value, setValue] = useState(initial);
  return (
    <Widget
      stepId={1}
      value={value}
      readOnly={false}
      labelSuffix={labelSuffix}
      compact={compact}
      onChange={(next) => {
        onChange(next);
        setValue(next);
      }}
    />
  );
}

const last = (onChange: ReturnType<typeof vi.fn>) => onChange.mock.calls.at(-1)?.[0];

describe('Projects/Workflows/settingWidgets', () => {
  it('writes the wait delay in seconds and clamps it to the allowed range', async () => {
    const onChange = vi.fn();
    renderPage(<Harness widget={WaitSetting} initial={{ delaySeconds: 3600 }} onChange={onChange} />);

    const hours = screen.getByRole('textbox', { name: 'Hours' });
    const minutes = screen.getByRole('textbox', { name: 'Minutes' });
    await userEvent.clear(hours);
    await userEvent.type(hours, '2');
    await userEvent.clear(minutes);
    await userEvent.type(minutes, '30');
    expect(last(onChange)).toEqual({ delaySeconds: 9000 });

    await userEvent.clear(hours);
    await userEvent.type(hours, '999');
    await userEvent.click(minutes);
    expect(last(onChange)).toEqual({ delaySeconds: 518400 });

    await userEvent.clear(hours);
    await userEvent.clear(minutes);
    await userEvent.click(hours);
    expect(last(onChange)).toEqual({ delaySeconds: 60 });
    expect(minutes).toHaveValue('1');
  });

  it('switches a wait between a delay and a context key', async () => {
    const onChange = vi.fn();
    renderPage(<Harness widget={WaitSetting} initial={{ delaySeconds: 5400 }} onChange={onChange} />);

    await userEvent.click(screen.getByRole('radio', { name: 'Until the time in shared context key' }));
    expect(last(onChange)).toEqual({ untilContextKey: '' });
    await userEvent.type(screen.getByRole('textbox', { name: 'Shared context key' }), 'release.go_live_at');
    expect(last(onChange)).toEqual({ untilContextKey: 'release.go_live_at' });

    await userEvent.click(screen.getByRole('radio', { name: 'For' }));
    expect(last(onChange)).toEqual({ delaySeconds: 3600 });
    expect(screen.getByRole('textbox', { name: 'Hours' })).toHaveValue('1');
  });

  it('keeps reviewers and other keys when the approval timeout changes', async () => {
    const onChange = vi.fn();
    const initial: KindConfig = {
      timeoutSeconds: 86400,
      onTimeout: 'fail',
      reviewers: [{ type: 'user', id: 4 }],
      allowEdit: true,
      maxRevisions: 2,
    };
    renderPage(<Harness widget={ApprovalTimeoutSetting} initial={initial} onChange={onChange} />);

    const hours = screen.getByRole('textbox', { name: 'Expires after (hours)' });
    await userEvent.clear(hours);
    await userEvent.type(hours, '2');
    await userEvent.click(screen.getByRole('combobox', { name: 'If no one decides' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Skip' }));

    expect(last(onChange)).toEqual({ ...initial, timeoutSeconds: 7200, onTimeout: 'skip' });
    expect(screen.getByText('The workflow continues without this step when the time runs out.')).toBeInTheDocument();
  });

  it('sets the transform output format and its output name together', async () => {
    const onChange = vi.fn();
    const initial = draftDataStep([], 'transform').kindConfig;
    const { unmount } = renderPage(
      <TransformFormatSetting stepId={1} value={initial} readOnly={false} onChange={onChange} />,
    );

    await userEvent.click(screen.getByRole('radio', { name: 'Text' }));
    expect(last(onChange)).toEqual({
      kindConfig: { ...initial, outputFormat: 'text', outputName: 'result.txt' },
      outputAssetSpecs: [{ name: 'result.txt', assetType: 'file', required: true, namePattern: null }],
    });
    unmount();

    renderPage(
      <TransformFormatSetting
        stepId={1}
        value={{ ...initial, outputName: 'totals.json' }}
        readOnly={false}
        onChange={onChange}
      />,
    );
    await userEvent.click(screen.getByRole('radio', { name: 'Text' }));
    expect(last(onChange)).toMatchObject({
      kindConfig: { outputFormat: 'text', outputName: 'totals.json' },
      outputAssetSpecs: [{ name: 'totals.json' }],
    });
  });

  it('shows a change made elsewhere', () => {
    const props = { stepId: 1, readOnly: false, onChange: vi.fn() };
    const { rerender } = renderPage(
      <>
        <WaitSetting {...props} value={{ delaySeconds: 3600 }} />
        <ApprovalTimeoutSetting {...props} value={{ timeoutSeconds: 3600, onTimeout: 'fail' }} />
        <HttpTimeoutSetting {...props} value={{ timeoutSeconds: 30 }} />
      </>,
    );

    rerender(
      <>
        <WaitSetting {...props} value={{ delaySeconds: 9000 }} />
        <ApprovalTimeoutSetting {...props} value={{ timeoutSeconds: 18000, onTimeout: 'skip' }} />
        <HttpTimeoutSetting {...props} value={{ timeoutSeconds: 45 }} />
      </>,
    );

    expect(screen.getByRole('textbox', { name: 'Hours' })).toHaveValue('2');
    expect(screen.getByRole('textbox', { name: 'Minutes' })).toHaveValue('30');
    expect(screen.getByRole('textbox', { name: 'Expires after (hours)' })).toHaveValue('5');
    expect(screen.getByRole('combobox', { name: 'If no one decides' })).toHaveValue('Skip');
    expect(screen.getByRole('textbox', { name: 'Timeout (seconds)' })).toHaveValue('45');
  });

  it('labels each field with the step name when given a suffix', () => {
    const props = { stepId: 1, readOnly: false, onChange: vi.fn(), labelSuffix: ' of Hold', compact: true };
    renderPage(
      <>
        <WaitSetting {...props} value={{ delaySeconds: 3600 }} />
        <WaitSetting {...props} stepId={2} value={{ untilContextKey: 'release.go_live_at' }} />
        <ApprovalTimeoutSetting {...props} value={{ timeoutSeconds: 3600, onTimeout: 'fail' }} />
        <TransformFormatSetting {...props} value={{ outputFormat: 'json' }} />
        <HttpTimeoutSetting {...props} value={{ timeoutSeconds: 30 }} />
      </>,
    );

    expect(screen.getByRole('textbox', { name: 'Hours of Hold' })).toBeInTheDocument();
    expect(screen.getByRole('textbox', { name: 'Minutes of Hold' })).toBeInTheDocument();
    expect(screen.getByRole('textbox', { name: 'Shared context key of Hold' })).toHaveValue('release.go_live_at');
    expect(screen.getByRole('textbox', { name: 'Expires after (hours) of Hold' })).toBeInTheDocument();
    expect(screen.getByRole('combobox', { name: 'If no one decides of Hold' })).toBeInTheDocument();
    expect(screen.getByRole('radiogroup', { name: 'Result format of Hold' })).toBeInTheDocument();
    expect(screen.getByRole('textbox', { name: 'Timeout (seconds) of Hold' })).toBeInTheDocument();
    expect(screen.queryByText('The workflow run stops when the time runs out.')).not.toBeInTheDocument();
    expect(screen.queryByText(/The run resumes at the time stored under this key/)).not.toBeInTheDocument();
  });
});
