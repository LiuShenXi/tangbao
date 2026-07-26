export type LeaseRecoveryAction = 'requeue_unstarted' | 'hold_observation' | 'terminal_timeout';

/**
 * A lost lease does not prove an upstream generation failed. Only work that
 * never reached the upstream-start marker may be queued again. Started work
 * remains observable-but-unclaimable until the configured server execution
 * deadline, which is the same deadline used by a live worker's abort timer.
 */
export function leaseRecoveryAction(upstreamStartedAt: Date | null, now: Date, jobMaxMs: number): LeaseRecoveryAction {
  if (upstreamStartedAt === null) return 'requeue_unstarted';
  return now.getTime() - upstreamStartedAt.getTime() >= jobMaxMs ? 'terminal_timeout' : 'hold_observation';
}
