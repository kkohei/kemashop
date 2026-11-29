# KEMA プロジェクトメモ

## 重要なURL・ドメイン(忘れないこと)

| 用途 | URL |
|------|-----|
| **Bカートのショップ(買い手向けサイト)** | **https://kema.i17.bcart.jp/** |
| 同・ログイン | https://kema.i17.bcart.jp/login.php |
| 同・新規会員登録 | https://kema.i17.bcart.jp/regist.php |
| 同・マイページ(注文履歴) | https://kema.i17.bcart.jp/mypage.php |
| 同・プライバシーポリシー | https://kema.i17.bcart.jp/privacy.php |
| **App Store(KEMA PRO SHOP)** | **https://apps.apple.com/jp/app/kema-pro-shop/id6791068342** |
| 中継サーバー(XServer VPS) | https://relay.kema.hair |
| 通知管理画面(一斉配信・退会申請) | https://relay.kema.hair/admin |
| サポートメール | info@kema.hair |

※「bcart.jp」はBカート(BtoB EC SaaS)の共通ドメイン。当プロジェクトのショップは上記サブドメイン。

## プロジェクト構成

- `bcart-relay-server/` … 中継サーバー(Node.js/Express)。XServer VPS(162.43.49.229)でPM2常駐。
  BカートWebhook受信 → 署名検証 → APNsプッシュ送信。管理画面 `/admin` で一斉配信・退会申請管理。
- `bcart-ios-app/` … iOSアプリ「KEMA PRO SHOP」(SwiftUI)。Bundle ID: `kema.Bcartapp`。
  WKWebViewでBカートを表示 + Face ID自動ログイン + プッシュ受信。App Store公開済み(v1.0)。
- `bcart-android-app/` … Androidアプリ(Kotlin/Jetpack Compose)。パッケージ: `hair.kema.proshop`。
  プッシュはFCM(Firebase設定が必要。google-services.json は app/ に配置、リポジトリには含めない)。
- `docs/bcart-ios-app/` … 設計書・申請ガイド・告知記事HTML。

## ブランチ運用(重要)

- `main` は現在ほぼ空。**実コードは `claude/amazing-allen-e0mjyv` にある**。
- 設計・修正用のブランチ(例: `fix/relay-security`)は、この `claude/amazing-allen-e0mjyv` に対するPRとして出す。
- Mac / VPS で盲目的に `git pull`(= main)しない。必ず対象ブランチを確認してから反映する:
  `git fetch && git checkout <branch> && git pull`

## 運用メモ

- 出荷通知: Bカートで発送状況を「発送済」にすると自動でプッシュ送信(logistics[].status === '発送済')
- 会員の識別キー: customer_id と customer_email の両方で端末照合
- サーバー反映手順: `ssh xserver` → `cd ~/kemashop/bcart-relay-server && git fetch && git checkout <branch> && git pull && npm install --omit=dev && pm2 restart bcart-relay`(branch は上記ブランチ運用を参照)
- 端末登録は `ALLOW_LEGACY_DEVICE_REGISTER=true`(既定)のまま運用し、`X-App-Token` を送る更新版アプリ配布後に `false` へ(詳細は bcart-relay-server/README.md)
- iOSアプリはXcodeがリポジトリのファイルを「参照」しているため、Mac側は `cd ~/kemashop && git fetch && git checkout <branch> && git pull` → Xcodeで再ビルドのみ

## 注意

- この開発環境(Claude Codeクラウド)からは kema.i17.bcart.jp へ直接アクセス不可(ネットワークポリシー制限)。
  Bカート管理画面の操作はユーザーに依頼すること。
- シークレット類(.env / APNs .p8 / トークン)はリポジトリに含めない。

## 進行中の作業と引き継ぎ(2026-11-29 時点・Grok Bot「KEMAPROSHOP」と共同作業)

このリポジトリは Claude Code と Grok Bot(KEMAPROSHOP)の両方で作業している。作業前に `git fetch` して下記ブランチ/PRの状態を確認し、重複作業を避けること。

### 未マージのPR(マージはオーナーの確認後のみ)
| PR | ブランチ → ベース | 内容 |
|----|------|------|
| #2 | `fix/relay-security` → 本ブランチ | 中継サーバーのWebhook署名検証強化 等。VPSはこのブランチで稼働中 |
| #1 | `design/top-ivory-minimal` → 本ブランチ | TOP/ロック画面デザインB(アイボリー・ミニマル) |
| #3 | `fix/ios-webview` → `design/top-ivory-minimal` | iOS WebView修正、アプリアイコンD4、背景アニメーション(光だまり・光の帯・金の粒子) |
| #4 | `fix/android` → 本ブランチ | Android修正 |
| #6 | `feat/news-ios` → `fix/ios-webview` | iOS お知らせ機能(ガラスのベルA・一覧/詳細ズーム遷移・起動時カード) |
| #5 | `feat/news` → 本ブランチ | 中継サーバー `GET /news`(data/news.json配信)・`npm test` で実プッシュを送らない修正 |

推奨マージ順: #2 → #1 → #3(ベースを本ブランチに変更してから)→ #6(同上)→ #5 → #4

### Mac / Xcode の構成(重要)
- Xcodeプロジェクト: `~/kemashop/bcart-ios-app/BcartApp/Bcartapp/Bcartapp.xcodeproj`(リポジトリ外管理・未コミット)
- `BcartApp/Bcartapp/` の8つの .swift(AppConfig, AppDelegate, BcartApp, BcartWebView, BiometricGate, DeviceRegistration, KeychainStore, RootView)は `../X.swift` へのシンボリックリンク。**新しい .swift ファイルを作ってもビルドされない**ので、既存ファイル内に追加すること。
- アプリアイコンは `BcartApp/Resources/AppIcon.appiconset` を Xcode の `Assets.xcassets` にコピーして使用。
- デプロイターゲット iOS 18.6。バージョン 1.3(ビルド6)。※App Storeは「1.02」を1.2と同一視するので注意。

### ルール
- KEMAロゴ(Kマーク・KEMAワードマーク・罫線・タグライン)は画像そのまま使用。拡大縮小と色変更のみ可、文字の組み直し禁止。
- マージ・VPSへのデプロイはオーナー確認後のみ。
- オーナーは日本語・git初心者。手順は具体的なコマンドで丁寧に。
