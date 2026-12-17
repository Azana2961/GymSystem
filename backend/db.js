const Database = require('better-sqlite3');
const path = require('path');
const { DB_PATH } = require('./dataPaths');

// Database lives in %APPDATA%\LaFitnessGym (see dataPaths.js) so uninstall/reinstall never deletes it
const db = new Database(DB_PATH);

// Enable WAL mode for high performance concurrent reads and writes
db.pragma('journal_mode = WAL');

// Initialize schema
db.exec(`
  CREATE TABLE IF NOT EXISTS members (
    id          TEXT PRIMARY KEY,
    name        TEXT NOT NULL,
    phone       TEXT,
    email       TEXT,
    plan        TEXT NOT NULL,
    expiry_date TEXT NOT NULL,
    status      TEXT NOT NULL, -- 'paid', 'due', 'expired'
    qr_token    TEXT UNIQUE NOT NULL,
    qr_path     TEXT,
    gender      TEXT,
    notes       TEXT,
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
    message_type    TEXT DEFAULT 'custom', -- 'welcome', 'expiry_alert', 'payment_receipt', 'custom', 'test'
    image_path      TEXT,
    status          TEXT DEFAULT 'pending', -- 'pending', 'processing', 'sent', 'failed', 'cancelled'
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
    status          TEXT NOT NULL, -- 'sent', 'failed'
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
    payment_type   TEXT DEFAULT 'Registration', -- 'Registration', 'Renewal', 'Due Clearance'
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

try {
  db.exec(`ALTER TABLE whatsapp_queue ADD COLUMN image_path TEXT;`);
} catch (_) {
  // Column already exists
}

try {
  db.exec(`ALTER TABLE attendance ADD COLUMN visitor_photo TEXT;`);
} catch (_) {
  // Column already exists
}

try {
  db.exec(`ALTER TABLE members ADD COLUMN due_amount REAL DEFAULT 0;`);
} catch (_) {
  // Column already exists
}

try {
  db.exec(`ALTER TABLE members ADD COLUMN paid_amount REAL DEFAULT 0;`);
} catch (_) {
  // Column already exists
}

// Prepared statements for maximum performance
const stmts = {
  getAllMembers: db.prepare(`SELECT * FROM members ORDER BY name ASC`),
  getMemberByToken: db.prepare(`SELECT * FROM members WHERE qr_token = ? OR id = ?`),
  getMemberById: db.prepare(`SELECT * FROM members WHERE id = ?`),
  countMembers: db.prepare(`SELECT COUNT(*) as count FROM members`),
  
  insertMember: db.prepare(`
    INSERT INTO members (id, name, phone, email, plan, expiry_date, status, qr_token, qr_path, gender, notes, due_amount, paid_amount, created_at)
    VALUES (@id, @name, @phone, @email, @plan, @expiry_date, @status, @qr_token, @qr_path, @gender, @notes, @due_amount, @paid_amount, @created_at)
  `),

  updateMember: db.prepare(`
    UPDATE members 
    SET name = @name, phone = @phone, email = @email, plan = @plan, 
        expiry_date = @expiry_date, status = @status, gender = @gender, notes = @notes,
        due_amount = @due_amount, paid_amount = @paid_amount
    WHERE id = @id
  `),

  deleteMember: db.prepare(`DELETE FROM members WHERE id = ?`),

  insertAttendance: db.prepare(`
    INSERT INTO attendance (member_id, qr_token, member_name, status, visitor_photo, scanned_at)
    VALUES (@member_id, @qr_token, @member_name, @status, @visitor_photo, @scanned_at)
  `),

  getRecentAttendance: db.prepare(`
    SELECT a.*, m.phone, m.plan, m.expiry_date as member_expiry, m.due_amount
    FROM attendance a
    LEFT JOIN members m ON (a.qr_token = m.qr_token OR a.member_id = m.id)
    ORDER BY a.id DESC
    LIMIT ?
  `),

  getTodayCheckinsCount: db.prepare(`
    SELECT COUNT(*) as count 
    FROM attendance 
    WHERE date(scanned_at) = date('now', 'localtime')
  `),

  getYesterdayCheckinsCount: db.prepare(`
    SELECT COUNT(*) as count 
    FROM attendance 
    WHERE date(scanned_at) = date('now', '-1 day', 'localtime')
  `),

  getMemberAttendance: db.prepare(`
    SELECT * FROM attendance
    WHERE member_id = ? OR qr_token = ?
    ORDER BY id DESC
    LIMIT 60
  `),

  // WhatsApp Queue Statements
  enqueueWaMessage: db.prepare(`
    INSERT INTO whatsapp_queue (member_id, recipient_phone, message_text, message_type, image_path, status, created_at)
    VALUES (@member_id, @recipient_phone, @message_text, @message_type, @image_path, 'pending', CURRENT_TIMESTAMP)
  `),

  getNextPendingWaMessage: db.prepare(`
    SELECT * FROM whatsapp_queue 
    WHERE status = 'pending' 
    ORDER BY id ASC 
    LIMIT 1
  `),

  updateWaQueueStatus: db.prepare(`
    UPDATE whatsapp_queue 
    SET status = @status, delay_seconds = @delay_seconds, attempts = attempts + 1, 
        last_error = @last_error, processed_at = CURRENT_TIMESTAMP
    WHERE id = @id
  `),

  getWaQueueList: db.prepare(`
    SELECT * FROM whatsapp_queue 
    ORDER BY id DESC 
    LIMIT ?
  `),

  getWaQueueByStatus: db.prepare(`
    SELECT * FROM whatsapp_queue 
    WHERE status = ? 
    ORDER BY id ASC 
    LIMIT ?
  `),

  getPendingWaCount: db.prepare(`
    SELECT COUNT(*) as count FROM whatsapp_queue WHERE status = 'pending'
  `),

  clearPendingWaQueue: db.prepare(`
    UPDATE whatsapp_queue 
    SET status = 'cancelled' 
    WHERE status = 'pending'
  `),

  insertWaLog: db.prepare(`
    INSERT INTO whatsapp_logs (queue_id, member_id, recipient_phone, message_text, message_type, status, delay_used_sec, error, created_at)
    VALUES (@queue_id, @member_id, @recipient_phone, @message_text, @message_type, @status, @delay_used_sec, @error, CURRENT_TIMESTAMP)
  `),

  getRecentWaLogs: db.prepare(`
    SELECT * FROM whatsapp_logs 
    ORDER BY id DESC 
    LIMIT ?
  `),

  getWaSentTodayCount: db.prepare(`
    SELECT COUNT(*) as count 
    FROM whatsapp_logs 
    WHERE status = 'sent' AND date(created_at) = date('now', 'localtime')
  `),

  // Settings
  getSetting: db.prepare(`SELECT value FROM whatsapp_settings WHERE key = ?`),
  setSetting: db.prepare(`INSERT OR REPLACE INTO whatsapp_settings (key, value) VALUES (?, ?)`),
  getAllSettings: db.prepare(`SELECT key, value FROM whatsapp_settings`),

  // Tablet devices
  upsertTabletDevice: db.prepare(`
    INSERT INTO tablet_devices (device_id, device_name, ip_address, battery_level, app_version, last_seen, total_scans)
    VALUES (@device_id, @device_name, @ip_address, @battery_level, @app_version, CURRENT_TIMESTAMP, 1)
    ON CONFLICT(device_id) DO UPDATE SET
      device_name = COALESCE(excluded.device_name, tablet_devices.device_name),
      ip_address = COALESCE(excluded.ip_address, tablet_devices.ip_address),
      battery_level = COALESCE(excluded.battery_level, tablet_devices.battery_level),
      app_version = COALESCE(excluded.app_version, tablet_devices.app_version),
      last_seen = CURRENT_TIMESTAMP,
      total_scans = tablet_devices.total_scans + 1
  `),

  getAllTabletDevices: db.prepare(`
    SELECT * FROM tablet_devices ORDER BY last_seen DESC
  `),

  // Due / Expired / Expiring soon queries (excludes deactivated members)
  getDueOrExpiredMembers: db.prepare(`
    SELECT * FROM members 
    WHERE status != 'deactivated'
      AND (status IN ('due', 'expired') 
           OR date(expiry_date) <= date('now', '+7 days', 'localtime'))
    ORDER BY expiry_date ASC
  `),

  // Daily Expenses / Ledger
  insertExpense: db.prepare(`
    INSERT INTO expenses (title, category, amount, payment_method, notes, expense_date, created_at)
    VALUES (@title, @category, @amount, @payment_method, @notes, @expense_date, @created_at)
  `),
  updateExpense: db.prepare(`
    UPDATE expenses
    SET title = @title, category = @category, amount = @amount,
        payment_method = @payment_method, notes = @notes, expense_date = @expense_date
    WHERE id = @id
  `),
  deleteExpense: db.prepare(`DELETE FROM expenses WHERE id = ?`),
  getExpenseById: db.prepare(`SELECT * FROM expenses WHERE id = ?`),
  getAllExpenses: db.prepare(`SELECT * FROM expenses ORDER BY expense_date DESC, id DESC`),
  getExpensesByDateRange: db.prepare(`
    SELECT * FROM expenses
    WHERE date(expense_date) >= date(?) AND date(expense_date) <= date(?)
    ORDER BY expense_date DESC, id DESC
  `),

  // Revenue & Ledger Payments
  insertPayment: db.prepare(`
    INSERT INTO payments (member_id, member_name, amount, payment_type, payment_method, notes, payment_date, created_at)
    VALUES (@member_id, @member_name, @amount, @payment_type, @payment_method, @notes, @payment_date, @created_at)
  `),
  getPaymentsByDateRange: db.prepare(`
    SELECT * FROM payments
    WHERE date(payment_date) >= date(?) AND date(payment_date) <= date(?)
    ORDER BY payment_date DESC, id DESC
  `),
};

function seedDefaultSettingsIfEmpty() {
  try {
    const row = db.prepare('SELECT COUNT(*) as count FROM whatsapp_settings').get();
    if (!row || row.count === 0) {
      const DEFAULT_PLANS = [
        { id: 'monthly_standard', name: 'Monthly Standard (Without Treadmill)', price: 3000, durationDays: 30, description: 'Per Month fee without treadmill access' },
        { id: 'monthly_electric', name: 'Monthly Electric (With Treadmill)', price: 4500, durationDays: 30, description: 'Per Month fee with treadmill & cardio access' },
        { id: 'standard_zumba', name: 'Standard + Zumba Class', price: 5500, durationDays: 30, description: 'Standard gym access (no treadmill) + Zumba classes' },
        { id: 'electric_zumba', name: 'Electric + Zumba Class', price: 7000, durationDays: 30, description: 'Gym access with treadmill + Zumba classes' },
        { id: 'standard_gt', name: 'Standard + General Training', price: 9000, durationDays: 30, description: 'Standard gym access (no treadmill) + General trainer coaching' },
        { id: 'electric_gt', name: 'Electric + General Training', price: 10500, durationDays: 30, description: 'Gym access with treadmill + General trainer coaching' },
        { id: 'standard_pt', name: 'Standard + Personal Training', price: 15000, durationDays: 30, description: 'Standard gym access (no treadmill) + Dedicated 1-on-1 Personal Trainer' },
        { id: 'electric_pt', name: 'Electric + Personal Training', price: 16500, durationDays: 30, description: 'Gym access with treadmill + Dedicated 1-on-1 Personal Trainer' },
        { id: 'standard_zumba_gt', name: 'Standard + Zumba + General Training', price: 11500, durationDays: 30, description: 'Standard gym access + Zumba classes + General training coaching' },
        { id: 'electric_zumba_gt', name: 'Electric + Zumba + General Training', price: 13000, durationDays: 30, description: 'Gym access with treadmill + Zumba classes + General training coaching' },
        { id: 'standard_zumba_pt', name: 'Standard + Zumba + Personal Training', price: 17500, durationDays: 30, description: 'Standard gym access + Zumba classes + 1-on-1 Personal Training' },
        { id: 'electric_zumba_pt', name: 'Electric + Zumba + Personal Training', price: 19500, durationDays: 30, description: 'Gym access with treadmill + Zumba classes + 1-on-1 Personal Training' },
        { id: 'zumba_only', name: 'Zumba Class Only', price: 2500, durationDays: 30, description: 'Monthly Zumba classes only' },
        { id: 'gt_only', name: 'General Training Only', price: 6000, durationDays: 30, description: 'Monthly General Training coaching only' },
        { id: 'pt_only', name: 'Personal Training Only', price: 12000, durationDays: 30, description: 'Monthly 1-on-1 Dedicated Personal Training only' },
      ];
      const PAYMENT_METHODS = ['Cash', 'Credit Card', 'Debit Card', 'Bank Transfer', 'JazzCash', 'Easypaisa'];
      const defaults = {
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
        allow_simulation_fallback: 'false',
        template_welcome: '{Salam|Hello|Welcome} {name}! 👋\\nThank you for joining *{gym_name}*! Your *{plan}* membership pass is active and valid until *{expiry_date}*.\\nYour Member ID is *{id}*.\\nScan the attached Digital Membership Pass QR code at the front desk kiosk for entry! 💪',
        template_due: '{Salam|Hello|Dear} {name}! ⚠️\\nFriendly reminder from *{gym_name}*.\\nYour *{plan}* membership is due for renewal on *{expiry_date}*.\\nKindly visit reception to renew and keep your gym access uninterrupted. Stay strong! 🏋️',
        template_expired: '{Salam|Hello|Dear} {name}!\\nYour *{plan}* membership at *{gym_name}* has *expired* as of *{expiry_date}*.\\nVisit reception today to reactivate your membership pass. We hope to see you back on the gym floor soon! 💪',
        template_receipt: '{Salam|Hello} {name}! 🧾\\nPayment confirmed at *{gym_name}*.\\nPlan: *{plan}*\\nAmount Paid: *Rs. {amount}* ({method})\\nValid Until: *{expiry_date}*\\nThank you for training with us! 🔥',
      };
      for (const [k, v] of Object.entries(defaults)) {
        stmts.setSetting.run(k, String(v));
      }
    } else {
      const existingPass = stmts.getSetting.get('app_password');
      if (!existingPass || !existingPass.value) {
        stmts.setSetting.run('app_password', 'admin123');
      }
    }
  } catch (_) {}
}
seedDefaultSettingsIfEmpty();

function getTodayScanForMember(memberId, qrToken, targetDateStr = null) {
  const target = targetDateStr ? String(targetDateStr).trim() : toLocalDateStr(new Date());
  const rows = stmts.getMemberAttendance.all(memberId || '', qrToken || memberId || '');
  for (const r of rows) {
    if (parseRecordLocalDateStr(r.scanned_at) === target) {
      return r;
    }
  }
  return null;
}

function getCheckedInTokensForDate(targetDateStr = null) {
  const target = targetDateStr ? String(targetDateStr).trim() : toLocalDateStr(new Date());
  const rows = stmts.getRecentAttendance.all(5000);
  const tokens = new Set();
  for (const r of rows) {
    if (parseRecordLocalDateStr(r.scanned_at) === target) {
      if (r.qr_token) tokens.add(String(r.qr_token).trim());
      if (r.member_id) tokens.add(String(r.member_id).trim());
    }
  }
  return Array.from(tokens);
}

// Batch attendance insertion transaction (enforces 1 check-in per member per day)
const insertAttendanceBatchTx = db.transaction((scans) => {
  const results = [];
  for (const scan of scans) {
    const member = stmts.getMemberByToken.get(scan.qr_token, scan.qr_token);
    let memberName = scan.member_name || 'Unknown Member';
    let memberId = null;
    let status = scan.status || 'paid';
    const resolvedQr = member ? member.qr_token : scan.qr_token;
    const scanTs = scan.scanned_at || new Date().toISOString();
    const scanDateStr = parseRecordLocalDateStr(scanTs) || toLocalDateStr(new Date());

    if (member) {
      memberName = member.name;
      memberId = member.id;
      status = member.status;
      const expiry = new Date(member.expiry_date);
      if (expiry < new Date()) {
        status = 'expired';
      }
    }

    // Skip if already checked in on this local calendar day
    const existing = getTodayScanForMember(memberId || resolvedQr, resolvedQr, scanDateStr);
    if (existing) {
      continue;
    }

    const res = stmts.insertAttendance.run({
      member_id: memberId,
      qr_token: resolvedQr,
      member_name: memberName,
      status: status,
      visitor_photo: scan.visitor_photo || null,
      scanned_at: scanTs,
    });

    results.push({
      id: Number(res.lastInsertRowid),
      member_id: memberId,
      member_name: memberName,
      qr_token: resolvedQr,
      status: status,
      visitor_photo: scan.visitor_photo || null,
      scanned_at: scanTs,
    });
  }
  return results;
});

function toLocalDateStr(d = new Date()) {
  const yr = d.getFullYear();
  const mo = String(d.getMonth() + 1).padStart(2, '0');
  const da = String(d.getDate()).padStart(2, '0');
  return `${yr}-${mo}-${da}`;
}

function parseRecordLocalDateStr(rawTs) {
  if (!rawTs) return '';
  const str = String(rawTs).trim();
  const normalized = str.includes('T') ? str : str.replace(' ', 'T') + 'Z';
  const parsed = new Date(normalized);
  if (isNaN(parsed.getTime())) {
    return str.split('T')[0].split(' ')[0];
  }
  return toLocalDateStr(parsed);
}

function getPreviousDateStr(dateStr) {
  const parts = String(dateStr || toLocalDateStr()).split('-').map(Number);
  if (parts.length === 3 && !parts.some(isNaN)) {
    const dt = new Date(parts[0], parts[1] - 1, parts[2]);
    dt.setDate(dt.getDate() - 1);
    return toLocalDateStr(dt);
  }
  const yd = new Date();
  yd.setDate(yd.getDate() - 1);
  return toLocalDateStr(yd);
}

function autoDeactivateExpiredMembers() {
  const members = stmts.getAllMembers.all();
  const now = new Date();
  let deactivatedCount = 0;
  for (const m of members) {
    const isVis =
      m.status === 'visitor' ||
      String(m.qr_token || '').toUpperCase().startsWith('VIS-') ||
      String(m.plan || '').toLowerCase().includes('visitor');
    if (isVis) continue;
    if (!m.expiry_date) continue;

    const expParts = String(m.expiry_date).split('T')[0].split('-').map(Number);
    if (expParts.length === 3 && !expParts.some(isNaN)) {
      const expDate = new Date(expParts[0], expParts[1] - 1, expParts[2], 23, 59, 59, 999);
      const daysExpired = Math.floor((now.getTime() - expDate.getTime()) / 86400000);
      if (daysExpired >= 60 && m.status !== 'deactivated') {
        stmts.updateMember.run({
          ...m,
          status: 'deactivated',
          due_amount: Number(m.due_amount || 0),
          paid_amount: Number(m.paid_amount || 0),
        });
        deactivatedCount++;
      }
    }
  }
  return deactivatedCount;
}

function isMemberEligibleForReminder(member) {
  if (!member || member.status === 'deactivated' || member.status === 'visitor') {
    return false;
  }
  const now = new Date();
  let expDate = now;
  if (member.expiry_date) {
    const expParts = String(member.expiry_date).split('T')[0].split('-').map(Number);
    if (expParts.length === 3 && !expParts.some(isNaN)) {
      expDate = new Date(expParts[0], expParts[1] - 1, expParts[2], 0, 0, 0, 0);
    }
  }

  const daysExpired = Math.floor((now.getTime() - expDate.getTime()) / 86400000);
  if (daysExpired >= 60) {
    return false; // 2+ months expired -> auto-deactivated
  }

  // Gather sent reminders for this member within their current expiry cycle (since expiryDate - 7 days)
  const cycleStartMs = expDate.getTime() - 7 * 86400000;
  const logs = stmts.getRecentWaLogs.all(500);
  const queue = stmts.getWaQueueList.all(200);
  const cleanMemberPhone = String(member.phone || '').replace(/[^0-9]/g, '').replace(/^03/, '923');

  const sentTimestamps = [];
  for (const row of [...logs, ...queue]) {
    const st = String(row.status || '').toLowerCase();
    if (st !== 'sent') continue;
    const mType = String(row.message_type || '').toLowerCase();
    if (mType === 'welcome' || mType === 'payment_receipt' || mType === 'pass_card') continue;

    const rowPhone = String(row.recipient_phone || '').replace(/[^0-9]/g, '').replace(/^03/, '923');
    const matchesMember =
      (row.member_id && String(row.member_id) === String(member.id)) ||
      (cleanMemberPhone && rowPhone === cleanMemberPhone);
    if (!matchesMember) continue;

    const rawTs = String(row.processed_at || row.sent_at || row.created_at || '').trim();
    if (!rawTs) continue;
    const normTs = rawTs.includes('T') ? rawTs : rawTs.replace(' ', 'T') + 'Z';
    const dt = new Date(normTs);
    if (!isNaN(dt.getTime()) && dt.getTime() >= cycleStartMs) {
      sentTimestamps.push(dt.getTime());
    }
  }

  // Deduplicate timestamps within the same calendar day (so 1 day = 1 reminder stage)
  sentTimestamps.sort((a, b) => a - b);
  const distinctDaysMs = [];
  const seenDateKeys = new Set();
  for (const ms of sentTimestamps) {
    const dk = toLocalDateStr(new Date(ms));
    if (!seenDateKeys.has(dk)) {
      seenDateKeys.add(dk);
      distinctDaysMs.push(ms);
    }
  }

  const stageCount = distinctDaysMs.length;
  if (stageCount === 0) {
    return true; // Stage 1: Initial reminder
  }

  const lastSentMs = distinctDaysMs[distinctDaysMs.length - 1];
  const lastSentDate = new Date(lastSentMs);
  const todayStart = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  const lastSentDayStart = new Date(lastSentDate.getFullYear(), lastSentDate.getMonth(), lastSentDate.getDate());
  const daysSinceLastSent = Math.floor((todayStart.getTime() - lastSentDayStart.getTime()) / 86400000);

  if (stageCount === 1) {
    // Stage 2: 3 days after 1st reminder
    return daysSinceLastSent >= 3;
  }
  if (stageCount === 2) {
    // Stage 3: After 1 month (30 days) of being expired
    return daysExpired >= 30 && daysSinceLastSent >= 3;
  }
  if (stageCount === 3) {
    // Stage 4: 3 days after the 1-month reminder
    return daysSinceLastSent >= 3;
  }

  // 4 reminders already sent -> wait until 60 days for auto-deactivation
  return false;
}

module.exports = {
  db,
  toLocalDateStr,
  parseRecordLocalDateStr,
  autoDeactivateExpiredMembers,
  isMemberEligibleForReminder,
  getAllMembers: () => {
    autoDeactivateExpiredMembers();
    return stmts.getAllMembers.all();
  },
  getMemberByToken: (token) => stmts.getMemberByToken.get(token, token),
  getMemberById: (id) => stmts.getMemberById.get(id),
  countMembers: () => stmts.countMembers.get().count,
  insertMember: (member) => stmts.insertMember.run({ due_amount: 0, paid_amount: 0, ...member }),
  updateMember: (member) => stmts.updateMember.run({ due_amount: 0, paid_amount: 0, ...member }),
  deleteMember: (id) => stmts.deleteMember.run(id),
  insertAttendance: (record) => stmts.insertAttendance.run({ visitor_photo: null, ...record }),
  insertAttendanceBatch: (scans) => insertAttendanceBatchTx(scans),
  getRecentAttendance: (limit = 50, dateStr = null) => {
    if (dateStr) {
      const target = String(dateStr).trim();
      const rows = stmts.getRecentAttendance.all(5000);
      return rows.filter((r) => parseRecordLocalDateStr(r.scanned_at) === target).slice(0, limit);
    }
    return stmts.getRecentAttendance.all(limit);
  },
  getTodayCheckinsCount: (dateStr = null) => {
    const target = dateStr ? String(dateStr).trim() : toLocalDateStr(new Date());
    const rows = stmts.getRecentAttendance.all(5000);
    let count = 0;
    for (const r of rows) {
      if (parseRecordLocalDateStr(r.scanned_at) === target) count++;
    }
    return count;
  },
  getYesterdayCheckinsCount: (dateStr = null) => {
    const target = dateStr ? getPreviousDateStr(dateStr) : getPreviousDateStr(toLocalDateStr(new Date()));
    const rows = stmts.getRecentAttendance.all(5000);
    let count = 0;
    for (const r of rows) {
      if (parseRecordLocalDateStr(r.scanned_at) === target) count++;
    }
    return count;
  },
  getDueOrExpiredMembers: () => stmts.getDueOrExpiredMembers.all(),
  getMemberAttendance: (id, qrToken) => stmts.getMemberAttendance.all(id, qrToken || id),
  getTodayScanForMember,
  getCheckedInTokensForDate,

  // Daily Expenses / Ledger helpers
  insertExpense: (exp) =>
    stmts.insertExpense.run({
      category: 'General',
      payment_method: 'Cash',
      notes: '',
      expense_date: toLocalDateStr(new Date()),
      created_at: new Date().toISOString(),
      ...exp,
    }),
  updateExpense: (exp) => stmts.updateExpense.run(exp),
  deleteExpense: (id) => stmts.deleteExpense.run(id),
  getExpenseById: (id) => stmts.getExpenseById.get(id),
  getAllExpenses: () => stmts.getAllExpenses.all(),
  getExpensesByDateRange: (startDate, endDate) =>
    stmts.getExpensesByDateRange.all(String(startDate).trim(), String(endDate).trim()),

  // Revenue Payments & Ledger Reporting
  insertPayment: (pay) =>
    stmts.insertPayment.run({
      member_id: null,
      member_name: 'Member',
      amount: 0,
      payment_type: 'Fee',
      payment_method: 'Cash',
      notes: '',
      payment_date: toLocalDateStr(new Date()),
      created_at: new Date().toISOString(),
      ...pay,
    }),
  getPaymentsByDateRange: (startDate, endDate) => {
    const s = startDate ? String(startDate).trim() : '2000-01-01';
    const e = endDate ? String(endDate).trim() : '2099-12-31';
    return stmts.getPaymentsByDateRange.all(s, e);
  },
  getLedgerReport: (startDate, endDate) => {
    const today = toLocalDateStr(new Date());
    const s = startDate ? String(startDate).trim() : today;
    const e = endDate ? String(endDate).trim() : today;

    const expenses = stmts.getExpensesByDateRange.all(s, e);
    const payments = stmts.getPaymentsByDateRange.all(s, e);

    const todayExpensesList = stmts.getExpensesByDateRange.all(today, today);
    const todayPaymentsList = stmts.getPaymentsByDateRange.all(today, today);

    const totalExpenses = expenses.reduce((sum, item) => sum + (Number(item.amount) || 0), 0);
    const totalRevenue = payments.reduce((sum, item) => sum + (Number(item.amount) || 0), 0);
    const netBalance = totalRevenue - totalExpenses;

    const todayExpenses = todayExpensesList.reduce((sum, item) => sum + (Number(item.amount) || 0), 0);
    const todayRevenue = todayPaymentsList.reduce((sum, item) => sum + (Number(item.amount) || 0), 0);
    const todayNetBalance = todayRevenue - todayExpenses;

    const categoryTotals = {};
    for (const exp of expenses) {
      const cat = exp.category || 'General';
      categoryTotals[cat] = (categoryTotals[cat] || 0) + (Number(exp.amount) || 0);
    }

    const revenueByMethod = {};
    for (const p of payments) {
      const method = (p.payment_method || 'Cash').trim();
      revenueByMethod[method] = (revenueByMethod[method] || 0) + (Number(p.amount) || 0);
    }

    const expensesByMethod = {};
    for (const exp of expenses) {
      const method = (exp.payment_method || 'Cash').trim();
      expensesByMethod[method] = (expensesByMethod[method] || 0) + (Number(exp.amount) || 0);
    }

    return {
      startDate: s,
      endDate: e,
      today,
      totalExpenses,
      totalRevenue,
      netBalance,
      todayExpenses,
      todayRevenue,
      todayNetBalance,
      expenses,
      payments,
      categoryTotals,
      revenueByMethod,
      expensesByMethod,
    };
  },

  // WhatsApp helpers
  enqueueWaMessage: (msg) => stmts.enqueueWaMessage.run({ image_path: null, ...msg }),
  getNextPendingWaMessage: () => stmts.getNextPendingWaMessage.get(),
  updateWaQueueStatus: (id, status, delaySec = 0, lastError = null) =>
    stmts.updateWaQueueStatus.run({
      id,
      status,
      delay_seconds: delaySec,
      last_error: lastError,
    }),
  getWaQueueList: (limit = 50) => stmts.getWaQueueList.all(limit),
  getPendingWaCount: () => stmts.getPendingWaCount.get().count,
  clearPendingWaQueue: () => stmts.clearPendingWaQueue.run(),
  insertWaLog: (log) => stmts.insertWaLog.run(log),
  getRecentWaLogs: (limit = 50) => stmts.getRecentWaLogs.all(limit),
  getWaSentTodayCount: () => stmts.getWaSentTodayCount.get().count,

  // Settings
  getSetting: (key, defVal = null) => {
    const row = stmts.getSetting.get(key);
    return row ? row.value : defVal;
  },
  setSetting: (key, value) => stmts.setSetting.run(key, String(value)),
  getAllSettings: () => {
    const rows = stmts.getAllSettings.all();
    const map = {};
    for (const r of rows) map[r.key] = r.value;
    return map;
  },

  // Tablet devices
  upsertTabletDevice: (dev) => stmts.upsertTabletDevice.run(dev),
  getAllTabletDevices: () => stmts.getAllTabletDevices.all(),
};
