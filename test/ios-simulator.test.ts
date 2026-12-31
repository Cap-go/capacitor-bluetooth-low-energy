import { expect, test } from 'bun:test';

import { pickSimulator } from '../scripts/test-ios.mjs';

const runtime = (version: string) => `com.apple.CoreSimulator.SimRuntime.${version}`;
const device = (name: string, udid: string, isAvailable = true) => ({ name, udid, isAvailable });

test('picks an iPhone on the newest iOS runtime whatever the model', () => {
  const picked = pickSimulator({
    [runtime('iOS-9-3')]: [device('iPhone 6s', 'old')],
    [runtime('iOS-26-1')]: [device('iPad Pro', 'ipad'), device('iPhone SE (3rd generation)', 'se')],
    [runtime('iOS-18-6')]: [device('iPhone 16', 'sixteen')],
    [runtime('watchOS-26-1')]: [device('Apple Watch', 'watch')],
  });
  expect(picked?.udid).toBe('se');
});

test('ignores unavailable, unsupported and non iPhone simulators', () => {
  const picked = pickSimulator({
    [runtime('iOS-15-5')]: [device('iPhone 13', 'unsupported')],
    [runtime('iOS-26-1')]: [device('iPhone 17', 'unavailable', false), device('iPad Pro', 'ipad')],
  });
  expect(picked).toBeUndefined();
});

test('returns nothing when no simulator is installed', () => {
  expect(pickSimulator({})).toBeUndefined();
});
