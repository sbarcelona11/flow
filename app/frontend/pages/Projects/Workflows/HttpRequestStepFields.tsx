import { Link } from '@inertiajs/react';
import { NumberInput, Select, Text, TextInput } from '@mantine/core';
import { useState } from 'react';

import type { ConfigItemPicker, Step } from '@/types/generated';

import { EFFECT_LABELS, EFFECT_TEXTS } from 'shared/lib/actionEffects';
import { companyProjectSettingsPath } from 'shared/routes';

import { actionOutputSpecs } from './builderDraft';
import classes from './BuilderPage.module.css';
import { INPUT_STYLES } from './inputStyles';
import { KeyValueRows } from './KeyValueRows';

const MAX_ROWS = 20;
const NONE = 'none';
const DEFAULT_SECRET_HEADER = 'Authorization';
const DEFAULT_OUTPUT = 'response.json';

interface Props {
  step: Pick<Step, 'id' | 'kindConfig'>;
  readOnly: boolean;
  configItems: ConfigItemPicker[];
  projectId?: number | null;
  onFieldChange: (field: string, value: unknown) => void;
}

type KindConfig = Step['kindConfig'];

const withoutKeys = (source: KindConfig, keys: (keyof KindConfig)[]): KindConfig => {
  const rest = { ...source };
  for (const key of keys) delete rest[key];
  return rest;
};

export function HttpRequestStepFields({ step, readOnly, configItems, projectId = null, onFieldChange }: Props) {
  const config = step.kindConfig;
  const [headerDraft, setHeaderDraft] = useState<string | null>(null);
  const args = (config.arguments ?? {}) as Record<string, unknown>;
  const secrets = configItems.filter((item) => item.itemType === 'secret');

  const update = (patch: Partial<KindConfig>) => onFieldChange('kindConfig', { ...config, ...patch });

  const setArguments = (key: 'url' | 'query' | 'headers', value: unknown) => {
    const next = { ...args };
    if (value === undefined || (typeof value === 'object' && value !== null && Object.keys(value).length === 0)) {
      delete next[key];
    } else {
      next[key] = value;
    }
    update({ arguments: next });
  };

  const chooseSecret = (value: string | null) => {
    if (!value || value === NONE) {
      onFieldChange('kindConfig', withoutKeys(config, ['secretId', 'secretHeader', 'secretPrefix']));
      return;
    }
    update({ secretId: Number(value), secretHeader: config.secretHeader ?? DEFAULT_SECRET_HEADER });
  };

  const setNumber = (key: 'timeoutSeconds' | 'maxBytes', value: string | number, scale = 1) => {
    if (typeof value === 'number') update({ [key]: Math.round(value * scale) });
    else onFieldChange('kindConfig', withoutKeys(config, [key]));
  };

  const changeOutput = (name: string) => {
    update({ outputName: name });
    onFieldChange('outputAssetSpecs', actionOutputSpecs(name.trim() || DEFAULT_OUTPUT));
  };

  return (
    <>
      <div style={{ marginBottom: 12 }}>
        <TextInput
          label="URL"
          value={typeof args.url === 'string' ? args.url : ''}
          disabled={readOnly}
          styles={INPUT_STYLES}
          onChange={(e) => setArguments('url', e.currentTarget.value)}
        />
        <div className={classes.consequence}>Read with GET over https. Redirects are not followed.</div>
      </div>

      <div style={{ marginBottom: 12 }}>
        <Text size="sm" fw={500} mb={4}>
          Query
        </Text>
        <KeyValueRows
          key={`query-${step.id}`}
          noun="query parameter"
          value={(args.query ?? {}) as Record<string, unknown>}
          readOnly={readOnly}
          max={MAX_ROWS}
          onChange={(query) => setArguments('query', query)}
        />
      </div>

      <div style={{ marginBottom: 12 }}>
        <Text size="sm" fw={500} mb={4}>
          Headers
        </Text>
        <KeyValueRows
          key={`headers-${step.id}`}
          noun="header"
          value={(args.headers ?? {}) as Record<string, unknown>}
          readOnly={readOnly}
          max={MAX_ROWS}
          onChange={(headers) => setArguments('headers', headers)}
        />
      </div>

      <div style={{ marginBottom: 12 }}>
        <Select
          label="Secret"
          data={[{ value: NONE, label: 'None' }, ...secrets.map((s) => ({ value: String(s.id), label: s.name }))]}
          value={config.secretId != null ? String(config.secretId) : NONE}
          disabled={readOnly}
          allowDeselect={false}
          styles={INPUT_STYLES}
          onChange={chooseSecret}
        />
        {config.secretId != null && (
          <>
            <TextInput
              mt={8}
              label="Secret header"
              placeholder={DEFAULT_SECRET_HEADER}
              value={headerDraft ?? config.secretHeader ?? ''}
              onBlur={() => setHeaderDraft(null)}
              disabled={readOnly}
              styles={INPUT_STYLES}
              onChange={(e) => {
                const header = e.currentTarget.value;
                setHeaderDraft(header);
                if (header === '') onFieldChange('kindConfig', withoutKeys(config, ['secretHeader']));
                else update({ secretHeader: header });
              }}
            />
            <TextInput
              mt={8}
              label="Secret prefix"
              placeholder="Bearer "
              value={config.secretPrefix ?? ''}
              disabled={readOnly}
              styles={INPUT_STYLES}
              onChange={(e) => {
                const prefix = e.currentTarget.value;
                if (prefix === '') onFieldChange('kindConfig', withoutKeys(config, ['secretPrefix']));
                else update({ secretPrefix: prefix });
              }}
            />
          </>
        )}
        <div className={classes.consequence}>
          A secret is sent only to a host on this project&apos;s allowed list (Project settings).
          {projectId != null && !readOnly && (
            <>
              {' '}
              <Link href={companyProjectSettingsPath(projectId)}>Edit allowed hosts</Link>
            </>
          )}
        </div>
      </div>

      <div style={{ marginBottom: 12, display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 8 }}>
        <NumberInput
          label="Timeout (seconds)"
          min={1}
          max={60}
          allowDecimal={false}
          value={config.timeoutSeconds ?? ''}
          disabled={readOnly}
          styles={INPUT_STYLES}
          onChange={(value) => setNumber('timeoutSeconds', value)}
        />
        <NumberInput
          label="Largest answer (KB)"
          min={1}
          allowDecimal={false}
          value={config.maxBytes != null ? Math.round(config.maxBytes / 1024) : ''}
          disabled={readOnly}
          styles={INPUT_STYLES}
          onChange={(value) => setNumber('maxBytes', value, 1024)}
        />
      </div>

      <div style={{ marginBottom: 12 }}>
        <TextInput
          label="Output name"
          value={config.outputName ?? DEFAULT_OUTPUT}
          disabled={readOnly}
          styles={INPUT_STYLES}
          onChange={(e) => changeOutput(e.currentTarget.value)}
        />
        <div className={classes.consequence}>The answer is saved to this file for later steps.</div>
      </div>

      <div>
        <Text size="sm" fw={500}>
          Effect
        </Text>
        <Text size="sm">{EFFECT_LABELS.read}</Text>
        <div className={classes.consequence}>{EFFECT_TEXTS.read}</div>
      </div>
    </>
  );
}
