export type TemplateKind = 'project' | 'workflow' | 'board' | 'agent' | 'skill' | 'api' | 'module' | 'connector';

/** C14: who stands behind a package. Information for the reviewer, never a reason to skip review. */
export type TemplateTrust = 'company' | 'verified' | 'community';

export interface TemplateRequires {
  integrations: string[];
  repositories: { key: string; purpose?: string }[];
  secrets: { name: string; description?: string; promptAtInstall?: boolean }[];
}

export interface TemplatePublisher {
  name: string;
  displayName: string;
  url: string | null;
  verified: boolean;
}

export interface TemplateSummary {
  identifier: string;
  namespace: string;
  slug: string;
  publisher: TemplatePublisher;
  name: string;
  summary: string | null;
  kind: TemplateKind;
  trust: TemplateTrust;
  /** Where it is published: the public repository's mirror, or the company's own private catalog. */
  source: 'public' | 'company';
  /** A company package names the member who published it. */
  publishedBy: string | null;
  /** The page of a company package; a public one lives at `templatePath`. */
  path: string | null;
  version: number;
  commitSha: string | null;
  categories: string[];
  installCount: number;
  requires: TemplateRequires;
  includes: Record<string, number>;
}

export interface TemplateInput {
  key: string;
  label: string;
  description?: string;
  type: 'string' | 'text' | 'select' | 'boolean';
  options?: string[];
  default?: string | boolean;
  required?: boolean;
}

export interface TemplateContents {
  agents: string[];
  skills: { name: string; fromRegistry: boolean }[];
  tools: { name: string; platform: boolean; image?: string }[];
  mcpServers: { name: string; connector: boolean; builtIn: boolean }[];
  assets: string[];
  workflows: { name: string; steps: string[] }[];
  triggers: { kind: string; workflow: string; column?: string; cron?: string }[];
  variables: string[];
  apiConnectors: TemplateApiConnector[];
  modules: PackageModule[];
}

export interface TemplateApiConnector {
  name: string;
  host: string;
  authType: string;
  operations: { label: string; effect: string; costCents: number | null }[];
}

export interface PackageModule {
  ref: string;
  kind: 'type' | 'capability' | 'block';
  label: string;
  effect: string | null;
  composite: boolean;
}

/** What installing a package would allow, as the server computed it; its digest is part of the plan digest. */
export interface PackagePermissions {
  hosts: {
    host: string;
    connector: string;
    authType?: string;
    authHost: boolean;
    scopes?: string[];
    resultHost: boolean;
    newToProject: boolean;
  }[];
  secrets: {
    name: string;
    host: string;
    connector: string;
    binding: { kind: 'value' | 'config_item' | 'unbound'; installName: string; configItemId?: number } | null;
  }[];
  operations: {
    connector: string;
    label: string;
    effect: string;
    costCents: number | null;
    unitCostCents?: number | null;
    quantityPath?: string | null;
    package: string;
  }[];
  modules: PackageModule[];
  packages: PackageRow[];
  trust: TemplateTrust | null;
}

export interface PackageRow {
  ref: string;
  digest: string;
  trust: TemplateTrust | null;
  publisher: string | null;
  dependency: boolean;
}

export interface PackageDependency extends PackageRow {
  action: 'install' | 'reuse';
}

export interface TemplateDetail extends TemplateSummary {
  readme: string | null;
  setup: string | null;
  inputs: TemplateInput[];
  contents: TemplateContents;
  boardColumns: string[];
  dependencies: { ref: string; digest: string; source?: 'company' }[];
  revoked: boolean;
  revocationReason: string | null;
  runsThirdPartyImages: boolean;
}

export const KIND_LABELS: Record<TemplateKind, string> = {
  project: 'Project',
  workflow: 'Workflow',
  board: 'Board',
  agent: 'Agent',
  skill: 'Skill',
  api: 'REST API',
  module: 'Module',
  connector: 'Connector',
};

export const KIND_COLORS: Record<TemplateKind, string> = {
  project: 'brand',
  workflow: 'blue',
  board: 'violet',
  agent: 'orange',
  skill: 'yellow',
  api: 'cyan',
  module: 'grape',
  connector: 'teal',
};

export const TRUST_LABELS: Record<TemplateTrust, string> = {
  company: 'Your company',
  verified: 'Verified publisher',
  community: 'Community',
};

const INCLUDE_LABELS: Record<string, [string, string]> = {
  columns: ['column', 'columns'],
  agents: ['agent', 'agents'],
  workflows: ['workflow', 'workflows'],
  steps: ['step', 'steps'],
  skills: ['skill', 'skills'],
  tools: ['tool', 'tools'],
  mcpServers: ['MCP server', 'MCP servers'],
  assets: ['asset', 'assets'],
  triggers: ['trigger', 'triggers'],
  apiConnectors: ['REST connector', 'REST connectors'],
  modules: ['module', 'modules'],
};

export const templatePath = (t: { namespace: string; slug: string }) => `/templates/${t.namespace}/${t.slug}`;

/** "7 columns · 3 agents · 2 workflows" from a template's section counts. */
export function describeIncludes(includes: Record<string, number>): string {
  return Object.entries(INCLUDE_LABELS)
    .filter(([key]) => (includes[key] ?? 0) > 0)
    .map(([key, [one, many]]) => `${includes[key]} ${includes[key] === 1 ? one : many}`)
    .join(' · ');
}
