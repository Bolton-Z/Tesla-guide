import React, { useEffect, useRef, useState } from 'react';
import { onAuthStateChanged, signOut, type User } from 'firebase/auth';
import { collection, doc, onSnapshot, query, where, type Unsubscribe } from 'firebase/firestore';
import {
  auth,
  db,
  ensureGoogleSignedIn,
  handleFirestoreError,
  normalizeLocalhostRedirect,
  OperationType,
} from './firebase-client.js';
import type {
  ActiveNavDestination,
  BatteryHealthSnapshot,
  ChargingSessionRecord,
  OrderRecord,
  PlanId,
  SubscriptionRecord,
  TariffConfig,
  TimelineSegment24h,
  TripRecord,
  UserProfileRecord,
  VehicleRecord,
  WsServerFrame,
} from '../shared/types.js';

type ManagerTab = 'vehicle' | 'trips' | 'battery' | 'profile';

const DEMO_VEHICLE_PREVIEW = {
  displayName: 'Model Y 长续航全轮驱动',
  socPercent: 82,
  ratedRangeKm: 428,
  insideTempC: 23.5,
  outsideTempC: 21.0,
  locked: true,
  sentryMode: true,
  climateOn: false,
  chargeLimitSoc: 90,
};

export function App(): React.ReactElement {
  const [user, setUser] = useState<User | null>(null);
  const [needsBrowserLink, setNeedsBrowserLink] = useState(false);
  const [errorBanner, setErrorBanner] = useState<string | null>(null);
  const [toastMsg, setToastMsg] = useState<string | null>(null);

  const [mode, setMode] = useState<'companion' | 'cockpit'>('companion');
  const [tab, setTab] = useState<ManagerTab>('vehicle');

  // Firestore & API synchronized state
  const [profile, setProfile] = useState<UserProfileRecord | null>(null);
  const [vehicles, setVehicles] = useState<VehicleRecord[]>([]);
  const [trips, setTrips] = useState<TripRecord[]>([]);
  const [charges, setCharges] = useState<ChargingSessionRecord[]>([]);
  const [sohList, setSohList] = useState<BatteryHealthSnapshot[]>([]);
  const [subscription, setSubscription] = useState<SubscriptionRecord | null>(null);
  const [orders, setOrders] = useState<OrderRecord[]>([]);
  const [timeline24h, setTimeline24h] = useState<TimelineSegment24h[]>([]);

  // Cockpit live state
  const [activeDest, setActiveDest] = useState<ActiveNavDestination | null>(null);
  const [cockpitOverviewMode, setCockpitOverviewMode] = useState(false);
  const [ttsMuted, setTtsMuted] = useState(false);
  const [powerState, setPowerState] = useState<'AWAKE' | 'SLEEPING'>('AWAKE');
  const [cockpitLockedReason, setCockpitLockedReason] = useState<string | null>(null);
  const [pairingInfo, setPairingInfo] = useState<{ code: string; expiresAt: number } | null>(null);
  const [teslaLinks, setTeslaLinks] = useState<{ oauthUrl: string; virtualKeyUrl: string } | null>(null);

  // Forms
  const [vinInput, setVinInput] = useState('LRW3E7FA9PC888888');
  const [carNameInput, setCarNameInput] = useState('我的特斯拉');
  const [regionInput, setRegionInput] = useState<'cn' | 'global'>('cn');
  const [peakPrice, setPeakPrice] = useState('1.08');
  const [flatPrice, setFlatPrice] = useState('0.68');
  const [valleyPrice, setValleyPrice] = useState('0.32');

  const overviewTimerRef = useRef<number | null>(null);
  const toastTimerRef = useRef<number | null>(null);

  function showToast(text: string, durationMs = 3000): void {
    setToastMsg(text);
    if (toastTimerRef.current) window.clearTimeout(toastTimerRef.current);
    toastTimerRef.current = window.setTimeout(() => setToastMsg(null), durationMs);
  }

  useEffect(() => {
    normalizeLocalhostRedirect();
  }, []);

  // Scoped Firestore listeners gated strictly inside onAuthStateChanged
  useEffect(() => {
    const unsubs: Unsubscribe[] = [];
    const clearListeners = () => {
      while (unsubs.length > 0) {
        unsubs.pop()?.();
      }
    };

    const unsubAuth = onAuthStateChanged(auth, (u) => {
      clearListeners();
      setUser(u);
      if (!u) {
        setProfile(null);
        setVehicles([]);
        setTrips([]);
        setCharges([]);
        setSohList([]);
        setSubscription(null);
        setOrders([]);
        setTeslaLinks(null);
        return;
      }

      void u.getIdToken().then(async (token) => {
        try {
          const res = await fetch('/api/me', {
            headers: { Authorization: `Bearer ${token}` },
          });
          if (!res.ok) return;
          const data = (await res.json()) as {
            teslaConnect?: { oauthUrl?: string; virtualKeyUrl?: string };
          };
          if (data.teslaConnect?.oauthUrl && data.teslaConnect?.virtualKeyUrl) {
            setTeslaLinks({
              oauthUrl: data.teslaConnect.oauthUrl,
              virtualKeyUrl: data.teslaConnect.virtualKeyUrl,
            });
          }
        } catch {
          // Ignore transient network hiccup during sign-in hydration
        }
      });

      unsubs.push(
        onSnapshot(
          doc(db, 'userProfiles', u.uid),
          (snap) => {
            if (snap.exists()) {
              const data = snap.data() as UserProfileRecord;
              setProfile(data);
              setPeakPrice(String(data.tariff.peakPricePerKwh));
              setFlatPrice(String(data.tariff.flatPricePerKwh));
              setValleyPrice(String(data.tariff.valleyPricePerKwh));
            }
          },
          (err) => setErrorBanner(handleFirestoreError(err, OperationType.GET, `userProfiles/${u.uid}`).error),
        ),
      );

      unsubs.push(
        onSnapshot(
          doc(db, 'subscriptions', u.uid),
          (snap) => {
            if (snap.exists()) setSubscription(snap.data() as SubscriptionRecord);
          },
          (err) => setErrorBanner(handleFirestoreError(err, OperationType.GET, `subscriptions/${u.uid}`).error),
        ),
      );

      unsubs.push(
        onSnapshot(
          query(collection(db, 'vehicles'), where('ownerId', '==', u.uid)),
          (snap) => setVehicles(snap.docs.map((d) => d.data() as VehicleRecord)),
          (err) => setErrorBanner(handleFirestoreError(err, OperationType.LIST, 'vehicles').error),
        ),
      );

      unsubs.push(
        onSnapshot(
          query(collection(db, 'trips'), where('ownerId', '==', u.uid)),
          (snap) =>
            setTrips(
              snap.docs
                .map((d) => d.data() as TripRecord)
                .sort((a, b) => b.endedAt - a.endedAt),
            ),
          (err) => setErrorBanner(handleFirestoreError(err, OperationType.LIST, 'trips').error),
        ),
      );

      unsubs.push(
        onSnapshot(
          query(collection(db, 'chargingSessions'), where('ownerId', '==', u.uid)),
          (snap) =>
            setCharges(
              snap.docs
                .map((d) => d.data() as ChargingSessionRecord)
                .sort((a, b) => b.endedAt - a.endedAt),
            ),
          (err) => setErrorBanner(handleFirestoreError(err, OperationType.LIST, 'chargingSessions').error),
        ),
      );

      unsubs.push(
        onSnapshot(
          query(collection(db, 'batterySnapshots'), where('ownerId', '==', u.uid)),
          (snap) =>
            setSohList(
              snap.docs
                .map((d) => d.data() as BatteryHealthSnapshot)
                .sort((a, b) => a.recordedAt - b.recordedAt),
            ),
          (err) => setErrorBanner(handleFirestoreError(err, OperationType.LIST, 'batterySnapshots').error),
        ),
      );

      unsubs.push(
        onSnapshot(
          query(collection(db, 'orders'), where('ownerId', '==', u.uid)),
          (snap) =>
            setOrders(
              snap.docs
                .map((d) => d.data() as OrderRecord)
                .sort((a, b) => b.createdAt - a.createdAt),
            ),
          (err) => setErrorBanner(handleFirestoreError(err, OperationType.LIST, 'orders').error),
        ),
      );
    });

    return () => {
      clearListeners();
      unsubAuth();
    };
  }, []);

  const currentVehicle = vehicles[0] ?? null;

  // Live WebSocket connection for real-time navigation & power state sync (with exponential backoff reconnect)
  useEffect(() => {
    if (!user || !currentVehicle) return;
    let ws: WebSocket | null = null;
    let reconnectTimer: number | null = null;
    let attempt = 0;
    let cancelled = false;

    const scheduleReconnect = () => {
      if (cancelled) return;
      if (reconnectTimer !== null) window.clearTimeout(reconnectTimer);
      const delayMs = Math.min(16_000, 1000 * 2 ** attempt);
      attempt = Math.min(attempt + 1, 5);
      reconnectTimer = window.setTimeout(() => {
        void connect();
      }, delayMs);
    };

    const connect = async () => {
      try {
        const token = await user.getIdToken();
        if (cancelled) return;
        const proto = window.location.protocol === 'https:' ? 'wss:' : 'ws:';
        const role = mode === 'cockpit' ? 'spare_cockpit' : 'companion_main';
        ws = new WebSocket(
          `${proto}//${window.location.host}/ws?token=${encodeURIComponent(token)}&vehicleId=${encodeURIComponent(currentVehicle.vehicleId)}&role=${role}`,
        );
        ws.onopen = () => {
          attempt = 0;
        };
        ws.onmessage = (evt) => {
          const frame = JSON.parse(evt.data) as WsServerFrame;
          if (frame.type === 'SNAPSHOT') {
            setActiveDest(frame.activeDestination);
            setPowerState(frame.powerState);
            setCockpitLockedReason(
              !frame.entitlement.cockpitNavAllowed
                ? '15 天免费试用或 VIP 会员已到期，车载全屏同步导航已锁定'
                : null,
            );
          } else if (frame.type === 'NAV_START') {
            setCockpitLockedReason(null);
            setActiveDest(frame.event.destination);
            showToast(`已自动开启车机同步导航：${frame.event.destination?.name ?? ''}`);
          } else if (frame.type === 'NAV_REROUTE') {
            setCockpitLockedReason(null);
            setActiveDest(frame.event.destination);
            showToast(`已同步车机新目的地：${frame.event.destination?.name ?? ''}`);
          } else if (frame.type === 'NAV_STOP') {
            setActiveDest(null);
            showToast('车机已结束导航，已切回电子眼巡航模式');
          } else if (frame.type === 'SLEEP_COCKPIT') {
            setPowerState('SLEEPING');
          } else if (frame.type === 'WAKE_COCKPIT') {
            setPowerState('AWAKE');
            showToast('检测到车门解锁唤醒 · 已自动连接车机');
          } else if (frame.type === 'ENTITLEMENT_LOCKED') {
            setCockpitLockedReason(frame.reason);
          } else if (frame.type === 'VEHICLE_STATE') {
            setTimeline24h(frame.timeline24h);
          }
        };
        ws.onclose = scheduleReconnect;
        ws.onerror = () => {
          ws?.close();
        };
      } catch {
        scheduleReconnect();
      }
    };

    void connect();

    return () => {
      cancelled = true;
      if (reconnectTimer !== null) window.clearTimeout(reconnectTimer);
      ws?.close();
    };
  }, [user, currentVehicle?.vehicleId, mode]);

  async function authedFetch(url: string, init?: RequestInit): Promise<Response | null> {
    const signRes = await ensureGoogleSignedIn();
    if (signRes.needsBrowserLink) {
      setNeedsBrowserLink(true);
    }
    if (!signRes.user) {
      if (signRes.error) setErrorBanner(`请先登录 Google 账号后再保存或控车（${signRes.error}）`);
      return null;
    }
    setErrorBanner(null);
    const token = await signRes.user.getIdToken();
    return fetch(url, {
      ...init,
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${token}`,
        ...(init?.headers ?? {}),
      },
    });
  }

  async function handleBindVehicle(): Promise<void> {
    const res = await authedFetch('/api/vehicles/bind', {
      method: 'POST',
      body: JSON.stringify({
        vin: vinInput,
        displayName: carNameInput,
        modelName: 'Model Y',
        region: regionInput,
        coordMode: 'auto_wgs84',
        originalPackKwh: 66.0,
      }),
    });
    if (!res) return;
    const data = await res.json();
    if (res.ok) {
      if (data.oauthUrl && data.virtualKeyUrl) {
        setTeslaLinks({ oauthUrl: data.oauthUrl, virtualKeyUrl: data.virtualKeyUrl });
      }
      showToast('车辆绑定成功，已激活 15 天全功能 VIP 试用！');
    } else {
      setErrorBanner(data.error || '绑定车辆失败');
    }
  }

  async function handleCommand(command: string, payload?: Record<string, unknown>): Promise<void> {
    if (!currentVehicle) {
      await handleBindVehicle();
      return;
    }
    const res = await authedFetch(`/api/vehicles/${currentVehicle.vehicleId}/command`, {
      method: 'POST',
      body: JSON.stringify({ command, payload }),
    });
    if (!res) return;
    const body = await res.json();
    if (res.ok) showToast(body.message);
  }

  async function handleScenario(scenario: string): Promise<void> {
    if (!currentVehicle) {
      await handleBindVehicle();
      return;
    }
    const res = await authedFetch(`/api/simulator/${currentVehicle.vehicleId}/scenario`, {
      method: 'POST',
      body: JSON.stringify({ scenario }),
    });
    if (res && res.ok) {
      showToast(`已触发车机信号模拟：${scenario}`);
    }
  }

  async function handleSaveTariff(): Promise<void> {
    const next: Partial<TariffConfig> = {
      currency: 'CNY',
      peakPricePerKwh: Number(peakPrice),
      flatPricePerKwh: Number(flatPrice),
      valleyPricePerKwh: Number(valleyPrice),
    };
    const res = await authedFetch('/api/settings/tariff', {
      method: 'PUT',
      body: JSON.stringify(next),
    });
    if (res && res.ok) showToast('分时电价配置已保存');
  }

  async function handleCreatePairingCode(): Promise<void> {
    if (!currentVehicle) {
      await handleBindVehicle();
      return;
    }
    const res = await authedFetch('/api/pairing/create', {
      method: 'POST',
      body: JSON.stringify({ vehicleId: currentVehicle.vehicleId }),
    });
    if (res && res.ok) {
      const data = (await res.json()) as { code: string; expiresAt: number };
      setPairingInfo(data);
    }
  }

  async function handleCheckoutVip(planId: Exclude<PlanId, 'TRIAL_15D'>): Promise<void> {
    const res = await authedFetch('/api/membership/checkout', {
      method: 'POST',
      body: JSON.stringify({ planId, provider: 'SANDBOX' }),
    });
    if (res && res.ok) {
      setCockpitLockedReason(null);
      showToast('VIP 会员开通成功，车载全屏同步导航已解锁！');
    }
  }

  async function handleUpdateCoordMode(coordMode: 'auto_wgs84' | 'gcj02'): Promise<void> {
    if (!currentVehicle) return;
    const res = await authedFetch(`/api/vehicles/${currentVehicle.vehicleId}/settings`, {
      method: 'PUT',
      body: JSON.stringify({ coordMode }),
    });
    if (res && res.ok) {
      const data = (await res.json()) as { vehicle: VehicleRecord };
      setVehicles((prev) =>
        prev.map((v) => (v.vehicleId === data.vehicle.vehicleId ? data.vehicle : v)),
      );
      showToast(coordMode === 'auto_wgs84' ? '已切换为自动 WGS-84 纠偏' : '已切换为直通 GCJ-02 坐标');
    }
  }

  async function handleUnbindVehicle(): Promise<void> {
    if (!currentVehicle) return;
    const res = await authedFetch(`/api/vehicles/${currentVehicle.vehicleId}`, {
      method: 'DELETE',
    });
    if (res && res.ok) {
      setActiveDest(null);
      setVehicles((prev) => prev.filter((v) => v.vehicleId !== currentVehicle.vehicleId));
      showToast('已解绑当前车辆');
    }
  }

  function triggerVoiceCommand(cmd: 'overview' | 'follow' | 'mute' | 'unmute' | 'refresh'): void {
    if (overviewTimerRef.current) {
      window.clearTimeout(overviewTimerRef.current);
      overviewTimerRef.current = null;
    }
    if (cmd === 'overview') {
      setCockpitOverviewMode(true);
      showToast('语音口令「查看全程」：全览路线中（10 秒后自动回锁车视角）');
      overviewTimerRef.current = window.setTimeout(() => {
        setCockpitOverviewMode(false);
      }, 10_000);
    } else if (cmd === 'follow') {
      setCockpitOverviewMode(false);
      showToast('语音口令「继续导航」：已恢复 3D 车道级跟随视角');
    } else if (cmd === 'mute') {
      setTtsMuted(true);
      showToast('语音口令「静音播报」：导航播报已静音');
    } else if (cmd === 'unmute') {
      setTtsMuted(false);
      showToast('语音口令「开启播报」：已恢复简洁语音播报');
    } else if (cmd === 'refresh') {
      showToast('语音口令「刷新路线」：已重新规划躲避拥堵最优路线');
    }
  }

  const standaloneUrl = typeof window !== 'undefined' ? window.location.href : '#';
  const tick = currentVehicle?.latestTick;
  const displaySoc = tick?.socPercent ?? DEMO_VEHICLE_PREVIEW.socPercent;
  const displayRange = tick?.ratedRangeKm ?? DEMO_VEHICLE_PREVIEW.ratedRangeKm;
  const displayInTemp = tick?.insideTempC ?? DEMO_VEHICLE_PREVIEW.insideTempC;
  const displayOutTemp = tick?.outsideTempC ?? DEMO_VEHICLE_PREVIEW.outsideTempC;
  const isLocked = tick?.locked ?? DEMO_VEHICLE_PREVIEW.locked;
  const isClimate = tick?.climateOn ?? DEMO_VEHICLE_PREVIEW.climateOn;
  const isSentry = tick?.sentryMode ?? DEMO_VEHICLE_PREVIEW.sentryMode;
  const latestSoh = sohList[sohList.length - 1];

  // 100% Pure Full-Screen Cockpit Kiosk Mode (ZERO tire pressure, battery, or media clutter!)
  if (mode === 'cockpit') {
    if (powerState === 'SLEEPING') {
      return (
        <div
          className="oled-blackout"
          onDoubleClick={() => setPowerState('AWAKE')}
          title="双击屏幕紧急唤醒"
        >
          <div style={{ fontSize: 14 }}>车辆已落锁离座满 10 秒 · 车载备用机超低功耗纯黑休眠中（双击屏幕可紧急唤醒）</div>
          <div style={{ display: 'flex', gap: 12 }}>
            <button className="btn btn-primary" onClick={() => handleScenario('door_unlock')}>
              模拟拉开车门自动亮屏唤醒
            </button>
            <button className="btn" onClick={() => setMode('companion')}>
              退出专机预览
            </button>
          </div>
        </div>
      );
    }

    return (
      <div className="cockpit-fullscreen">
        {toastMsg && <div className="sync-toast">{toastMsg}</div>}

        {cockpitLockedReason && (
          <div className="lock-overlay">
            <span className="badge badge-danger">会员权益已到期</span>
            <h2 style={{ fontSize: 24 }}>{cockpitLockedReason}</h2>
            <p style={{ color: 'var(--muted)', maxWidth: 460, fontSize: 14 }}>
              日常车况、远程控车与历史报表仍可在随身主力机正常查看；续费 VIP 后将立即自动恢复车机目的地实时同步与全屏车道级导航。
            </p>
            <div style={{ display: 'flex', gap: 12, marginTop: 8 }}>
              <button className="btn btn-vip" onClick={() => { setMode('companion'); setTab('profile'); }}>
                前往随身主力机续费 VIP
              </button>
              <button className="btn" onClick={() => setMode('companion')}>
                返回管家界面
              </button>
            </div>
          </div>
        )}

        {/* Stylized 3D Multi-Lane Highway Vector Canvas */}
        <svg className="cockpit-road-canvas" viewBox="0 0 1280 720" preserveAspectRatio="xMidYMid slice">
          <defs>
            <linearGradient id="laneFill" x1="0" y1="0" x2="0" y2="1">
              <stop offset="0%" stopColor="#1e293b" stopOpacity="0.35" />
              <stop offset="100%" stopColor="#0f172a" stopOpacity="0.95" />
            </linearGradient>
          </defs>
          <polygon points="520,250 760,250 1180,720 100,720" fill="url(#laneFill)" />
          <line x1="580" y1="250" x2="360" y2="720" stroke="rgba(255,255,255,0.22)" strokeWidth="3" strokeDasharray="18,16" />
          <line x1="640" y1="250" x2="640" y2="720" stroke="rgba(255,255,255,0.22)" strokeWidth="3" strokeDasharray="18,16" />
          <line x1="700" y1="250" x2="920" y2="720" stroke="rgba(255,255,255,0.22)" strokeWidth="3" strokeDasharray="18,16" />
          {activeDest && (
            <polygon
              points={cockpitOverviewMode ? '615,210 665,210 770,720 510,720' : '642,250 698,250 905,720 645,720'}
              fill="rgba(59,130,246,0.34)"
            />
          )}
          <polygon points="640,585 612,640 640,625 668,640" fill="#3b82f6" />
        </svg>

        <div className="cockpit-top-hud">
          <div className="turn-card">
            {activeDest ? (
              <>
                <div style={{ fontSize: 13, color: '#93c5fd', fontWeight: 600 }}>
                  {cockpitOverviewMode ? '全程路线总览模式' : '距下一路口 180 米 · 靠右进入匝道'}
                </div>
                <div style={{ fontSize: 24, fontWeight: 800, marginTop: 4 }}>{activeDest.name}</div>
                <div className="lane-strip">
                  <span className="lane-pill">⬆️ 直行</span>
                  <span className="lane-pill">⬆️ 直行</span>
                  <span className="lane-pill recommended">↗️ 推荐车道</span>
                  <span className="lane-pill recommended">↗️ 右转匝道</span>
                </div>
              </>
            ) : (
              <>
                <div style={{ fontSize: 13, color: 'var(--muted)' }}>电子眼车道巡航就绪</div>
                <div style={{ fontSize: 20, fontWeight: 700, marginTop: 4 }}>等待特斯拉车机设定导航目的地…</div>
              </>
            )}
          </div>

          <div style={{ display: 'flex', flexDirection: 'column', alignItems: 'flex-end', gap: 12 }}>
            <div className="speed-limit-cluster">
              <div className="current-speed-pill">
                <div style={{ fontSize: 30, fontWeight: 800 }}>{tick?.speedKmh ?? 0}</div>
                <div style={{ fontSize: 11, color: 'var(--muted)' }}>km/h</div>
              </div>
              <div className="speed-sign">100</div>
            </div>
            <div className="traffic-light-pill">● 前方红灯 26 秒</div>
          </div>
        </div>

        <div className="cockpit-bottom-hud">
          <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
            <span className="minimal-corner-dot" onDoubleClick={() => setMode('companion')} title="双击返回管家模式">
              <span className="brand-dot" style={{ width: 8, height: 8 }} />
              车机实时同步中 · 离线语音口令就绪 {ttsMuted ? '· 已静音' : ''}
            </span>
            <button className="btn" onClick={() => triggerVoiceCommand('overview')}>🎙️“查看全程”</button>
            <button className="btn" onClick={() => triggerVoiceCommand('follow')}>🎙️“继续导航”</button>
            <button className="btn" onClick={() => triggerVoiceCommand(ttsMuted ? 'unmute' : 'mute')}>
              🎙️“{ttsMuted ? '开启播报' : '静音播报'}”
            </button>
            <button className="btn" onClick={() => triggerVoiceCommand('refresh')}>🎙️“刷新路线”</button>
          </div>

          <div style={{ display: 'flex', alignItems: 'center', gap: 10, flexWrap: 'wrap' }}>
            <button className="btn" onClick={() => handleScenario('start_nav_a')}>模拟车机设目的地 A</button>
            <button className="btn" onClick={() => handleScenario('reroute_nav_b')}>模拟中途改目的地 B</button>
            <button className="btn" onClick={() => handleScenario('cancel_nav')}>模拟取消导航</button>
            <button className="btn" onClick={() => handleScenario('complete_trip_and_lock')}>模拟锁车自动息屏</button>
            <div className="eta-bar">
              {activeDest
                ? `剩余 ${((activeDest.milesToArrival ?? 6.2) * 1.609).toFixed(1)} km · 预计 ${activeDest.minutesToArrival ?? 18} 分钟`
                : '巡航模式 · 限速拍照监控中'}
            </div>
            <button className="btn" onClick={() => setMode('companion')}>退出专机画面</button>
          </div>
        </div>
      </div>
    );
  }

  return (
    <div className="app-shell">
      {toastMsg && <div className="sync-toast">{toastMsg}</div>}

      <header className="top-bar">
        <div className="brand-row">
          <span className="brand-dot" />
          <div>
            <div className="brand-title">特玩智驾 · 车主管家与全屏同步导航</div>
            <div className="brand-sub">
              随身主力机负责车况控车、行程报表与会员管理 · 车内备用机独立运行 100% 全屏车道级导航
            </div>
          </div>
        </div>

        <div className="top-actions">
          <button className="btn btn-primary" onClick={() => setMode('cockpit')}>
            进入车载全屏导航专机画面
          </button>
          {user ? (
            <button className="btn" onClick={() => signOut(auth)}>
              退出登录 ({user.displayName || user.email || '车主'})
            </button>
          ) : (
            <button className="btn" onClick={() => ensureGoogleSignedIn().then((r) => setNeedsBrowserLink(r.needsBrowserLink))}>
              使用 Google 账号登录
            </button>
          )}
        </div>
      </header>

      {needsBrowserLink && (
        <div className="alert-banner" role="alert">
          当前预览窗口拦截了登录弹窗，请点击{' '}
          <a href={standaloneUrl} target="_blank" rel="noopener noreferrer" style={{ color: '#fff', fontWeight: 700 }}>
            在新浏览器标签页中打开并登录
          </a>
        </div>
      )}

      {errorBanner && (
        <div className="alert-banner" role="alert">
          {errorBanner}
        </div>
      )}

      {tab === 'vehicle' && (
        <>
          <div className="grid-2">
            <section className="card">
              <div className="card-header">
                <span className="card-title">
                  {currentVehicle ? `${currentVehicle.displayName} (${currentVehicle.vin.slice(-6)})` : DEMO_VEHICLE_PREVIEW.displayName}
                </span>
                <span className="badge">
                  {isLocked ? '已落锁' : '已解锁'} · {isSentry ? '哨兵守护中' : '哨兵关闭'}
                </span>
              </div>

              <div className="hero-soc">
                <span className="soc-num">{displaySoc}%</span>
                <span className="soc-range">表显续航 {displayRange} km</span>
              </div>

              <div className="stat-row">
                <div className="stat-box">
                  <div className="stat-label">车内 / 车外温度</div>
                  <div className="stat-val">{displayInTemp}°C / {displayOutTemp}°C</div>
                </div>
                <div className="stat-box">
                  <div className="stat-label">充电上限</div>
                  <div className="stat-val">{tick?.chargeLimitSoc ?? 90}%</div>
                </div>
                <div className="stat-box">
                  <div className="stat-label">车机导航同步</div>
                  <div className="stat-val">{activeDest ? activeDest.name : '待命巡航'}</div>
                </div>
              </div>

              {!currentVehicle && (
                <div style={{ marginTop: 16, paddingTop: 14, borderTop: '1px solid var(--border)' }}>
                  <div style={{ fontSize: 13, color: 'var(--muted)', marginBottom: 8 }}>
                    绑定你的特斯拉以激活 15 天全功能 VIP 免费试用与实时导航同步：
                  </div>
                  <div className="input-row">
                    <input className="field" value={carNameInput} onChange={(e) => setCarNameInput(e.target.value)} placeholder="车辆昵称" />
                    <input className="field" value={vinInput} onChange={(e) => setVinInput(e.target.value)} placeholder="17位车架号 VIN" />
                    <select className="field" value={regionInput} onChange={(e) => setRegionInput(e.target.value as 'cn' | 'global')}>
                      <option value="cn">中国大陆区域 (tesla.cn)</option>
                      <option value="global">港澳及海外区域 (tesla.com)</option>
                    </select>
                    <button className="btn btn-primary" onClick={handleBindVehicle}>
                      授权绑定并开启 15 天试用
                    </button>
                  </div>
                </div>
              )}
            </section>

            <section className="card">
              <div className="card-header">
                <span className="card-title">快捷远程控车</span>
                <span className="badge">{isClimate ? '空调运行中' : '空调已关'}</span>
              </div>
              <div className="controls-grid">
                <button className={`ctrl-btn ${isLocked ? 'active' : ''}`} onClick={() => handleCommand(isLocked ? 'unlock_doors' : 'lock_doors')}>
                  <strong>{isLocked ? '🔒 车门解锁' : '🔓 车门落锁'}</strong>
                  <span className="brand-sub">{isLocked ? '当前已锁车' : '当前未锁车'}</span>
                </button>
                <button className={`ctrl-btn ${isClimate ? 'active' : ''}`} onClick={() => handleCommand(isClimate ? 'climate_off' : 'climate_on')}>
                  <strong>❄️ 空调开关</strong>
                  <span className="brand-sub">{displayInTemp}°C</span>
                </button>
                <button className="ctrl-btn" onClick={() => handleCommand('climate_warm')}>
                  <strong>🔥 一键温暖</strong>
                  <span className="brand-sub">空调+方向盘+座椅</span>
                </button>
                <button className="ctrl-btn" onClick={() => handleCommand('climate_cool')}>
                  <strong>🧊 急速降温</strong>
                  <span className="brand-sub">19.5°C 强冷</span>
                </button>
                <button className={`ctrl-btn ${isSentry ? 'active' : ''}`} onClick={() => handleCommand('sentry_toggle')}>
                  <strong>👁️ 哨兵模式</strong>
                  <span className="brand-sub">{isSentry ? '开启中' : '已关闭'}</span>
                </button>
                <button className="ctrl-btn" onClick={() => handleCommand('frunk_open')}>
                  <strong>🚗 开启前备厢</strong>
                  <span className="brand-sub">解锁弹开</span>
                </button>
                <button className="ctrl-btn" onClick={() => handleCommand('trunk_toggle')}>
                  <strong>🚙 后备厢开关</strong>
                  <span className="brand-sub">{tick?.trunkOpen ? '已开启' : '已关闭'}</span>
                </button>
                <button className="ctrl-btn" onClick={() => handleCommand('windows_vent_toggle')}>
                  <strong>🪟 车窗通风</strong>
                  <span className="brand-sub">{tick?.windowsVenting ? '通风中' : '已关窗'}</span>
                </button>
                <button className="ctrl-btn" onClick={() => handleCommand('charge_port_toggle')}>
                  <strong>⚡ 充电口盖</strong>
                  <span className="brand-sub">{tick?.chargePortOpen ? '已开启' : '已关闭'}</span>
                </button>
                <button className="ctrl-btn" onClick={() => handleCommand('flash_lights')}>
                  <strong>💡 闪灯寻车</strong>
                  <span className="brand-sub">双闪提醒</span>
                </button>
                <button className="ctrl-btn" onClick={() => handleCommand('honk_horn')}>
                  <strong>📯 鸣笛寻车</strong>
                  <span className="brand-sub">短促鸣笛</span>
                </button>
              </div>
            </section>
          </div>

          <section className="card">
            <div className="card-header">
              <span className="card-title">今日 24 小时用车状态时间轴 & 实车模拟器</span>
              <span className="brand-sub">蓝色=行驶 · 绿色=充电 · 灰蓝=驻车 · 深色=休眠</span>
            </div>
            <div className="timeline-bar">
              {(timeline24h.length > 0
                ? timeline24h
                : [
                    { state: 'Asleep' as const, startMs: 0, endMs: 40 },
                    { state: 'Driving' as const, startMs: 40, endMs: 55 },
                    { state: 'Parked' as const, startMs: 55, endMs: 80 },
                    { state: 'Charging' as const, startMs: 80, endMs: 100 },
                  ]
              ).map((seg, idx) => (
                <div
                  key={idx}
                  className={`tl-${seg.state}`}
                  style={{ flex: Math.max(1, seg.endMs - seg.startMs) }}
                  title={seg.state}
                />
              ))}
            </div>
            <div className="input-row">
              <button className="btn" onClick={() => handleScenario('door_unlock')}>1. 模拟上车开门唤醒</button>
              <button className="btn" onClick={() => handleScenario('start_nav_a')}>2. 模拟车机设导航(万象城)</button>
              <button className="btn" onClick={() => handleScenario('reroute_nav_b')}>3. 模拟中途改地址(深圳北站)</button>
              <button className="btn" onClick={() => handleScenario('complete_trip_and_lock')}>4. 模拟到达锁车(归档行程)</button>
              <button className="btn" onClick={() => handleScenario('fast_charge_session')}>5. 模拟充电归档(算分时电费)</button>
            </div>
          </section>
        </>
      )}

      {tab === 'trips' && (
        <div className="grid-2">
          <section className="card">
            <div className="card-header">
              <span className="card-title">历史行程与动能回收分析</span>
              <span className="badge">共 {trips.length} 段行程</span>
            </div>
            {trips.length === 0 ? (
              <p className="brand-sub">暂无归档行程，可在「爱车」页点击“模拟到达锁车”自动生成行程与能耗曲线。</p>
            ) : (
              trips.map((t) => (
                <div key={t.tripId} className="stat-box" style={{ marginBottom: 10 }}>
                  <div style={{ display: 'flex', justifyContent: 'space-between', fontWeight: 700 }}>
                    <span>→ {t.endAddress}</span>
                    <span>{t.distanceKm} km</span>
                  </div>
                  <div className="brand-sub" style={{ marginTop: 6 }}>
                    净耗电 {t.energyUsedKwh} kWh · 能耗 {t.efficiencyWhPerKm} Wh/km · 动能回收 {t.regenEnergyKwh} kWh ({t.regenRatioPercent}%) · 最高车速 {t.maxSpeedKmh} km/h
                  </div>
                </div>
              ))
            )}
          </section>

          <section className="card">
            <div className="card-header">
              <span className="card-title">充电记录与峰谷分时电价设置</span>
              <span className="badge">共 {charges.length} 次充电</span>
            </div>
            <div className="input-row" style={{ marginBottom: 14 }}>
              <input className="field" style={{ width: 105 }} value={peakPrice} onChange={(e) => setPeakPrice(e.target.value)} placeholder="峰时电价" />
              <input className="field" style={{ width: 105 }} value={flatPrice} onChange={(e) => setFlatPrice(e.target.value)} placeholder="平时电价" />
              <input className="field" style={{ width: 105 }} value={valleyPrice} onChange={(e) => setValleyPrice(e.target.value)} placeholder="谷时电价" />
              <button className="btn btn-primary" onClick={handleSaveTariff}>保存分时电价 (元/度)</button>
            </div>
            {charges.length === 0 ? (
              <p className="brand-sub">暂无充电账单，点击「爱车」页“模拟充电归档”可验证谷电自动计费。</p>
            ) : (
              charges.map((c) => (
                <div key={c.sessionId} className="stat-box" style={{ marginBottom: 10 }}>
                  <div style={{ display: 'flex', justifyContent: 'space-between', fontWeight: 700 }}>
                    <span>{c.chargerType} 充电 +{c.energyAddedKwh} kWh</span>
                    <span style={{ color: '#34d399' }}>¥{c.calculatedCost.toFixed(2)}</span>
                  </div>
                  <div className="brand-sub" style={{ marginTop: 6 }}>
                    电量 {c.startSocPercent}% → {c.endSocPercent}% · 峰值功率 {c.peakPowerKw} kW · 谷电 {c.valleyKwh} 度 / 峰电 {c.peakKwh} 度
                  </div>
                </div>
              ))
            )}
          </section>
        </div>
      )}

      {tab === 'battery' && (
        <section className="card">
          <div className="card-header">
            <span className="card-title">电池健康度 (SOH) 与衰减趋势</span>
            <span className="badge">{latestSoh ? `健康度 ${latestSoh.sohPercent}%` : '预估健康度 97.5%'}</span>
          </div>
          <div className="stat-row">
            <div className="stat-box">
              <div className="stat-label">当前满电可用容量</div>
              <div className="stat-val">{latestSoh?.nominalFullPackKwh ?? 64.35} kWh</div>
            </div>
            <div className="stat-box">
              <div className="stat-label">新车出厂标称容量</div>
              <div className="stat-val">{latestSoh?.originalPackKwh ?? 66.0} kWh</div>
            </div>
            <div className="stat-box">
              <div className="stat-label">累计等效充放循环</div>
              <div className="stat-val">{latestSoh?.equivalentCycles ?? 47.3} 次</div>
            </div>
          </div>
          <div style={{ marginTop: 18 }}>
            <svg viewBox="0 0 600 140" style={{ width: '100%', height: 140, background: 'rgba(255,255,255,0.02)', borderRadius: 12 }}>
              <line x1="30" y1="25" x2="570" y2="25" stroke="rgba(255,255,255,0.08)" />
              <line x1="30" y1="115" x2="570" y2="115" stroke="rgba(255,255,255,0.08)" />
              <polyline
                fill="none"
                stroke="#10b981"
                strokeWidth="3"
                points={
                  sohList.length > 1
                    ? sohList
                        .map((s, idx) => {
                          const x = 40 + (idx / (sohList.length - 1)) * 520;
                          const y = 120 - ((s.sohPercent - 85) / 15) * 90;
                          return `${x},${Math.max(20, Math.min(120, y))}`;
                        })
                        .join(' ')
                    : '40,32 220,38 410,43 560,46'
                }
              />
            </svg>
          </div>
        </section>
      )}

      {tab === 'profile' && (
        <div className="grid-2">
          <section className="card">
            <div className="card-header">
              <span className="card-title">车载常驻备用机 6 位配对码</span>
              <span className="badge">5 分钟单次有效</span>
            </div>
            <p className="brand-sub">
              在车内常驻的安卓或 iPhone 备用机上打开 App，选择「设为车载导航专机」并输入以下 6 位配对码，即可一键免密登录并永久锁定全屏车道级导航模式。
            </p>
            {pairingInfo ? (
              <div className="pairing-code-display">{pairingInfo.code}</div>
            ) : (
              <div style={{ height: 16 }} />
            )}
            <button className="btn btn-primary" onClick={handleCreatePairingCode}>
              生成车载备用机 6 位配对码
            </button>
          </section>

          <section className="card">
            <div className="card-header">
              <span className="card-title">VIP 会员中心（15 天全功能试用）</span>
              <span className={`badge ${subscription?.status === 'EXPIRED' ? 'badge-danger' : 'badge-vip'}`}>
                {subscription
                  ? subscription.status === 'TRIAL'
                    ? '15 天免费试用中'
                    : subscription.status === 'VIP_ACTIVE'
                      ? `VIP 生效中 (${subscription.planId})`
                      : '已到期（车载导航已锁）'
                  : '首次绑车送 15 天全功能试用'}
              </span>
            </div>
            <p className="brand-sub" style={{ marginBottom: 14 }}>
              新用户绑车即享 15 天全功能免费试用；到期后随身管家基础车况与历史记录仍可查看，车载全屏同步导航需开通 VIP 解锁。
            </p>
            <div className="controls-grid">
              <button className="ctrl-btn" onClick={() => handleCheckoutVip('MONTHLY')}>
                <strong>月度 VIP</strong>
                <span className="brand-sub">¥12 / 30 天</span>
              </button>
              <button className="ctrl-btn" onClick={() => handleCheckoutVip('QUARTERLY')}>
                <strong>季度 VIP</strong>
                <span className="brand-sub">¥28 / 90 天</span>
              </button>
              <button className="ctrl-btn active" onClick={() => handleCheckoutVip('YEARLY')}>
                <strong>年度 VIP</strong>
                <span className="brand-sub">¥98 / 365 天</span>
              </button>
              <button className="ctrl-btn" onClick={() => handleCheckoutVip('LIFETIME')}>
                <strong>终身创始 VIP</strong>
                <span className="brand-sub">¥298 一次买断</span>
              </button>
            </div>
            {orders.length > 0 && (
              <div className="brand-sub" style={{ marginTop: 12 }}>
                最近开通记录：{orders[0]?.planId} ({orders[0]?.status})
              </div>
            )}
            {profile && (
              <div className="brand-sub" style={{ marginTop: 6 }}>
                当前账号：{profile.email || profile.ownerId}
              </div>
            )}
          </section>

          {currentVehicle && (
            <section className="card" style={{ gridColumn: '1 / -1' }}>
              <div className="card-header">
                <span className="card-title">当前绑定车辆与坐标校准</span>
                <span className="badge">特斯拉官方授权已生效 · 虚拟钥匙已配对</span>
              </div>
              <p className="brand-sub" style={{ marginBottom: 14 }}>
                当前车辆：{currentVehicle.displayName}（{currentVehicle.vin}）· 中国大陆自动执行 WGS-84 → GCJ-02 纠偏，港澳台与海外保持原始坐标。
              </p>
              <div className="input-row">
                <button
                  className={`btn ${currentVehicle.coordMode === 'auto_wgs84' ? 'btn-primary' : ''}`}
                  onClick={() => handleUpdateCoordMode('auto_wgs84')}
                >
                  自动 WGS-84 纠偏
                </button>
                <button
                  className={`btn ${currentVehicle.coordMode === 'gcj02' ? 'btn-primary' : ''}`}
                  onClick={() => handleUpdateCoordMode('gcj02')}
                >
                  直通 GCJ-02 坐标
                </button>
                <button
                  className="btn"
                  style={{ borderColor: 'rgba(239,68,68,0.5)', color: '#fca5a5' }}
                  onClick={handleUnbindVehicle}
                >
                  解绑当前车辆
                </button>
              </div>
              {teslaLinks && (
                <div className="input-row" style={{ marginTop: 12 }}>
                  <a
                    className="btn btn-primary"
                    href={teslaLinks.oauthUrl}
                    target="_blank"
                    rel="noopener noreferrer"
                    style={{ textDecoration: 'none' }}
                  >
                    前往特斯拉官方授权 (OAuth)
                  </a>
                  <a
                    className="btn"
                    href={teslaLinks.virtualKeyUrl}
                    target="_blank"
                    rel="noopener noreferrer"
                    style={{ textDecoration: 'none' }}
                  >
                    一键配对车机虚拟钥匙
                  </a>
                </div>
              )}
            </section>
          )}
        </div>
      )}

      <nav className="bottom-nav">
        <button className={`tab-btn ${tab === 'vehicle' ? 'active' : ''}`} onClick={() => setTab('vehicle')}>
          爱车与控车
        </button>
        <button className={`tab-btn ${tab === 'trips' ? 'active' : ''}`} onClick={() => setTab('trips')}>
          行程与充电
        </button>
        <button className={`tab-btn ${tab === 'battery' ? 'active' : ''}`} onClick={() => setTab('battery')}>
          电池健康
        </button>
        <button className={`tab-btn ${tab === 'profile' ? 'active' : ''}`} onClick={() => setTab('profile')}>
          配对与 VIP
        </button>
      </nav>
    </div>
  );
}
