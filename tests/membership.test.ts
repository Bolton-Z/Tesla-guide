import { describe, expect, it } from 'vitest';
import {
  AppleIapVerifyAdapter,
  InMemoryMembershipStore,
  MEMBERSHIP_PLANS,
  MembershipService,
  TRIAL_DURATION_MS,
  WeChatPayV3Adapter,
} from '../src/domain/membership-service.js';

describe('MembershipService (Review Focus #4 & #5)', () => {
  it('grants 15-day trial once per uid, locks cockpit nav + disables 500ms telemetry after 15 days, and blocks re-bind reset', async () => {
    const store = new InMemoryMembershipStore();
    const svc = new MembershipService(store);
    const t0 = 1_700_000_000_000;

    const first = await svc.activateTrialOnFirstBind('user_1', 'veh_1', t0);
    expect(first.subscription.status).toBe('TRIAL');
    expect(first.subscription.planId).toBe('TRIAL_15D');
    expect(first.telemetryStreamEnabled).toBe(true);

    const midTrial = await svc.evaluateEntitlement('user_1', t0 + 5 * 86_400_000);
    expect(midTrial.cockpitNavAllowed).toBe(true);
    expect(midTrial.daysRemaining).toBe(10);

    // Day 16: expired -> cockpit nav locked, high-freq telemetry stream auto-disabled
    const expired = await svc.evaluateEntitlement('user_1', t0 + TRIAL_DURATION_MS + 1000);
    expect(expired.cockpitNavAllowed).toBe(false);
    expect(expired.telemetryStreamEnabled).toBe(false);
    expect(expired.status).toBe('EXPIRED');
    expect(expired.daysRemaining).toBe(0);

    // Unbind & re-bind on Day 16 MUST NOT reset trial (Review Focus #4)
    const rebind = await svc.activateTrialOnFirstBind('user_1', 'veh_2', t0 + TRIAL_DURATION_MS + 5000);
    expect(rebind.subscription.status).toBe('EXPIRED');
    expect(rebind.telemetryStreamEnabled).toBe(false);

    // Sandbox VIP renewal immediately restores cockpit nav & telemetry stream
    const yearlySub = await svc.purchaseWithSandbox('user_1', 'YEARLY', t0 + TRIAL_DURATION_MS + 6000);
    expect(yearlySub.status).toBe('VIP_ACTIVE');
    const renewed = await svc.evaluateEntitlement('user_1', t0 + TRIAL_DURATION_MS + 7000);
    expect(renewed.cockpitNavAllowed).toBe(true);
    expect(renewed.telemetryStreamEnabled).toBe(true);
    expect(renewed.daysRemaining).toBeGreaterThanOrEqual(364);

    // Admin lifetime VIP grant sets expiresAt to null and never expires
    const lifetime = await svc.grantAdminLifetimeVip('user_1', t0 + TRIAL_DURATION_MS + 8000);
    expect(lifetime.planId).toBe('LIFETIME');
    expect(lifetime.expiresAt).toBeNull();
    const tenYearsLater = await svc.evaluateEntitlement('user_1', t0 + 10 * 365 * 86_400_000);
    expect(tenYearsLater.cockpitNavAllowed).toBe(true);
    expect(tenYearsLater.status).toBe('VIP_ACTIVE');
    expect(MEMBERSHIP_PLANS.length).toBe(4);
  });

  it('rejects expired (>5 min), unknown, and already-used 6-digit pairing codes (Review Focus #5)', async () => {
    const svc = new MembershipService(new InMemoryMembershipStore());
    const p1 = await svc.createPairingCode('user_1', 'veh_1', 1000);
    expect(p1.code).toMatch(/^\d{6}$/);

    const claimed = await svc.claimPairingCode(p1.code, 'android_spare_1', 50_000);
    expect(claimed).toEqual({ ownerId: 'user_1', vehicleId: 'veh_1' });
    await expect(svc.claimPairingCode(p1.code, 'attacker', 51_000)).rejects.toThrow('PAIRING_CODE_USED');

    const p2 = await svc.createPairingCode('user_1', 'veh_1', 1000);
    await expect(svc.claimPairingCode(p2.code, 'android_spare_2', 302_000)).rejects.toThrow('PAIRING_CODE_EXPIRED');

    await expect(svc.claimPairingCode('000000', 'android_spare_3', 2000)).rejects.toThrow('PAIRING_CODE_NOT_FOUND');
  });

  it('exposes clean Apple IAP and WeChat Pay V3 adapter interfaces ready for merchant credentials', async () => {
    const iap = new AppleIapVerifyAdapter();
    const wx = new WeChatPayV3Adapter();
    await expect(iap.verifyPayment({ uid: 'u1', planId: 'MONTHLY', receiptOrToken: '' })).rejects.toThrow(
      'APPLE_IAP_CREDENTIALS_NOT_CONFIGURED',
    );
    await expect(wx.verifyPayment({ uid: 'u1', planId: 'MONTHLY', receiptOrToken: '' })).rejects.toThrow(
      'WECHAT_PAY_V3_CREDENTIALS_NOT_CONFIGURED',
    );
  });
});
