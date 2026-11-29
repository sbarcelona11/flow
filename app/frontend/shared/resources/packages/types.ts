import type { ResponseFileSummary } from './imageLine';

/** C14: who stands behind a package. Information for the reviewer, never a reason to skip review. */
export type TemplateTrust = 'company' | 'verified' | 'community';

export interface TemplatePublisher {
  name: string;
  displayName: string;
  url: string | null;
  verified: boolean;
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
    responseFile?: ResponseFileSummary;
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

export const TRUST_LABELS: Record<TemplateTrust, string> = {
  company: 'Your company',
  verified: 'Verified publisher',
  community: 'Community',
};

export interface PlanItem {
  section: string;
  key: string;
  name: string;
  action: 'create' | 'reuse' | 'copy' | 'conflict' | 'error';
  existingId?: number;
  installName?: string;
  package?: string;
}

export interface PlanServer {
  key: string;
  name: string;
  transport: string;
  destination: string;
  configItems: { name: string; goesTo: string }[];
}

export interface InstallPlan {
  target: 'new_project' | 'existing_project';
  projectName: string;
  digest: string;
  resolved: boolean;
  items: PlanItem[];
  boardAction: string;
  warnings: string[];
  errors?: string[];
  checklist: { kind: string; ref: string }[];
  permissions?: PackagePermissions | null;
  dependencies?: PackageDependency[];
  servers?: PlanServer[];
}
