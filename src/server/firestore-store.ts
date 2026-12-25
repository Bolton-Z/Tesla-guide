import type { Firestore } from 'firebase-admin/firestore';
import { InMemoryMembershipStore, type MembershipStore } from '../domain/membership-service.js';
import { DEFAULT_TARIFF_CONFIG } from './runtime-config.js';
import type {
  BatteryHealthSnapshot,
  ChargingSessionRecord,
  DevicePairingRecord,
  OrderRecord,
  SubscriptionRecord,
  TariffConfig,
  TripRecord,
  UserProfileRecord,
  VehicleRecord,
} from '../shared/types.js';

export interface AppDataStore extends MembershipStore {
  getOrCreateUserProfile(uid: string, email: string | null, displayName?: string | null): Promise<UserProfileRecord>;
  updateUserTariff(uid: string, tariff: TariffConfig): Promise<UserProfileRecord>;
  saveVehicle(vehicle: VehicleRecord): Promise<void>;
  getVehicle(vehicleId: string): Promise<VehicleRecord | null>;
  listVehiclesByOwner(uid: string): Promise<VehicleRecord[]>;
  deleteVehicle(vehicleId: string, uid: string): Promise<boolean>;
  saveTrip(trip: TripRecord): Promise<void>;
  listTrips(vehicleId: string, uid: string): Promise<TripRecord[]>;
  saveChargingSession(session: ChargingSessionRecord): Promise<void>;
  listChargingSessions(vehicleId: string, uid: string): Promise<ChargingSessionRecord[]>;
  saveBatterySnapshot(snapshot: BatteryHealthSnapshot): Promise<void>;
  listBatterySnapshots(vehicleId: string, uid: string): Promise<BatteryHealthSnapshot[]>;
}

export class InMemoryAppDataStore extends InMemoryMembershipStore implements AppDataStore {
  private profiles = new Map<string, UserProfileRecord>();
  private vehicles = new Map<string, VehicleRecord>();
  private trips: TripRecord[] = [];
  private charges: ChargingSessionRecord[] = [];
  private batterySnaps: BatteryHealthSnapshot[] = [];

  public async getOrCreateUserProfile(
    uid: string,
    email: string | null,
    displayName: string | null = null,
  ): Promise<UserProfileRecord> {
    const existing = this.profiles.get(uid);
    if (existing) return { ...existing };
    const now = Date.now();
    const created: UserProfileRecord = {
      ownerId: uid,
      email,
      displayName,
      phone: null,
      wechatUnionId: null,
      appleSub: null,
      tariff: { ...DEFAULT_TARIFF_CONFIG },
      createdAt: now,
      updatedAt: now,
    };
    this.profiles.set(uid, created);
    return { ...created };
  }

  public async updateUserTariff(uid: string, tariff: TariffConfig): Promise<UserProfileRecord> {
    const profile = await this.getOrCreateUserProfile(uid, null);
    const updated: UserProfileRecord = {
      ...profile,
      tariff,
      updatedAt: Date.now(),
    };
    this.profiles.set(uid, updated);
    return { ...updated };
  }

  public async saveVehicle(vehicle: VehicleRecord): Promise<void> {
    this.vehicles.set(vehicle.vehicleId, { ...vehicle });
  }

  public async getVehicle(vehicleId: string): Promise<VehicleRecord | null> {
    const v = this.vehicles.get(vehicleId);
    return v ? { ...v } : null;
  }

  public async listVehiclesByOwner(uid: string): Promise<VehicleRecord[]> {
    return Array.from(this.vehicles.values()).filter((v) => v.ownerId === uid);
  }

  public async deleteVehicle(vehicleId: string, uid: string): Promise<boolean> {
    const v = this.vehicles.get(vehicleId);
    if (!v || v.ownerId !== uid) return false;
    this.vehicles.delete(vehicleId);
    return true;
  }

  public override async setVehicleTelemetryStreamEnabled(uid: string, enabled: boolean): Promise<void> {
    await super.setVehicleTelemetryStreamEnabled(uid, enabled);
    for (const [id, v] of this.vehicles.entries()) {
      if (v.ownerId === uid) {
        this.vehicles.set(id, { ...v, telemetryStreamEnabled: enabled });
      }
    }
  }

  public async saveTrip(trip: TripRecord): Promise<void> {
    this.trips.unshift({ ...trip });
  }

  public async listTrips(vehicleId: string, uid: string): Promise<TripRecord[]> {
    return this.trips.filter((t) => t.vehicleId === vehicleId && t.ownerId === uid);
  }

  public async saveChargingSession(session: ChargingSessionRecord): Promise<void> {
    this.charges.unshift({ ...session });
  }

  public async listChargingSessions(vehicleId: string, uid: string): Promise<ChargingSessionRecord[]> {
    return this.charges.filter((c) => c.vehicleId === vehicleId && c.ownerId === uid);
  }

  public async saveBatterySnapshot(snapshot: BatteryHealthSnapshot): Promise<void> {
    this.batterySnaps.push({ ...snapshot });
  }

  public async listBatterySnapshots(vehicleId: string, uid: string): Promise<BatteryHealthSnapshot[]> {
    return this.batterySnaps
      .filter((b) => b.vehicleId === vehicleId && b.ownerId === uid)
      .sort((a, b) => a.recordedAt - b.recordedAt);
  }
}

export class FirestoreAppDataStore implements AppDataStore {
  constructor(private readonly db: Firestore) {}

  public async getOrCreateUserProfile(
    uid: string,
    email: string | null,
    displayName: string | null = null,
  ): Promise<UserProfileRecord> {
    const ref = this.db.collection('userProfiles').doc(uid);
    const snap = await ref.get();
    if (snap.exists) {
      return snap.data() as UserProfileRecord;
    }
    const now = Date.now();
    const created: UserProfileRecord = {
      ownerId: uid,
      email,
      displayName,
      phone: null,
      wechatUnionId: null,
      appleSub: null,
      tariff: { ...DEFAULT_TARIFF_CONFIG },
      createdAt: now,
      updatedAt: now,
    };
    await ref.set(created);
    return created;
  }

  public async updateUserTariff(uid: string, tariff: TariffConfig): Promise<UserProfileRecord> {
    const existing = await this.getOrCreateUserProfile(uid, null);
    const updated: UserProfileRecord = {
      ...existing,
      tariff,
      updatedAt: Date.now(),
    };
    await this.db.collection('userProfiles').doc(uid).set(updated, { merge: true });
    return updated;
  }

  public async saveVehicle(vehicle: VehicleRecord): Promise<void> {
    await this.db.collection('vehicles').doc(vehicle.vehicleId).set(vehicle);
  }

  public async getVehicle(vehicleId: string): Promise<VehicleRecord | null> {
    const snap = await this.db.collection('vehicles').doc(vehicleId).get();
    return snap.exists ? (snap.data() as VehicleRecord) : null;
  }

  public async listVehiclesByOwner(uid: string): Promise<VehicleRecord[]> {
    const snap = await this.db.collection('vehicles').where('ownerId', '==', uid).limit(20).get();
    return snap.docs.map((d) => d.data() as VehicleRecord);
  }

  public async deleteVehicle(vehicleId: string, uid: string): Promise<boolean> {
    const existing = await this.getVehicle(vehicleId);
    if (!existing || existing.ownerId !== uid) return false;
    await this.db.collection('vehicles').doc(vehicleId).delete();
    return true;
  }

  public async getSubscription(uid: string): Promise<SubscriptionRecord | null> {
    const snap = await this.db.collection('subscriptions').doc(uid).get();
    return snap.exists ? (snap.data() as SubscriptionRecord) : null;
  }

  public async saveSubscription(record: SubscriptionRecord): Promise<void> {
    await this.db.collection('subscriptions').doc(record.ownerId).set(record);
  }

  public async saveOrder(order: OrderRecord): Promise<void> {
    await this.db.collection('orders').doc(order.orderId).set(order);
  }

  public async listOrders(uid: string): Promise<OrderRecord[]> {
    const snap = await this.db.collection('orders').where('ownerId', '==', uid).limit(50).get();
    return snap.docs
      .map((d) => d.data() as OrderRecord)
      .sort((a, b) => b.createdAt - a.createdAt);
  }

  public async savePairingCode(record: DevicePairingRecord): Promise<void> {
    await this.db.collection('devicePairings').doc(record.code).set(record);
  }

  public async getPairingCode(code: string): Promise<DevicePairingRecord | null> {
    const snap = await this.db.collection('devicePairings').doc(code).get();
    return snap.exists ? (snap.data() as DevicePairingRecord) : null;
  }

  public async claimPairingCodeAtomic(
    code: string,
    deviceId: string,
    nowMs: number,
  ): Promise<{ ownerId: string; vehicleId: string }> {
    const ref = this.db.collection('devicePairings').doc(code);
    return this.db.runTransaction(async (tx) => {
      const snap = await tx.get(ref);
      if (!snap.exists) {
        throw new Error('PAIRING_CODE_NOT_FOUND');
      }
      const rec = snap.data() as DevicePairingRecord;
      if (rec.status === 'CLAIMED') {
        throw new Error('PAIRING_CODE_USED');
      }
      if (nowMs > rec.expiresAt) {
        throw new Error('PAIRING_CODE_EXPIRED');
      }
      tx.update(ref, {
        status: 'CLAIMED',
        claimedDeviceId: deviceId,
        claimedAt: nowMs,
      });
      return { ownerId: rec.ownerId, vehicleId: rec.vehicleId };
    });
  }

  public async setVehicleTelemetryStreamEnabled(uid: string, enabled: boolean): Promise<void> {
    const vehicles = await this.listVehiclesByOwner(uid);
    await Promise.all(
      vehicles.map((v) =>
        this.db.collection('vehicles').doc(v.vehicleId).set(
          { telemetryStreamEnabled: enabled, updatedAt: Date.now() },
          { merge: true },
        ),
      ),
    );
  }

  public async saveTrip(trip: TripRecord): Promise<void> {
    await this.db.collection('trips').doc(trip.tripId).set(trip);
  }

  public async listTrips(vehicleId: string, uid: string): Promise<TripRecord[]> {
    const snap = await this.db.collection('trips').where('ownerId', '==', uid).limit(50).get();
    return snap.docs
      .map((d) => d.data() as TripRecord)
      .filter((t) => t.vehicleId === vehicleId)
      .sort((a, b) => b.endedAt - a.endedAt);
  }

  public async saveChargingSession(session: ChargingSessionRecord): Promise<void> {
    await this.db.collection('chargingSessions').doc(session.sessionId).set(session);
  }

  public async listChargingSessions(vehicleId: string, uid: string): Promise<ChargingSessionRecord[]> {
    const snap = await this.db
      .collection('chargingSessions')
      .where('ownerId', '==', uid)
      .limit(50)
      .get();
    return snap.docs
      .map((d) => d.data() as ChargingSessionRecord)
      .filter((c) => c.vehicleId === vehicleId)
      .sort((a, b) => b.endedAt - a.endedAt);
  }

  public async saveBatterySnapshot(snapshot: BatteryHealthSnapshot): Promise<void> {
    await this.db.collection('batterySnapshots').doc(snapshot.snapshotId).set(snapshot);
  }

  public async listBatterySnapshots(vehicleId: string, uid: string): Promise<BatteryHealthSnapshot[]> {
    const snap = await this.db
      .collection('batterySnapshots')
      .where('ownerId', '==', uid)
      .limit(100)
      .get();
    return snap.docs
      .map((d) => d.data() as BatteryHealthSnapshot)
      .filter((b) => b.vehicleId === vehicleId)
      .sort((a, b) => a.recordedAt - b.recordedAt);
  }
}
