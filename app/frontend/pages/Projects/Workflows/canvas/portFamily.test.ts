import { describe, expect, it } from 'vitest';

import { portLook } from './portFamily';

describe('portLook', () => {
  it('reads aixle/string@1 as a text circle', () => {
    expect(portLook('aixle/string@1')).toMatchObject({ family: 'text', shape: 'circle', list: false });
  });

  it('reads aixle/number@1 as a number diamond', () => {
    expect(portLook('aixle/number@1')).toMatchObject({ family: 'number', shape: 'diamond', list: false });
  });

  it('reads aixle/integer@1 as a number diamond', () => {
    expect(portLook('aixle/integer@1')).toMatchObject({ family: 'number', shape: 'diamond', list: false });
  });

  it('reads aixle/boolean@1 as a boolean triangle', () => {
    expect(portLook('aixle/boolean@1')).toMatchObject({ family: 'boolean', shape: 'triangle', list: false });
  });

  it.each(['aixle/date@1', 'aixle/datetime@1', 'aixle/period@1'])('reads %s as a time hexagon', (type) => {
    expect(portLook(type)).toMatchObject({ family: 'time', shape: 'hexagon', list: false });
  });

  it('reads aixle/record@1 as a record square', () => {
    expect(portLook('aixle/record@1')).toMatchObject({ family: 'record', shape: 'square', list: false });
  });

  it('reads aixle/file@1 as a file tab', () => {
    expect(portLook('aixle/file@1')).toMatchObject({ family: 'file', shape: 'tab', list: false });
  });

  it('reads list<aixle/file@1> as a file tab with a double ring', () => {
    expect(portLook('list<aixle/file@1>')).toMatchObject({ family: 'file', shape: 'tab', list: true });
  });

  it('reads a bare list as any with a double ring', () => {
    expect(portLook('list')).toMatchObject({ family: 'any', shape: 'hollow', list: true });
  });

  it.each([null, undefined, '', 'acme/widget@3'])('reads an unknown or null type as a hollow any (%s)', (type) => {
    expect(portLook(type)).toMatchObject({ family: 'any', shape: 'hollow', list: false });
  });

  it('gives the colour as the family token', () => {
    expect(portLook('aixle/datetime@1').colour).toBe('var(--app-port-time)');
    expect(portLook('list<aixle/integer@1>').colour).toBe('var(--app-port-number)');
    expect(portLook(null).colour).toBe('var(--app-port-any)');
  });
});
