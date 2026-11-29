// 管理画面のお知らせ作成・編集・削除・画像アップロードのテスト。
// プッシュ送信は setPushSender() でモックに差し替えており、実際には絶対に送らない。
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'admin-news-test-'));
const NEWS = path.join(dir, 'data', 'news.json');
const IMGS = path.join(dir, 'imgs');
process.env.RELAY_DB_PATH = ':memory:';
process.env.NEWS_FILE = NEWS;
process.env.NEWS_IMAGE_DIR = IMGS;
process.env.DOTENV_CONFIG_PATH = '/nonexistent/.env';
process.env.ADMIN_SECRET = 'test-admin-secret';
process.env.APNS_KEY_PATH = '/nonexistent/key.p8';
process.env.FCM_SERVICE_ACCOUNT_PATH = '/nonexistent/sa.json';

const { app, setPushSender } = await import('../src/app.js');
const { store } = await import('../src/db.js');

const pushCalls = [];
setPushSender(async (devices, message) => {
  pushCalls.push({ devices, message });
  return { results: devices.map((d) => ({ ok: true, deviceToken: d.device_token })), invalid: [] };
});
// 端末が1台でもいれば「送るべき状況」になる(モックなので実送信はされない)
store.registerDevice({ memberId: 'm1', deviceToken: 'tok-mock-1', platform: 'ios' });

const H = { 'content-type': 'application/json', 'X-Admin-Token': 'test-admin-secret' };
let server, base;
test.before(async () => {
  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  base = `http://127.0.0.1:${server.address().port}`;
});
test.after(() => {
  server?.close();
  fs.rmSync(dir, { recursive: true, force: true });
});

const post = (url, body, headers = H) => fetch(base + url, { method: 'POST', headers, body: JSON.stringify(body) });
const valid = (over = {}) => ({
  title: '年末年始の営業について', body: '12月29日から休業です。', category: 'お知らせ',
  date: '2026-11-29', important: false, linkUrl: '', imageUrl: '', ...over,
});

// 1x1 の最小PNG / 偽物
const PNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==', 'base64');
const JPG = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(32, 1)]);

test('auth: every admin news endpoint rejects missing/wrong token', async () => {
  // 認証失敗は 15分に10回まで数えられる(ブルートフォース対策)ので、合計7回だけ試す
  const none = { 'content-type': 'application/json' };
  const bad = { 'content-type': 'application/json', 'X-Admin-Token': 'wrong' };
  assert.equal((await fetch(`${base}/admin/news`, { headers: none })).status, 401);
  assert.equal((await post('/admin/news', valid(), none)).status, 401);
  assert.equal((await fetch(`${base}/admin/news`, { headers: bad })).status, 401);
  assert.equal((await post('/admin/news', valid(), bad)).status, 401);
  assert.equal((await fetch(`${base}/admin/news/abc`, { method: 'PUT', headers: bad, body: '{}' })).status, 401);
  assert.equal((await fetch(`${base}/admin/news/abc`, { method: 'DELETE', headers: bad })).status, 401);
  assert.equal((await fetch(`${base}/admin/news/image`, { method: 'POST', headers: { ...bad, 'content-type': 'image/png' }, body: PNG })).status, 401);
  assert.equal(pushCalls.length, 0);
  assert.equal(fs.existsSync(NEWS), false, 'nothing written by unauthenticated requests');
});

test('no CORS headers on admin endpoints (CSRF-safe: custom header cannot be sent cross-site)', async () => {
  const r = await fetch(`${base}/admin/news`, { headers: { ...H, Origin: 'https://evil.example' } });
  assert.equal(r.headers.get('access-control-allow-origin'), null);
  const pre = await fetch(`${base}/admin/news`, { method: 'OPTIONS', headers: { Origin: 'https://evil.example', 'Access-Control-Request-Method': 'POST', 'Access-Control-Request-Headers': 'x-admin-token' } });
  assert.equal(pre.headers.get('access-control-allow-origin'), null);
});

test('CRUD: create -> list -> /news -> update -> delete, newest first, backup kept', async () => {
  let r = await fetch(`${base}/admin/news`, { headers: H });
  assert.deepEqual((await r.json()).items, []);

  r = await post('/admin/news', valid({ title: 'A', date: '2026-11-01' }));
  assert.equal(r.status, 200);
  const a = (await r.json()).item;
  assert.match(a.id, /^n-20261101-[0-9a-f]{6}$/);
  r = await post('/admin/news', valid({ title: 'B', date: '2026-11-20', important: true, linkUrl: 'https://kema.i17.bcart.jp/' }));
  const b = (await r.json()).item;

  r = await fetch(`${base}/admin/news`, { headers: H });
  const list = (await r.json()).items;
  assert.deepEqual(list.map((i) => i.title), ['B', 'A']);
  assert.deepEqual(list[0].errors, []);

  // 公開 /news にも反映(再起動不要)
  const pub = await (await fetch(`${base}/news`)).json();
  assert.deepEqual(pub.items.map((i) => i.title), ['B', 'A']);
  assert.equal(pub.items[0].important, true);

  r = await fetch(`${base}/admin/news/${a.id}`, { method: 'PUT', headers: H, body: JSON.stringify(valid({ title: 'A2', date: '2026-11-01' })) });
  assert.equal(r.status, 200);
  assert.equal((await (await fetch(`${base}/news`)).json()).items.find((i) => i.id === a.id).title, 'A2');
  assert.ok(fs.existsSync(`${NEWS}.bak`), 'backup file exists');
  assert.ok(!fs.readdirSync(path.dirname(NEWS)).some((f) => f.includes('.tmp-')), 'no temp file left');

  r = await fetch(`${base}/admin/news/${b.id}`, { method: 'DELETE', headers: H });
  assert.equal(r.status, 200);
  assert.deepEqual((await (await fetch(`${base}/news`)).json()).items.map((i) => i.id), [a.id]);
  assert.equal((await fetch(`${base}/admin/news/${b.id}`, { method: 'DELETE', headers: H })).status, 404);
  assert.equal((await fetch(`${base}/admin/news/nope`, { method: 'PUT', headers: H, body: JSON.stringify(valid()) })).status, 404);
  assert.equal(pushCalls.length, 0, 'saving without the push checkbox sends nothing');
});

test('validation: bad input is rejected with a Japanese message and nothing is written', async () => {
  const before = fs.readFileSync(NEWS, 'utf8');
  for (const bad of [
    valid({ title: '' }), valid({ date: '2026/11/29' }), valid({ category: '' }),
    valid({ linkUrl: 'javascript:alert(1)' }), valid({ imageUrl: 'http://x.example/a.jpg' }),
    valid({ imageUrl: '/assets/../src/config.js' }),
  ]) {
    const r = await post('/admin/news', bad);
    assert.equal(r.status, 400);
    assert.ok((await r.json()).error.length > 0);
  }
  assert.equal(fs.readFileSync(NEWS, 'utf8'), before);
});

test('push: only when push=true; uses broadcast with newsId; nothing sent otherwise', async () => {
  pushCalls.length = 0;
  let r = await post('/admin/news', valid({ title: '通知なし' }));
  assert.equal((await r.json()).push, undefined);
  r = await post('/admin/news', { ...valid({ title: '通知なし2' }), push: false });
  assert.equal(pushCalls.length, 0);

  r = await post('/admin/news', { ...valid({ title: '通知あり', body: '本文です' }), push: true });
  const j = await r.json();
  assert.equal(j.push.ok, true);
  assert.equal(j.push.sent, 1);
  assert.equal(pushCalls.length, 1);
  assert.equal(pushCalls[0].message.title, '通知あり');
  assert.equal(pushCalls[0].message.data.newsId, j.item.id);
  assert.equal(pushCalls[0].message.data.url, '/');
});

test('push failure does not lose the saved news', async () => {
  setPushSender(async () => { throw new Error('apns down'); });
  const r = await post('/admin/news', { ...valid({ title: '失敗しても保存' }), push: true });
  const j = await r.json();
  assert.equal(r.status, 200);
  assert.equal(j.push.ok, false);
  assert.ok((await (await fetch(`${base}/news`)).json()).items.some((i) => i.title === '失敗しても保存'));
  setPushSender(async (devices, message) => { pushCalls.push({ devices, message }); return { results: [], invalid: [] }; });
});

test('image upload: accepts jpg/png, rejects other types, fake content, empty and oversize', async () => {
  const up = (type, body) => fetch(`${base}/admin/news/image`, { method: 'POST', headers: { 'X-Admin-Token': 'test-admin-secret', 'content-type': type }, body });

  let r = await up('image/png', PNG);
  assert.equal(r.status, 200);
  const { imageUrl } = await r.json();
  assert.match(imageUrl, /^\/assets\/news\/news-[a-z0-9]+-[0-9a-f]{8}\.png$/);
  assert.ok(fs.existsSync(path.join(IMGS, path.basename(imageUrl))));
  const served = await fetch(base + imageUrl);
  assert.equal(served.status, 200);
  assert.equal(Buffer.from(await served.arrayBuffer()).length, PNG.length);

  assert.equal((await up('image/jpeg', JPG)).status, 200);
  assert.equal((await up('image/gif', Buffer.from('GIF89a......'))).status, 415);
  assert.equal((await up('image/svg+xml', Buffer.from('<svg onload=alert(1)/>'))).status, 415);
  assert.equal((await up('application/pdf', Buffer.from('%PDF-1.4 ......'))).status, 415);
  assert.equal((await up('image/png', Buffer.from('this is not a png at all'))).status, 415); // 中身が画像でない
  assert.equal((await up('image/jpeg', PNG)).status, 415); // 申告と中身が違う
  assert.equal((await up('image/png', Buffer.alloc(0))).status, 415);
  assert.equal((await up('image/png', Buffer.concat([PNG, Buffer.alloc(5 * 1024 * 1024)]))).status, 413);
  assert.ok(fs.readdirSync(IMGS).every((f) => /\.(png|jpg)$/.test(f)));
});

test('uploaded image is attached to an item and removed from disk when replaced/deleted', async () => {
  const up = await fetch(`${base}/admin/news/image`, { method: 'POST', headers: { 'X-Admin-Token': 'test-admin-secret', 'content-type': 'image/png' }, body: PNG });
  const { imageUrl } = await up.json();
  const file = path.join(IMGS, path.basename(imageUrl));
  const { item } = await (await post('/admin/news', valid({ title: '写真つき', imageUrl }))).json();
  assert.equal((await (await fetch(`${base}/news`)).json()).items.find((i) => i.id === item.id).imageUrl, imageUrl);
  assert.ok(fs.existsSync(file));
  await fetch(`${base}/admin/news/${item.id}`, { method: 'DELETE', headers: H });
  assert.ok(!fs.existsSync(file));
});

test('broken news.json: admin refuses to overwrite it (409) and keeps the file intact', async () => {
  const keep = fs.readFileSync(NEWS, 'utf8');
  fs.writeFileSync(NEWS, '{ "items": [ { oops');
  const r = await post('/admin/news', valid());
  assert.equal(r.status, 409);
  assert.equal(fs.readFileSync(NEWS, 'utf8'), '{ "items": [ { oops');
  const l = await (await fetch(`${base}/admin/news`, { headers: H })).json();
  assert.ok(l.broken);
  fs.writeFileSync(NEWS, keep);
});

test('invalid items already in the file are preserved when saving another item', async () => {
  fs.writeFileSync(NEWS, JSON.stringify({ items: [{ id: 'hand-edited', title: 'x' }] }));
  const { item } = await (await post('/admin/news', valid({ title: '新規' }))).json();
  const raw = JSON.parse(fs.readFileSync(NEWS, 'utf8')).items;
  assert.deepEqual(raw.map((i) => i.id), [item.id, 'hand-edited']);
  const l = (await (await fetch(`${base}/admin/news`, { headers: H })).json()).items;
  assert.ok(l.find((i) => i.id === 'hand-edited').errors.length > 0);
});

test('admin page serves and contains the news management UI', async () => {
  const html = await (await fetch(`${base}/admin`)).text();
  assert.match(html, /お知らせ/);
  assert.match(html, /保存と同時にプッシュ通知を送る/);
});
