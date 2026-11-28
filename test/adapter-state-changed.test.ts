import { expect, test } from 'bun:test';

import type { AdapterStateChangedEvent } from '../src/definitions';

test('AdapterStateChangedEvent carries enabled flag', () => {
  const off: AdapterStateChangedEvent = { enabled: false };
  const on: AdapterStateChangedEvent = { enabled: true };
  expect(off.enabled).toBe(false);
  expect(on.enabled).toBe(true);
});
