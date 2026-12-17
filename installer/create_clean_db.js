const fs = require('fs');
const path = require('path');
const Database = require(path.join(__dirname, '..', 'backend', 'node_modules', 'better-sqlite3'));

const cleanDbPath = path.join(__dirname, 'staging', 'backend', 'gym_backend.db');
if (fs.existsSync(cleanDbPath)) {
  fs.unlinkSync(cleanDbPath);
}

// Also remove wal / shm files if any
const walPath = cleanDbPath + '-wal';
const shmPath = cleanDbPath + '-shm';
if (fs.existsSync(walPath)) fs.unlinkSync(walPath);
if (fs.existsSync(shmPath)) fs.unlinkSync(shmPath);

const db = new Database(cleanDbPath);
db.pragma('journal_mode = DELETE');

db.exec(`
  CREATE TABLE IF NOT EXISTS members (
    id          TEXT PRIMARY KEY,
    name        TEXT NOT NULL,
    phone       TEXT,
    email       TEXT,
    plan        TEXT NOT NULL,
    expiry_date TEXT NOT NULL,
    status      TEXT NOT NULL,
    qr_token    TEXT UNIQUE NOT NULL,
    qr_path     TEXT,
    gender      TEXT,
    notes       TEXT,
    due_amount  REAL DEFAULT 0,
    paid_amount REAL DEFAULT 0,
    created_at  TEXT DEFAULT CURRENT_TIMESTAMP
  );

  CREATE TABLE IF NOT EXISTS attendance (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    member_id     TEXT,
    qr_token      TEXT NOT NULL,
    member_name   TEXT NOT NULL,
    status        TEXT NOT NULL,
    visitor_photo TEXT,
    scanned_at    TEXT NOT NULL,
    created_at    TEXT DEFAULT CURRENT_TIMESTAMP
  );

  CREATE TABLE IF NOT EXISTS whatsapp_queue (
    id              INTEGER PRIMARY KEY AUTOINCREMENT,
    member_id       TEXT,
    recipient_phone TEXT NOT NULL,
    message_text    TEXT NOT NULL,
    message_type    TEXT DEFAULT 'custom',
    image_path      TEXT,
    status          TEXT DEFAULT 'pending',
    delay_seconds   REAL DEFAULT 0,
    attempts        INTEGER DEFAULT 0,
    last_error      TEXT,
    created_at      TEXT DEFAULT CURRENT_TIMESTAMP,
    processed_at    TEXT
  );

  CREATE TABLE IF NOT EXISTS whatsapp_logs (
    id              INTEGER PRIMARY KEY AUTOINCREMENT,
    queue_id        INTEGER,
    member_id       TEXT,
    recipient_phone TEXT NOT NULL,
    message_text    TEXT NOT NULL,
    message_type    TEXT,
    status          TEXT NOT NULL,
    delay_used_sec  REAL DEFAULT 0,
    error           TEXT,
    created_at      TEXT DEFAULT CURRENT_TIMESTAMP
  );

  CREATE TABLE IF NOT EXISTS whatsapp_settings (
    key             TEXT PRIMARY KEY,
    value           TEXT NOT NULL
  );

  CREATE TABLE IF NOT EXISTS tablet_devices (
    device_id       TEXT PRIMARY KEY,
    device_name     TEXT,
    ip_address      TEXT,
    battery_level   REAL,
    app_version     TEXT,
    last_seen       TEXT DEFAULT CURRENT_TIMESTAMP,
    total_scans     INTEGER DEFAULT 0
  );

  CREATE TABLE IF NOT EXISTS expenses (
    id             INTEGER PRIMARY KEY AUTOINCREMENT,
    title          TEXT NOT NULL,
    category       TEXT DEFAULT 'General',
    amount         REAL NOT NULL DEFAULT 0,
    payment_method TEXT DEFAULT 'Cash',
    notes          TEXT,
    expense_date   TEXT NOT NULL,
    created_at     TEXT DEFAULT CURRENT_TIMESTAMP
  );

  CREATE TABLE IF NOT EXISTS payments (
    id             INTEGER PRIMARY KEY AUTOINCREMENT,
    member_id      TEXT,
    member_name    TEXT,
    amount         REAL NOT NULL DEFAULT 0,
    payment_type   TEXT DEFAULT 'Registration',
    payment_method TEXT DEFAULT 'Cash',
    notes          TEXT,
    payment_date   TEXT NOT NULL,
    created_at     TEXT DEFAULT CURRENT_TIMESTAMP
  );

  CREATE INDEX IF NOT EXISTS idx_members_qr ON members(qr_token);
  CREATE INDEX IF NOT EXISTS idx_attendance_scanned_at ON attendance(scanned_at DESC);
  CREATE INDEX IF NOT EXISTS idx_wa_queue_status ON whatsapp_queue(status, id ASC);
  CREATE INDEX IF NOT EXISTS idx_wa_logs_created ON whatsapp_logs(created_at DESC);
  CREATE INDEX IF NOT EXISTS idx_expenses_date ON expenses(expense_date DESC);
  CREATE INDEX IF NOT EXISTS idx_payments_date ON payments(payment_date DESC);
`);

const DEFAULT_PLANS = [
  {
    id: 'monthly_standard',
    name: 'Monthly Standard (Without Treadmill)',
    price: 3000,
    durationDays: 30,
    description: 'Per Month fee without treadmill access',
  },
  {
    id: 'monthly_electric',
    name: 'Monthly Electric (With Treadmill)',
    price: 4500,
    durationDays: 30,
    description: 'Per Month fee with treadmill & cardio access',
  },
  {
    id: 'standard_zumba',
    name: 'Standard + Zumba Class',
    price: 5500,
    durationDays: 30,
    description: 'Standard gym access (no treadmill) + Zumba classes',
  },
  {
    id: 'electric_zumba',
    name: 'Electric + Zumba Class',
    price: 7000,
    durationDays: 30,
    description: 'Gym access with treadmill + Zumba classes',
  },
  {
    id: 'standard_gt',
    name: 'Standard + General Training',
    price: 9000,
    durationDays: 30,
    description: 'Standard gym access (no treadmill) + General trainer coaching',
  },
  {
    id: 'electric_gt',
    name: 'Electric + General Training',
    price: 10500,
    durationDays: 30,
    description: 'Gym access with treadmill + General trainer coaching',
  },
  {
    id: 'standard_pt',
    name: 'Standard + Personal Training',
    price: 15000,
    durationDays: 30,
    description: 'Standard gym access (no treadmill) + Dedicated 1-on-1 Personal Trainer',
  },
  {
    id: 'electric_pt',
    name: 'Electric + Personal Training',
    price: 16500,
    durationDays: 30,
    description: 'Gym access with treadmill + Dedicated 1-on-1 Personal Trainer',
  },
  {
    id: 'standard_zumba_gt',
    name: 'Standard + Zumba + General Training',
    price: 11500,
    durationDays: 30,
    description: 'Standard gym access + Zumba classes + General training coaching',
  },
  {
    id: 'electric_zumba_gt',
    name: 'Electric + Zumba + General Training',
    price: 13000,
    durationDays: 30,
    description: 'Gym access with treadmill + Zumba classes + General training coaching',
  },
  {
    id: 'standard_zumba_pt',
    name: 'Standard + Zumba + Personal Training',
    price: 17500,
    durationDays: 30,
    description: 'Standard gym access + Zumba classes + 1-on-1 Personal Training',
  },
  {
    id: 'electric_zumba_pt',
    name: 'Electric + Zumba + Personal Training',
    price: 19500,
    durationDays: 30,
    description: 'Gym access with treadmill + Zumba classes + 1-on-1 Personal Training',
  },
  {
    id: 'zumba_only',
    name: 'Zumba Class Only',
    price: 2500,
    durationDays: 30,
    description: 'Monthly Zumba classes only',
  },
  {
    id: 'gt_only',
    name: 'General Training Only',
    price: 6000,
    durationDays: 30,
    description: 'Monthly General Training coaching only',
  },
  {
    id: 'pt_only',
    name: 'Personal Training Only',
    price: 12000,
    durationDays: 30,
    description: 'Monthly 1-on-1 Dedicated Personal Training only',
  },
];

const PAYMENT_METHODS = [
  'Cash',
  'Credit Card',
  'Debit Card',
  'Bank Transfer',
  'JazzCash',
  'Easypaisa',
];

const insertSetting = db.prepare(`INSERT OR REPLACE INTO whatsapp_settings (key, value) VALUES (?, ?)`);
const settingsToSeed = {
  gym_name: 'Lá Fitness',
  app_password: 'admin123',
  enable_joining_fee: 'true',
  joining_fee_amount: '2000',
  plans_json: JSON.stringify(DEFAULT_PLANS),
  payment_methods_json: JSON.stringify(PAYMENT_METHODS),
  enable_welcome_msg: 'true',
  enable_expiry_alerts: 'true',
  enable_payment_receipts: 'true',
  min_delay_sec: '5',
  max_delay_sec: '14',
  burst_batch_size: '5',
  cooldown_sec: '30',
  daily_limit: '150',
  is_paused: 'false',
  provider_mode: 'real_whatsapp',
  allow_simulation_fallback: 'true',
  template_welcome:
    '{Salam|Hello|Welcome} {name}! 👋\n' +
    'Thank you for joining *{gym_name}*! Your *{plan}* membership pass is active and valid until *{expiry_date}*.\n' +
    'Your Member ID is *{id}*.\n' +
    'Scan the attached Digital Membership Pass QR code at the front desk kiosk for entry! 💪',
  template_due:
    '{Salam|Hello|Dear} {name}! ⚠️\n' +
    'Friendly reminder from *{gym_name}*.\n' +
    'Your *{plan}* membership is due for renewal on *{expiry_date}*.\n' +
    'Kindly visit reception to renew and keep your gym access uninterrupted. Stay strong! 🏋️',
  template_expired:
    '{Salam|Hello|Dear} {name}!\n' +
    'Your *{plan}* membership at *{gym_name}* has *expired* as of *{expiry_date}*.\n' +
    'Visit reception today to reactivate your membership pass. We hope to see you back on the gym floor soon! 💪',
  template_receipt:
    '{Salam|Hello} {name}! 🧾\n' +
    'Payment confirmed at *{gym_name}*.\n' +
    'Plan: *{plan}*\n' +
    'Amount Paid: *Rs. {amount}* ({method})\n' +
    'Valid Until: *{expiry_date}*\n' +
    'Thank you for training with us! 🔥',
};

for (const [k, v] of Object.entries(settingsToSeed)) {
  insertSetting.run(k, String(v));
}

console.log('--- CLEAN PRODUCTION DATABASE CREATED ---');
console.log('Members count:', db.prepare('SELECT count(*) as count FROM members').get().count);
console.log('Attendance count:', db.prepare('SELECT count(*) as count FROM attendance').get().count);
console.log('Queue count:', db.prepare('SELECT count(*) as count FROM whatsapp_queue').get().count);
console.log('Logs count:', db.prepare('SELECT count(*) as count FROM whatsapp_logs').get().count);

db.close();
