import { Badge, Tooltip } from '@mantine/core';

import type WorkflowRunAsset from 'types/generated/WorkflowRunAsset';

import { plainLine } from 'shared/resources/connectors/reviewText';

const text = (value: unknown) => (typeof value === 'string' ? plainLine(value, 100) : '');

export function AiGeneratedBadge({ provenance }: { provenance: WorkflowRunAsset['provenance'] }) {
  if (provenance?.aiGenerated !== true) return null;

  const maker = text(provenance.generatedBy);
  const model = text(provenance.model);
  const detail = `Made by${maker ? ` ${maker}` : ''}${model ? ` with ${model}` : ''}`;

  return (
    <Tooltip label={detail} multiline maw={320} events={{ hover: true, focus: true, touch: true }}>
      <Badge variant="light" color="grape" tabIndex={0} aria-label={`AI-generated. ${detail}`}>
        AI-generated
      </Badge>
    </Tooltip>
  );
}
