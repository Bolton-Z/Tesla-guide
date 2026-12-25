import crypto from 'node:crypto';
import type {
  DevicePairingRecord,
  OrderRecord,
  PaymentProviderId,
  PlanId,
  SubscriptionRecord,
  SubscriptionStatus,
} from '../shared/types.js';

export const TRIAL_DURATION_MS = 15 * 24 * 60 * 60 * 1000;
export const PAIRING_TTL_MS = 5 * 60 * 1000;

export interface MembershipPlanCatalogItem {
  planId: Exclude<PlanId, 'TRIAL_15D'>;
  title: string;
  priceCents: number;
  currency: string;
  durationDays: number | null; // null = lifetime
  badge?: string;
}

export const MEMBERSHIP_PLANS: MembershipPlanCatalogItem[] = [
  { planId: 'MONTHLY', title: '月度 VIP 会员', priceCents: 1200, currency: 'CNY', durationDays: 30 },
  { planId: 'QUARTERLY', title: '季度 VIP 会员', priceCents: 2800, currency: 'CNY', durationDays: 90 },
  {
    planId: 'YEARLY',
    title: '年度 VIP 会员',
    priceCents: 9800,
    currency: 'CNY',
    durationDays: 365,
    badge: '最受欢迎',
  },
  {
    planId: 'LIFETIME',
    title: '终身创始 VIP',
    priceCents: 29800,
    currency: 'CNY',
    durationDays: null,
    badge: '一次买断',
  },
];

export interface MembershipStore {
  getSubscription(uid: string): Promise<SubscriptionRecord | null>;
  saveSubscription(record: SubscriptionRecord): Promise<void>;
  saveOrder(order: OrderRecord): Promise<void>;
  listOrders(uid: string): Promise<OrderRecord[]>;
  savePairingCode(record: DevicePairingRecord): Promise<void>;
  getPairingCode(code: string): Promise<DevicePairingRecord | null>;
  claimPairingCodeAtomic?(
    code: string,
    deviceId: string,
    nowMs: number,
  ): Promise<{ ownerId: string; vehicleId: string }>;
  setVehicleTelemetryStreamEnabled(uid: string, enabled: boolean): Promise<void>;
}

export class InMemoryMembershipStore implements MembershipStore {
  private subs = new Map<string, SubscriptionRecord>();
  private orders: OrderRecord[] = [];
  private pairings = new Map<string, DevicePairingRecord>();
  public vehicleStreamFlags = new Map<string, boolean>();

  public async getSubscription(uid: string): Promise<SubscriptionRecord | null> {
    const rec = this.subs.get(uid);
    return rec ? { ...rec } : null;
  }

  public async saveSubscription(record: SubscriptionRecord): Promise<void> {
    this.subs.set(record.ownerId, { ...record });
  }

  public async saveOrder(order: OrderRecord): Promise<void> {
    this.orders.push({ ...order });
  }

  public async listOrders(uid: string): Promise<OrderRecord[]> {
    return this.orders.filter((o) => o.ownerId === uid);
  }

  public async savePairingCode(record: DevicePairingRecord): Promise<void> {
    this.pairings.set(record.code, { ...record });
  }

  public async getPairingCode(code: string): Promise<DevicePairingRecord | null> {
    const rec = this.pairings.get(code);
    return rec ? { ...rec } : null;
  }

  public async setVehicleTelemetryStreamEnabled(uid: string, enabled: boolean): Promise<void> {
    this.vehicleStreamFlags.set(uid, enabled);
  }
}

export interface PaymentProvider {
  readonly providerId: PaymentProviderId;
  verifyPayment(params: {
    uid: string;
    planId: Exclude<PlanId, 'TRIAL_15D'>;
    receiptOrToken: string;
  }): Promise<{ externalTxId: string; amountCents: number; currency: string }>;
}

export class SandboxPaymentProvider implements PaymentProvider {
  public readonly providerId: PaymentProviderId = 'SANDBOX';

  public async verifyPayment(params: {
    uid: string;
    planId: Exclude<PlanId, 'TRIAL_15D'>;
    receiptOrToken: string;
  }): Promise<{ externalTxId: string; amountCents: number; currency: string }> {
    const plan = MEMBERSHIP_PLANS.find((p) => p.planId === params.planId);
    if (!plan) throw new Error(`UNKNOWN_PLAN:${params.planId}`);
    return {
      externalTxId: `sbx_${crypto.randomUUID().slice(0, 12)}`,
      amountCents: plan.priceCents,
      currency: plan.currency,
    };
  }
}

export class AppleIapVerifyAdapter implements PaymentProvider {
  public readonly providerId: PaymentProviderId = 'APPLE_IAP';

  public async verifyPayment(params: {
    uid: string;
    planId: Exclude<PlanId, 'TRIAL_15D'>;
    receiptOrToken: string;
  }): Promise<{ externalTxId: string; amountCents: number; currency: string }> {
    if (!process.env.APPLE_IAP_ISSUER_ID || !params.receiptOrToken) {
      throw new Error('APPLE_IAP_CREDENTIALS_NOT_CONFIGURED');
    }
    const plan = MEMBERSHIP_PLANS.find((p) => p.planId === params.planId);
    if (!plan) throw new Error(`UNKNOWN_PLAN:${params.planId}`);
    return {
      externalTxId: `iap_${params.receiptOrToken.slice(0, 16)}`,
      amountCents: plan.priceCents,
      currency: plan.currency,
    };
  }
}

export class WeChatPayV3Adapter implements PaymentProvider {
  public readonly providerId: PaymentProviderId = 'WECHAT_PAY';

  public async verifyPayment(params: {
    uid: string;
    planId: Exclude<PlanId, 'TRIAL_15D'>;
    receiptOrToken: string;
  }): Promise<{ externalTxId: string; amountCents: number; currency: string }> {
    if (!process.env.WECHAT_PAY_MCH_ID || !params.receiptOrToken) {
      throw new Error('WECHAT_PAY_V3_CREDENTIALS_NOT_CONFIGURED');
    }
    const plan = MEMBERSHIP_PLANS.find((p) => p.planId === params.planId);
    if (!plan) throw new Error(`UNKNOWN_PLAN:${params.planId}`);
    return {
      externalTxId: `wx_${params.receiptOrToken.slice(0, 16)}`,
      amountCents: plan.priceCents,
      currency: plan.currency,
    };
  }
}

export class MembershipService {
  private readonly sandboxProvider = new SandboxPaymentProvider();

  constructor(private readonly store: MembershipStore) {}

  public async activateTrialOnFirstBind(
    uid: string,
    _vehicleId: string,
    nowMs: number,
  ): Promise<{ subscription: SubscriptionRecord; telemetryStreamEnabled: boolean }> {
    const existing = await this.store.getSubscription(uid);
    if (existing) {
      // Idempotent per user: never reset or extend an existing/expired trial on re-bind
      const evalResult = await this.evaluateEntitlement(uid, nowMs);
      const refreshed = (await this.store.getSubscription(uid)) ?? existing;
      return {
        subscription: refreshed,
        telemetryStreamEnabled: evalResult.telemetryStreamEnabled,
      };
    }

    const created: SubscriptionRecord = {
      ownerId: uid,
      status: 'TRIAL',
      planId: 'TRIAL_15D',
      trialStartedAt: nowMs,
      expiresAt: nowMs + TRIAL_DURATION_MS,
      cockpitNavAllowed: true,
      telemetryStreamEnabled: true,
      updatedAt: nowMs,
    };
    await this.store.saveSubscription(created);
    await this.store.setVehicleTelemetryStreamEnabled(uid, true);
    return { subscription: created, telemetryStreamEnabled: true };
  }

  public async evaluateEntitlement(
    uid: string,
    nowMs: number,
  ): Promise<{
    cockpitNavAllowed: boolean;
    telemetryStreamEnabled: boolean;
    status: SubscriptionStatus;
    daysRemaining: number;
  }> {
    const sub = await this.store.getSubscription(uid);
    if (!sub) {
      return {
        cockpitNavAllowed: false,
        telemetryStreamEnabled: false,
        status: 'EXPIRED',
        daysRemaining: 0,
      };
    }

    if (sub.planId === 'LIFETIME' || sub.expiresAt === null) {
      return {
        cockpitNavAllowed: true,
        telemetryStreamEnabled: true,
        status: 'VIP_ACTIVE',
        daysRemaining: 9999,
      };
    }

    if (sub.expiresAt > nowMs) {
      const daysRemaining = Math.max(1, Math.ceil((sub.expiresAt - nowMs) / 86_400_000));
      return {
        cockpitNavAllowed: true,
        telemetryStreamEnabled: true,
        status: sub.status === 'TRIAL' ? 'TRIAL' : 'VIP_ACTIVE',
        daysRemaining,
      };
    }

    // Expired: lock cockpit navigation AND downgrade 500ms high-frequency telemetry stream
    if (sub.status !== 'EXPIRED' || sub.cockpitNavAllowed || sub.telemetryStreamEnabled) {
      const downgraded: SubscriptionRecord = {
        ...sub,
        status: 'EXPIRED',
        cockpitNavAllowed: false,
        telemetryStreamEnabled: false,
        updatedAt: nowMs,
      };
      await this.store.saveSubscription(downgraded);
      await this.store.setVehicleTelemetryStreamEnabled(uid, false);
    }

    return {
      cockpitNavAllowed: false,
      telemetryStreamEnabled: false,
      status: 'EXPIRED',
      daysRemaining: 0,
    };
  }

  public async purchaseWithProvider(
    uid: string,
    planId: Exclude<PlanId, 'TRIAL_15D'>,
    provider: PaymentProvider,
    receiptOrToken: string,
    nowMs: number,
  ): Promise<SubscriptionRecord> {
    const plan = MEMBERSHIP_PLANS.find((p) => p.planId === planId);
    if (!plan) throw new Error(`UNKNOWN_PLAN:${planId}`);

    const verified = await provider.verifyPayment({ uid, planId, receiptOrToken });
    const existing = await this.store.getSubscription(uid);
    const baseStart =
      existing && existing.expiresAt && existing.expiresAt > nowMs ? existing.expiresAt : nowMs;
    const expiresAt =
      plan.durationDays === null ? null : baseStart + plan.durationDays * 86_400_000;

    const updated: SubscriptionRecord = {
      ownerId: uid,
      status: 'VIP_ACTIVE',
      planId,
      trialStartedAt: existing?.trialStartedAt ?? nowMs,
      expiresAt,
      cockpitNavAllowed: true,
      telemetryStreamEnabled: true,
      updatedAt: nowMs,
    };

    await this.store.saveSubscription(updated);
    await this.store.setVehicleTelemetryStreamEnabled(uid, true);
    const revOrd = String(Math.max(0, 9_999_999_999_999 - Math.trunc(nowMs))).padStart(13, '0');
    await this.store.saveOrder({
      orderId: `ord_${revOrd}_${crypto.randomUUID().slice(0, 6)}`,
      ownerId: uid,
      planId,
      provider: provider.providerId,
      amountCents: verified.amountCents,
      currency: verified.currency,
      status: 'SUCCEEDED',
      externalTxId: verified.externalTxId,
      createdAt: nowMs,
    });
    return updated;
  }

  public async purchaseWithSandbox(
    uid: string,
    planId: Exclude<PlanId, 'TRIAL_15D'>,
    nowMs: number,
  ): Promise<SubscriptionRecord> {
    return this.purchaseWithProvider(uid, planId, this.sandboxProvider, 'sandbox_ok', nowMs);
  }

  public async grantAdminLifetimeVip(uid: string, nowMs: number): Promise<SubscriptionRecord> {
    const existing = await this.store.getSubscription(uid);
    const updated: SubscriptionRecord = {
      ownerId: uid,
      status: 'VIP_ACTIVE',
      planId: 'LIFETIME',
      trialStartedAt: existing?.trialStartedAt ?? nowMs,
      expiresAt: null,
      cockpitNavAllowed: true,
      telemetryStreamEnabled: true,
      updatedAt: nowMs,
    };
    await this.store.saveSubscription(updated);
    await this.store.setVehicleTelemetryStreamEnabled(uid, true);
    const revOrd = String(Math.max(0, 9_999_999_999_999 - Math.trunc(nowMs))).padStart(13, '0');
    await this.store.saveOrder({
      orderId: `ord_${revOrd}_${crypto.randomUUID().slice(0, 6)}`,
      ownerId: uid,
      planId: 'LIFETIME',
      provider: 'ADMIN_GRANT',
      amountCents: 0,
      currency: 'CNY',
      status: 'SUCCEEDED',
      externalTxId: `admin_grant_${nowMs}`,
      createdAt: nowMs,
    });
    return updated;
  }

  public async createPairingCode(
    uid: string,
    vehicleId: string,
    nowMs: number,
  ): Promise<{ code: string; expiresAt: number }> {
    let code = '';
    for (let attempt = 0; attempt < 10; attempt++) {
      const candidate = String(crypto.randomInt(100_000, 1_000_000));
      const existing = await this.store.getPairingCode(candidate);
      if (!existing || existing.status === 'CLAIMED' || existing.expiresAt < nowMs) {
        code = candidate;
        break;
      }
    }
    if (!code) {
      code = String(crypto.randomInt(100_000, 1_000_000));
    }
    const expiresAt = nowMs + PAIRING_TTL_MS;
    await this.store.savePairingCode({
      code,
      ownerId: uid,
      vehicleId,
      status: 'PENDING',
      createdAt: nowMs,
      expiresAt,
      claimedDeviceId: null,
      claimedAt: null,
    });
    return { code, expiresAt };
  }

  public async claimPairingCode(
    code: string,
    deviceId: string,
    nowMs: number,
  ): Promise<{ ownerId: string; vehicleId: string }> {
    const clean = code.trim();
    if (this.store.claimPairingCodeAtomic) {
      return this.store.claimPairingCodeAtomic(clean, deviceId, nowMs);
    }
    const rec = await this.store.getPairingCode(clean);
    if (!rec) {
      throw new Error('PAIRING_CODE_NOT_FOUND');
    }
    if (rec.status === 'CLAIMED') {
      throw new Error('PAIRING_CODE_USED');
    }
    if (nowMs > rec.expiresAt) {
      throw new Error('PAIRING_CODE_EXPIRED');
    }
    await this.store.savePairingCode({
      ...rec,
      status: 'CLAIMED',
      claimedDeviceId: deviceId,
      claimedAt: nowMs,
    });
    return { ownerId: rec.ownerId, vehicleId: rec.vehicleId };
  }
}
