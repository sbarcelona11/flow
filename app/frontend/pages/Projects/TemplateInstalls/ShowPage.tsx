import { Head, router, usePage } from '@inertiajs/react';
import {
  Alert,
  Anchor,
  Badge,
  Button,
  Card,
  Group,
  PasswordInput,
  Progress,
  Select,
  Stack,
  Text,
  Title,
  Typography,
} from '@mantine/core';
import { useState } from 'react';
import Markdown from 'react-markdown';
import remarkGfm from 'remark-gfm';

import { AuthLayout } from 'layouts/AuthLayout';

import { unitCostLine } from 'shared/lib/actionCost';
import { formatCostCents } from 'shared/lib/formatUsage';
import { postNavigate } from 'shared/lib/postNavigate';
import { EffectLine, SecretLines } from 'shared/resources/connectors/reviewParts';
import { plainLine } from 'shared/resources/connectors/reviewText';
import {
  approveCompanyProjectTemplateInstallPath,
  companyProjectOverviewIndexPath,
  companyProjectTemplateInstallSetupItemPath,
} from 'shared/routes';
import { MarkdownLink } from 'shared/ui/MarkdownLink';
import { PageHeader } from 'shared/ui/PageHeader';

import { ApprovalReviewersField, type Reviewer, type ReviewerOptions } from '../Workflows/ApprovalReviewersField';

import { RevocationNotice, UninstallCard } from './components/PackageStatus';
import type { Revocation, UninstallState } from './components/PackageStatus';

interface SetupItem {
  id: number;
  kind:
    | 'secret'
    | 'integration'
    | 'repository'
    | 'oauth'
    | 'review'
    | 'probe'
    | 'trigger'
    | 'board'
    | 'reviewers'
    | 'connect';
  ref: string;
  status: 'pending' | 'done' | 'failed' | 'dismissed';
  label: string;
  detail: Record<string, unknown>;
}

/** A row this install created that still waits for review, with the digest of what is shown. */
interface ReviewRow {
  type: 'ApiConnector' | 'ApiOperation' | 'ModuleDefinition';
  id: number;
  digest: string;
  package: string | null;
  name: string;
  host?: string;
  authType?: string;
  secretBindings?: string[];
  connector?: string;
  label?: string;
  effect?: string | null;
  costCents?: number | null;
  unitCostCents?: number | null;
  quantityPath?: string | null;
  ref?: string;
  kind?: string;
}

interface Props {
  [key: string]: unknown;
  project: { id: number; name: string };
  install: { id: number; name: string; version: number; setup: string | null };
  items: SetupItem[];
  reviewerOptions?: ReviewerOptions;
  repositories: { id: number; fullName: string }[];
  integrationsPath: string;
  mcpServersPath: string;
  waitingForReview?: { connectors: number; operations: number; modules: number };
  review?: ReviewRow[];
  reviewError?: string | null;
  reviewPaths?: { connectors: string; modules: string };
  update?: { version: number; ref: string; path: string } | null;
  revocation?: Revocation | null;
  uninstall?: UninstallState;
}

const count = (n: number, one: string, many: string) => `${n} ${n === 1 ? one : many}`;

function ReviewRowLine({ row }: { row: ReviewRow }) {
  if (row.type === 'ApiConnector') {
    return (
      <Stack gap={4}>
        <Text size="sm" fw={600}>
          {`Connector ${plainLine(row.name, 80)}: calls ${plainLine(row.host)}`}
        </Text>
        <SecretLines bindings={row.secretBindings ?? []} />
      </Stack>
    );
  }
  if (row.type === 'ApiOperation') {
    return (
      <Stack gap={2}>
        <Text size="sm" ff="monospace">
          {`${plainLine(row.label)} · ${plainLine(row.connector, 80)}${
            row.costCents ? ` · ${formatCostCents(row.costCents)} per call` : ''
          }`}
        </Text>
        {unitCostLine(row) && (
          <Text size="xs" c="dimmed">
            {plainLine(unitCostLine(row) ?? '', 160)}
          </Text>
        )}
        <EffectLine effect={row.effect ?? undefined} />
      </Stack>
    );
  }
  return <Text size="sm">{`${plainLine(row.name, 120)} — ${plainLine(row.kind, 20)} ${plainLine(row.ref, 120)}`}</Text>;
}

function WaitingForReview({ props }: { props: Props }) {
  const waiting = props.waitingForReview;
  const rows = props.review ?? [];
  const [approving, setApproving] = useState(false);
  if (!waiting || rows.length === 0) return null;

  const summary = [
    waiting.connectors > 0 && count(waiting.connectors, 'connector', 'connectors'),
    waiting.operations > 0 && count(waiting.operations, 'operation', 'operations'),
    waiting.modules > 0 && count(waiting.modules, 'block or type', 'blocks and types'),
  ]
    .filter(Boolean)
    .join(', ');
  const packages = [...new Set(rows.map((row) => row.package).filter((ref): ref is string => !!ref))];
  const approve = () => {
    setApproving(true);
    router.post(
      approveCompanyProjectTemplateInstallPath(props.project.id, props.install.id),
      { digests: rows.map((row) => ({ type: row.type, id: row.id, digest: row.digest })) },
      { preserveScroll: true, onFinish: () => setApproving(false) },
    );
  };

  return (
    <Card withBorder padding="lg" radius="md">
      <Stack gap="sm">
        <Title order={2} size="h4">
          {`Waiting for review: ${summary}`}
        </Title>
        <Text size="sm" c="var(--app-text-secondary)">
          {`From package ${packages.map((ref) => plainLine(ref, 120)).join(', ')}. Nothing of it runs until a project writer approves it.`}
        </Text>
        {props.reviewError && (
          <Alert color="red" variant="light" role="alert">
            {plainLine(props.reviewError, 300)}
          </Alert>
        )}
        {rows.map((row) => (
          <ReviewRowLine key={`${row.type}:${row.id}`} row={row} />
        ))}
        <Group justify="space-between">
          {props.reviewPaths && (
            <Group gap="sm">
              <Anchor href={props.reviewPaths.connectors} size="sm">
                Review in Connectors → REST APIs
              </Anchor>
              <Anchor href={props.reviewPaths.modules} size="sm">
                Review in Blocks
              </Anchor>
            </Group>
          )}
          <Button onClick={approve} loading={approving}>
            Approve all and enable
          </Button>
        </Group>
      </Stack>
    </Card>
  );
}

const STATUS_COLORS: Record<SetupItem['status'], string> = {
  pending: 'yellow',
  failed: 'red',
  done: 'green',
  dismissed: 'gray',
};

function ItemActions({ item, props }: { item: SetupItem; props: Props }) {
  const [value, setValue] = useState('');
  const [repositoryId, setRepositoryId] = useState<string | null>(null);
  const [reviewers, setReviewers] = useState<Reviewer[]>([]);
  const url = companyProjectTemplateInstallSetupItemPath(props.project.id, props.install.id, item.id);
  const act = (operation: string, data: Record<string, unknown> = {}) =>
    router.patch(url, { operation, ...data }, { preserveScroll: true });

  if (item.status === 'done' || item.status === 'dismissed') return null;
  const mustBeDone = item.kind === 'connect' || (item.kind === 'reviewers' && item.detail.required === true);

  return (
    <Group gap="xs" wrap="wrap">
      {item.kind === 'secret' && (
        <>
          <PasswordInput
            aria-label={`Value for ${String(item.detail.name)}`}
            placeholder="Paste the value"
            value={value}
            onChange={(e) => setValue(e.currentTarget.value)}
            w={260}
            size="xs"
            autoComplete="off"
          />
          <Button size="xs" disabled={!value} onClick={() => act('add_secret', { value })}>
            Save
          </Button>
        </>
      )}
      {item.kind === 'repository' &&
        (props.repositories.length > 0 ? (
          <>
            <Select
              aria-label="Repository"
              placeholder="Choose a repository"
              data={props.repositories.map((r) => ({ value: String(r.id), label: r.fullName }))}
              value={repositoryId}
              onChange={setRepositoryId}
              size="xs"
              w={260}
            />
            <Button
              size="xs"
              disabled={!repositoryId}
              onClick={() => act('attach_repository', { repository_id: repositoryId })}
            >
              Attach
            </Button>
          </>
        ) : (
          <Text size="xs" c="var(--app-text-tertiary)">
            Add a repository to the project first.
          </Text>
        ))}
      {item.kind === 'integration' && (
        <Button size="xs" component="a" href={props.integrationsPath} variant="light">
          Connect
        </Button>
      )}
      {(item.kind === 'oauth' || item.kind === 'probe') && (
        <>
          {item.kind === 'oauth' && (
            <Button size="xs" component="a" href={props.mcpServersPath} variant="light">
              Sign in
            </Button>
          )}
          <Button size="xs" variant="subtle" onClick={() => act('recheck')}>
            Check again
          </Button>
        </>
      )}
      {item.kind === 'reviewers' && (
        <>
          <ApprovalReviewersField
            value={reviewers}
            notify
            options={props.reviewerOptions}
            readOnly={false}
            showNotify={false}
            onChange={(next) => setReviewers(next.reviewers)}
          />
          <Button size="xs" disabled={reviewers.length === 0} onClick={() => act('set_reviewers', { reviewers })}>
            Save reviewers
          </Button>
        </>
      )}
      {item.kind === 'connect' &&
        (typeof item.detail.connectPath === 'string' ? (
          <Button size="xs" onClick={() => postNavigate(String(item.detail.connectPath))}>
            Connect
          </Button>
        ) : (
          <Text size="xs" c="var(--app-text-tertiary)">
            Ask someone who manages connectors to connect it
          </Text>
        ))}
      {item.kind === 'review' && typeof item.detail.reviewPath === 'string' && (
        <Button size="xs" component="a" href={item.detail.reviewPath} variant="light">
          Review
        </Button>
      )}
      {item.kind === 'trigger' && !item.detail.missing && (
        <Button size="xs" onClick={() => act('activate')} data-tour="setup-trigger-activate">
          Activate
        </Button>
      )}
      {!mustBeDone && (
        <Button size="xs" variant="subtle" color="gray" onClick={() => act('dismiss')}>
          Dismiss
        </Button>
      )}
    </Group>
  );
}

const ShowPage = () => {
  const props = usePage<Props>().props;
  const { install, items } = props;
  const finished = items.filter((i) => i.status === 'done' || i.status === 'dismissed').length;

  return (
    <AuthLayout>
      <Head title={`Set up ${install.name}`} />
      <PageHeader
        title={`Set up ${install.name}`}
        subtitle={`Installed from the template catalog (version ${install.version}). What is left before it runs on its own.`}
        mb={20}
      />
      <Stack gap="lg" maw={860}>
        {items.length > 0 && (
          <Group gap="sm">
            <Progress value={(finished / items.length) * 100} w={240} aria-label="Setup progress" />
            <Text size="sm" c="var(--app-text-secondary)">
              {finished} of {items.length} done
            </Text>
          </Group>
        )}
        <RevocationNotice revocation={props.revocation} />
        {props.update && (
          <Alert color="blue" variant="light" title={`Update available: version ${props.update.version}`}>
            <Group justify="space-between" gap="sm">
              <Text size="sm">
                {`${plainLine(props.update.ref, 120)} is published. See what it changes before anything moves.`}
              </Text>
              <Anchor href={props.update.path} size="sm">
                Review the update
              </Anchor>
            </Group>
          </Alert>
        )}
        <WaitingForReview props={props} />
        {install.setup && (
          <Card withBorder padding="lg" radius="md">
            <Typography>
              <Markdown remarkPlugins={[remarkGfm]} components={{ a: MarkdownLink }}>
                {install.setup}
              </Markdown>
            </Typography>
          </Card>
        )}
        {items.length === 0 ? (
          <Text c="var(--app-text-secondary)">Nothing left to set up.</Text>
        ) : (
          <Card withBorder padding={0} radius="md" data-tour="setup-checklist">
            {items.map((item) => (
              <Stack key={item.id} gap={6} p="md" style={{ borderBottom: '1px solid var(--app-border-subtle)' }}>
                <Group justify="space-between">
                  <Title order={3} size="sm">
                    {item.label}
                  </Title>
                  <Badge color={STATUS_COLORS[item.status]} variant="light" tt="none">
                    {item.status}
                  </Badge>
                </Group>
                {typeof item.detail.description === 'string' && (
                  <Text size="xs" c="var(--app-text-tertiary)">
                    {item.detail.description}
                  </Text>
                )}
                {typeof item.detail.missing === 'string' && (
                  <Text size="xs" c="var(--app-warning-fg)">
                    {item.detail.missing}
                  </Text>
                )}
                <ItemActions item={item} props={props} />
              </Stack>
            ))}
          </Card>
        )}
        <UninstallCard projectId={props.project.id} installId={install.id} uninstall={props.uninstall} />
        <Anchor href={companyProjectOverviewIndexPath(props.project.id)} size="sm">
          Go to the project
        </Anchor>
      </Stack>
    </AuthLayout>
  );
};

export default ShowPage;
