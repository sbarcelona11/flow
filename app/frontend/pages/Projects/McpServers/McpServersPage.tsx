import { Head, usePage } from '@inertiajs/react';

import type { Connector, MCPServer, Project } from '@/types/generated';

import { useFeatureFlag } from 'shared/lib/hooks/useFeatureFlag';
import { ConnectorsTabs } from 'shared/resources/connectors/ConnectorsTabs';
import { McpServersContent } from 'shared/resources/mcp-servers/McpServersContent';
import { companyProjectConnectorsPath, companyProjectMCPServersPath } from 'shared/routes';

import { persistentProjectLayout, setPageLayout } from '../ProjectLayout';

interface Props {
  project: Project;
  mcpServers: MCPServer[];
  archivedServers: MCPServer[];
  waitingServers: MCPServer[];
  openReviewId: number | null;
  configItemNames: string[];
  connectors: Connector[];
  connectorQuery: string;
  catalogSyncedAt: string | null;
}

const McpServersPage = () => {
  const {
    project,
    mcpServers,
    archivedServers,
    waitingServers,
    openReviewId,
    configItemNames,
    connectors,
    connectorQuery,
    catalogSyncedAt,
  } = usePage<{
    props: Props;
  }>().props as unknown as Props;

  const restEnabled = useFeatureFlag('workflowActionSteps');

  return (
    <>
      {restEnabled && <ConnectorsTabs projectId={project.id} active="mcp" />}
      <Head title={`Connectors — ${project.name}`} />
      <McpServersContent
        mcpServers={mcpServers}
        archivedMcpServers={archivedServers}
        waitingServers={waitingServers}
        openReviewId={openReviewId}
        projectId={project.id}
        configItemNames={configItemNames}
        basePath={companyProjectMCPServersPath(project.id)}
        title="Connectors"
        subtitle="MCP servers this project can use — installed from the public catalog or added by hand."
        connectors={connectors}
        connectorQuery={connectorQuery}
        connectorsPath={companyProjectConnectorsPath(project.id)}
        catalogSyncedAt={catalogSyncedAt}
      />
    </>
  );
};

setPageLayout(McpServersPage, persistentProjectLayout);

export default McpServersPage;
