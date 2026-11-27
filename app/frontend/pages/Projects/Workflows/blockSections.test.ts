import { describe, expect, it } from 'vitest';

import { buildAixleBlock } from 'test/factories/aixleBlock';
import { buildCompanyBlock } from 'test/factories/companyBlock';
import { buildBlock } from 'test/factories/moduleBlock';

import { aixleAsBlock, librarySections, withAixle } from './blockSections';

describe('Projects/Workflows/blockSections: librarySections', () => {
  it('keeps what can be inserted and an unusable project block for its reason', () => {
    const sections = librarySections(
      [
        buildBlock({ key: 'local/a@1' }),
        buildBlock({ key: 'local/agent@1', executor: 'agent', target: null }),
        buildBlock({ key: 'local/b@1', status: 'invalid', available: false, unavailableReason: 'broken' }),
      ],
      [buildCompanyBlock()],
      [buildAixleBlock()],
      '',
    );

    expect(sections.project.map((b) => b.key)).toEqual(['local/a@1', 'local/b@1']);
    expect(sections.aixle.map((b) => b.key)).toEqual(['aixle/draft-with-agent@1']);
    expect(sections.company).toHaveLength(1);
  });

  it('searches label and description in every source, ignoring case and surrounding spaces', () => {
    const sections = librarySections(
      [buildBlock({ label: 'Invoice lookup' }), buildBlock({ key: 'local/x@1', label: 'Other' })],
      [buildCompanyBlock({ description: 'Finds INVOICES' })],
      [buildAixleBlock({ label: 'Send invoice' }), buildAixleBlock({ key: 'aixle/b@1', label: 'Nope' })],
      ' invoice ',
    );

    expect([sections.project.length, sections.company.length, sections.aixle.length]).toEqual([1, 1, 1]);
  });
});

describe('Projects/Workflows/blockSections: aixleAsBlock', () => {
  it('makes a composite block the insertion path can expand, with one input per port', () => {
    const block = aixleAsBlock(buildAixleBlock());

    expect(block.key).toBe('aixle/draft-with-agent@1');
    expect(Object.keys(block.composite?.ports.in ?? {})).toEqual(['brief']);
    expect(block.composite?.ports.in.brief?.type).toBe('aixle/string@1');
  });

  it('keeps the out ports the entry names', () => {
    const block = aixleAsBlock(buildAixleBlock());

    expect(block.ports).toEqual({ in: { brief: 'aixle/string@1' }, out: { draft: 'aixle/file@1' } });
    expect(block.composite?.ports.out.draft?.type).toBe('aixle/file@1');
  });
});

describe('Projects/Workflows/blockSections: withAixle', () => {
  it('adds the Aixle blocks after the project ones', () => {
    const merged = withAixle([buildBlock({ key: 'local/a@1' })], [buildAixleBlock()]);

    expect(merged.map((b) => b.key)).toEqual(['local/a@1', 'aixle/draft-with-agent@1']);
  });
});
