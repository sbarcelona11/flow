import { ActionIcon, Menu } from '@mantine/core';
import { IconDots } from '@tabler/icons-react';
import { type KeyboardEvent, type MouseEvent, useRef } from 'react';

import { useCanStartFromPort, useCanvasActions } from './CanvasActions';

export const NEW_NODE_FROM_PORT = 'New node from this port…';

const keepKeys = (event: KeyboardEvent<HTMLElement>) => event.stopPropagation();
const keepClicks = (event: MouseEvent<HTMLElement>) => event.stopPropagation();

/** The menu of an out port: what a drag from its handle onto the empty canvas does, by keyboard. */
export function PortMenu({ nodeId, handleId, label }: { nodeId: string; handleId: string; label: string }) {
  const { newNodeFromPort } = useCanvasActions();
  const canStartFromPort = useCanStartFromPort();
  const trigger = useRef<HTMLButtonElement>(null);
  if (!canStartFromPort(nodeId, handleId)) return null;
  return (
    <div className="nodrag nopan" onKeyDown={keepKeys} onClick={keepClicks}>
      <Menu position="bottom-start" withinPortal>
        <Menu.Target>
          <ActionIcon ref={trigger} size="xs" variant="subtle" aria-label={label}>
            <IconDots size={12} aria-hidden />
          </ActionIcon>
        </Menu.Target>
        <Menu.Dropdown>
          <Menu.Item onClick={() => newNodeFromPort(nodeId, handleId, trigger.current)}>{NEW_NODE_FROM_PORT}</Menu.Item>
        </Menu.Dropdown>
      </Menu>
    </div>
  );
}
