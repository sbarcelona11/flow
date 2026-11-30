import { Link } from '@inertiajs/react';
import {
  Alert,
  Button,
  Checkbox,
  Group,
  Loader,
  Modal,
  NumberInput,
  Stack,
  Text,
  Textarea,
  TextInput,
} from '@mantine/core';
import { useEffect, useMemo, useRef, useState } from 'react';

import { ApiError, apiRequest } from 'shared/lib/apiFetch';
import { plainLine } from 'shared/resources/connectors/reviewText';
import { companyProjectPackagePublicationsPath, newCompanyProjectPackagePublicationPath } from 'shared/routes';

import { slugOf } from './slugOf';

interface Candidates {
  namespace: string;
  connectors: { id: number; name: string; host: string; operations: number }[];
  blocks: { id: number; label: string; ref: string }[];
  workflows: { id: number; name: string }[];
  published: { slug: string; latestVersion: number }[];
  /** Approvals with reviewers, by workflow: the package asks the installer for them again, under a role name. */
  reviewer_steps?: { workflow_id: number; step_id: number; step_name: string }[];
}

interface Published {
  ref: string;
  version: number;
  name: string;
  path: string;
}

export interface PublishDialogProps {
  projectId: number;
  opened: boolean;
  onClose: () => void;
  /** Initial state only; the suggested version stays the next one after the company's newest for the slug. */
  preselected?: {
    blockIds: number[];
    connectorIds: number[];
    slug?: string;
    name?: string;
    shared?: boolean;
    /** What the package's newest version holds: kept selected, and named when the new version would leave it out. */
    previous?: PreviousContents;
  };
}

export interface PreviousContents {
  /** Block refs as the package names them, in the company namespace. */
  blocks: string[];
  connectors: string[];
  workflows: string[];
}

const REF_TAIL = /\/([^/@]+)@(\d+)$/;
const blockSlug = (ref: string) => REF_TAIL.exec(ref)?.[1] ?? ref;
const slugAndVersion = (ref: string) => REF_TAIL.exec(ref)?.slice(1).join('@') ?? ref;

/** The candidates that carry the previous version's contents over; a block already picked replaces its older version. */
function carriedOver(candidates: Candidates, previous: PreviousContents, pickedBlockIds: number[]) {
  const pickedSlugs = new Set(
    candidates.blocks.filter((block) => pickedBlockIds.includes(block.id)).map((block) => blockSlug(block.ref)),
  );
  const wanted = new Set(previous.blocks.filter((ref) => !pickedSlugs.has(blockSlug(ref))).map(slugAndVersion));
  return {
    blockIds: candidates.blocks.filter((block) => wanted.has(slugAndVersion(block.ref))).map((block) => block.id),
    connectorIds: candidates.connectors.filter((c) => previous.connectors.includes(c.name)).map((c) => c.id),
    workflowIds: candidates.workflows.filter((w) => previous.workflows.includes(w.name)).map((w) => w.id),
  };
}

/** What the previous version held that the current selection leaves out, as a person reads it. */
function droppedFrom(
  candidates: Candidates,
  previous: PreviousContents,
  picked: { blockIds: number[]; connectorIds: number[]; workflowIds: number[] },
): string[] {
  const pickedNames = <T extends { id: number }>(items: T[], ids: number[], name: (item: T) => string) =>
    new Set(items.filter((item) => ids.includes(item.id)).map(name));
  const slugs = pickedNames(candidates.blocks, picked.blockIds, (block) => blockSlug(block.ref));
  const connectors = pickedNames(candidates.connectors, picked.connectorIds, (c) => c.name);
  const workflows = pickedNames(candidates.workflows, picked.workflowIds, (w) => w.name);
  return [
    ...previous.blocks.filter((ref) => !slugs.has(blockSlug(ref))).map((ref) => `the block ${ref}`),
    ...previous.connectors.filter((name) => !connectors.has(name)).map((name) => `the connector ${name}`),
    ...previous.workflows.filter((name) => !workflows.has(name)).map((name) => `the workflow ${name}`),
  ];
}

const ROLE_MAX = 80;
const SLUG = /^[a-z0-9]+(-[a-z0-9]+)*$/;

const toggle = (list: number[], id: number, on: boolean) => (on ? [...list, id] : list.filter((item) => item !== id));
const union = (list: number[], more: number[]) => [...list, ...more.filter((id) => !list.includes(id))];

/** Publishes some of the project's reviewed connectors, blocks and workflows to the company's private catalog. */
export function PublishDialog({ projectId, opened, onClose, preselected }: PublishDialogProps) {
  const [candidates, setCandidates] = useState<Candidates | null>(null);
  const [loadProblem, setLoadProblem] = useState<string | null>(null);
  const [connectorIds, setConnectorIds] = useState<number[]>(preselected?.connectorIds ?? []);
  const [blockIds, setBlockIds] = useState<number[]>(preselected?.blockIds ?? []);
  const [workflowIds, setWorkflowIds] = useState<number[]>([]);
  const [name, setName] = useState(preselected?.name ?? '');
  const [slug, setSlug] = useState(preselected?.slug ?? '');
  const [slugEdited, setSlugEdited] = useState(Boolean(preselected?.slug));
  const [summary, setSummary] = useState('');
  const [version, setVersion] = useState<number | string>(1);
  const [versionEdited, setVersionEdited] = useState(false);
  const [problems, setProblems] = useState<string[]>([]);
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState<Published | null>(null);
  const [dropAccepted, setDropAccepted] = useState(false);
  const [roles, setRoles] = useState<Record<number, string>>({});
  const previous = preselected?.previous;
  const initial = useRef(preselected);

  useEffect(() => {
    if (!opened) return;
    let current = true;
    apiRequest<Candidates>(newCompanyProjectPackagePublicationPath(projectId))
      .then((loaded) => {
        if (!current) return;
        setCandidates(loaded);
        const first = initial.current;
        const kept = first?.previous && carriedOver(loaded, first.previous, first.blockIds);
        setConnectorIds((ids) =>
          union(
            ids.filter((id) => loaded.connectors.some((connector) => connector.id === id)),
            kept?.connectorIds ?? [],
          ),
        );
        setBlockIds((ids) =>
          union(
            ids.filter((id) => loaded.blocks.some((block) => block.id === id)),
            kept?.blockIds ?? [],
          ),
        );
        if (kept) setWorkflowIds((ids) => union(ids, kept.workflowIds));
      })
      .catch(
        (error) =>
          current && setLoadProblem(error instanceof ApiError ? error.message : 'Could not load this project.'),
      );
    return () => {
      current = false;
    };
  }, [opened, projectId]);

  const existing = candidates?.published.find((entry) => entry.slug === slug);
  const latest = existing?.latestVersion ?? 0;
  const duplicatesPackage = preselected?.shared === false && existing !== undefined;
  const suggested = latest + 1;
  const shownVersion = versionEdited ? version : suggested;
  const reviewerSteps = (candidates?.reviewer_steps ?? []).filter((step) => workflowIds.includes(step.workflow_id));
  const roleOf = (step: { step_id: number; step_name: string }) => roles[step.step_id] ?? step.step_name;
  const chosen = connectorIds.length + blockIds.length + workflowIds.length;
  const slugProblem = slug !== '' && !SLUG.test(slug) ? 'Use lowercase words joined by dashes.' : null;
  const dropped =
    candidates && previous && preselected?.slug === slug
      ? droppedFrom(candidates, previous, { blockIds, connectorIds, workflowIds })
      : [];
  const ready =
    candidates !== null &&
    chosen > 0 &&
    name.trim() !== '' &&
    SLUG.test(slug) &&
    Number(shownVersion) >= 1 &&
    (dropped.length === 0 || dropAccepted);

  const publish = async () => {
    setBusy(true);
    setProblems([]);
    try {
      const published = await apiRequest<Published>(companyProjectPackagePublicationsPath(projectId), {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          slug,
          name: name.trim(),
          summary: summary.trim(),
          version: Number(shownVersion),
          apiConnectorIds: connectorIds,
          moduleDefinitionIds: blockIds,
          workflowIds,
          reviewerLabels: Object.fromEntries(
            reviewerSteps.map((step) => [step.step_id, roleOf(step).trim()]).filter(([, label]) => label !== ''),
          ),
        }),
      });
      setDone(published);
    } catch (error) {
      const reasons =
        error instanceof ApiError && error.body && typeof error.body === 'object' && 'errors' in error.body
          ? (error.body as { errors: unknown[] }).errors.map(String)
          : [error instanceof Error ? error.message : 'The package was not published.'];
      setProblems(reasons.map((reason) => plainLine(reason, 300)));
    } finally {
      setBusy(false);
    }
  };

  const nothingToOffer = useMemo(
    () =>
      candidates !== null &&
      candidates.connectors.length + candidates.blocks.length + candidates.workflows.length === 0,
    [candidates],
  );

  return (
    <Modal opened={opened} onClose={onClose} title="Publish to company catalog" size="lg">
      {done ? (
        <Stack gap="md">
          <Alert color="green" variant="light" title="Published">
            <Text size="sm">
              {plainLine(done.ref, 160)} is in your company&apos;s catalog. Everyone in the company can see and install
              it; nobody outside it can.
            </Text>
          </Alert>
          <Group justify="flex-end">
            <Button variant="default" onClick={onClose}>
              Close
            </Button>
            <Button component={Link} href={done.path}>
              Open the package
            </Button>
          </Group>
        </Stack>
      ) : (
        <Stack gap="md">
          <Text size="sm" c="dimmed">
            A snapshot of what you pick, as it is now. It is published under{' '}
            <b>{candidates ? plainLine(candidates.namespace, 80) : 'your company'}</b> and shown to your company as
            published by you. Secrets stay here: the package names them, and whoever installs it adds their own.
          </Text>
          {loadProblem && (
            <Alert color="red" variant="light" role="alert">
              {loadProblem}
            </Alert>
          )}
          {duplicatesPackage && (
            <Alert color="yellow" variant="light">
              {`A package named ${plainLine(slug, 80)} already exists in your company; publishing adds a new version to it.`}
            </Alert>
          )}
          {!candidates && !loadProblem && <Loader size="sm" aria-label="Loading" />}
          {nothingToOffer && (
            <Text size="sm">
              Nothing here can be published yet. Connectors and blocks have to be reviewed and enabled first, and the
              ones that came from another package are required by it instead.
            </Text>
          )}
          {candidates && !nothingToOffer && (
            <>
              <Checklist
                title="REST connectors"
                items={candidates.connectors.map((connector) => ({
                  id: connector.id,
                  label: plainLine(connector.name, 120),
                  detail: `${plainLine(connector.host, 120)} · ${connector.operations} ${connector.operations === 1 ? 'operation' : 'operations'}`,
                }))}
                selected={connectorIds}
                onChange={(id, on) => setConnectorIds((ids) => toggle(ids, id, on))}
              />
              <Checklist
                title="Blocks"
                items={candidates.blocks.map((block) => ({
                  id: block.id,
                  label: plainLine(block.label, 120),
                  detail: plainLine(block.ref, 120),
                }))}
                selected={blockIds}
                onChange={(id, on) => setBlockIds((ids) => toggle(ids, id, on))}
              />
              <Checklist
                title="Workflows"
                items={candidates.workflows.map((workflow) => ({
                  id: workflow.id,
                  label: plainLine(workflow.name, 120),
                }))}
                selected={workflowIds}
                onChange={(id, on) => setWorkflowIds((ids) => toggle(ids, id, on))}
              />
              {reviewerSteps.length > 0 && (
                <Stack gap={6}>
                  <Text size="sm" fw={600}>
                    Reviewers
                  </Text>
                  <Text size="xs" c="dimmed">
                    The package never names the people who review an approval. Whoever installs it is asked to choose
                    them, under the role you name here.
                  </Text>
                  {reviewerSteps.map((step) => (
                    <TextInput
                      key={step.step_id}
                      label={`Reviewer role for ${plainLine(step.step_name, 120)}`}
                      value={roleOf(step)}
                      maxLength={ROLE_MAX}
                      onChange={(event) => {
                        const role = event.currentTarget.value;
                        setRoles((current) => ({ ...current, [step.step_id]: role }));
                      }}
                    />
                  ))}
                </Stack>
              )}
              <Text size="xs" c="dimmed">
                What these use comes along: the connectors behind a block, the types its ports name, and the agents and
                skills a workflow needs.
              </Text>
              <TextInput
                label="Name"
                value={name}
                onChange={(event) => {
                  setName(event.currentTarget.value);
                  if (!slugEdited) setSlug(slugOf(event.currentTarget.value));
                }}
              />
              <TextInput
                label="Slug"
                description="The package is called namespace/slug. A new version of a package keeps its slug."
                value={slug}
                error={slugProblem}
                onChange={(event) => {
                  setSlug(event.currentTarget.value);
                  setSlugEdited(true);
                }}
              />
              <Textarea
                label="Summary"
                description="Optional. One sentence for the catalog."
                value={summary}
                onChange={(event) => setSummary(event.currentTarget.value)}
                autosize
                minRows={2}
              />
              <NumberInput
                label="Version"
                description={
                  latest > 0
                    ? `Version ${latest} is already published. A version never changes; use ${suggested} or higher.`
                    : 'A published version never changes. Fix something by publishing the next one.'
                }
                value={shownVersion}
                min={1}
                allowDecimal={false}
                onChange={(value) => {
                  setVersion(value);
                  setVersionEdited(true);
                }}
              />
            </>
          )}
          {dropped.length > 0 && (
            <Alert color="yellow" variant="light" role="alert" title="Something would be left out">
              <Stack gap={6}>
                <Text size="sm">
                  {`This version leaves out what ${plainLine(slug, 80)}'s previous version held. Projects that update to it lose:`}
                </Text>
                <Stack gap={2} component="ul" m={0} pl="md">
                  {dropped.map((item) => (
                    <Text key={item} size="sm" component="li">
                      {plainLine(item, 200)}
                    </Text>
                  ))}
                </Stack>
                <Checkbox
                  label="Publish without them"
                  checked={dropAccepted}
                  onChange={(event) => setDropAccepted(event.currentTarget.checked)}
                />
              </Stack>
            </Alert>
          )}
          {problems.length > 0 && (
            <Alert color="red" variant="light" role="alert" title="It was not published">
              <Stack gap={2}>
                {problems.map((problem) => (
                  <Text key={problem} size="sm">
                    {problem}
                  </Text>
                ))}
              </Stack>
            </Alert>
          )}
          <Group justify="flex-end">
            <Button variant="default" onClick={onClose}>
              Cancel
            </Button>
            <Button disabled={!ready} loading={busy} onClick={publish}>
              Publish
            </Button>
          </Group>
        </Stack>
      )}
    </Modal>
  );
}

function Checklist({
  title,
  items,
  selected,
  onChange,
}: {
  title: string;
  items: { id: number; label: string; detail?: string }[];
  selected: number[];
  onChange: (id: number, on: boolean) => void;
}) {
  if (items.length === 0) return null;
  return (
    <Stack gap={4} role="group" aria-label={title}>
      <Text size="sm" fw={600}>
        {title}
      </Text>
      {items.map((item) => (
        <Checkbox
          key={item.id}
          label={item.label}
          description={item.detail}
          checked={selected.includes(item.id)}
          onChange={(event) => onChange(item.id, event.currentTarget.checked)}
        />
      ))}
    </Stack>
  );
}
