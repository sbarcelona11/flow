import type { CompanyBlock } from '@/types/generated';

export const buildCompanyBlock = (overrides: Partial<CompanyBlock> = {}): CompanyBlock => ({
  key: 'acme/lookup@1',
  label: 'Lookup',
  description: null,
  executor: 'action',
  effect: 'read',
  version: 1,
  source: 'company',
  ports: { in: {}, out: { items: 'aixle/string@1' } },
  package: { ref: 'acme/crm@1', namespace: 'acme', slug: 'crm', version: 1, name: 'Crm' },
  state: 'available',
  installedVersion: null,
  installId: null,
  usedBy: 0,
  available: true,
  unavailableReason: null,
  ...overrides,
});
