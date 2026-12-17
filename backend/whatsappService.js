const db = require('./db');
const http = require('http');
const https = require('https');
const fs = require('fs');
const path = require('path');
const realWhatsAppManager = require('./realWhatsapp');
const { QR_DIR } = require('./qrService');

/**
 * Intelligent WhatsApp Queue & Anti-Ban Delivery Engine
 *
 * Why WhatsApp bans numbers:
 * 1. Rapid burst sending (multiple messages sent per second)
 * 2. Static uniform delays (e.g. exactly 3 seconds every time, recognized by Meta's anti-bot algorithms)
 * 3. Exact duplicate content hashes (sending 100 identical strings)
 * 4. Continuous high volume without fatigue pauses
 *
 * How this engine guarantees safety:
 * ✓ Random Jitter Delays: Computes unpredictable random intervals (e.g. 5-14s + micro-jitter)
 * ✓ Fatigue Cooldown Pauses: After every N messages (e.g. 5), takes a human-like 30-60s rest break
 * ✓ Strict Zero Concurrency: Strictly sequential processing via persistent FIFO queue
 * ✓ Spintax & Personalization: Rotates phrases {Salam|Hello|Hi} so message hashes are never identical
 * ✓ Daily Safety Ceiling: Auto-pauses if daily limit is approached
 * ✓ Real WhatsApp Web Socket: Directly dispatches real messages via linked device QR session
 * ✓ Multi-Mode Dispatch: Supports Real WhatsApp, Local Gateway, Webhook, Cloud API, or Safe Simulation
 */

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

class WhatsAppService {
  constructor() {
    this.broadcastFn = null;
    this.isProcessing = false;
    this.isPaused = false;
    this.consecutiveSent = 0;
    this.currentTask = null;
    this.status = 'idle'; // 'idle' | 'waiting' | 'cooldown' | 'sending' | 'paused'

    // Load defaults or stored settings from SQLite
    this.initSettings();
  }

  setBroadcaster(fn) {
    this.broadcastFn = fn;
    realWhatsAppManager.setBroadcaster(fn);
  }

  broadcast(event, payload) {
    if (this.broadcastFn) {
      try {
        this.broadcastFn(event, payload);
      } catch (err) {
        console.error('[WhatsApp] Broadcast error:', err.message);
      }
    }
  }

  initSettings() {
    const defaults = {
      min_delay_sec: '5',
      max_delay_sec: '14',
      burst_batch_size: '5',
      cooldown_sec: '30',
      daily_limit: '150',
      is_paused: 'false',
      provider_mode: 'real_whatsapp', // 'real_whatsapp' | 'simulation' | 'gateway'
      allow_simulation_fallback: 'false',
      gateway_url: '',
      gateway_api_key: '',
      gym_name: 'Lá Fitness',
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
      enable_joining_fee: 'true',
      joining_fee_amount: '2000',
      app_password: 'admin123',
      plans_json: JSON.stringify(DEFAULT_PLANS),
      payment_methods_json: JSON.stringify(['Cash', 'Credit Card', 'Debit Card', 'Bank Transfer', 'JazzCash', 'Easypaisa']),
    };

    const current = db.getAllSettings();
    for (const [k, v] of Object.entries(defaults)) {
      if (!current[k]) {
        db.setSetting(k, v);
      }
    }
    // Always upgrade legacy 'simulation' mode to 'real_whatsapp' and disable silent simulation fallback
    if (current.provider_mode === 'simulation' || realWhatsAppManager.hasStoredSession()) {
      db.setSetting('provider_mode', 'real_whatsapp');
    }
    if (current.allow_simulation_fallback !== 'false') {
      db.setSetting('allow_simulation_fallback', 'false');
    }
    if (!current.gym_name || current.gym_name === 'Titan Gym') {
      db.setSetting('gym_name', 'Lá Fitness');
    }
    // Upgrade legacy joining fee if at old default (5000)
    if (!current.joining_fee_amount || current.joining_fee_amount === '5000') {
      db.setSetting('joining_fee_amount', '2000');
    }
    // Upgrade legacy plans if not set or containing old dummy tiers
    const storedPlans = current.plans_json;
    if (!storedPlans || storedPlans.includes('Basic Plan')) {
      db.setSetting('plans_json', JSON.stringify(DEFAULT_PLANS));
    }
    this.isPaused = db.getSetting('is_paused', 'false') === 'true';
    this.checkDailyRollover();
  }

  /**
   * Refreshes the daily safety limit when midnight / new calendar day begins.
   */
  checkDailyRollover() {
    try {
      const todayStr = new Date().toLocaleDateString('en-CA'); // 'YYYY-MM-DD'
      const lastActiveDate = db.getSetting('last_active_date', '');
      if (lastActiveDate !== todayStr) {
        db.setSetting('last_active_date', todayStr);
        if (db.getSetting('paused_due_to_limit', 'false') === 'true') {
          db.setSetting('paused_due_to_limit', 'false');
          this.isPaused = false;
          db.setSetting('is_paused', 'false');
          console.log(`[WhatsApp] New day (${todayStr}) started. Daily message counter refreshed to 0 and queue unpaused.`);
        }
      }
    } catch (err) {
      console.warn('[WhatsApp] checkDailyRollover error:', err.message);
    }
  }

  getSettings() {
    const allStored = db.getAllSettings();
    return {
      ...allStored,
      min_delay_sec: parseInt(db.getSetting('min_delay_sec', '5'), 10),
      max_delay_sec: parseInt(db.getSetting('max_delay_sec', '14'), 10),
      burst_batch_size: parseInt(db.getSetting('burst_batch_size', '5'), 10),
      cooldown_sec: parseInt(db.getSetting('cooldown_sec', '30'), 10),
      daily_limit: parseInt(db.getSetting('daily_limit', '150'), 10),
      is_paused: this.isPaused,
      provider_mode: db.getSetting('provider_mode', 'real_whatsapp'),
      allow_simulation_fallback: db.getSetting('allow_simulation_fallback', 'true') === 'true',
      gateway_url: db.getSetting('gateway_url', ''),
      gateway_api_key: db.getSetting('gateway_api_key', ''),
      gym_name: db.getSetting('gym_name', 'Lá Fitness'),
      template_welcome: db.getSetting('template_welcome', ''),
      template_due: db.getSetting('template_due', ''),
      template_expired: db.getSetting('template_expired', ''),
      template_receipt: db.getSetting('template_receipt', ''),
      enable_welcome_msg: db.getSetting('enable_welcome_msg', 'true'),
      enable_expiry_alerts: db.getSetting('enable_expiry_alerts', 'true'),
      enable_payment_receipts: db.getSetting('enable_payment_receipts', 'true'),
      enable_joining_fee: db.getSetting('enable_joining_fee', 'true'),
      joining_fee_amount: db.getSetting('joining_fee_amount', '2000'),
      app_password: db.getSetting('app_password', 'admin123'),
      plans_json: db.getSetting('plans_json', JSON.stringify(DEFAULT_PLANS)),
      payment_methods_json: db.getSetting('payment_methods_json', JSON.stringify(['Cash', 'JazzCash', 'Easypaisa'])),
    };
  }

  updateSettings(newSettings) {
    if (!newSettings || typeof newSettings !== 'object') return;
    for (const [k, v] of Object.entries(newSettings)) {
      if (v !== undefined && v !== null) {
        db.setSetting(k, String(v));
      }
    }
    if (newSettings.is_paused !== undefined) {
      this.isPaused = String(newSettings.is_paused) === 'true';
    }
    this.broadcast('whatsapp:settings_updated', this.getSettings());
  }

  /**
   * Spintax parser:
   * Replaces {Hello|Hi|Salam} with one randomly chosen variant
   */
  parseSpintax(text) {
    if (!text) return '';
    let result = text;
    const regex = /\{([^{}]+)\}/g;
    while (regex.test(result)) {
      result = result.replace(regex, (match, choices) => {
        const options = choices.split('|');
        return options[Math.floor(Math.random() * options.length)].trim();
      });
    }
    return result;
  }

  /**
   * Cleans and formats phone numbers to international E.164 (defaults to PK +92 format)
   */
  formatPhone(raw) {
    if (!raw) return '';
    let clean = String(raw).replace(/[^0-9+]/g, '');
    if (clean.startsWith('0092')) {
      clean = '92' + clean.slice(4);
    } else if (clean.startsWith('+92')) {
      clean = '92' + clean.slice(3);
    } else if (clean.startsWith('03') && clean.length === 11) {
      clean = '92' + clean.slice(1);
    } else if (clean.startsWith('03')) {
      clean = '92' + clean.slice(1);
    } else if (clean.startsWith('3') && clean.length === 10) {
      clean = '92' + clean;
    } else if (clean.startsWith('+')) {
      clean = clean.slice(1);
    }
    return clean.replace(/[^0-9]/g, '');
  }

  /**
   * Formats template variables and spintax
   */
  renderMessage(template, data = {}) {
    let msg = template || '';
    const defaultData = {
      gym_name: this.getSettings().gym_name || 'Lá Fitness',
      name: 'Valued Member',
      plan: 'Membership',
      expiry_date: '',
      amount: '',
      days_left: '',
      date: new Date().toLocaleDateString('en-GB'),
      ...data,
    };

    for (const [key, value] of Object.entries(defaultData)) {
      const reg = new RegExp(`\\{${key}\\}`, 'gi');
      msg = msg.replace(reg, String(value || ''));
    }

    return this.parseSpintax(msg);
  }

  /**
   * Computes a randomized delay with micro-jitter (Human Mimicry)
   */
  computeRandomDelay() {
    const settings = this.getSettings();
    const minMs = Math.max(2000, settings.min_delay_sec * 1000);
    const maxMs = Math.max(minMs, settings.max_delay_sec * 1000);
    const base = Math.floor(Math.random() * (maxMs - minMs + 1)) + minMs;
    // Add micro jitter between -750ms and +750ms
    const jitter = Math.floor(Math.random() * 1500) - 750;
    return Math.max(2000, base + jitter);
  }

  /**
   * Enqueues a message (with optional Pass Card / QR Image) into the persistent SQLite queue
   */
  enqueue({
    member_id = null,
    recipient_phone,
    message_text,
    message_type = 'custom',
    image_path = null,
    image_base64 = null,
  }) {
    this.checkDailyRollover();

    const formattedPhone = this.formatPhone(recipient_phone);
    if (!formattedPhone || formattedPhone.length < 7 || formattedPhone === '923000000000') {
      const err = new Error('Member does not have a valid phone number');
      err.code = 'NO_PHONE';
      throw err;
    }

    // Check if WhatsApp is connected
    const realStatus = realWhatsAppManager.getStatus();
    if (!realStatus.isConnected) {
      const err = new Error('First connect the WhatsApp');
      err.code = 'WHATSAPP_DISCONNECTED';
      throw err;
    }

    // Check daily safety cap
    const settings = this.getSettings();
    const sentToday = db.getWaSentTodayCount();
    if (sentToday >= settings.daily_limit) {
      const err = new Error('Today message limit reached so try tomorrow');
      err.code = 'DAILY_LIMIT_REACHED';
      throw err;
    }

    let resolvedImagePath = image_path;

    // If a base64 PNG image (e.g., full captured Digital Membership Pass card) is provided, save it
    if (image_base64) {
      try {
        const cleanBase64 = String(image_base64).replace(/^data:image\/\w+;base64,/, '');
        const fileName = `PASS-${member_id || 'MEMBER'}-${Date.now()}.png`;
        const filePath = path.join(QR_DIR, fileName);
        fs.writeFileSync(filePath, Buffer.from(cleanBase64, 'base64'));
        resolvedImagePath = `/qrcodes/${fileName}`;
      } catch (imgErr) {
        console.warn('[WhatsApp] Failed to save base64 pass image:', imgErr.message);
      }
    }

    // Fallback: for welcome/receipt/pass messages, attach the member's QR image if no pass image was provided
    if (
      !resolvedImagePath &&
      member_id &&
      (message_type === 'welcome' || message_type === 'payment_receipt' || message_type === 'pass_card')
    ) {
      try {
        const m = db.getMemberById(member_id) || db.getMemberByToken(member_id);
        if (m && m.qr_path) {
          resolvedImagePath = m.qr_path;
        }
      } catch (_) {}
    }

    let rendered = message_text ? this.parseSpintax(message_text) : '';

    // If neither text nor image could be resolved, synthesize a fallback receipt/pass text from member record
    if ((!rendered || !rendered.trim()) && !resolvedImagePath) {
      const m = member_id ? (db.getMemberById(member_id) || db.getMemberByToken(member_id)) : null;
      if (m) {
        rendered = this.renderMessage(
          '*{gym_name} - Official Membership Pass*\n' +
            'Member: *{name}* (ID: *{id}*)\n' +
            'Plan: *{plan}*\n' +
            'Valid Till: *{expiry_date}*\n' +
            'Thank you for training with us!',
          {
            name: m.name,
            id: m.id,
            plan: m.plan,
            expiry_date: m.expiry_date,
          }
        );
      } else {
        throw new Error('Message text or image is required');
      }
    }

    const result = db.enqueueWaMessage({
      member_id,
      recipient_phone: formattedPhone,
      message_text: rendered,
      message_type,
      image_path: resolvedImagePath,
    });

    const queueItem = {
      id: Number(result.lastInsertRowid),
      member_id,
      recipient_phone: formattedPhone,
      message_text: rendered,
      message_type,
      image_path: resolvedImagePath,
      status: 'pending',
      created_at: new Date().toISOString(),
    };

    this.broadcast('whatsapp:queued', queueItem);

    // Trigger queue worker if not already running
    this.startWorker();

    return queueItem;
  }

  /**
   * Enqueues bulk messages safely
   */
  enqueueBulk(items = []) {
    const enqueued = [];
    for (const item of items) {
      try {
        const q = this.enqueue(item);
        enqueued.push(q);
      } catch (err) {
        console.warn(`[WhatsApp] Failed to enqueue bulk item:`, err.message);
      }
    }
    return enqueued;
  }

  /**
   * Pauses the queue
   */
  pause() {
    this.isPaused = true;
    db.setSetting('is_paused', 'true');
    this.status = 'paused';
    this.broadcast('whatsapp:paused', { is_paused: true });
    console.log('[WhatsApp Queue] Paused by user');
  }

  /**
   * Resumes the queue
   */
  resume() {
    this.isPaused = false;
    db.setSetting('is_paused', 'false');
    this.status = 'idle';
    this.broadcast('whatsapp:resumed', { is_paused: false });
    console.log('[WhatsApp Queue] Resumed');
    this.startWorker();
  }

  /**
   * Cancels all pending messages
   */
  clearPending() {
    db.clearPendingWaQueue();
    this.status = 'idle';
    this.currentTask = null;
    this.broadcast('whatsapp:cleared', { message: 'All pending messages cleared' });
    console.log('[WhatsApp Queue] Pending queue cleared');
  }

  /**
   * Starts the background queue worker
   */
  async startWorker() {
    if (this.isProcessing) return;
    this.isProcessing = true;

    try {
      while (!this.isPaused) {
        // 1. Check daily safety cap & rollover
        this.checkDailyRollover();
        const settings = this.getSettings();
        const sentToday = db.getWaSentTodayCount();
        if (sentToday >= settings.daily_limit) {
          console.warn(`[WhatsApp] Daily safety ceiling reached (${sentToday}/${settings.daily_limit}). Auto-pausing for today.`);
          db.setSetting('paused_due_to_limit', 'true');
          this.pause();
          db.clearPendingWaQueue();
          this.broadcast('whatsapp:daily_limit_reached', {
            sentToday,
            limit: settings.daily_limit,
            message: 'Today message limit reached so try tomorrow',
          });
          break;
        }

        // 2. Fetch next pending message
        const nextMsg = db.getNextPendingWaMessage();
        if (!nextMsg) {
          this.status = 'idle';
          this.currentTask = null;
          this.consecutiveSent = 0;
          break;
        }

        const isInteractiveReceipt =
          nextMsg.message_type === 'welcome' ||
          nextMsg.message_type === 'payment_receipt' ||
          nextMsg.message_type === 'pass_card' ||
          nextMsg.message_type === 'real_direct' ||
          nextMsg.message_type === 'test';

        // 3. Human Fatigue Cooldown Check (only for bulk campaigns, never for single front-desk receipts)
        if (
          !isInteractiveReceipt &&
          this.consecutiveSent > 0 &&
          this.consecutiveSent % settings.burst_batch_size === 0
        ) {
          const cooldownSec = settings.cooldown_sec;
          console.log(`[WhatsApp Anti-Ban] Batch fatigue cooldown: resting for ${cooldownSec}s after ${this.consecutiveSent} messages...`);
          this.status = 'cooldown';
          this.broadcast('whatsapp:cooldown', {
            consecutiveSent: this.consecutiveSent,
            cooldownSeconds: cooldownSec,
            resumingAt: new Date(Date.now() + cooldownSec * 1000).toISOString(),
          });
          await new Promise((r) => setTimeout(r, cooldownSec * 1000));
        }

        if (this.isPaused) break;

        // 4. Compute delay: fast 1.0s for front-desk receipts/passes, randomized anti-ban delay for bulk reminders
        const delayMs = isInteractiveReceipt ? 1000 : this.computeRandomDelay();
        const delaySec = Number((delayMs / 1000).toFixed(1));

        this.status = 'waiting';
        this.currentTask = {
          id: nextMsg.id,
          memberId: nextMsg.member_id,
          phone: nextMsg.recipient_phone,
          type: nextMsg.message_type,
          delaySec,
          scheduledSendTime: new Date(Date.now() + delayMs).toISOString(),
        };

        console.log(`[WhatsApp Anti-Ban] Waiting random human delay ${delaySec}s before sending to +${nextMsg.recipient_phone}...`);
        this.broadcast('whatsapp:waiting', {
          queueId: nextMsg.id,
          memberId: nextMsg.member_id,
          recipient: nextMsg.recipient_phone,
          delaySeconds: delaySec,
          targetSendTime: this.currentTask.scheduledSendTime,
        });

        // Human wait interval
        await new Promise((r) => setTimeout(r, delayMs));

        if (this.isPaused) break;

        // 5. Send message via active provider
        this.status = 'sending';
        let sendSuccess = false;
        let sendError = null;

        try {
          await this.dispatchMessage(
            nextMsg.recipient_phone,
            nextMsg.message_text,
            settings,
            nextMsg.image_path
          );
          sendSuccess = true;
          this.consecutiveSent++;
        } catch (err) {
          sendSuccess = false;
          sendError = err.message || 'Dispatch failed';
          console.error(`[WhatsApp] Failed to send to +${nextMsg.recipient_phone}:`, sendError);

          const isNetOrDisconnect =
            sendError.includes('First connect the WhatsApp') ||
            sendError.includes('NOT connected') ||
            sendError.includes('reconnecting') ||
            sendError.includes('ENOTFOUND') ||
            sendError.includes('ECONNRESET') ||
            sendError.includes('ETIMEDOUT') ||
            sendError.includes('EHOSTUNREACH') ||
            sendError.includes('socket closed') ||
            sendError.includes('Network') ||
            sendError.includes('disconnected');

          if (isNetOrDisconnect) {
            console.warn('[WhatsApp] Network or WhatsApp disconnected during dispatch. Halting queue.');
            this.status = 'disconnected';
            this.broadcast('whatsapp:disconnected', {
              message: 'First connect the WhatsApp',
              error: sendError,
            });
            break;
          }
        }

        // 6. Update SQLite Queue and Logs
        const isTransientDisconnect =
          !sendSuccess &&
          sendError &&
          (sendError.includes('reconnecting') || sendError.includes('NOT connected')) &&
          (nextMsg.attempts || 0) < 4;

        if (isTransientDisconnect) {
          db.updateWaQueueStatus(nextMsg.id, 'pending', delaySec, sendError);
          console.log(`[WhatsApp] Message #${nextMsg.id} kept in PENDING queue while socket reconnects (attempt ${(nextMsg.attempts || 0) + 1}/4)...`);
          await new Promise((r) => setTimeout(r, 5000));
          continue;
        }

        const finalStatus = sendSuccess ? 'sent' : 'failed';
        db.updateWaQueueStatus(nextMsg.id, finalStatus, delaySec, sendError);

        db.insertWaLog({
          queue_id: nextMsg.id,
          member_id: nextMsg.member_id,
          recipient_phone: nextMsg.recipient_phone,
          message_text: nextMsg.message_text,
          message_type: nextMsg.message_type,
          status: finalStatus,
          delay_used_sec: delaySec,
          error: sendError,
        });

        console.log(`[WhatsApp] Message #${nextMsg.id} to +${nextMsg.recipient_phone} marked as ${finalStatus.toUpperCase()}`);

        this.broadcast('whatsapp:completed', {
          id: nextMsg.id,
          memberId: nextMsg.member_id,
          recipient: nextMsg.recipient_phone,
          status: finalStatus,
          delayUsed: delaySec,
          error: sendError,
          sentToday: db.getWaSentTodayCount(),
          pendingCount: db.getPendingWaCount(),
        });
      }
    } catch (err) {
      console.error('[WhatsApp Worker Fatal]:', err);
    } finally {
      this.isProcessing = false;
      this.currentTask = null;
      if (!this.isPaused) {
        this.status = 'idle';
      }
    }
  }

  /**
   * Dispatches the actual message (or Image + Caption) over the wire
   */
  async dispatchMessage(phone, text, settings, imagePath = null) {
    const mode = settings.provider_mode || 'real_whatsapp';
    const hasSession = realWhatsAppManager.hasStoredSession();

    if (mode === 'real_whatsapp' || hasSession || realWhatsAppManager.getStatus().isConnected) {
      let realStatus = realWhatsAppManager.getStatus();
      if (!realStatus.isConnected && hasSession) {
        console.log(`[WhatsApp] Waiting for Real WhatsApp socket to finish reconnecting before sending to +${phone}...`);
        await realWhatsAppManager.waitForConnection(25000);
        realStatus = realWhatsAppManager.getStatus();
      }

      if (realStatus.isConnected) {
        return await realWhatsAppManager.sendRealMessage(phone, text, { imagePath });
      }

      throw new Error('First connect the WhatsApp');
    }

    if (mode === 'gateway' && settings.gateway_url) {
      return this.sendViaHttpGateway(settings.gateway_url, settings.gateway_api_key, phone, text);
    }

    if (mode === 'simulation' || !settings.gateway_url) {
      // High-Fidelity Safe Simulation Mode
      // Simulates typing delay and successful network round-trip without burning numbers during test
      await new Promise((r) => setTimeout(r, 600));
      return {
        status: 'simulated_success',
        phone,
        timestamp: new Date().toISOString(),
      };
    }

    throw new Error(`Unsupported WhatsApp provider mode: ${mode}`);
  }

  /**
   * HTTP Gateway Dispatcher (e.g. Baileys server, UltraMsg, Twilio, or local Webhook)
   */
  sendViaHttpGateway(url, apiKey, phone, text) {
    return new Promise((resolve, reject) => {
      const payload = JSON.stringify({ to: phone, message: text });
      const parsedUrl = new URL(url);
      const isHttps = parsedUrl.protocol === 'https:';
      const client = isHttps ? https : http;

      const req = client.request(
        parsedUrl,
        {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            'Content-Length': Buffer.byteLength(payload),
            ...(apiKey ? { Authorization: `Bearer ${apiKey}` } : {}),
          },
          timeout: 10000,
        },
        (res) => {
          let body = '';
          res.on('data', (chunk) => (body += chunk));
          res.on('end', () => {
            if (res.statusCode >= 200 && res.statusCode < 300) {
              resolve({ statusCode: res.statusCode, body });
            } else {
              reject(new Error(`Gateway error HTTP ${res.statusCode}: ${body.slice(0, 100)}`));
            }
          });
        }
      );

      req.on('error', reject);
      req.on('timeout', () => {
        req.destroy();
        reject(new Error('Gateway request timed out'));
      });

      req.write(payload);
      req.end();
    });
  }

  /**
   * Generate instant wa.me click-to-chat link
   */
  generateWaMeLink(phone, text) {
    const clean = this.formatPhone(phone);
    const encoded = encodeURIComponent(text);
    return `https://wa.me/${clean}?text=${encoded}`;
  }

  // ── Automated Triggers ──────────────────────────────────────────────────

  /**
   * Trigger Welcome Message on Member Registration (with QR Pass Image attached)
   */
  sendWelcomeMessage(member, imageBase64 = null) {
    if (!member.phone) return null;
    const settings = this.getSettings();
    const template =
      (settings.template_welcome && settings.template_welcome.trim()) ||
      '{Salam|Hello|Hi|Welcome} {name}! 👋\n' +
        'Thank you for joining *{gym_name}*! Your *{plan}* membership pass is active and valid until *{expiry_date}*.\n' +
        'Your Member ID is *{id}*.\n' +
        'Scan the attached Digital Membership Pass QR code at the front desk kiosk for entry! 💪';

    const rendered = this.renderMessage(template, {
      name: member.name,
      plan: member.plan,
      expiry_date: member.expiry_date,
      id: member.id,
    });

    return this.enqueue({
      member_id: member.id,
      recipient_phone: member.phone,
      message_text: rendered,
      message_type: 'welcome',
      image_path: member.qr_path || null,
      image_base64: imageBase64,
    });
  }

  /**
   * Trigger Expiry Reminders for Due / Overdue Members
   */
  sendExpiryAlerts(daysThreshold = 4) {
    this.checkDailyRollover();

    const realStatus = realWhatsAppManager.getStatus();
    if (!realStatus.isConnected) {
      const err = new Error('First connect the WhatsApp');
      err.code = 'WHATSAPP_DISCONNECTED';
      throw err;
    }

    const settings = this.getSettings();
    const sentToday = db.getWaSentTodayCount();
    if (sentToday >= settings.daily_limit) {
      const err = new Error('Today message limit reached so try tomorrow');
      err.code = 'DAILY_LIMIT_REACHED';
      throw err;
    }

    db.autoDeactivateExpiredMembers();
    const dueMembers = db.getDueOrExpiredMembers();
    const queuedList = [];

    const templateDue =
      (settings.template_due && settings.template_due.trim()) ||
      '{Salam|Hello|Dear} {name}! ⚠️\n' +
        'This is a friendly reminder from *{gym_name}*.\n' +
        'Your *{plan}* membership is due for renewal on *{expiry_date}*.\n' +
        '{Please renew at the reception to keep your access uninterrupted|Kindly visit reception to settle dues|Please reach out to front desk to renew your pass}.\n' +
        'Stay strong! 🏋️';

    const templateExpired =
      (settings.template_expired && settings.template_expired.trim()) ||
      '{Salam|Hello|Dear} {name}!\n' +
        'Your *{plan}* membership at *{gym_name}* has *expired* as of *{expiry_date}*.\n' +
        '{Renew today to continue your fitness routine|Visit reception to reactivate your membership pass}.\n' +
        'We hope to see you back on the gym floor soon! 💪';

    for (const member of dueMembers) {
      if (!member.phone) continue;
      const cleanPhone = this.formatPhone(member.phone);
      if (!cleanPhone || cleanPhone.length < 7 || cleanPhone === '923000000000') {
        continue;
      }
      if (!db.isMemberEligibleForReminder(member)) continue;

      const isExpired = new Date(member.expiry_date) < new Date();
      const template = isExpired ? templateExpired : templateDue;
      const text = this.renderMessage(template, {
        name: member.name,
        plan: member.plan,
        expiry_date: member.expiry_date,
        id: member.id,
      });

      try {
        const item = this.enqueue({
          member_id: member.id,
          recipient_phone: member.phone,
          message_text: text,
          message_type: 'expiry_alert',
        });
        queuedList.push(item);
      } catch (err) {
        console.warn(`[WhatsApp] Skip member ${member.name}: ${err.message}`);
      }
    }

    return {
      count: queuedList.length,
      items: queuedList,
    };
  }

  /**
   * Trigger Payment / Renewal Receipt
   */
  sendPaymentReceipt(member, paymentData = {}) {
    if (!member.phone) return null;
    const settings = this.getSettings();
    const template =
      (settings.template_receipt && settings.template_receipt.trim()) ||
      '{Salam|Hello} {name}! 🧾\n' +
        'Payment confirmed at *{gym_name}*.\n' +
        'Plan: *{plan}*\n' +
        'Amount Paid: *Rs. {amount}*\n' +
        'Method: *{method}*\n' +
        'New Expiry Date: *{expiry_date}*\n' +
        'Thank you for your business! 🔥';

    const text = this.renderMessage(template, {
      name: member.name,
      plan: member.plan,
      amount: paymentData.amount || '0',
      method: paymentData.method || 'Cash',
      expiry_date: member.expiry_date,
      id: member.id,
    });

    return this.enqueue({
      member_id: member.id,
      recipient_phone: member.phone,
      message_text: text,
      message_type: 'payment_receipt',
      image_base64: paymentData.image_base64 || null,
    });
  }

  /**
   * Broadcast Custom Announcement with Spintax & Dynamic Placeholders
   */
  sendBroadcast({ target = 'all', templateText }) {
    this.checkDailyRollover();

    const realStatus = realWhatsAppManager.getStatus();
    if (!realStatus.isConnected) {
      const err = new Error('First connect the WhatsApp');
      err.code = 'WHATSAPP_DISCONNECTED';
      throw err;
    }

    const settings = this.getSettings();
    const sentToday = db.getWaSentTodayCount();
    if (sentToday >= settings.daily_limit) {
      const err = new Error('Today message limit reached so try tomorrow');
      err.code = 'DAILY_LIMIT_REACHED';
      throw err;
    }

    let members = db.getAllMembers();
    if (target === 'due') {
      members = members.filter((m) => m.status === 'due');
    } else if (target === 'expired') {
      members = members.filter((m) => m.status === 'expired');
    } else if (target === 'active') {
      members = members.filter((m) => m.status === 'paid');
    }

    const enqueued = [];
    for (const m of members) {
      if (!m.phone) continue;
      const msg = this.renderMessage(templateText, {
        name: m.name,
        plan: m.plan,
        expiry_date: m.expiry_date,
        id: m.id,
      });

      try {
        const q = this.enqueue({
          member_id: m.id,
          recipient_phone: m.phone,
          message_text: msg,
          message_type: 'broadcast',
        });
        enqueued.push(q);
      } catch (e) {}
    }

    return {
      target,
      count: enqueued.length,
      items: enqueued,
    };
  }

  /**
   * Get Live Engine Status
   */
  getStatus() {
    return {
      status: this.status,
      isPaused: this.isPaused,
      isProcessing: this.isProcessing,
      consecutiveSent: this.consecutiveSent,
      currentTask: this.currentTask,
      pendingCount: db.getPendingWaCount(),
      sentTodayCount: db.getWaSentTodayCount(),
      recentQueue: db.getWaQueueList(40),
      settings: this.getSettings(),
      realWhatsApp: realWhatsAppManager.getStatus(),
    };
  }
}

// Singleton instance
const whatsappService = new WhatsAppService();

module.exports = whatsappService;
