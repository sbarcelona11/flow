import '@testing-library/jest-dom/vitest';
import { describe, expect, it } from 'vitest';

import { fireEvent, renderAuthedPage, screen, userEvent } from 'test/renderPage';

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

describe('AiGeneratedBadge against a drifting server shape', () => {
  it.each(['false', 'true', 1, {}, null])('shows nothing when aiGenerated is %j', (aiGenerated) => {
    renderAuthedPage(<AiGeneratedBadge provenance={{ ...made, aiGenerated } as never} />);

    expect(screen.queryByText('AI-generated')).not.toBeInTheDocument();
  });

  it('leaves out a maker or model that is not a string instead of throwing', async () => {
    renderAuthedPage(
      <AiGeneratedBadge provenance={{ generatedBy: 42, model: { a: 1 }, aiGenerated: true } as never} />,
    );

    await userEvent.hover(screen.getByText('AI-generated'));
    expect(await screen.findByRole('tooltip')).toHaveTextContent(/^Made by\s*$/);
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

  it('falls back to plain text, not a second link, when the image fails to load', () => {
    renderAuthedPage(<AssetImagePreview asset={file} />);

    fireEvent.error(screen.getByRole('img', { name: 'image.png' }));

    expect(screen.queryByRole('img')).not.toBeInTheDocument();
    expect(screen.getByText('Preview unavailable')).toBeInTheDocument();
    expect(screen.queryByRole('link')).not.toBeInTheDocument();
  });
});
