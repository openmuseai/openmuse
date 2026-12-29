import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readOrigins } from '../origins.mjs';

const env = {
  MOBILE_SOCIAL_MAIN_ORIGIN: 'https://main.example.invalid/',
  MOBILE_SOCIAL_NATIVE_ORIGIN: 'http://native.example.invalid:9999',
};

test('normalizes deployment origins without interchanging the two grants', () => {
  assert.deepEqual(readOrigins(env), {
    main: 'https://main.example.invalid',
    native: env.MOBILE_SOCIAL_NATIVE_ORIGIN,
  });
});

test('rejects missing or non-origin endpoints without logging their values', () => {
  for (const key of Object.keys(env)) {
    for (const value of [undefined, ' ', 'bad', 'file:///bad',
      'https://user@host', 'https://host/path', 'https://host?q', 'https://host#ref']) {
      assert.throws(() => readOrigins({ ...env, [key]: value }),
        { message: (value?.trim() ? 'Invalid ' : 'Missing ') + key });
    }
  }
});
