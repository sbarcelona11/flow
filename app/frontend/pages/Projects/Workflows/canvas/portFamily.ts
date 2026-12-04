export type PortFamily = 'text' | 'number' | 'boolean' | 'time' | 'record' | 'file' | 'any';
export type PortShape = 'circle' | 'diamond' | 'triangle' | 'hexagon' | 'square' | 'tab' | 'hollow';

export interface PortLook {
  family: PortFamily;
  shape: PortShape;
  list: boolean;
  colour: string;
}

const FAMILY_OF_TYPE: Record<string, PortFamily> = {
  'aixle/string@1': 'text',
  'aixle/number@1': 'number',
  'aixle/integer@1': 'number',
  'aixle/boolean@1': 'boolean',
  'aixle/date@1': 'time',
  'aixle/datetime@1': 'time',
  'aixle/period@1': 'time',
  'aixle/record@1': 'record',
  'aixle/file@1': 'file',
};

const SHAPE_OF_FAMILY: Record<PortFamily, PortShape> = {
  text: 'circle',
  number: 'diamond',
  boolean: 'triangle',
  time: 'hexagon',
  record: 'square',
  file: 'tab',
  any: 'hollow',
};

const LIST_OF = /^list<(.+)>$/;

export function portLook(type: string | null | undefined): PortLook {
  const raw = type?.trim() ?? '';
  const inner = LIST_OF.exec(raw)?.[1];
  const list = inner !== undefined || raw === 'list';
  const family = FAMILY_OF_TYPE[inner ?? raw] ?? 'any';
  return { family, shape: SHAPE_OF_FAMILY[family], list, colour: `var(--app-port-${family})` };
}
