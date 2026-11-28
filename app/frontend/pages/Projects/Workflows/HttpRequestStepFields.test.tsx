import '@testing-library/jest-dom/vitest';
import { useState } from 'react';
import { describe, expect, it, vi } from 'vitest';

import type { ConfigItemPicker, Step } from '@/types/generated';
import { buildStep } from 'test/factories/step';
import { renderPage, screen, userEvent } from 'test/renderPage';

import { draftDataStep } from './builderDraft';
import { HttpRequestStepFields } from './HttpRequestStepFields';

const configItems: ConfigItemPicker[] = [
  { id: 7, name: 'API_KEY', itemType: 'secret' },
  { id: 8, name: 'REGION', itemType: 'variable' },
];

function Harness({ onChange, readOnly = false }: { onChange: (f: string, v: unknown) => void; readOnly?: boolean }) {
  const [step, setStep] = useState<Step>(buildStep({ ...draftDataStep([], 'http_request'), id: -1 }));
  return (
    <HttpRequestStepFields
      step={step}
      readOnly={readOnly}
      configItems={configItems}
      projectId={7}
      onFieldChange={(field, value) => {
        onChange(field, value);
        setStep((was) => ({ ...was, [field]: value }) as Step);
      }}
    />
  );
}

const last = (onChange: ReturnType<typeof vi.fn>) =>
  onChange.mock.calls.filter(([field]) => field === 'kindConfig').at(-1)?.[1];

describe('Projects/Workflows/HttpRequestStepFields', () => {
  it('sets a URL, a query value and a secret', async () => {
    const onChange = vi.fn();
    renderPage(<Harness onChange={onChange} />);

    const url = screen.getByRole('textbox', { name: 'URL' });
    await userEvent.clear(url);
    await userEvent.type(url, 'https://api.example.com/items');
    await userEvent.click(screen.getByRole('button', { name: 'Add query parameter' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Query parameter name 1' }), 'lang');
    await userEvent.type(screen.getByRole('textbox', { name: 'Query parameter value 1' }), 'en');
    await userEvent.click(screen.getByRole('combobox', { name: 'Secret' }));
    await userEvent.click(await screen.findByRole('option', { name: 'API_KEY' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Secret prefix' }), 'Bearer ');

    expect(last(onChange)).toEqual({
      target: 'http_request',
      method: 'GET',
      arguments: { url: 'https://api.example.com/items', query: { lang: 'en' } },
      effect: 'read',
      timeoutSeconds: 30,
      maxBytes: 1048576,
      outputName: 'response.json',
      secretId: 7,
      secretHeader: 'Authorization',
      secretPrefix: 'Bearer ',
    });
  });

  it('offers only secret config items', async () => {
    renderPage(<Harness onChange={vi.fn()} />);

    await userEvent.click(screen.getByRole('combobox', { name: 'Secret' }));

    expect(await screen.findByRole('option', { name: 'API_KEY' })).toBeInTheDocument();
    expect(screen.getByRole('option', { name: 'None' })).toBeInTheDocument();
    expect(screen.queryByRole('option', { name: 'REGION' })).not.toBeInTheDocument();
  });

  it('stores the largest answer in bytes and the timeout in seconds', async () => {
    const onChange = vi.fn();
    renderPage(<Harness onChange={onChange} />);

    const size = screen.getByRole('textbox', { name: 'Largest answer (KB)' });
    await userEvent.clear(size);
    await userEvent.type(size, '2');
    const timeout = screen.getByRole('textbox', { name: 'Timeout (seconds)' });
    await userEvent.clear(timeout);
    await userEvent.type(timeout, '5');

    expect(last(onChange)).toMatchObject({ maxBytes: 2048, timeoutSeconds: 5 });
  });

  it('says a secret goes only to an allowed host, and links to the setting', () => {
    renderPage(<Harness onChange={vi.fn()} />);

    expect(
      screen.getByText("A secret is sent only to a host on this project's allowed list (Project settings)."),
    ).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Edit allowed hosts' })).toHaveAttribute(
      'href',
      '/company/projects/7/settings',
    );
    expect(screen.getByText('Read')).toBeInTheDocument();
  });

  it('drops an emptied secret header and hides the settings link from a viewer', async () => {
    const onChange = vi.fn();
    const { unmount } = renderPage(<Harness onChange={onChange} />);
    await userEvent.click(screen.getByRole('combobox', { name: 'Secret' }));
    await userEvent.click(await screen.findByRole('option', { name: 'API_KEY' }));
    await userEvent.clear(screen.getByRole('textbox', { name: 'Secret header' }));

    expect(last(onChange)).not.toHaveProperty('secretHeader');
    unmount();

    renderPage(<Harness onChange={vi.fn()} readOnly />);
    expect(screen.queryByRole('link', { name: 'Edit allowed hosts' })).not.toBeInTheDocument();
  });

  it('lets the secret header be retyped from empty without snapping back to the default', async () => {
    const onChange = vi.fn();
    renderPage(<Harness onChange={onChange} />);
    await userEvent.click(screen.getByRole('combobox', { name: 'Secret' }));
    await userEvent.click(await screen.findByRole('option', { name: 'API_KEY' }));

    const header = screen.getByRole('textbox', { name: 'Secret header' });
    await userEvent.clear(header);
    await userEvent.type(header, 'X-Api-Key');
    expect(header).toHaveValue('X-Api-Key');
    expect(last(onChange)).toMatchObject({ secretHeader: 'X-Api-Key' });

    await userEvent.clear(header);
    await userEvent.tab();
    expect(last(onChange)).not.toHaveProperty('secretHeader');
    expect(header).toHaveValue('');
    expect(header).toHaveAttribute('placeholder', 'Authorization');
  });
});
