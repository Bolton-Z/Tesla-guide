import { describe, expect, it } from 'vitest';
import { loadFirebaseAppletConfig, resolveListenTarget } from '../src/server/runtime-config.js';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

describe('resolveListenTarget & loadFirebaseAppletConfig', () => {
  it('binds 127.0.0.1:8080 locally and logs localhost', () => {
    expect(resolveListenTarget({})).toEqual({
      host: '127.0.0.1',
      port: 8080,
      publicLogUrl: 'http://localhost:8080',
    });
  });

  it('binds 0.0.0.0:$PORT in Cloud Run when K_SERVICE is set', () => {
    expect(resolveListenTarget({ K_SERVICE: 'tesla-cockpit', PORT: '9090' })).toEqual({
      host: '0.0.0.0',
      port: 9090,
      publicLogUrl: 'http://localhost:9090',
    });
  });

  it('loads and validates firebase-applet-config.json with named firestoreDatabaseId', () => {
    const tmpFile = path.join(os.tmpdir(), `fb-cfg-${Date.now()}.json`);
    fs.writeFileSync(
      tmpFile,
      JSON.stringify({
        projectId: 'demo-proj',
        appId: '1:123:web:abc',
        apiKey: 'AIza-demo',
        authDomain: 'demo-proj.firebaseapp.com',
        firestoreDatabaseId: 'tesla-cockpit-db',
      }),
    );
    const cfg = loadFirebaseAppletConfig(tmpFile);
    expect(cfg.projectId).toBe('demo-proj');
    expect(cfg.firestoreDatabaseId).toBe('tesla-cockpit-db');
    fs.unlinkSync(tmpFile);

    const workspaceCfg = loadFirebaseAppletConfig();
    expect(workspaceCfg.projectId).toBe('mindful-safeguard-x3zd3');
    expect(workspaceCfg.firestoreDatabaseId).toBe('tesla-cockpit-db');
  });
});
