// 実機へのテスト送信(手動専用)。`npm test` からは実行されません。
// 使い方: ADMIN_SECRET=... npm run push-test -- <memberId> [タイトル] [本文] [newsId]
// 指定した1会員の端末にだけ送ります(全端末には送りません)。
import 'dotenv/config';

const [memberId, title = 'テスト通知', body = 'これはテストです', newsId] = process.argv.slice(2);
const base = process.env.RELAY_URL || `http://localhost:${process.env.PORT || 8080}`;
const secret = process.env.ADMIN_SECRET;
if (!memberId || !secret) {
  console.error('使い方: npm run push-test -- <memberId> [タイトル] [本文] [newsId]  (.env の ADMIN_SECRET が必要)');
  process.exit(1);
}
const res = await fetch(`${base}/push/test`, {
  method: 'POST',
  headers: { 'content-type': 'application/json', 'X-Admin-Token': secret },
  body: JSON.stringify({ memberId, title, body, ...(newsId ? { newsId } : {}) }),
});
console.log(res.status, await res.text());
