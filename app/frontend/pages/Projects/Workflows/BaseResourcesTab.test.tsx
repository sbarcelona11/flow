import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import { renderPage, screen } from 'test/renderPage';

import { BaseResourcesTab } from './BaseResourcesTab';

const workflow = {
  inheritAllProjectResources: false,
  baseToolIds: [],
  baseSkillIds: [],
  baseMCPServerIds: [],
  baseAssetIds: [],
  baseRepositoryIds: [],
  baseConfigItemIds: [],
  baseAwsOidcRoleIds: [],
  baseIntegrationIds: [],
  runnerId: null,
  budgetCents: null,
  runInputs: [{ name: 'since', label: 'Since', type: 'aixle/date@1' as const, required: true }],
};

function renderTab(actionsEnabled: boolean) {
  renderPage(
    <BaseResourcesTab
      workflow={workflow}
      tools={[]}
      toolGroups={[]}
      skills={[]}
      mcpServers={[]}
      assets={[]}
      repositories={[]}
      configItems={[]}
      runners={[]}
      readOnly={false}
      actionsEnabled={actionsEnabled}
      onWorkflowChange={vi.fn()}
    />,
  );
}

describe('Projects/Workflows/BaseResourcesTab run inputs', () => {
  it('declares run inputs only with action steps on', () => {
    renderTab(true);
    expect(screen.getByRole('button', { name: 'Add input' })).toBeInTheDocument();
  });

  it('hides the editor without the flag', () => {
    renderTab(false);
    expect(screen.queryByRole('button', { name: 'Add input' })).not.toBeInTheDocument();
  });
});
