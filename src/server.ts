import { createServerApp } from './server/app.js';
import { getNamedFirestoreAdmin } from './server/firebase-admin.js';
import { FirestoreAppDataStore } from './server/firestore-store.js';
import { resolveListenTarget } from './server/runtime-config.js';

const { host, port, publicLogUrl } = resolveListenTarget(process.env);
const db = getNamedFirestoreAdmin();
const dataStore = new FirestoreAppDataStore(db);

const { httpServer } = createServerApp({ dataStore });

httpServer.listen(port, host, () => {
  console.log(`Tesla Cockpit & Companion Server listening at ${publicLogUrl}`);
});
