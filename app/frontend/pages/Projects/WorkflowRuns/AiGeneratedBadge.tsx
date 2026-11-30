import { Badge, Tooltip } from '@mantine/core';

import type WorkflowRunAsset from 'types/generated/WorkflowRunAsset';

import { plainLine } from 'shared/resources/connectors/reviewText';

export function AiGeneratedBadge({ provenance }: { provenance: WorkflowRunAsset['provenance'] }) {
  if (!provenance?.aiGenerated) return null;

  const maker = plainLine(provenance.generatedBy, 100);
  const model = provenance.model ? plainLine(provenance.model, 100) : '';
  const detail = `Made by ${maker}${model ? ` with ${model}` : ''}`;

  return (
    <Tooltip label={detail} multiline maw={320} events={{ hover: true, focus: true, touch: true }}>
      <Badge variant="light" color="grape" tabIndex={0} aria-label={`AI-generated. ${detail}`}>
        AI-generated
      </Badge>
    </Tooltip>
  );
}
