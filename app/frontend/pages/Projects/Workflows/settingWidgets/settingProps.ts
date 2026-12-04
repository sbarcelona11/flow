export interface SettingProps<V> {
  stepId: number;
  value: V;
  readOnly: boolean;
  onChange: (next: V) => void;
  /** Appended to each field's accessible name, e.g. " of <step>" where several steps show the field at once. */
  labelSuffix?: string;
  /** Leaves out the consequence and helper text; the labels stay. */
  compact?: boolean;
}

/** The accessible name a field gets with a suffix; without one the visible label names it. */
export const suffixed = (label: string, suffix: string | undefined) => (suffix ? `${label}${suffix}` : undefined);
