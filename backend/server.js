const express = require('express');
const cors = require('cors');
const http = require('http');
const fs = require('fs');
const path = require('path');
const os = require('os');
const { WebSocketServer } = require('ws');
const QRCode = require('qrcode');

// Data folder + error log must load first so any startup failure is recorded to
// %APPDATA%\LaFitnessGym\server_error.log (the server runs hidden, with no console window)
const { DATA_DIR, appendLog } = require('./dataPaths');
process.on('uncaughtException', (err) => {
  appendLog(`UNCAUGHT EXCEPTION: ${err && err.stack ? err.stack : err}`);
  console.error('[FATAL] Uncaught exception:', err);
});
process.on('unhandledRejection', (reason) => {
  appendLog(`UNHANDLED REJECTION: ${reason && reason.stack ? reason.stack : reason}`);
  console.error('[WARN] Unhandled promise rejection:', reason);
});

let db;
try {
  db = require('./db');
} catch (err) {
  appendLog(`DATABASE FAILED TO OPEN in ${DATA_DIR}: ${err && err.stack ? err.stack : err}`);
  throw err;
}
appendLog(`Server starting. Data folder: ${DATA_DIR}`);
const seed = require('./seed');
const { generateQrToken, generateAndSaveQr, QR_DIR } = require('./qrService');
const whatsappService = require('./whatsappService');
const realWhatsAppManager = require('./realWhatsapp');

const app = express();
const server = http.createServer(app);
const wss = new WebSocketServer({ server, path: '/ws' });

const PORT = process.env.PORT || 5000;

// Permissive CORS for Tablet & LAN connections
app.use(cors({
  origin: '*',
  methods: ['GET', 'POST', 'PUT', 'DELETE', 'OPTIONS'],
  allowedHeaders: ['Content-Type', 'Authorization', 'x-device-id', 'x-tablet-id'],
}));

app.use(express.json({ limit: '10mb' }));
app.use(express.urlencoded({ extended: true, limit: '10mb' }));
// Explicit Tablet Kiosk App routes (served from root /tablet directory)
const tabletDir = path.join(__dirname, '..', 'tablet');
app.get(['/tablet', '/tablet/', '/kiosk'], (req, res) => {
  res.sendFile(path.join(tabletDir, 'index.html'));
});
app.use('/tablet', express.static(tabletDir));

app.use('/qrcodes', express.static(QR_DIR));
app.use(express.static(path.join(__dirname, 'public')));

// Set of connected SSE clients
const sseClients = new Set();

/**
 * Broadcast an event to all connected WebSocket and SSE clients
 */
function broadcast(eventType, data) {
  const payload = JSON.stringify({ type: eventType, data, timestamp: new Date().toISOString() });

  // 1. WebSocket broadcast
  wss.clients.forEach((client) => {
    if (client.readyState === 1) { // OPEN
      try {
        client.send(payload);
      } catch (err) {}
    }
  });

  // 2. Server-Sent Events broadcast
  sseClients.forEach((res) => {
    try {
      res.write(`event: ${eventType}\n`);
      res.write(`data: ${payload}\n\n`);
    } catch (err) {}
  });

  // 3. Auto-trigger WhatsApp queue worker when Real WhatsApp connects
  if (eventType === 'whatsapp:real:connected') {
    setTimeout(() => whatsappService.startWorker(), 1000);
  }
}

// Wire WhatsApp services real-time broadcaster
whatsappService.setBroadcaster(broadcast);
realWhatsAppManager.setBroadcaster(broadcast);

// ── WebSocket Connection Handler ──────────────────────────────────────────
wss.on('connection', (ws, req) => {
  const clientIp = (req.socket.remoteAddress || '').replace(/^.*:/, '');
  console.log(`[WS] Client connected from ${clientIp}`);

  // Automatically record this tablet connection in database so PC dashboard detects it instantly
  try {
    db.upsertTabletDevice({
      device_id: 'tablet-' + (clientIp || 'client'),
      device_name: 'Lá Fitness Kiosk',
      ip_address: clientIp || '127.0.0.1',
      battery_level: 100,
      app_version: '2.2.0',
    });
  } catch (_) {}

  broadcast('tablet:connected', { ip: clientIp, timestamp: new Date().toISOString() });

  // Send initial state on connection
  ws.send(JSON.stringify({
    type: 'init',
    data: {
      recentAttendance: db.getRecentAttendance(15),
      totalCheckinsToday: db.getTodayCheckinsCount(),
      whatsappStatus: whatsappService.getStatus(),
    },
    timestamp: new Date().toISOString(),
  }));

  ws.on('close', () => {
    console.log('[WS] Client disconnected');
  });

  ws.on('error', (err) => {
    console.error('[WS Error]:', err.message);
  });
});

// ── SSE Endpoint: Real-time Attendance Stream ─────────────────────────────
app.get('/api/attendance/stream', (req, res) => {
  res.setHeader('Content-Type', 'text/event-stream');
  res.setHeader('Cache-Control', 'no-cache');
  res.setHeader('Connection', 'keep-alive');
  res.flushHeaders();

  sseClients.add(res);
  console.log('[SSE] Client connected to live stream');

  res.write(`data: ${JSON.stringify({ type: 'connected', time: new Date() })}\n\n`);

  req.on('close', () => {
    sseClients.delete(res);
    console.log('[SSE] Client disconnected');
  });
});

// ── Helper to retrieve all Local IPv4 Network Addresses ───────────────────
function getLocalIpAddresses() {
  const interfaces = os.networkInterfaces();
  const preferred = [];
  const standard = [];
  const fallback = [];

  for (const name of Object.keys(interfaces)) {
    const lowerName = name.toLowerCase();
    const isVirtual =
      lowerName.includes('vethernet') ||
      lowerName.includes('wsl') ||
      lowerName.includes('vmware') ||
      lowerName.includes('virtualbox') ||
      lowerName.includes('vbox') ||
      lowerName.includes('docker') ||
      lowerName.includes('hyper-v') ||
      lowerName.includes('loopback') ||
      lowerName.includes('pseudo');

    const isPreferred =
      !isVirtual &&
      (lowerName.includes('wi-fi') ||
        lowerName.includes('wifi') ||
        lowerName.includes('wlan') ||
        lowerName.includes('wireless') ||
        lowerName.includes('local area connection*') ||
        lowerName.includes('hotspot') ||
        lowerName.includes('ethernet'));

    for (const net of interfaces[name] || []) {
      const isIPv4 = net.family === 'IPv4' || net.family === 4;
      if (!isIPv4 || net.internal || !net.address) continue;
      if (net.address.startsWith('127.') || net.address.startsWith('169.254.')) continue;

      if (isPreferred) {
        preferred.push(net.address);
      } else if (!isVirtual) {
        standard.push(net.address);
      } else {
        fallback.push(net.address);
      }
    }
  }

  return [...preferred, ...standard, ...fallback];
}

// ── Health & Reachability Probes ──────────────────────────────────────────
app.get('/', (req, res, next) => {
  if (req.accepts('html')) {
    return next();
  }
  const ips = getLocalIpAddresses();
  res.json({
    status: 'ok',
    server: 'Gym System Local Hub',
    time: new Date().toISOString(),
    localIp: ips[0] || 'localhost',
    port: PORT,
    totalMembers: db.countMembers(),
    todayCheckins: db.getTodayCheckinsCount(),
  });
});

app.get('/api/health', (req, res) => {
  res.json({ status: 'ok', time: new Date().toISOString() });
});

// Fast ping probe specifically designed for Tablet "Test Connection" button
app.get('/api/ping', (req, res) => {
  const ip = (req.headers['x-forwarded-for'] || req.socket.remoteAddress || '').replace(/^.*:/, '');
  try {
    db.upsertTabletDevice({
      device_id: 'tablet-' + (ip || 'client'),
      device_name: 'Lá Fitness Kiosk',
      ip_address: ip || '127.0.0.1',
      battery_level: 100,
      app_version: '2.2.0-adaptive',
    });
  } catch (_) {}

  const ips = getLocalIpAddresses();
  res.json({
    success: true,
    message: 'Lá Fitness Backend is online & reachable',
    serverTime: new Date().toISOString(),
    primaryIp: ips[0] || '127.0.0.1',
    port: PORT,
  });
});

// ── Tablet IP Connection & Network Discovery ─────────────────────────────
app.get('/api/network/info', async (req, res) => {
  try {
    const ips = getLocalIpAddresses();
    const primaryIp = ips[0] || '127.0.0.1';
    const baseUrl = `http://${primaryIp}:${PORT}`;

    // Generate a QR Code encoding the Tablet Auto-Connect payload
    const tabletUrl = `${baseUrl}/tablet`;
    const connectPayload = JSON.stringify({
      serverUrl: baseUrl,
      tabletUrl,
      primaryIp,
      port: PORT,
      wsUrl: `ws://${primaryIp}:${PORT}/ws`,
      gymName: whatsappService.getSettings().gym_name || 'Lá Fitness',
    });

    const qrDataUrl = await QRCode.toDataURL(connectPayload, {
      errorCorrectionLevel: 'M',
      margin: 2,
      width: 280,
    });

    res.json({
      success: true,
      hostname: os.hostname(),
      port: PORT,
      primaryIp,
      allIps: ips,
      baseUrl,
      tabletUrl,
      pingUrl: `${baseUrl}/api/ping`,
      syncUrl: `${baseUrl}/api/members/sync`,
      scanUrl: `${baseUrl}/api/attendance/scan`,
      batchScanUrl: `${baseUrl}/api/attendance/batch`,
      wsUrl: `ws://${primaryIp}:${PORT}/ws`,
      configQr: qrDataUrl,
      instructions: [
        '1. Connect your Tablet and Laptop to the SAME Wi-Fi or hotspot network.',
        `2. In the Tablet Kiosk Settings, enter Host IP / Base URL: ${baseUrl}`,
        `3. Alternatively, open ${tabletUrl} on your tablet browser directly!`,
        '4. Or scan this setup QR Code on screen with the tablet camera to configure automatically.',
        '5. Tap "Test Connection" on the tablet to verify reachability.',
      ],
    });
  } catch (err) {
    res.status(500).json({ success: false, error: err.message });
  }
});

// Tablet Kiosk Configuration
app.get('/api/tablet/config', (req, res) => {
  const ips = getLocalIpAddresses();
  res.json({
    success: true,
    gymName: whatsappService.getSettings().gym_name || 'Lá Fitness',
    serverTime: new Date().toISOString(),
    primaryIp: ips[0] || '127.0.0.1',
    autoSyncIntervalSec: 300,
    scanCooldownMs: 2000,
    offlineCachingEnabled: true,
  });
});

// Tablet Heartbeat & Device Registry
app.post('/api/tablet/heartbeat', (req, res) => {
  try {
    const { device_id, device_name, battery_level, app_version } = req.body;
    const ip = req.headers['x-forwarded-for'] || req.socket.remoteAddress || '';

    if (!device_id) {
      return res.status(400).json({ success: false, message: 'device_id is required' });
    }

    db.upsertTabletDevice({
      device_id,
      device_name: device_name || 'Gym Tablet Kiosk',
      ip_address: ip.replace(/^.*:/, ''), // clean IPv6 mapped
      battery_level: battery_level || null,
      app_version: app_version || '1.0.0',
    });

    broadcast('tablet:heartbeat', {
      device_id,
      device_name,
      battery_level,
      last_seen: new Date().toISOString(),
    });

    res.json({ success: true, timestamp: new Date().toISOString() });
  } catch (err) {
    res.status(500).json({ success: false, error: err.message });
  }
});

app.get('/api/tablet/devices', (req, res) => {
  const devices = db.getAllTabletDevices();
  const now = Date.now();
  const enriched = devices.map((d) => {
    let lastSeenMs = 0;
    if (d.last_seen) {
      const timeStr = d.last_seen.includes('T') ? d.last_seen : d.last_seen.replace(' ', 'T') + 'Z';
      lastSeenMs = new Date(timeStr).getTime();
    }
    const isOnline = (now - lastSeenMs) < 90000; // seen within 90s
    return {
      ...d,
      is_online: isOnline,
    };
  });
  const hasWsClients = Boolean(wss.clients && wss.clients.size > 0);
  const hasConnectedTablet = enriched.some((d) => d.is_online) || hasWsClients;
  res.json({
    success: true,
    devices: enriched,
    hasConnectedTablet,
    connectedCount: Math.max(enriched.filter((d) => d.is_online).length, hasWsClients ? 1 : 0),
  });
});

// Force all connected tablets to re-sync members roster
app.post('/api/tablet/broadcast-sync', (req, res) => {
  const members = db.getAllMembers();
  broadcast('sync:force', { count: members.length, timestamp: new Date().toISOString() });
  res.json({ success: true, message: 'Broadcasted sync signal to all connected tablets', count: members.length });
});

// ── 1. Tablet Member Sync: GET /api/members/sync ──────────────────────────
app.get('/api/members/sync', (req, res) => {
  try {
    const all = db.getAllMembers();
    // Exact schema expected by TabletApp's Member.fromJson
    const members = all.map((m) => {
      const isVis =
        m.status === 'visitor' ||
        String(m.qr_token || '').toUpperCase().startsWith('VIS-') ||
        String(m.plan || '').toLowerCase().includes('visitor');
      const dueAmt = Number(m.due_amount || 0);
      let status = isVis ? 'visitor' : (dueAmt > 0 ? 'due' : m.status);
      if (!isVis && new Date(m.expiry_date) < new Date()) {
        status = 'expired';
      }
      return {
        id: m.id,
        qr_token: m.qr_token,
        name: m.name,
        status: status,
        expiry_date: m.expiry_date,
        phone: m.phone,
        plan: m.plan,
        email: m.email,
        gender: m.gender,
        due_amount: dueAmt,
      };
    });

    res.json({
      success: true,
      timestamp: new Date().toISOString(),
      count: members.length,
      checked_in_today: db.getCheckedInTokensForDate(),
      members,
    });
  } catch (err) {
    console.error('Sync error:', err);
    res.status(500).json({ success: false, error: 'Database error during sync' });
  }
});

// ── 2. Attendance Scan: POST /api/attendance/scan ────────────────────────
app.post('/api/attendance/scan', (req, res) => {
  try {
    const { qr_token, scanned_at, device_id, visitor_photo_base64, visitor_photo } = req.body;
    if (!qr_token) {
      return res.status(400).json({ success: false, message: 'qr_token is required' });
    }

    const timestamp = scanned_at || new Date().toISOString();
    const member = db.getMemberByToken(qr_token);

    if (!member) {
      return res.status(404).json({
        success: false,
        message: 'Member with this QR code not found in gym system',
      });
    }

    // Determine current status (including 'visitor')
    const isVisitorMember =
      member.status === 'visitor' ||
      String(member.qr_token || '').toUpperCase().startsWith('VIS-') ||
      String(qr_token).toUpperCase().startsWith('VIS-') ||
      String(member.plan || '').toLowerCase().includes('visitor');

    const dueAmt = Number(member.due_amount || 0);
    let status = isVisitorMember ? 'visitor' : (dueAmt > 0 ? 'due' : member.status);
    const now = new Date();
    let isExpired = false;
    let isDeactivated = member.status === 'deactivated';
    if (member.expiry_date) {
      const expParts = String(member.expiry_date).split('T')[0].split('-').map(Number);
      if (expParts.length === 3) {
        const endOfExpiryDay = new Date(expParts[0], expParts[1] - 1, expParts[2], 23, 59, 59, 999);
        isExpired = endOfExpiryDay < now;
        const daysExpired = Math.floor((now.getTime() - endOfExpiryDay.getTime()) / 86400000);
        if (daysExpired >= 60) {
          isDeactivated = true;
        }
      }
    }
    if (!isVisitorMember) {
      if (isDeactivated) {
        status = 'deactivated';
      } else if (isExpired) {
        status = 'expired';
      } else if (status !== 'due') {
        const expiry = new Date(member.expiry_date);
        const daysLeft = Math.ceil((expiry - now) / 86400000);
        if (daysLeft <= 5) {
          status = 'due';
        }
      }
    }

    // Enforce 1 attendance check-in per person per day
    const scanDateStr = db.parseRecordLocalDateStr(timestamp) || db.toLocalDateStr(new Date());
    const existingToday = db.getTodayScanForMember(member.id, member.qr_token, scanDateStr);
    if (existingToday) {
      console.log(`[ATTENDANCE] Duplicate scan blocked for ${member.name} (already checked in today at ${existingToday.scanned_at})`);
      return res.json({
        success: true,
        already_checked_in: true,
        message: `${member.name} has already checked in today!`,
        status: 'already_checked_in',
        member_status: status,
        is_visitor: isVisitorMember,
        due_amount: dueAmt,
        first_scan_at: existingToday.scanned_at,
        visitor_photo: existingToday.visitor_photo || null,
        member: {
          id: member.id,
          name: member.name,
          status: status,
          expiry_date: member.expiry_date,
          plan: member.plan,
          due_amount: dueAmt,
        },
        attendance: existingToday,
      });
    }

    // Save camera snapshot if provided (Visitor, Due, or Expired check-in)
    let savedPhotoUrl = visitor_photo || null;
    if (visitor_photo_base64) {
      try {
        const cleanB64 = String(visitor_photo_base64).replace(/^data:image\/\w+;base64,/, '');
        const prefix = status.toUpperCase();
        const fileName = `${prefix}-${member.id}-${Date.now()}.jpg`;
        const filePath = path.join(QR_DIR, fileName);
        fs.writeFileSync(filePath, Buffer.from(cleanB64, 'base64'));
        savedPhotoUrl = `/qrcodes/${fileName}`;
      } catch (photoErr) {
        console.warn('[ATTENDANCE] Failed to save check-in photo:', photoErr.message);
      }
    }

    // Save attendance entry to SQLite
    const result = db.insertAttendance({
      member_id: member.id,
      qr_token: member.qr_token,
      member_name: member.name,
      status: status,
      visitor_photo: savedPhotoUrl,
      scanned_at: timestamp,
    });

    const attendanceRecord = {
      id: Number(result.lastInsertRowid),
      member_id: member.id,
      member_name: member.name,
      qr_token: member.qr_token,
      status: status,
      plan: member.plan,
      phone: member.phone,
      due_amount: dueAmt,
      visitor_photo: savedPhotoUrl,
      scanned_at: timestamp,
      device_id: device_id || 'tablet',
    };

    console.log(`[ATTENDANCE] Checked in: ${member.name} (${status.toUpperCase()})${savedPhotoUrl ? ' [PHOTO CAPTURED]' : ''} at ${timestamp}`);

    // Broadcast attendance in real time to the laptop dashboard
    broadcast('attendance:new', attendanceRecord);

    res.json({
      success: true,
      message: `Welcome, ${member.name}!`,
      status: status,
      is_visitor: isVisitorMember,
      due_amount: dueAmt,
      visitor_photo: savedPhotoUrl,
      member: {
        id: member.id,
        name: member.name,
        status: status,
        expiry_date: member.expiry_date,
        plan: member.plan,
        due_amount: dueAmt,
      },
      attendance: attendanceRecord,
    });
  } catch (err) {
    console.error('Scan recording error:', err);
    res.status(500).json({ success: false, error: err.message });
  }
});

// ── Offline Batch Sync: POST /api/attendance/batch ────────────────────────
// When a tablet was offline and queued check-ins locally, it posts them all once online
app.post('/api/attendance/batch', (req, res) => {
  try {
    const { scans } = req.body;
    if (!Array.isArray(scans) || scans.length === 0) {
      return res.status(400).json({ success: false, message: 'scans array is required' });
    }

    // Deduplicate against already-checked-in members BEFORE saving any offline photos to disk
    const seenInBatch = new Set();
    const dedupedScans = [];
    for (const scan of scans) {
      const token = String(scan.qr_token || scan.member_id || '').trim();
      if (!token) continue;
      const member = db.getMemberByToken(token);
      const resolvedId = member ? member.id : (scan.member_id || token);
      const resolvedQr = member ? member.qr_token : token;
      const scanTs = scan.scanned_at || new Date().toISOString();
      const scanDateStr = db.parseRecordLocalDateStr(scanTs) || db.toLocalDateStr(new Date());
      const batchKey = `${resolvedId}::${scanDateStr}`;

      if (seenInBatch.has(batchKey)) continue;
      if (db.getTodayScanForMember(resolvedId, resolvedQr, scanDateStr)) continue;
      seenInBatch.add(batchKey);

      if (scan.visitor_photo && (scan.visitor_photo.length > 200 || scan.visitor_photo.startsWith('data:image'))) {
        try {
          const cleanB64 = String(scan.visitor_photo).replace(/^data:image\/\w+;base64,/, '');
          const fileName = `VISITOR-${resolvedId || 'OFFLINE'}-${Date.now()}-${Math.floor(Math.random() * 1000)}.jpg`;
          const filePath = path.join(QR_DIR, fileName);
          fs.writeFileSync(filePath, Buffer.from(cleanB64, 'base64'));
          scan.visitor_photo = `/qrcodes/${fileName}`;
        } catch (photoErr) {
          console.warn('[BATCH SYNC] Could not save offline visitor photo snapshot:', photoErr.message);
        }
      }
      dedupedScans.push(scan);
    }

    const saved = dedupedScans.length > 0 ? db.insertAttendanceBatch(dedupedScans) : [];
    console.log(`[BATCH SYNC] Successfully processed ${saved.length} offline check-ins from tablet`);

    // Broadcast latest batch to dashboard
    broadcast('attendance:batch', { count: saved.length, records: saved });

    res.json({
      success: true,
      processed: saved.length,
      records: saved,
    });
  } catch (err) {
    console.error('Batch scan error:', err);
    res.status(500).json({ success: false, error: err.message });
  }
});

function calculatePlanExpiry(startDate = new Date(), planName = '') {
  const clean = String(planName || '').trim().toLowerCase();
  if (clean.includes('visitor') || clean.includes('guest') || clean.includes('day')) {
    const nextDay = new Date(startDate);
    nextDay.setDate(nextDay.getDate() + 1);
    return nextDay.toISOString().split('T')[0];
  }

  let months = 1;
  if (clean.includes('silver') || clean.includes('quarter') || clean.includes('3 month')) {
    months = 3;
  } else if (clean.includes('gold') || clean.includes('half') || clean.includes('6 month')) {
    months = 6;
  } else if (clean.includes('platinum') || clean.includes('vip') || clean.includes('annual') || clean.includes('year') || clean.includes('12 month')) {
    months = 12;
  }

  const d = new Date(startDate);
  const startDay = d.getDate();
  d.setMonth(d.getMonth() + months);
  if (d.getDate() !== startDay) {
    d.setDate(0);
  }
  return d.toISOString().split('T')[0];
}

// ── 3. Member Registration: POST /api/members/register ────────────────────
app.post('/api/members/register', async (req, res) => {
  try {
    const {
      id,
      qr_token,
      name,
      phone,
      plan,
      expiry_date,
      status,
      email,
      gender,
      notes,
      due_amount,
      paid_amount,
      send_welcome,
      image_base64,
    } = req.body;

    if (!name || !name.trim()) {
      return res.status(400).json({ success: false, message: 'Member name is required' });
    }

    const isVisitorReg =
      status === 'visitor' ||
      String(plan || '').toLowerCase().includes('visitor');
    const dueAmt = isVisitorReg ? 0 : (Number(due_amount) || 0);
    const paidAmt = isVisitorReg ? 0 : (Number(paid_amount) || 0);
    const resolvedStatus = isVisitorReg
      ? 'visitor'
      : (dueAmt > 0 ? 'due' : (status || 'paid'));

    const memberId = (id && String(id).trim()) || ((isVisitorReg ? 'V' : 'M') + Date.now().toString().slice(-6));
    const qrToken = (qr_token && String(qr_token).trim()) || generateQrToken(isVisitorReg ? 'VIS' : 'GYM');

    // Generate physical PNG and DataURL
    const { url, dataUrl } = await generateAndSaveQr(qrToken);

    const newMember = {
      id: memberId,
      name: name.trim(),
      phone: (phone || '').trim(),
      email: (email || '').trim(),
      plan: plan || 'Monthly',
      expiry_date: expiry_date || calculatePlanExpiry(new Date(), plan),
      status: resolvedStatus,
      qr_token: qrToken,
      qr_path: url,
      gender: gender || 'Other',
      notes: notes || '',
      due_amount: dueAmt,
      paid_amount: paidAmt,
      created_at: new Date().toISOString(),
    };

    db.insertMember(newMember);

    if (paidAmt > 0) {
      try {
        db.insertPayment({
          member_id: newMember.id,
          member_name: newMember.name,
          amount: paidAmt,
          payment_type: 'Registration',
          payment_method: req.body.payment_method || 'Cash',
          notes: `Registration fee for ${newMember.plan}`,
          payment_date: new Date().toISOString().split('T')[0],
        });
      } catch (_) {}
    }

    console.log(`[REGISTRATION] New member: ${newMember.name} (QR: ${qrToken}, Status: ${resolvedStatus}, Udhaar: ${dueAmt})`);

    // Broadcast new member to any connected laptop or tablet
    broadcast('member:new', newMember);

    // Auto-trigger WhatsApp welcome notification with anti-ban delay queue
    let whatsappQueued = null;
    if (newMember.phone && send_welcome !== false) {
      try {
        whatsappQueued = whatsappService.sendWelcomeMessage(newMember, image_base64 || null);
      } catch (waErr) {
        console.warn('[WhatsApp] Welcome queue skipped:', waErr.message);
      }
    }

    res.status(201).json({
      success: true,
      message: 'Member registered successfully',
      member: {
        id: newMember.id,
        qr_token: newMember.qr_token,
        name: newMember.name,
        phone: newMember.phone,
        plan: newMember.plan,
        expiry_date: newMember.expiry_date,
        status: newMember.status,
        qr_url: newMember.qr_path,
        qr_data_url: dataUrl,
      },
      whatsappQueued,
    });
  } catch (err) {
    console.error('Registration error:', err);
    res.status(500).json({ success: false, error: err.message });
  }
});

// ── 4. Member Management API ──────────────────────────────────────────────
app.get('/api/members', (req, res) => {
  const members = db.getAllMembers();
  res.json({ success: true, count: members.length, members });
});

app.get('/api/members/:id', (req, res) => {
  const member = db.getMemberById(req.params.id);
  if (!member) return res.status(404).json({ success: false, message: 'Member not found' });
  res.json({ success: true, member });
});

app.get('/api/members/:id/attendance', (req, res) => {
  try {
    const member = db.getMemberById(req.params.id);
    const token = member ? member.qr_token : req.params.id;
    const records = db.getMemberAttendance(req.params.id, token);
    res.json({ success: true, count: records.length, records });
  } catch (err) {
    res.status(500).json({ success: false, error: err.message });
  }
});

app.put('/api/members/:id', (req, res) => {
  try {
    const existing = db.getMemberById(req.params.id);
    if (!existing) return res.status(404).json({ success: false, message: 'Member not found' });

    const dueAmt = req.body.due_amount !== undefined
      ? Number(req.body.due_amount) || 0
      : Number(existing.due_amount || 0);
    const paidAmt = req.body.paid_amount !== undefined
      ? (Number(req.body.paid_amount) || 0)
      : Number(existing.paid_amount || 0);

    let resolvedStatus = req.body.status ?? existing.status;
    if (resolvedStatus !== 'visitor') {
      if (dueAmt > 0) {
        resolvedStatus = 'due';
      } else if (req.body.due_amount !== undefined && dueAmt === 0 && resolvedStatus === 'due') {
        resolvedStatus = 'paid';
      }
    }

    const updated = {
      id: req.params.id,
      name: req.body.name ?? existing.name,
      phone: req.body.phone ?? existing.phone,
      email: req.body.email ?? existing.email,
      plan: req.body.plan ?? existing.plan,
      expiry_date: req.body.expiry_date ?? existing.expiry_date,
      status: resolvedStatus,
      gender: req.body.gender ?? existing.gender,
      notes: req.body.notes ?? existing.notes,
      due_amount: dueAmt,
      paid_amount: paidAmt,
      qr_token: existing.qr_token,
    };

    db.updateMember(updated);
    broadcast('member:updated', updated);

    const collectedNow = Number(req.body.receipt_amount) ||
      (paidAmt > Number(existing.paid_amount || 0) ? paidAmt - Number(existing.paid_amount || 0) : 0);
    if (collectedNow > 0) {
      try {
        db.insertPayment({
          member_id: updated.id,
          member_name: updated.name,
          amount: collectedNow,
          payment_type: req.body.receipt_amount ? 'Fee Collection' : 'Payment',
          payment_method: req.body.payment_method || 'Cash',
          notes: req.body.payment_notes || `Fee payment for ${updated.plan}`,
          payment_date: new Date().toISOString().split('T')[0],
        });
      } catch (_) {}
    }

    // If renewed or paid, send receipt if requested
    if (req.body.send_receipt && updated.phone) {
      try {
        whatsappService.sendPaymentReceipt(updated, {
          amount: req.body.receipt_amount || req.body.paid_amount || '0',
          method: req.body.payment_method || 'Cash',
        });
      } catch (e) {}
    }

    res.json({ success: true, member: updated });
  } catch (err) {
    res.status(500).json({ success: false, error: err.message });
  }
});

app.delete('/api/members/:id', (req, res) => {
  try {
    const existing = db.getMemberById(req.params.id);
    if (!existing) return res.status(404).json({ success: false, message: 'Member not found' });

    db.deleteMember(req.params.id);
    broadcast('member:deleted', { id: req.params.id, qr_token: existing.qr_token });
    res.json({ success: true, message: 'Member deleted' });
  } catch (err) {
    res.status(500).json({ success: false, error: err.message });
  }
});

// ── 5. Attendance Feed & Statistics ───────────────────────────────────────
app.get('/api/attendance/feed', (req, res) => {
  const limit = Math.min(parseInt(req.query.limit, 10) || 100, 1000);
  const dateStr = req.query.date ? String(req.query.date).trim() : null;
  const feed = db.getRecentAttendance(limit, dateStr);
  res.json({ success: true, count: feed.length, date: dateStr, feed });
});

app.get('/api/stats', (req, res) => {
  const dateStr = req.query.date ? String(req.query.date).trim() : null;
  const members = db.getAllMembers();
  const todayCheckins = db.getTodayCheckinsCount(dateStr);
  const yesterdayCheckins = db.getYesterdayCheckinsCount(dateStr);

  let active = 0;
  let due = 0;
  let expired = 0;
  let visitors = 0;
  let totalDueAmount = 0;

  const now = new Date();
  for (const m of members) {
    const isVis =
      m.status === 'visitor' ||
      String(m.qr_token || '').toUpperCase().startsWith('VIS-') ||
      String(m.plan || '').toLowerCase().includes('visitor');
    const dueAmt = Number(m.due_amount || 0);
    totalDueAmount += dueAmt;

    let isExpired = false;
    if (m.expiry_date) {
      const expParts = String(m.expiry_date).split('T')[0].split('-').map(Number);
      if (expParts.length === 3) {
        const endOfExpiryDay = new Date(expParts[0], expParts[1] - 1, expParts[2], 23, 59, 59, 999);
        isExpired = endOfExpiryDay < now;
      }
    }

    if (isVis) {
      visitors++;
      active++;
    } else if (isExpired || m.status === 'expired' || m.status === 'deactivated') {
      expired++;
    } else if (m.status === 'due' || dueAmt > 0) {
      due++;
    } else {
      active++;
    }
  }

  res.json({
    success: true,
    stats: {
      totalMembers: members.length,
      todayCheckins,
      yesterdayCheckins,
      activeMembers: active,
      dueMembers: due,
      expiredMembers: expired,
      visitorMembers: visitors,
      totalDueAmount,
      whatsappPending: db.getPendingWaCount(),
      whatsappSentToday: db.getWaSentTodayCount(),
    },
  });
});

// ── 5b. Daily Expenses & Ledger Endpoints ─────────────────────────────────
app.get('/api/expenses', (req, res) => {
  try {
    const startDate = req.query.start_date ? String(req.query.start_date).trim() : null;
    const endDate = req.query.end_date ? String(req.query.end_date).trim() : null;

    let expenses = [];
    if (startDate && endDate) {
      expenses = db.getExpensesByDateRange(startDate, endDate);
    } else if (startDate) {
      expenses = db.getExpensesByDateRange(startDate, startDate);
    } else {
      expenses = db.getAllExpenses();
    }

    const totalExpenses = expenses.reduce((sum, e) => sum + (Number(e.amount) || 0), 0);
    res.json({
      success: true,
      count: expenses.length,
      total_expenses: totalExpenses,
      expenses,
    });
  } catch (err) {
    res.status(500).json({ success: false, error: err.message });
  }
});

app.post('/api/expenses', (req, res) => {
  try {
    const { title, category, amount, payment_method, notes, expense_date } = req.body;
    if (!title || !String(title).trim()) {
      return res.status(400).json({ success: false, message: 'Expense title is required' });
    }
    const numAmount = Number(amount);
    if (isNaN(numAmount) || numAmount <= 0) {
      return res.status(400).json({ success: false, message: 'Valid positive amount is required' });
    }

    const dateStr =
      expense_date && String(expense_date).trim()
        ? String(expense_date).trim().split('T')[0]
        : db.toLocalDateStr(new Date());

    const payload = {
      title: String(title).trim(),
      category: category && String(category).trim() ? String(category).trim() : 'General',
      amount: numAmount,
      payment_method: payment_method && String(payment_method).trim() ? String(payment_method).trim() : 'Cash',
      notes: notes ? String(notes).trim() : '',
      expense_date: dateStr,
      created_at: new Date().toISOString(),
    };

    const result = db.insertExpense(payload);
    const created = {
      id: Number(result.lastInsertRowid),
      ...payload,
    };

    broadcast('expense:new', created);
    res.status(201).json({ success: true, expense: created });
  } catch (err) {
    res.status(500).json({ success: false, error: err.message });
  }
});

app.put('/api/expenses/:id', (req, res) => {
  try {
    const id = parseInt(req.params.id, 10);
    const existing = db.getExpenseById(id);
    if (!existing) {
      return res.status(404).json({ success: false, message: 'Expense not found' });
    }

    const updated = {
      id,
      title: req.body.title !== undefined ? String(req.body.title).trim() : existing.title,
      category: req.body.category !== undefined ? String(req.body.category).trim() : existing.category,
      amount: req.body.amount !== undefined ? (Number(req.body.amount) || 0) : Number(existing.amount),
      payment_method:
        req.body.payment_method !== undefined ? String(req.body.payment_method).trim() : existing.payment_method,
      notes: req.body.notes !== undefined ? String(req.body.notes).trim() : (existing.notes || ''),
      expense_date:
        req.body.expense_date !== undefined
          ? String(req.body.expense_date).trim().split('T')[0]
          : existing.expense_date,
    };

    db.updateExpense(updated);
    broadcast('expense:updated', updated);
    res.json({ success: true, expense: updated });
  } catch (err) {
    res.status(500).json({ success: false, error: err.message });
  }
});

app.delete('/api/expenses/:id', (req, res) => {
  try {
    const id = parseInt(req.params.id, 10);
    const existing = db.getExpenseById(id);
    if (!existing) {
      return res.status(404).json({ success: false, message: 'Expense not found' });
    }

    db.deleteExpense(id);
    broadcast('expense:deleted', { id });
    res.json({ success: true, message: 'Expense deleted' });
  } catch (err) {
    res.status(500).json({ success: false, error: err.message });
  }
});

// ── Ledger & Financial Report: GET /api/ledger/report ─────────────────────
app.get('/api/ledger/report', (req, res) => {
  try {
    const { start_date, end_date } = req.query;
    const report = db.getLedgerReport(start_date, end_date);
    res.json({ success: true, report });
  } catch (err) {
    res.status(500).json({ success: false, error: err.message });
  }
});

app.post('/api/payments', (req, res) => {
  try {
    const { member_id, member_name, amount, payment_type, payment_method, notes, payment_date } = req.body;
    if (!amount || Number(amount) <= 0) {
      return res.status(400).json({ success: false, message: 'Valid payment amount is required' });
    }
    const payResult = db.insertPayment({
      member_id: member_id || null,
      member_name: member_name || 'Walk-in Member',
      amount: Number(amount),
      payment_type: payment_type || 'Fee',
      payment_method: payment_method || 'Cash',
      notes: notes || '',
      payment_date: payment_date || new Date().toISOString().split('T')[0],
    });
    const createdPayment = {
      id: Number(payResult.lastInsertRowid),
      member_id,
      member_name: member_name || 'Walk-in Member',
      amount: Number(amount),
      payment_type: payment_type || 'Fee',
      payment_method: payment_method || 'Cash',
      notes: notes || '',
      payment_date: payment_date || new Date().toISOString().split('T')[0],
    };
    broadcast('payment:new', createdPayment);
    res.status(201).json({ success: true, payment: createdPayment });
  } catch (err) {
    res.status(500).json({ success: false, error: err.message });
  }
});

// ── 6. WhatsApp Anti-Ban Automation Endpoints ──────────────────────────────

// Current status of the anti-ban engine & queue
app.get('/api/whatsapp/status', (req, res) => {
  res.json({
    success: true,
    ...whatsappService.getStatus(),
  });
});

// Anti-ban settings (delays, burst batch size, cooldowns)
app.get('/api/whatsapp/settings', (req, res) => {
  res.json({
    success: true,
    settings: whatsappService.getSettings(),
  });
});

app.post('/api/whatsapp/settings', (req, res) => {
  try {
    whatsappService.updateSettings(req.body);
    res.json({
      success: true,
      message: 'Anti-ban settings updated successfully',
      settings: whatsappService.getSettings(),
    });
  } catch (err) {
    res.status(500).json({ success: false, error: err.message });
  }
});

// Active & pending WhatsApp queue
app.get('/api/whatsapp/queue', (req, res) => {
  const limit = Math.min(parseInt(req.query.limit, 10) || 50, 100);
  const queue = db.getWaQueueList(limit);
  res.json({
    success: true,
    count: queue.length,
    pendingCount: db.getPendingWaCount(),
    queue,
  });
});

// WhatsApp historical sent logs
app.get('/api/whatsapp/logs', (req, res) => {
  const limit = Math.min(parseInt(req.query.limit, 10) || 50, 100);
  const logs = db.getRecentWaLogs(limit);
  res.json({
    success: true,
    count: logs.length,
    sentToday: db.getWaSentTodayCount(),
    logs,
  });
});

// Enqueue a single message (or standalone Pass Card image) with random anti-ban delay
app.post('/api/whatsapp/send', (req, res) => {
  try {
    const { member_id, phone, text, type, image_base64, image_path } = req.body;
    if (!phone || (!text && !image_base64 && !image_path && !member_id)) {
      return res.status(400).json({ success: false, message: 'phone and either text, image, or member_id are required' });
    }

    const item = whatsappService.enqueue({
      member_id: member_id || null,
      recipient_phone: phone,
      message_text: text || '',
      message_type: type || 'custom',
      image_base64: image_base64 || null,
      image_path: image_path || null,
    });

    res.json({
      success: true,
      message: 'Message added to Anti-Ban Queue with randomized time delay',
      item,
    });
  } catch (err) {
    const isDisconnected = err.code === 'WHATSAPP_DISCONNECTED' || err.message.includes('connect');
    const isLimit = err.code === 'DAILY_LIMIT_REACHED' || err.message.includes('limit');
    const statusCode = (isDisconnected || isLimit || err.code === 'NO_PHONE') ? 400 : 500;
    res.status(statusCode).json({
      success: false,
      code: err.code || (isDisconnected ? 'WHATSAPP_DISCONNECTED' : (isLimit ? 'DAILY_LIMIT_REACHED' : 'ERROR')),
      message: err.message,
      error: err.message,
    });
  }
});

// Quick anti-ban test message to demo random delay
app.post('/api/whatsapp/send-test', (req, res) => {
  try {
    const { phone } = req.body;
    const targetPhone = String(phone || '').trim();
    if (!targetPhone) {
      return res.status(400).json({ success: false, code: 'NO_PHONE', message: 'Valid phone number is required' });
    }
    const settings = whatsappService.getSettings();

    const sampleText =
      '{Salam|Hello|Hi} there! ⚡\n' +
      'This is a verified test dispatch from *' +
      settings.gym_name +
      '* Anti-Ban Delivery Engine.\n' +
      'Random human delay was applied successfully!';

    const item = whatsappService.enqueue({
      recipient_phone: targetPhone,
      message_text: sampleText,
      message_type: 'test',
    });

    res.json({
      success: true,
      message: `Test message enqueued for ${targetPhone}. Check live timer in web console!`,
      item,
    });
  } catch (err) {
    const isDisconnected = err.code === 'WHATSAPP_DISCONNECTED' || err.message.includes('connect');
    const isLimit = err.code === 'DAILY_LIMIT_REACHED' || err.message.includes('limit');
    const statusCode = (isDisconnected || isLimit || err.code === 'NO_PHONE') ? 400 : 500;
    res.status(statusCode).json({
      success: false,
      code: err.code || (isDisconnected ? 'WHATSAPP_DISCONNECTED' : (isLimit ? 'DAILY_LIMIT_REACHED' : 'ERROR')),
      message: err.message,
      error: err.message,
    });
  }
});

// Trigger automated expiry/due alerts for members due or expired
app.post('/api/whatsapp/send-expiry-alerts', (req, res) => {
  try {
    const result = whatsappService.sendExpiryAlerts(4);
    res.json({
      success: true,
      message: `Enqueued ${result.count} expiry reminders into Anti-Ban Queue`,
      count: result.count,
      items: result.items,
    });
  } catch (err) {
    const isDisconnected = err.code === 'WHATSAPP_DISCONNECTED' || err.message.includes('connect');
    const isLimit = err.code === 'DAILY_LIMIT_REACHED' || err.message.includes('limit');
    const statusCode = (isDisconnected || isLimit || err.code === 'NO_PHONE') ? 400 : 500;
    res.status(statusCode).json({
      success: false,
      code: err.code || (isDisconnected ? 'WHATSAPP_DISCONNECTED' : (isLimit ? 'DAILY_LIMIT_REACHED' : 'ERROR')),
      message: err.message,
      error: err.message,
    });
  }
});

// Broadcast custom announcement to filtered members safely
app.post('/api/whatsapp/broadcast', (req, res) => {
  try {
    const { target, template } = req.body;
    if (!template || !template.trim()) {
      return res.status(400).json({ success: false, message: 'template text is required' });
    }

    const result = whatsappService.sendBroadcast({
      target: target || 'all',
      templateText: template,
    });

    res.json({
      success: true,
      message: `Enqueued ${result.count} broadcast messages into Anti-Ban Queue`,
      target: result.target,
      count: result.count,
    });
  } catch (err) {
    const isDisconnected = err.code === 'WHATSAPP_DISCONNECTED' || err.message.includes('connect');
    const isLimit = err.code === 'DAILY_LIMIT_REACHED' || err.message.includes('limit');
    const statusCode = (isDisconnected || isLimit || err.code === 'NO_PHONE') ? 400 : 500;
    res.status(statusCode).json({
      success: false,
      code: err.code || (isDisconnected ? 'WHATSAPP_DISCONNECTED' : (isLimit ? 'DAILY_LIMIT_REACHED' : 'ERROR')),
      message: err.message,
      error: err.message,
    });
  }
});

// Pause / Resume / Clear Queue Controls
app.post('/api/whatsapp/pause', (req, res) => {
  whatsappService.pause();
  res.json({ success: true, message: 'WhatsApp queue paused' });
});

app.post('/api/whatsapp/resume', (req, res) => {
  whatsappService.resume();
  res.json({ success: true, message: 'WhatsApp queue resumed' });
});

app.post('/api/whatsapp/clear', (req, res) => {
  whatsappService.clearPending();
  res.json({ success: true, message: 'Pending WhatsApp queue cleared' });
});

// ── 7. Real WhatsApp Web Client Endpoints ─────────────────────────────────

// Get real WhatsApp connection status, connected phone number, and QR if pending
app.get('/api/whatsapp/real/status', (req, res) => {
  res.json({
    success: true,
    ...realWhatsAppManager.getStatus(),
  });
});

// Get latest QR code (Data URL & raw string) for phone pairing
app.get('/api/whatsapp/real/qr', async (req, res) => {
  try {
    const forceReset = req.query.fresh === '1' || req.query.force === '1';
    if (forceReset) {
      await realWhatsAppManager.startFreshQrSession(true);
    } else if (
      realWhatsAppManager.status === 'disconnected' &&
      !realWhatsAppManager.isInitializing
    ) {
      await realWhatsAppManager.startFreshQrSession(false);
    }
    res.json({
      success: true,
      ...realWhatsAppManager.getStatus(),
    });
  } catch (err) {
    res.status(500).json({ success: false, error: err.message });
  }
});

// Reconnect or manually initialize Real WhatsApp socket
app.post('/api/whatsapp/real/start', async (req, res) => {
  try {
    const forceReset = Boolean(req.body && req.body.forceReset);
    const status = await realWhatsAppManager.startFreshQrSession(forceReset);
    res.json({
      success: true,
      message: 'WhatsApp Web initialization triggered',
      status,
    });
  } catch (err) {
    res.status(500).json({ success: false, error: err.message });
  }
});

// Log out active WhatsApp Web session and clear stored keys
app.post('/api/whatsapp/real/logout', async (req, res) => {
  try {
    const result = await realWhatsAppManager.logout();
    res.json(result);
  } catch (err) {
    res.status(500).json({ success: false, error: err.message });
  }
});

// Request 8-digit mobile pairing code instead of scanning QR
app.post('/api/whatsapp/real/pairing-code', async (req, res) => {
  try {
    const { phone } = req.body;
    if (!phone) {
      return res.status(400).json({ success: false, message: 'phone number is required' });
    }
    const result = await realWhatsAppManager.requestPairingCode(phone);
    res.json(result);
  } catch (err) {
    res.status(500).json({ success: false, error: err.message });
  }
});

// Direct or queued real WhatsApp message sender
app.post('/api/whatsapp/send-real', async (req, res) => {
  try {
    const { phone, text, immediate } = req.body;
    if (!phone || !text) {
      return res.status(400).json({ success: false, message: 'phone and text are required' });
    }

    if (immediate) {
      whatsappService.checkDailyRollover();
      const realStatus = realWhatsAppManager.getStatus();
      if (!realStatus.isConnected) {
        return res.status(400).json({
          success: false,
          code: 'WHATSAPP_DISCONNECTED',
          message: 'First connect the WhatsApp',
          error: 'First connect the WhatsApp',
        });
      }
      const settings = whatsappService.getSettings();
      if (db.getWaSentTodayCount() >= settings.daily_limit) {
        return res.status(400).json({
          success: false,
          code: 'DAILY_LIMIT_REACHED',
          message: 'Today message limit reached so try tomorrow',
          error: 'Today message limit reached so try tomorrow',
        });
      }
      // Direct real dispatch
      const result = await realWhatsAppManager.sendRealMessage(phone, text);
      res.json({
        success: true,
        message: `Real WhatsApp message delivered to +${phone}`,
        result,
      });
    } else {
      // Queue through anti-ban safety engine
      const item = whatsappService.enqueue({
        recipient_phone: phone,
        message_text: text,
        message_type: 'real_direct',
      });
      res.json({
        success: true,
        message: `Real WhatsApp message enqueued into Anti-Ban Queue with random time delay`,
        item,
      });
    }
  } catch (err) {
    const isDisconnected = err.code === 'WHATSAPP_DISCONNECTED' || err.message.includes('connect');
    const isLimit = err.code === 'DAILY_LIMIT_REACHED' || err.message.includes('limit');
    const statusCode = (isDisconnected || isLimit || err.code === 'NO_PHONE') ? 400 : 500;
    res.status(statusCode).json({
      success: false,
      code: err.code || (isDisconnected ? 'WHATSAPP_DISCONNECTED' : (isLimit ? 'DAILY_LIMIT_REACHED' : 'ERROR')),
      message: err.message,
      error: err.message,
    });
  }
});

// ── Startup & Server Launch ───────────────────────────────────────────────
async function start() {
  // Production mode: start with clean database (no dummy seeding)

  server.on('error', (err) => {
    appendLog(`SERVER LISTEN ERROR on port ${PORT}: ${err && err.message ? err.message : err}`);
    console.error('[FATAL] Server failed to listen:', err);
  });

  server.listen(PORT, '0.0.0.0', () => {
    const ips = getLocalIpAddresses();
    console.log('\n================================================================');
    console.log('   GYM SYSTEM LOCAL HUB & ANTI-BAN WHATSAPP ENGINE ONLINE');
    console.log(`   Port: ${PORT}`);
    console.log('----------------------------------------------------------------');
    console.log(`   Localhost Web Console:   http://localhost:${PORT}`);
    ips.forEach((ip) => {
      console.log(`   LAN / Wi-Fi Access:      http://${ip}:${PORT}`);
    });
    console.log('----------------------------------------------------------------');
    console.log('   TABLET CONNECTION CONFIG:');
    if (ips.length > 0) {
      console.log(`   -> Set Tablet Server Host IP to: http://${ips[0]}:${PORT}`);
      console.log(`   -> Auto-Connect QR & Setup:     http://${ips[0]}:${PORT}`);
    } else {
      console.log(`   -> Set Tablet Server Host IP to: http://192.168.1.50:${PORT}`);
    }
    console.log('----------------------------------------------------------------');
    console.log('   WHATSAPP ANTI-BAN ENGINE:');
    const waSettings = whatsappService.getSettings();
    console.log(`   -> Random Delay Range: ${waSettings.min_delay_sec}s - ${waSettings.max_delay_sec}s (+ jitter)`);
    console.log(`   -> Fatigue Cooldown:   ${waSettings.cooldown_sec}s break every ${waSettings.burst_batch_size} messages`);
    console.log(`   -> Daily Safety Limit: ${waSettings.daily_limit} messages`);
    console.log(`   -> Active Mode:        ${waSettings.provider_mode.toUpperCase()}`);
    console.log('================================================================\n');

    // Start background queue worker if any pending messages existed prior to restart
    whatsappService.startWorker();

    // Start Real WhatsApp multi-device connection in background
    realWhatsAppManager.init().catch((err) => {
      console.warn('[Real WhatsApp Startup Alert]:', err.message);
    });
  });
}

start().catch(console.error);

