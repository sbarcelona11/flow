import '@testing-library/jest-dom/vitest';
import { describe, expect, it } from 'vitest';

import { renderAuthedPage, screen, userEvent } from 'test/renderPage';

import { AiGeneratedBadge } from './AiGeneratedBadge';
import { AssetImagePreview } from './AssetImagePreview';

const made = { generatedBy: 'Gemini / generate_image', model: 'gemini-2.5-flash-image', aiGenerated: true };

describe('AiGeneratedBadge', () => {
  it('names the file as AI-generated and says who made it on hover', async () => {
    renderAuthedPage(<AiGeneratedBadge provenance={made} />);

    expect(screen.getByLabelText(/^AI-generated\. Made by Gemini/)).toBeInTheDocument();
    await userEvent.hover(screen.getByText('AI-generated'));
    expect(await screen.findByRole('tooltip')).toHaveTextContent(
      'Made by Gemini / generate_image with gemini-2.5-flash-image',
    );
  });

  it('is plain text, so a hostile model name never becomes markup', async () => {
    const model = '<img src=x onerror=alert(1)>';
    renderAuthedPage(<AiGeneratedBadge provenance={{ ...made, model }} />);

    await userEvent.hover(screen.getByText('AI-generated'));
    expect(await screen.findByRole('tooltip')).toHaveTextContent(`with ${model}`);
    expect(screen.queryByRole('img', { hidden: true })).not.toBeInTheDocument();
    expect(document.body.innerHTML).not.toMatch(/<(img|script)/i);
  });

  it('clips a very long model name', async () => {
    renderAuthedPage(<AiGeneratedBadge provenance={{ ...made, model: 'm'.repeat(500) }} />);

    await userEvent.hover(screen.getByText('AI-generated'));
    expect((await screen.findByRole('tooltip')).textContent?.length).toBeLessThan(200);
  });

  it.each([null, { ...made, aiGenerated: false }])('renders nothing for %j', (provenance) => {
    renderAuthedPage(<AiGeneratedBadge provenance={provenance} />);

    expect(screen.queryByText('AI-generated')).not.toBeInTheDocument();
  });
});

describe('AssetImagePreview', () => {
  const file = { name: 'image.png', contentType: 'image/png', downloadUrl: '/files/image.png' };

  it.each(['image/png', 'image/jpeg', 'image/webp'])('boxes in a %s preview and loads it lazily', (contentType) => {
    renderAuthedPage(<AssetImagePreview asset={{ ...file, contentType }} />);

    const img = screen.getByRole('img', { name: 'image.png' });
    expect(img).toHaveAttribute('src', '/files/image.png');
    expect(img).toHaveAttribute('loading', 'lazy');
    expect(img).toHaveStyle({ maxWidth: '240px', maxHeight: '160px' });
  });

  it.each(['application/pdf', 'image/svg+xml', 'image/gif', null])('draws no image for %s', (contentType) => {
    renderAuthedPage(<AssetImagePreview asset={{ ...file, contentType }} />);

    expect(screen.queryByRole('img')).not.toBeInTheDocument();
  });

  it('draws no image without a download link', () => {
    renderAuthedPage(<AssetImagePreview asset={{ ...file, downloadUrl: undefined }} />);

    expect(screen.queryByRole('img')).not.toBeInTheDocument();
  });
});
