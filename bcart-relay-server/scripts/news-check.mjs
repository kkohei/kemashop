// お知らせファイルの書式チェック: npm run news:check [ファイル]
// 何も送信しません。結果を表示するだけです。
import fs from 'node:fs';
import { parseNews, DEFAULT_NEWS_FILE } from '../src/news.js';

const file = process.argv[2] || process.env.NEWS_FILE || DEFAULT_NEWS_FILE;
let doc;
try {
  doc = JSON.parse(fs.readFileSync(file, 'utf8'));
} catch (err) {
  console.error(`✗ ${file} を読めません: ${err.message}`);
  console.error('  (カンマの付け忘れ・付けすぎ、" の閉じ忘れがよくある原因です)');
  process.exit(1);
}
const { items, errors } = parseNews(doc);
errors.forEach((e) => console.error(`✗ ${e}`));
console.log(`${errors.length ? '△' : '✓'} 配信される件数: ${items.length}件`);
items.forEach((it) => console.log(`  ${it.date} [${it.category}]${it.important ? '★' : ''} ${it.title}`));
process.exit(errors.length ? 1 : 0);
