import type http from 'node:http';
import { WebSocketServer, WebSocket } from 'ws';
import type { VerifiedCaller } from './firebase-admin.js';
import type { DeviceRole, SubscriptionStatus, WsServerFrame } from '../shared/types.js';

interface ConnectedClient {
  ws: WebSocket;
  uid: string;
  vehicleId: string;
  role: DeviceRole;
  isAlive: boolean;
}

export class CockpitWsHub {
  private wss: WebSocketServer;
  private clients = new Set<ConnectedClient>();
  private heartbeatTimer: NodeJS.Timeout;

  constructor(
    httpServer: http.Server,
    private readonly handlers: {
      verifyToken: (token: string) => Promise<VerifiedCaller>;
      buildInitialSnapshot: (uid: string, vehicleId: string, role: DeviceRole) => Promise<WsServerFrame[]>;
    },
  ) {
    this.wss = new WebSocketServer({ noServer: true });

    httpServer.on('upgrade', async (req, socket, head) => {
      socket.on('error', () => {
        socket.destroy();
      });
      try {
        const url = new URL(req.url || '/', 'http://localhost');
        if (url.pathname !== '/ws') {
          socket.destroy();
          return;
        }
        const token = url.searchParams.get('token') || '';
        const vehicleId = url.searchParams.get('vehicleId') || '';
        const roleParam = url.searchParams.get('role');
        let role: DeviceRole = roleParam === 'spare_cockpit' ? 'spare_cockpit' : 'companion_main';

        if (!token || !vehicleId) {
          socket.write('HTTP/1.1 401 Unauthorized\r\n\r\n');
          socket.destroy();
          return;
        }

        const caller = await this.handlers.verifyToken(token);
        if (caller.deviceRole === 'spare_cockpit') {
          role = 'spare_cockpit';
          if (caller.vehicleId && caller.vehicleId !== vehicleId) {
            socket.write('HTTP/1.1 403 Forbidden\r\n\r\n');
            socket.destroy();
            return;
          }
        }
        const initialFrames = await this.handlers.buildInitialSnapshot(caller.uid, vehicleId, role);

        this.wss.handleUpgrade(req, socket, head, (ws) => {
          const client: ConnectedClient = {
            ws,
            uid: caller.uid,
            vehicleId,
            role,
            isAlive: true,
          };
          this.clients.add(client);

          ws.on('pong', () => {
            client.isAlive = true;
          });

          ws.on('error', () => {
            this.clients.delete(client);
          });

          ws.on('close', () => {
            this.clients.delete(client);
          });

          for (const frame of initialFrames) {
            this.safeSend(ws, frame);
          }
        });
      } catch {
        socket.write('HTTP/1.1 401 Unauthorized\r\n\r\n');
        socket.destroy();
      }
    });

    this.heartbeatTimer = setInterval(() => {
      for (const client of this.clients) {
        if (!client.isAlive) {
          client.ws.terminate();
          this.clients.delete(client);
          continue;
        }
        client.isAlive = false;
        client.ws.ping();
      }
    }, 25_000);
    this.heartbeatTimer.unref();
  }

  private safeSend(ws: WebSocket, frame: WsServerFrame): void {
    if (ws.readyState === WebSocket.OPEN) {
      ws.send(JSON.stringify(frame));
    }
  }

  public broadcastToVehicle(
    vehicleId: string,
    frame: WsServerFrame,
    options?: {
      entitlement?: { cockpitNavAllowed: boolean; status: SubscriptionStatus };
    },
  ): void {
    const isNavFrame =
      frame.type === 'NAV_START' || frame.type === 'NAV_REROUTE' || frame.type === 'NAV_STOP';

    for (const client of this.clients) {
      if (client.vehicleId !== vehicleId) continue;

      if (isNavFrame && options?.entitlement && !options.entitlement.cockpitNavAllowed) {
        this.safeSend(client.ws, {
          type: 'ENTITLEMENT_LOCKED',
          reason: '15 天免费试用或 VIP 会员已到期，车载同步导航已锁定，请在随身主力机续费后立即恢复。',
          status: options.entitlement.status,
          timestampMs: frame.timestampMs,
        });
        continue;
      }

      this.safeSend(client.ws, frame);
    }
  }

  public close(): void {
    clearInterval(this.heartbeatTimer);
    for (const client of this.clients) {
      client.ws.terminate();
    }
    this.clients.clear();
    this.wss.close();
  }
}
