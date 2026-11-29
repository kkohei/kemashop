// お知らせ(GET /news)のテスト。プッシュ送信は一切行わない
// (送信関数に到達する前に返る経路だけを叩き、APNs/FCM の鍵も設定しない)。
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'news-test-'));
const NEWS = path.join(dir, 'news.json');
process.env.RELAY_DB_PATH = ':memory:';
process.env.NEWS_FILE = NEWS;
process.env.DOTENV_CONFIG_PATH = '/nonexistent/.env';
process.env.ADMIN_SECRET = 'test-admin-secret';
// 万一送信経路に入っても外部へ出ないよう、鍵の場所を存在しないパスにする
process.env.APNS_KEY_PATH = '/nonexistent/key.p8';
process.env.FCM_SERVICE_ACCOUNT_PATH = '/nonexistent/sa.json';

const { parseNews, validateItem } = await import('../src/news.js');
const { app } = await import('../src/app.js');

const item = (over = {}) => ({
  id: 'n1', date: '2026-11-27', category: '重要', title: '年末年始の営業について',
  body: '本文', imageUrl: null, important: true, linkUrl: null, ...over,
});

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

// mtime の分解能対策: 書くたびに mtime をずらす
let tick = 0;
function writeNews(doc) {
  fs.writeFileSync(NEWS, typeof doc === 'string' ? doc : JSON.stringify(doc));
  const t = new Date(Date.now() + ++tick * 2000);
  fs.utimesSync(NEWS, t, t);
}

test('validateItem: required fields and formats', () => {
  assert.deepEqual(validateItem(item()), []);
  assert.ok(validateItem(item({ id: 'bad id!' })).length);
  assert.ok(validateItem(item({ date: '2026/11/27' })).length);
  assert.ok(validateItem(item({ date: '2026-02-30' })).length);
  assert.ok(validateItem(item({ title: '' })).length);
  assert.ok(validateItem(item({ category: undefined })).length);
  assert.ok(validateItem(item({ body: 3 })).length);
  assert.ok(validateItem(item({ important: 'yes' })).length);
  assert.ok(validateItem(item({ imageUrl: 'http://example.com/a.jpg' })).length);
  assert.ok(validateItem(item({ imageUrl: 'javascript:alert(1)' })).length);
  assert.ok(validateItem(item({ linkUrl: 'javascript:alert(1)' })).length);
  assert.deepEqual(validateItem(item({ imageUrl: '/assets/news/a.jpg', linkUrl: 'https://kema.i17.bcart.jp/' })), []);
  assert.ok(validateItem(item({ imageUrl: '/assets/../src/config.js' })).length);
});

test('parseNews: drops invalid/duplicate items, sorts newest first, normalizes', () => {
  const { items, errors } = parseNews({
    items: [
      item({ id: 'old', date: '2026-01-01', extra: 'x' }),
      item({ id: 'new', date: '2026-12-01', important: undefined }),
      item({ id: 'old' }),
      { id: 'broken' },
    ],
  });
  assert.deepEqual(items.map((i) => i.id), ['new', 'old']);
  assert.equal(items[0].important, false);
  assert.equal('extra' in items[1], false);
  assert.equal(errors.length, 2);
  assert.deepEqual(parseNews([item()]).items.length, 1); // 配列だけでも可
  assert.equal(parseNews({}).items.length, 0);
});

test('GET /news: missing file -> empty feed', async () => {
  const r = await fetch(`${base}/news`);
  assert.equal(r.status, 200);
  assert.deepEqual(await r.json(), { version: 1, items: [] });
});

test('GET /news: serves file, ETag + 304, cache headers', async () => {
  writeNews({ items: [item(), item({ id: 'n2', date: '2026-11-20', important: false })] });
  const r = await fetch(`${base}/news`);
  assert.equal(r.status, 200);
  assert.match(r.headers.get('content-type'), /application\/json/);
  assert.match(r.headers.get('cache-control'), /max-age=60/);
  const etag = r.headers.get('etag');
  assert.ok(etag);
  const j = await r.json();
  assert.deepEqual(j.items.map((i) => i.id), ['n1', 'n2']);
  assert.deepEqual(Object.keys(j.items[0]).sort(), ['body', 'category', 'date', 'id', 'imageUrl', 'important', 'linkUrl', 'title']);

  const r2 = await fetch(`${base}/news`, { headers: { 'If-None-Match': etag } });
  assert.equal(r2.status, 304);
  const r3 = await fetch(`${base}/news`, { headers: { 'If-None-Match': `W/${etag}` } });
  assert.equal(r3.status, 304);
});

test('GET /news: edits are picked up without restart; ETag changes', async () => {
  writeNews({ items: [item({ title: 'A' })] });
  const a = await fetch(`${base}/news`);
  const ea = a.headers.get('etag');
  writeNews({ items: [item({ title: 'B' })] });
  const b = await fetch(`${base}/news`, { headers: { 'If-None-Match': ea } });
  assert.equal(b.status, 200);
  assert.notEqual(b.headers.get('etag'), ea);
  assert.equal((await b.json()).items[0].title, 'B');
});

test('GET /news: broken JSON keeps serving the last good content', async () => {
  writeNews({ items: [item({ title: 'good' })] });
  assert.equal((await (await fetch(`${base}/news`)).json()).items[0].title, 'good');
  writeNews('{ "items": [ { "id": "x", }');
  const r = await fetch(`${base}/news`);
  assert.equal(r.status, 200);
  assert.equal((await r.json()).items[0].title, 'good');
});

test('push endpoints reject a bad newsId before sending anything', async () => {
  const h = { 'content-type': 'application/json', 'X-Admin-Token': 'test-admin-secret' };
  const r = await fetch(`${base}/push/test`, {
    method: 'POST', headers: h, body: JSON.stringify({ memberId: 'nobody', newsId: '../x' }),
  });
  assert.equal(r.status, 400);
  const b = await fetch(`${base}/admin/broadcast`, {
    method: 'POST', headers: h, body: JSON.stringify({ title: 't', body: 'b', newsId: 123 }),
  });
  assert.equal(b.status, 400);
});
