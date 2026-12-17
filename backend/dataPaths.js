/**
 * Central location for all persistent gym data (database, WhatsApp session, QR codes, logs).
 *
 * Data is stored OUTSIDE the program install folder, in:
 *   %APPDATA%\LaFitnessGym   (e.g. C:\Users\<name>\AppData\Roaming\LaFitnessGym)
 *
 * Why: the Windows uninstaller deletes everything inside the install folder, and
 * "C:\Program Files" is read-only for normal users. Keeping data in AppData means
 * uninstalling, reinstalling or updating the app can never wipe members/attendance,
 * and the server can always write its files.
 *
 * Override with the GYM_DATA_DIR environment variable (useful for testing).
 */
const fs = require('fs');
const os = require('os');
const path = require('path');

function resolveDataDir() {
  if (process.env.GYM_DATA_DIR && process.env.GYM_DATA_DIR.trim()) {
    return path.resolve(process.env.GYM_DATA_DIR.trim());
  }
  const appData =
    process.env.APPDATA && process.env.APPDATA.trim()
      ? process.env.APPDATA.trim()
      : path.join(os.homedir(), 'AppData', 'Roaming');
  return path.join(appData, 'LaFitnessGym');
}

const DATA_DIR = resolveDataDir();
const DB_PATH = path.join(DATA_DIR, 'gym_backend.db');
const AUTH_DIR = path.join(DATA_DIR, 'whatsapp_auth_session');
const QR_DIR = path.join(DATA_DIR, 'qrcodes');
const LOG_PATH = path.join(DATA_DIR, 'server_error.log');

// Legacy locations used by older versions (inside the install folder)
const LEGACY_DB_PATH = path.join(__dirname, 'gym_backend.db');
const LEGACY_AUTH_DIR = path.join(__dirname, 'whatsapp_auth_session');
const LEGACY_QR_DIR = path.join(__dirname, 'public', 'qrcodes');

function appendLog(message) {
  try {
    fs.mkdirSync(DATA_DIR, { recursive: true });
    fs.appendFileSync(LOG_PATH, `[${new Date().toISOString()}] ${message}\n`);
  } catch (_) {
    // Logging must never crash the server
  }
}

function copyDirRecursive(src, dest) {
  fs.mkdirSync(dest, { recursive: true });
  for (const entry of fs.readdirSync(src, { withFileTypes: true })) {
    const s = path.join(src, entry.name);
    const d = path.join(dest, entry.name);
    if (entry.isDirectory()) {
      copyDirRecursive(s, d);
    } else if (!fs.existsSync(d)) {
      fs.copyFileSync(s, d);
    }
  }
}

function dbHasRealData(dbFile) {
  // A fresh empty database is ~4-40 KB; only migrate legacy DBs that could contain records.
  try {
    return fs.statSync(dbFile).size > 0;
  } catch (_) {
    return false;
  }
}

/**
 * One-time migration: copies data from the old install-folder locations into DATA_DIR.
 * Never overwrites anything that already exists in DATA_DIR.
 */
function migrateLegacyData() {
  try {
    fs.mkdirSync(DATA_DIR, { recursive: true });
  } catch (err) {
    appendLog(`Failed to create data directory ${DATA_DIR}: ${err.message}`);
    return;
  }

  // 1. Database (+ WAL/SHM journal files so recent writes are not lost)
  if (!fs.existsSync(DB_PATH) && fs.existsSync(LEGACY_DB_PATH) && dbHasRealData(LEGACY_DB_PATH)) {
    try {
      fs.copyFileSync(LEGACY_DB_PATH, DB_PATH);
      for (const suffix of ['-wal', '-shm']) {
        if (fs.existsSync(LEGACY_DB_PATH + suffix)) {
          fs.copyFileSync(LEGACY_DB_PATH + suffix, DB_PATH + suffix);
        }
      }
      appendLog(`Migrated database from ${LEGACY_DB_PATH} to ${DB_PATH}`);
    } catch (err) {
      appendLog(`Database migration failed: ${err.message}`);
    }
  }

  // 2. WhatsApp linked-device session
  if (!fs.existsSync(path.join(AUTH_DIR, 'creds.json')) && fs.existsSync(path.join(LEGACY_AUTH_DIR, 'creds.json'))) {
    try {
      copyDirRecursive(LEGACY_AUTH_DIR, AUTH_DIR);
      appendLog(`Migrated WhatsApp session from ${LEGACY_AUTH_DIR}`);
    } catch (err) {
      appendLog(`WhatsApp session migration failed: ${err.message}`);
    }
  }

  // 3. Member QR codes & check-in photos
  if (fs.existsSync(LEGACY_QR_DIR)) {
    try {
      copyDirRecursive(LEGACY_QR_DIR, QR_DIR);
    } catch (err) {
      appendLog(`QR code migration failed: ${err.message}`);
    }
  }

  try {
    fs.mkdirSync(QR_DIR, { recursive: true });
  } catch (_) {}
}

migrateLegacyData();

module.exports = {
  DATA_DIR,
  DB_PATH,
  AUTH_DIR,
  QR_DIR,
  LOG_PATH,
  appendLog,
};

