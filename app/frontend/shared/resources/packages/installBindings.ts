import type { SecretChoice } from './PermissionsSummary';

/** What the plan is computed with: the kind of each binding, never a typed value. */
export const plannedBindings = (choices: Record<string, SecretChoice>) =>
  Object.fromEntries(
    Object.entries(choices)
      .filter(([, choice]) => choice !== '')
      .map(([name, choice]) => [
        name,
        choice.startsWith('item:') ? { config_item_id: choice.slice('item:'.length) } : { value: '' },
      ]),
  );

/** What an install is posted with: the typed value of each secret entered now. */
export const postedBindings = (choices: Record<string, SecretChoice>, values: Record<string, string>) =>
  Object.fromEntries(
    Object.entries(choices)
      .filter(([, choice]) => choice !== '')
      .map(([name, choice]) => [
        name,
        choice.startsWith('item:') ? { config_item_id: choice.slice('item:'.length) } : { value: values[name] ?? '' },
      ]),
  );
