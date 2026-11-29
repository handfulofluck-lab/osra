import { describe, test, expect } from '@jest/globals';

describe('sameReviewFamily', () => {
  test('Neon family matches its peer families', async () => {
    const mod = await import('./verified-gate-policy.mjs');
    const { FAMILY, sameReviewFamily } = mod;
    const neonFamily = FAMILY['Neon'];
    const carbonFamily = FAMILY['Antigravity']; // google-carbon
    const hydrogenFamily = FAMILY['Hydrogen']; // google-hydrogen

    // Neon should be considered same as its peer families
    expect(sameReviewFamily(neonFamily, carbonFamily)).toBe(true);
    expect(sameReviewFamily(neonFamily, hydrogenFamily)).toBe(true);

    // Different families should not match
    expect(sameReviewFamily(neonFamily, 'anthropic')).toBe(false);
    expect(sameReviewFamily('anthropic', carbonFamily)).toBe(false);
  });
});