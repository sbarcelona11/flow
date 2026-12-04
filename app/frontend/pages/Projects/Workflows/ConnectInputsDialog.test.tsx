import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import { buildCompositeBlock } from 'test/factories/moduleBlock';
import { buildStep } from 'test/factories/step';
import { renderPage, screen, userEvent } from 'test/renderPage';

import type { BindingOption } from './canvas/connections';
import { ConnectInputsDialog } from './ConnectInputsDialog';
import type { PortSource } from './portBindings';

const block = buildCompositeBlock();

function show(
  options: BindingOption[] = [],
  steps = [buildStep({ id: 9, position: 9 })],
  initial?: Record<string, PortSource>,
) {
  const onConnect = vi.fn();
  renderPage(
    <ConnectInputsDialog
      block={block}
      options={options}
      steps={steps}
      initial={initial}
      startOutputs={[]}
      busy={false}
      problem={null}
      onConnect={onConnect}
      onClose={vi.fn()}
    />,
  );
  return onConnect;
}

describe('ConnectInputsDialog', () => {
  it('caps a typed value at the 4 KB the server allows, counted in bytes', async () => {
    const onConnect = show();
    const field = screen.getByRole('textbox', { name: 'invoice value' });

    // 3 bytes per character: 1,400 of them are 4,200 bytes, over the cap.
    await userEvent.click(field);
    await userEvent.paste('€'.repeat(1400));
    await userEvent.click(screen.getByRole('button', { name: 'Insert' }));

    const sent = (onConnect.mock.calls[0][0] as { invoice: { literal: string } }).invoice.literal;
    expect(new TextEncoder().encode(sent).length).toBeLessThanOrEqual(4096);
    expect(new TextEncoder().encode(sent).length).toBeGreaterThan(4090);
    expect(sent).toBe('€'.repeat(sent.length));
  });

  it('keeps an all-ASCII value of 4,096 characters whole', async () => {
    const onConnect = show();
    await userEvent.click(screen.getByRole('textbox', { name: 'invoice value' }));
    await userEvent.paste('a'.repeat(4096));
    await userEvent.click(screen.getByRole('button', { name: 'Insert' }));

    expect((onConnect.mock.calls[0][0] as { invoice: { literal: string } }).invoice.literal).toHaveLength(4096);
  });

  it('offers the earlier steps given as options', async () => {
    const onConnect = show([{ stepId: 1, stepName: 'Plan', port: 'plan.md', type: 'aixle/string@1', file: 'plan.md' }]);
    await userEvent.click(screen.getAllByLabelText('invoice')[0]);
    await userEvent.click(await screen.findByRole('option', { name: /Plan: plan.md/ }));
    await userEvent.click(screen.getByRole('button', { name: 'Insert' }));

    expect(onConnect).toHaveBeenCalledWith({ invoice: { output: { step: 1, file: 'plan.md' } } });
  });

  describe('opens the dialog with the preset chosen when some inputs are left', () => {
    it('shows an output source as the chosen option and sends it unchanged', async () => {
      const plan = { stepId: -1, stepName: 'Plan', port: 'plan', type: 'aixle/string@1', file: 'plan.md' };
      const onConnect = show([plan], undefined, { invoice: { output: { step: 'new-1', file: 'plan.md' } } });

      expect(screen.getByRole('combobox', { name: 'invoice' })).toHaveValue('Plan: plan (aixle/string@1)');
      await userEvent.click(screen.getByRole('button', { name: 'Insert' }));

      expect(onConnect).toHaveBeenCalledWith({ invoice: { output: { step: 'new-1', file: 'plan.md' } } });
    });

    it('shows a literal as the typed value', async () => {
      const onConnect = show([], undefined, { invoice: { literal: 'INV-1' } });

      expect(screen.getByRole('textbox', { name: 'invoice value' })).toHaveValue('INV-1');
      await userEvent.click(screen.getByRole('button', { name: 'Insert' }));

      expect(onConnect).toHaveBeenCalledWith({ invoice: { literal: 'INV-1' } });
    });
  });

  it('offers the output file a plain agent step declares, as the Bind to menu does', async () => {
    const agent = buildStep({
      id: 4,
      position: 4,
      name: 'Draft plan',
      outputAssetSpecs: [{ name: 'plan.md', assetType: 'file', required: true }],
    });
    const onConnect = show([], [agent]);
    await userEvent.click(screen.getAllByLabelText('invoice')[0]);
    await userEvent.click(await screen.findByRole('option', { name: /Draft plan: plan.md/ }));
    await userEvent.click(screen.getByRole('button', { name: 'Insert' }));

    expect(onConnect).toHaveBeenCalledWith({ invoice: { output: { step: 4, file: 'plan.md' } } });
  });
});
