import { Badge, Group, Text, Tooltip } from '@mantine/core';
import { IconRosetteDiscountCheckFilled } from '@tabler/icons-react';

import { type TemplatePublisher, type TemplateTrust, TRUST_LABELS } from '../types';

/** C14: the trust level changes the badge and the copy, never the review a package goes through. */
export function TrustBadge({ trust }: { trust: TemplateTrust | null | undefined }) {
  if (!trust) return null;
  return (
    <Badge size="sm" variant="light" color={trust === 'community' ? 'gray' : 'blue'} tt="none">
      {TRUST_LABELS[trust]}
    </Badge>
  );
}

export function PublisherLabel({ publisher, trust }: { publisher: TemplatePublisher; trust?: TemplateTrust }) {
  return (
    <Group gap={4} wrap="nowrap">
      <Text size="xs" c="var(--app-text-tertiary)">
        by {publisher.displayName}
      </Text>
      {publisher.verified && (
        <Tooltip label="Verified publisher">
          <IconRosetteDiscountCheckFilled size={14} color="var(--app-primary)" aria-label="Verified publisher" />
        </Tooltip>
      )}
      {trust && trust !== 'verified' && <TrustBadge trust={trust} />}
    </Group>
  );
}
