import { describe, expect, it } from 'vitest';
import { leaseRecoveryAction } from '../../src/lease-recovery.js';

describe('worker lease recovery policy', () => {
  it('requeues only work that never reached the upstream-start marker', () => {
    const now = new Date('2026-07-25T10:00:00.000Z');
    expect(leaseRecoveryAction(null, now, 30_000)).toBe('requeue_unstarted');
  });

  it('holds started work without a duplicate generation until the server execution deadline', () => {
    const now = new Date('2026-07-25T10:00:00.000Z');
    expect(leaseRecoveryAction(new Date('2026-07-25T09:59:45.000Z'), now, 30_000)).toBe('hold_observation');
    expect(leaseRecoveryAction(new Date('2026-07-25T09:59:29.999Z'), now, 30_000)).toBe('terminal_timeout');
  });
});
