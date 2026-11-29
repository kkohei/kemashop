import express from 'express';
import rateLimit from 'express-rate-limit';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { config } from './config.js';
import { store } from './db.js';
import { sendToDevices } from './push.js';
import { safeEqual, redactKey, redactKeys } from './util.js';
import { verifyWebhook } from './webhook.js';
import {
  createNewsSource, DEFAULT_NEWS_FILE, readRawItems, writeItemsAtomic, buildItem, newId, validateItem, NEWS_IMAGE_PREFIX,
} from './news.js';
import crypto from 'node:crypto';
// bcart.js(受注API取得)は再入荷ポーリング等の将来拡張用。ここでは未使用。

export const app = express();
app.set('trust proxy', config.trustProxy);
app.disable('x-powered-by');

// HMAC検証のため生ボディを保持しつつ JSON もパースする
app.use(
  express.json({
    limit: '1mb',
    verify: (req, _res, buf) => {
      req.rawBody = buf.toString('utf8');
    },
  })
);

// async ハンドラの例外を Express のエラーハンドラ(500)へ流す
const wrap = (fn) => (req, res, next) => Promise.resolve(fn(req, res, next)).catch(next);

// ---- レート制限 ----
const limiter = (windowMs, limit, extra = {}) =>
  rateLimit({
    windowMs,
    limit,
    standardHeaders: true,
    legacyHeaders: false,
    message: { ok: false, error: 'too many requests' },
    // 万一 X-Forwarded-For が無い/設定不一致でも落ちないように検証警告を無効化
    validate: { xForwardedForHeader: false, trustProxy: false },
    ...extra,
  });
const MIN = 60 * 1000;
const limitDevices = limiter(MIN, 30);
const limitDeletion = limiter(MIN, 10);
const limitWebhook = limiter(MIN, 120); // Bカートの実トラフィックに余裕を持たせる
const limitAdminGeneral = limiter(MIN, 60);
const limitAdminStrict = limiter(MIN, 10);
// 認証失敗(401/503)だけを数える。成功リクエストは対象外 → ブルートフォース対策
// (400/404/413/415 など入力ミスは数えない: お知らせの入力ミスで管理画面から締め出されないように)
const limitAuthFail = limiter(15 * MIN, 10, {
  skipSuccessfulRequests: true,
  requestWasSuccessful: (_req, res) => res.statusCode !== 401 && res.statusCode !== 503,
});
const limitPushTest = limiter(MIN, 10);
const limitNews = limiter(MIN, 120);
const limitAdminNews = limiter(MIN, 90);
const limitAdminUpload = limiter(MIN, 20);

// ---- ヘルスチェック ----
app.get('/healthz', (_req, res) => res.json({ ok: true }));

// ---- 静的ファイル配信(告知記事の画像など) ----
const publicDir = fileURLToPath(new URL('../public', import.meta.url));
const newsImageDir = config.newsImageDir ? path.resolve(config.newsImageDir) : path.join(publicDir, 'news');
// アップロード画像はファイル名が毎回変わる(内容が同じ名前で入れ替わらない)ので長めにキャッシュしてよい
app.use('/assets/news', express.static(newsImageDir, { maxAge: '7d' }));
app.use('/assets', express.static(publicDir, { maxAge: '7d' }));

// ---- お知らせ(公開・読み取り専用) ----
// data/news.json(NEWS_FILE で変更可)を検証して配信する。ファイルを書き換えれば再起動なしで反映。
// ETag 付き: アプリは If-None-Match を送り、変更が無ければ 304(本文なし)で済む。
const newsSource = createNewsSource(config.newsFile || DEFAULT_NEWS_FILE);
export const NEWS_ID_RE = /^[A-Za-z0-9_-]{1,64}$/;

app.get('/news', limitNews, (req, res) => {
  const { body, etag } = newsSource.get();
  res.set({
    ETag: etag,
    'Cache-Control': 'public, max-age=60, stale-while-revalidate=300',
    'Access-Control-Allow-Origin': '*',
  });
  const inm = req.get('If-None-Match');
  if (inm && inm.split(/\s*,\s*/).some((t) => t.replace(/^W\//, '') === etag)) {
    return res.status(304).end();
  }
  res.type('application/json; charset=utf-8').send(body);
});

// ---- アプリ認証(段階移行) ----
// 新: X-App-Token == APP_REGISTER_SECRET なら認証済み。
// 旧(配布済みアプリはトークンを送らない): ALLOW_LEGACY_DEVICE_REGISTER=true の間は許可し、毎回警告ログ。
function appAuth(req, res, next) {
  const token = req.get('X-App-Token');
  if (token && config.devices.registerSecret && safeEqual(token, config.devices.registerSecret)) {
    req.appAuthed = true;
    return next();
  }
  if (config.devices.allowLegacy) {
    console.warn(
      `[devices] レガシー認証で受付(${token ? 'X-App-Token 不一致' : 'X-App-Token なし'}) ${req.method} ${req.path} ip=${req.ip}`
    );
    return next();
  }
  return res.status(401).json({ ok: false, error: 'unauthorized' });
}

const isStr = (v, max) => typeof v === 'string' && v.length > 0 && v.length <= max;
// APNs の :path やログに混入しないよう、空白・制御文字・スラッシュを拒否(FCMトークンは英数記号で / を含まない)
const isToken = (v) => isStr(v, 512) && !/[/\s\x00-\x1f]/.test(v);

// ---- デバイス登録 ----
// アプリがログイン成功時に呼ぶ: { memberId, deviceToken, platform }
app.post('/devices/register', limitDevices, appAuth, (req, res) => {
  const { memberId, deviceToken, platform } = req.body || {};
  const mid = typeof memberId === 'number' ? String(memberId) : memberId;
  if (!isStr(mid, 255) || !isToken(deviceToken)) {
    return res.status(400).json({ ok: false, error: 'memberId と deviceToken は必須です' });
  }
  store.registerDevice({
    memberId: mid,
    deviceToken,
    platform: platform === 'android' ? 'android' : 'ios',
  });
  res.json({ ok: true });
});

// ---- デバイス登録解除(ログアウト/退会時にアプリが呼ぶ想定) ----
app.post('/devices/unregister', limitDevices, appAuth, (req, res) => {
  const { deviceToken, memberId } = req.body || {};
  const mid = typeof memberId === 'number' ? String(memberId) : memberId;
  if (!isToken(deviceToken) || (mid != null && mid !== '' && !isStr(mid, 255))) {
    return res.status(400).json({ ok: false, error: 'deviceToken は必須です' });
  }
  const removed = store.unregisterDevice({ deviceToken, memberId: mid });
  res.json({ ok: true, removed });
});

// ---- 管理画面(一斉配信) ----
const adminHtml = fs.readFileSync(new URL('./admin.html', import.meta.url), 'utf8');

function requireAdmin(req, res, next) {
  if (!config.adminSecret) {
    return res.status(503).json({ ok: false, error: 'ADMIN_SECRET が未設定です(.env を確認)' });
  }
  if (!safeEqual(req.get('X-Admin-Token') || '', config.adminSecret)) {
    return res.status(401).json({ ok: false, error: 'unauthorized' });
  }
  next();
}

app.get('/admin', limitAdminGeneral, (_req, res) => res.type('html').send(adminHtml));

app.get('/admin/stats', limitAdminStrict, limitAuthFail, requireAdmin, (_req, res) => {
  res.json({
    ok: true,
    devices: store.deviceCount(),
    pendingDeletions: store.pendingDeletionCount(),
    broadcasts: store.listBroadcasts(),
    deletionRequests: store.listDeletionRequests(),
  });
});

// 退会申請を「対応済み」にする(Bカート管理画面で会員削除を終えた後に押す)
app.post('/admin/deletion-handled', limitAdminStrict, limitAuthFail, requireAdmin, (req, res) => {
  const { id } = req.body || {};
  if (!id) return res.status(400).json({ ok: false, error: 'id は必須です' });
  store.markDeletionHandled(id);
  res.json({ ok: true });
});

// プッシュ送信関数(テストで差し替えて「実際には送らない」ことを保証する)
let pushSender = sendToDevices;
export function setPushSender(fn) {
  pushSender = fn || sendToDevices;
}

/** 全端末への一斉配信(管理画面の一斉配信とお知らせの「同時に通知」で共用) */
async function broadcastToAll({ title, body, newsId }) {
  const devices = store.allDevices();
  if (devices.length === 0) {
    return { ok: true, sent: 0, failed: 0, removed: 0 };
  }
  const { results, invalid } = await pushSender(devices, { title, body, data: { url: '/', ...(newsId ? { newsId } : {}) } });
  invalid.forEach((t) => store.removeToken(t));
  const sent = results.filter((r) => r.ok).length;
  store.addBroadcast({ title, body, sentCount: sent });
  console.log(`[broadcast] "${title}" 送信=${sent} 失敗=${results.length - sent} 無効削除=${invalid.length}`);
  return { ok: true, sent, failed: results.length - sent, removed: invalid.length };
}

// 全端末への一斉配信
app.post(
  '/admin/broadcast',
  limitAdminStrict,
  limitAuthFail,
  requireAdmin,
  wrap(async (req, res) => {
    const { title, body, newsId } = req.body || {};
    if (!title || !body) {
      return res.status(400).json({ ok: false, error: 'title と body は必須です' });
    }
    if (newsId != null && newsId !== '' && (typeof newsId !== 'string' || !NEWS_ID_RE.test(newsId))) {
      return res.status(400).json({ ok: false, error: 'newsId が不正です' });
    }
    res.json(await broadcastToAll({ title, body, newsId }));
  })
);

// ---- 管理画面: お知らせの作成・編集・削除・画像アップロード ----
// 認証は他の管理APIと同じ X-Admin-Token(カスタムヘッダー)。カスタムヘッダーは別サイトのフォーム/
// <img> 等からは付けられず、CORS も許可していない(/admin/* には Access-Control-* を返さない)ので、
// CSRF にも安全。/news(公開GET)だけが読み取り専用で CORS を許可している。
const adminNewsGuard = [limitAdminNews, limitAuthFail, requireAdmin];
const NEWS_IMAGE_MAX = 5 * 1024 * 1024;
const IMAGE_TYPES = { 'image/jpeg': 'jpg', 'image/png': 'png', 'image/webp': 'webp' };

/** ファイル先頭のバイトで実際の形式を判定(Content-Type の自己申告は信用しない) */
export function sniffImage(buf) {
  if (!Buffer.isBuffer(buf) || buf.length < 12) return null;
  if (buf[0] === 0xff && buf[1] === 0xd8 && buf[2] === 0xff) return 'jpg';
  if (buf.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))) return 'png';
  if (buf.subarray(0, 4).toString('latin1') === 'RIFF' && buf.subarray(8, 12).toString('latin1') === 'WEBP') return 'webp';
  return null;
}

function loadNewsForWrite(res) {
  const r = readRawItems(newsSource.file);
  if (r.broken) {
    res.status(409).json({ ok: false, error: `news.json が壊れているため保存できません(${r.broken})。バックアップ news.json.bak を確認してください` });
    return null;
  }
  return r.items;
}

const todayJst = () => new Date(Date.now() + 9 * 3600 * 1000).toISOString().slice(0, 10);

/** 他の項目から参照されなくなった、管理画面アップロード画像を消す */
function cleanupImage(url, items) {
  if (typeof url !== 'string' || !url.startsWith(NEWS_IMAGE_PREFIX)) return;
  const name = path.basename(url);
  if (name !== url.slice(NEWS_IMAGE_PREFIX.length) || !/^[A-Za-z0-9._-]+$/.test(name)) return;
  if (items.some((i) => i && i.imageUrl === url)) return;
  try {
    fs.unlinkSync(path.join(newsImageDir, name));
  } catch {}
}

function pushTextFor(item) {
  const oneLine = String(item.body || '').replace(/\s+/g, ' ').trim();
  return { title: item.title.slice(0, 50), body: (oneLine || item.category).slice(0, 100), newsId: item.id };
}

async function maybePush(wantPush, item) {
  if (wantPush !== true) return undefined;
  try {
    const r = await broadcastToAll(pushTextFor(item));
    return { ok: true, sent: r.sent, failed: r.failed };
  } catch (err) {
    console.error('[news] プッシュ送信に失敗(お知らせは保存済み):', err.message);
    return { ok: false, error: 'push-failed' };
  }
}

// 一覧(新しい順。不正な項目にも errors を付けて返す)
app.get('/admin/news', ...adminNewsGuard, (_req, res) => {
  const r = readRawItems(newsSource.file);
  if (r.broken) return res.json({ ok: true, broken: r.broken, items: [], today: todayJst() });
  const items = r.items
    .map((it, i) => ({ it, i }))
    .sort((a, b) => {
      const da = String(a.it?.date || ''), db = String(b.it?.date || '');
      return da === db ? a.i - b.i : da < db ? 1 : -1;
    })
    .map(({ it }) => ({ ...it, errors: validateItem(it) }));
  res.json({ ok: true, items, today: todayJst() });
});

app.post(
  '/admin/news',
  ...adminNewsGuard,
  wrap(async (req, res) => {
    const items = loadNewsForWrite(res);
    if (!items) return;
    const input = req.body || {};
    const date = typeof input.date === 'string' && input.date ? input.date : todayJst();
    const id = newId(date, new Set(items.map((i) => i && i.id)));
    const built = buildItem({ ...input, date }, id);
    if (built.errors) return res.status(400).json({ ok: false, error: built.errors.join(' / ') });
    writeItemsAtomic(newsSource.file, [built.item, ...items]);
    newsSource.invalidate();
    console.log(`[news] 作成 ${id}`);
    res.json({ ok: true, item: built.item, push: await maybePush(input.push, built.item) });
  })
);

app.put(
  '/admin/news/:id',
  ...adminNewsGuard,
  wrap(async (req, res) => {
    if (!NEWS_ID_RE.test(req.params.id)) return res.status(400).json({ ok: false, error: 'id が不正です' });
    const items = loadNewsForWrite(res);
    if (!items) return;
    const idx = items.findIndex((i) => i && i.id === req.params.id);
    if (idx < 0) return res.status(404).json({ ok: false, error: 'お知らせが見つかりません' });
    const built = buildItem(req.body || {}, req.params.id);
    if (built.errors) return res.status(400).json({ ok: false, error: built.errors.join(' / ') });
    const old = items[idx];
    const next = items.slice();
    next[idx] = built.item;
    writeItemsAtomic(newsSource.file, next);
    newsSource.invalidate();
    if (old?.imageUrl !== built.item.imageUrl) cleanupImage(old?.imageUrl, next);
    console.log(`[news] 更新 ${req.params.id}`);
    res.json({ ok: true, item: built.item, push: await maybePush((req.body || {}).push, built.item) });
  })
);

app.delete('/admin/news/:id', ...adminNewsGuard, (req, res) => {
  if (!NEWS_ID_RE.test(req.params.id)) return res.status(400).json({ ok: false, error: 'id が不正です' });
  const items = loadNewsForWrite(res);
  if (!items) return;
  const idx = items.findIndex((i) => i && i.id === req.params.id);
  if (idx < 0) return res.status(404).json({ ok: false, error: 'お知らせが見つかりません' });
  const removed = items[idx];
  const next = items.filter((_, i) => i !== idx);
  writeItemsAtomic(newsSource.file, next);
  newsSource.invalidate();
  cleanupImage(removed?.imageUrl, next);
  console.log(`[news] 削除 ${req.params.id}`);
  res.json({ ok: true });
});

// 画像アップロード(生バイナリ。Content-Type: image/jpeg|png|webp、5MBまで)。
// 保存名はサーバーが決める(元のファイル名は使わない)。
app.post(
  '/admin/news/image',
  limitAdminUpload,
  limitAuthFail,
  requireAdmin,
  express.raw({ type: Object.keys(IMAGE_TYPES), limit: NEWS_IMAGE_MAX }),
  (req, res) => {
    const declared = IMAGE_TYPES[(req.get('Content-Type') || '').split(';')[0].trim().toLowerCase()];
    if (!declared || !Buffer.isBuffer(req.body) || req.body.length === 0) {
      return res.status(415).json({ ok: false, error: '画像は JPEG / PNG / WebP のみアップロードできます' });
    }
    const real = sniffImage(req.body);
    if (!real || real !== declared) {
      return res.status(415).json({ ok: false, error: '画像ファイルとして読めませんでした(JPEG / PNG / WebP のみ)' });
    }
    fs.mkdirSync(newsImageDir, { recursive: true });
    const name = `news-${Date.now().toString(36)}-${crypto.randomBytes(4).toString('hex')}.${real}`;
    fs.writeFileSync(path.join(newsImageDir, name), req.body, { mode: 0o644 });
    res.json({ ok: true, imageUrl: `${NEWS_IMAGE_PREFIX}${name}` });
  }
);

// ---- 退会(アカウント削除)申請 ----
// アプリの「退会申請」ボタンから呼ばれる。管理者が管理画面で実際に削除する運用。
app.post('/account/deletion-request', limitDeletion, (req, res) => {
  const { memberId, deviceToken } = req.body || {};
  store.addDeletionRequest({ memberId, deviceToken });
  console.log('[deletion] 退会申請 member=', memberId ? redactKey(memberId) : '(不明)');
  res.json({ ok: true });
});

// ---- 手動テスト送信(管理者のみ) ----
app.post(
  '/push/test',
  limitPushTest,
  limitAuthFail,
  requireAdmin,
  wrap(async (req, res) => {
    const { memberId, title = 'テスト通知', body = 'これはテストです', newsId } = req.body || {};
    if (!memberId) return res.status(400).json({ ok: false, error: 'memberId は必須です' });
    if (newsId != null && newsId !== '' && (typeof newsId !== 'string' || !NEWS_ID_RE.test(newsId))) {
      return res.status(400).json({ ok: false, error: 'newsId が不正です' });
    }
    const devices = store.devicesForMember(memberId);
    if (devices.length === 0) {
      return res.status(404).json({ ok: false, error: 'この会員の端末が登録されていません' });
    }
    const { results, invalid } = await sendToDevices(devices, { title, body, ...(newsId ? { data: { newsId } } : {}) });
    invalid.forEach((t) => store.removeToken(t));
    res.json({ ok: true, sent: devices.length, results, removed: invalid.length });
  })
);

// ---- Webhook ----
// フェーズ0調査用: 検証を通過した(または非strictの)受信内容をファイルに追記。
// 顧客情報を含むため、サイズ上限を超えたら .1 にローテーションして古い分は破棄する。
function captureWebhook(req) {
  if (!config.webhook.capture) return;
  try {
    const dir = path.resolve('data');
    fs.mkdirSync(dir, { recursive: true });
    const file = path.join(dir, 'webhook-capture.log');
    try {
      if (fs.statSync(file).size >= config.webhook.captureMaxBytes) fs.renameSync(file, `${file}.1`);
    } catch {}
    const record = {
      at: new Date().toISOString(),
      signature: req.get('Bcart-Signature') || null,
      body: req.body,
    };
    fs.writeFileSync(file, JSON.stringify(record) + '\n', { flag: 'a', mode: 0o600 });
  } catch (err) {
    console.error('[capture] 失敗', err.message);
  }
}

const inflight = new Set(); // 同一イベントの並行処理を防ぐ

// 順序: 検証 → 重複チェック → 処理 → 成功したら処理済み記録 → 応答
//   401 検証NG(strict) / 200 成功or重複 / 500 処理失敗(未記録なので再送で再処理される)
app.post(
  '/webhook/bcart',
  limitWebhook,
  wrap(async (req, res) => {
    const verdict = verifyWebhook(
      {
        signatureHeader: req.get('Bcart-Signature'),
        token: req.query.token || req.get('X-Relay-Token'),
        rawBody: req.rawBody || '',
      },
      config.webhook
    );
    if (!verdict.ok) {
      console.warn('[webhook] 検証NG:', verdict.reason, config.webhook.strict ? '(拒否)' : '(継続: strict=false)');
      if (config.webhook.strict) return res.status(401).json({ ok: false, error: verdict.reason });
    }
    captureWebhook(req);

    const event = req.body || {};
    const eventType = event.event_type || 'unknown';
    // 冪等キー: Bカートの idempotency_key は null のことがあるため event_id(UUID)を優先
    const eventKey = event.event_id || event.idempotency_key || `${eventType}:${event?.data?.object?.id}`;

    if (store.isEventProcessed(eventKey)) {
      console.log('[webhook] 重複スキップ:', eventKey);
      return res.json({ ok: true, duplicate: true });
    }
    if (inflight.has(eventKey)) {
      // 処理中の同一イベント。Bカートに再送させる
      return res.status(503).set('Retry-After', '5').json({ ok: false, error: 'in-progress' });
    }
    inflight.add(eventKey);
    try {
      const { markKeys } = await handleEvent(eventType, event);
      store.markEventProcessed(eventKey);
      markKeys.forEach((k) => store.markEventProcessed(k));
      res.json({ ok: true });
    } catch (err) {
      console.error('[webhook] 処理エラー(未記録・再送で再処理可):', eventKey, err.message);
      res.status(500).json({ ok: false, error: 'processing-failed' });
    } finally {
      inflight.delete(eventKey);
    }
  })
);

// イベント種別ごとの処理。
// Bカートの実ペイロード(確定)に基づく:
//   - event_type: 'order.created' / 'order.updated'
//   - 会員ID:   data.object.customer_id
//   - 出荷状況: data.object.logistics[].status === '発送済'
//   - 受注番号: data.object.code
async function handleEvent(eventType, event) {
  const order = event?.data?.object;
  const markKeys = []; // 処理成功後に処理済みとして記録する追加キー
  if (!order) return { markKeys };

  if (eventType === 'order.created' || eventType === 'order.updated') {
    // 端末は customer_id でも email でも登録され得るため、両方のキーで照合する
    const keys = [order.customer_id, order.customer_email].filter(Boolean);
    const shipped =
      Array.isArray(order.logistics) && order.logistics.some((l) => l.status === '発送済');

    let message = null;
    if (eventType === 'order.created') {
      message = {
        title: 'ご注文を承りました',
        body: 'ご注文ありがとうございます。内容をご確認ください。',
        data: { url: '/mypage.php', orderId: order.id },
      };
    } else if (shipped && !store.isEventProcessed(`shipped:${order.id}`)) {
      // order.updated は編集の度に飛ぶため、出荷通知は1受注につき1回だけ送る
      message = {
        title: '出荷しました',
        body: `ご注文(No.${order.code})を発送しました。`,
        data: { url: '/mypage.php', orderId: order.id },
      };
      markKeys.push(`shipped:${order.id}`);
    }

    await pushToKeys(keys, message, eventType);
    return { markKeys };
  }

  // 会員・配送先イベント等は現状通知対象外(必要になれば追加)
  console.log('[webhook] 通知対象外のイベント:', eventType);
  return { markKeys };
}

// 複数キー(customer_id / email)に紐づく端末を重複なく集める(platform込み)
function devicesForKeys(keys) {
  const seen = new Map();
  for (const k of keys) {
    for (const d of store.devicesForMember(String(k))) {
      seen.set(d.device_token, d);
    }
  }
  return [...seen.values()];
}

async function pushToKeys(keys, message, eventType) {
  if (!keys.length || !message) {
    console.log('[webhook] 送信なし type=', eventType, 'keys=', redactKeys(keys));
    return;
  }
  const devices = devicesForKeys(keys);
  if (devices.length === 0) {
    console.log('[webhook] 端末未登録 keys=', redactKeys(keys));
    return;
  }
  const { results, invalid } = await sendToDevices(devices, message);
  invalid.forEach((t) => store.removeToken(t));
  // 無効トークン以外の理由で全件失敗(APNs/FCM障害等)なら失敗扱い → 500 で再送させる
  const transientFail = results.filter((r) => !r.ok && !invalid.includes(r.deviceToken));
  if (results.length > 0 && !results.some((r) => r.ok) && transientFail.length > 0) {
    throw new Error(`push failed for all devices (${transientFail[0].reason || transientFail[0].status})`);
  }
  console.log(`[webhook] 送信 type=${eventType} keys=${redactKeys(keys).join(',')} 端末=${devices.length}`);
}


// ---- 共通エラーハンドラ(未捕捉の例外・不正JSON) ----
// eslint-disable-next-line no-unused-vars
app.use((err, _req, res, _next) => {
  if (err?.type === 'entity.parse.failed' || err?.status === 400) {
    return res.status(400).json({ ok: false, error: 'bad request' });
  }
  if (err?.type === 'entity.too.large') return res.status(413).json({ ok: false, error: 'too large' });
  console.error('[error]', err?.message || err);
  res.status(500).json({ ok: false, error: 'internal error' });
});
