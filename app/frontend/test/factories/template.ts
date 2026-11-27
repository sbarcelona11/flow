import type { TemplateDetail, TemplateSummary } from 'pages/Templates/types';
import type { PackagePermissions } from 'shared/resources/packages/types';

export const buildTemplateSummary = (overrides: Partial<TemplateSummary> = {}): TemplateSummary => ({
  identifier: 'acme/dev-team-sdlc',
  namespace: 'acme',
  slug: 'dev-team-sdlc',
  publisher: { name: 'acme', displayName: 'Acme Corp', url: null, verified: false },
  name: 'Dev team SDLC',
  summary: 'Board, agents and a delivery workflow for a code repository.',
  kind: 'project',
  trust: 'community',
  source: 'public',
  publishedBy: null,
  path: null,
  version: 3,
  commitSha: 'a'.repeat(40),
  categories: ['engineering'],
  installCount: 12,
  requires: { integrations: ['github'], repositories: [{ key: 'app_repo' }], secrets: [{ name: 'SENTRY_TOKEN' }] },
  includes: { columns: 4, agents: 1, workflows: 1, steps: 2 },
  ...overrides,
});

export const buildTemplateDetail = (overrides: Partial<TemplateDetail> = {}): TemplateDetail => ({
  ...buildTemplateSummary(),
  readme: '# Dev team SDLC',
  setup: 'Connect GitHub first.',
  inputs: [{ key: 'default_branch', label: 'Default branch', type: 'string', default: 'main' }],
  contents: {
    agents: ['architect'],
    skills: [{ name: 'code-review', fromRegistry: true }],
    tools: [{ name: 'run_tests', platform: false, image: 'ghcr.io/acme/runner@sha256:aaa' }],
    mcpServers: [{ name: 'Sentry', connector: false, builtIn: false }],
    assets: [],
    workflows: [{ name: 'Delivery', steps: ['Tech design', 'Implement'] }],
    triggers: [{ kind: 'column', workflow: 'delivery', column: 'design' }],
    variables: ['SENTRY_ORG'],
    apiConnectors: [],
    modules: [],
  },
  boardColumns: ['Backlog', 'Tech Design', 'Done'],
  dependencies: [],
  revoked: false,
  revocationReason: null,
  runsThirdPartyImages: true,
  ...overrides,
});

export const buildPackagePermissions = (overrides: Partial<PackagePermissions> = {}): PackagePermissions => ({
  hosts: [
    {
      host: 'api.example.com',
      connector: 'Acme',
      authType: 'bearer',
      authHost: false,
      resultHost: false,
      newToProject: true,
    },
  ],
  secrets: [
    {
      name: 'ACME_TOKEN',
      host: 'api.example.com',
      connector: 'Acme',
      binding: { kind: 'unbound', installName: 'ACME_TOKEN' },
    },
  ],
  operations: [
    {
      connector: 'Acme',
      label: 'POST /v1/messages',
      effect: 'send',
      costCents: 2,
      package: 'acme/acme-api@1',
    },
    { connector: 'Acme', label: 'GET /v1/clients', effect: 'read', costCents: null, package: 'acme/acme-api@1' },
  ],
  modules: [
    { ref: 'acme/list-clients@1', kind: 'block', label: 'List Acme clients', effect: 'read', composite: false },
  ],
  packages: [
    { ref: 'acme/acme-api@1', digest: 'f'.repeat(64), trust: 'community', publisher: 'Acme', dependency: false },
  ],
  trust: 'community',
  ...overrides,
});
