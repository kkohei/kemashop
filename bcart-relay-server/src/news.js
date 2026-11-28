// お知らせ(News)フィードの読み込み・検証。
// オーナーが VPS 上で data/news.json を書き換えるだけで、アプリ更新なしに反映される。
// ファイルは毎リクエストで mtime/サイズを確認し、変わっていれば読み直す(再起動不要)。
// JSON が壊れている場合は直前の正常な内容を配信し続け、ログに理由を出す。
import fs from 'node:fs';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

export const DEFAULT_NEWS_FILE = fileURLToPath(new URL('../data/news.json', import.meta.url));
export const LIMITS = { id: 64, category: 20, title: 100, body: 5000, url: 500, items: 200 };
const ID_RE = /^[A-Za-z0-9_-]{1,64}$/;
const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;

const isNonEmpty = (v, max) => typeof v === 'string' && v.trim().length > 0 && v.length <= max;

/** imageUrl: https の絶対URL、または中継サーバーの /assets/... パス */
function validImageUrl(v) {
  if (v == null || v === '') return true;
  if (typeof v !== 'string' || v.length > LIMITS.url) return false;
  if (v.startsWith('/assets/') && !v.includes('..')) return true;
  return isHttpsUrl(v);
}
function isHttpsUrl(v) {
  if (typeof v !== 'string' || v.length > LIMITS.url) return false;
  try {
    return new URL(v).protocol === 'https:';
  } catch {
    return false;
  }
}
function validDate(v) {
  if (typeof v !== 'string' || !DATE_RE.test(v)) return false;
  const d = new Date(`${v}T00:00:00Z`);
  return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === v;
}

/**
 * 1件を検証。問題があれば日本語の理由の配列を返す(空なら OK)。
 */
export function validateItem(item) {
  const errs = [];
  if (!item || typeof item !== 'object' || Array.isArray(item)) return ['オブジェクトではありません'];
  if (typeof item.id !== 'string' || !ID_RE.test(item.id)) errs.push('id は英数字・-・_ の64文字以内で必須です');
  if (!validDate(item.date)) errs.push('date は "2026-12-01" の形式で必須です');
  if (!isNonEmpty(item.category, LIMITS.category)) errs.push(`category は${LIMITS.category}文字以内で必須です`);
  if (!isNonEmpty(item.title, LIMITS.title)) errs.push(`title は${LIMITS.title}文字以内で必須です`);
  if (typeof item.body !== 'string' || item.body.length > LIMITS.body) errs.push(`body は${LIMITS.body}文字以内の文字列です`);
  if (!validImageUrl(item.imageUrl)) errs.push('imageUrl は https:// のURL か /assets/... のパス(または空)です');
  if (item.important != null && typeof item.important !== 'boolean') errs.push('important は true か false です');
  if (item.linkUrl != null && item.linkUrl !== '' && !isHttpsUrl(item.linkUrl)) errs.push('linkUrl は https:// のURL(または空)です');
  return errs;
}

/** アプリへ返す形に正規化(未知のキーは落とす) */
function normalize(item) {
  return {
    id: item.id,
    date: item.date,
    category: item.category.trim(),
    title: item.title.trim(),
    body: item.body,
    imageUrl: item.imageUrl || null,
    important: item.important === true,
    linkUrl: item.linkUrl || null,
  };
}

/**
 * news.json の中身(パース済み)を検証して { items, errors } を返す。
 * 形式: { "items": [ ... ] } または [ ... ]
 * 不正な項目は除外(他の項目は配信)、errors に理由を積む。
 */
export function parseNews(doc) {
  const errors = [];
  const list = Array.isArray(doc) ? doc : doc && Array.isArray(doc.items) ? doc.items : null;
  if (!list) return { items: [], errors: ['"items" の配列が見つかりません'] };
  const seen = new Set();
  const items = [];
  list.forEach((raw, i) => {
    const errs = validateItem(raw);
    if (!errs.length && seen.has(raw.id)) errs.push(`id "${raw.id}" が重複しています`);
    if (errs.length) {
      errors.push(`${i + 1}件目${raw && raw.id ? `(${raw.id})` : ''}: ${errs.join(' / ')}`);
      return;
    }
    seen.add(raw.id);
    items.push(normalize(raw));
  });
  // 新しい順(同日なら元の並び順)
  const sorted = items
    .map((it, i) => ({ it, i }))
    .sort((a, b) => (a.it.date === b.it.date ? a.i - b.i : a.it.date < b.it.date ? 1 : -1))
    .map((x) => x.it)
    .slice(0, LIMITS.items);
  if (items.length > LIMITS.items) errors.push(`件数が多すぎます(先頭${LIMITS.items}件のみ配信)`);
  return { items: sorted, errors };
}

/** ファイルを読み、変更があった時だけ再パースするローダー */
export function createNewsSource(file = DEFAULT_NEWS_FILE, log = console) {
  let sig = null; // mtime+size
  let current = build([]); // 直前の正常な内容
  function build(items) {
    const body = JSON.stringify({ version: 1, items });
    const etag = `"${crypto.createHash('sha1').update(body).digest('base64url')}"`;
    return { body, etag, count: items.length };
  }
  return {
    file: path.resolve(file),
    get() {
      let st;
      try {
        st = fs.statSync(file);
      } catch {
        // ファイルなし → 空のフィード
        if (sig !== 'missing') {
          sig = 'missing';
          current = build([]);
        }
        return current;
      }
      const s = `${st.mtimeMs}:${st.size}`;
      if (s === sig) return current;
      try {
        const doc = JSON.parse(fs.readFileSync(file, 'utf8'));
        const { items, errors } = parseNews(doc);
        errors.forEach((e) => log.warn(`[news] 除外: ${e}`));
        current = build(items);
        log.log?.(`[news] 読み込み ${items.length}件 (${path.basename(file)})`);
      } catch (err) {
        log.error(`[news] ${path.basename(file)} を読めません(直前の内容を配信し続けます): ${err.message}`);
      }
      sig = s;
      return current;
    },
  };
}
