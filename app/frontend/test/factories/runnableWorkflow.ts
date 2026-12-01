import type RunnableWorkflow from '@/types/generated/RunnableWorkflow';

export const buildRunnableWorkflow = (overrides: Partial<RunnableWorkflow> = {}): RunnableWorkflow => ({
  id: 7,
  name: 'Client report',
  inputs: [{ name: 'client_name', label: 'Client', type: 'aixle/string@1', required: true, default: null }],
  outputs: [{ stepKey: '12', stepName: 'Write the report', outputName: 'report.md', type: 'aixle/string@1' }],
  effect: 'read',
  estimate: { cents: 0, agents: false },
  ...overrides,
});
