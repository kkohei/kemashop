import SwiftUI
import WebKit
import Combine

/// ルート画面。状態に応じて Welcome / ロック / WebView を切り替える。
struct RootView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var news = NewsStore.shared
    /// ベル / 最新1行 → お知らせシートのズーム遷移用
    @Namespace private var newsNS
    /// 起動時カードで表示中のお知らせ
    @State private var launchItem: NewsItem?

    var body: some View {
        ZStack {
            if appState.route == .welcome {
                WelcomeView(newsNamespace: newsNS)
            } else {
                // Welcome を抜けたら(.web / .locked)WebView と下部バーは常にマウントしたままにする。
                // ロック中も破棄しないので、カート/フォーム状態が保たれ、ロック中に届いた通知も処理できる。
                VStack(spacing: 0) {
                    BcartWebView()
                        // お知らせのベル: WebView の右下。Bカートの「ページ上部へ」ボタン(右下 1em)より上に置く
                        .overlay(alignment: .bottomTrailing) {
                            if appState.route == .web {
                                NewsBellButton(namespace: newsNS)
                                    .padding(.trailing, 16)
                                    .padding(.bottom, 76)
                                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                            }
                        }
                    BottomBar()
                }
                .allowsHitTesting(appState.route == .web)
                .accessibilityHidden(appState.route == .locked)
                // 設定シートは解錠中のみ(シートはオーバーレイより前面に出てしまうため、ロック時に閉じる)
                .sheet(isPresented: $appState.showSettings) {
                    SettingsView().environmentObject(appState)
                }

                // ロック画面はWebViewの上に重ねるオーバーレイ
                if appState.route == .locked {
                    LockView()
                }

                // 重要なお知らせの起動時カード(解錠後に1回だけ)
                if let item = launchItem, appState.route == .web {
                    NewsLaunchCard(item: item, count: news.unreadCount,
                                   onOpen: {
                                       launchItem = nil
                                       Task { await news.open(id: item.id) }
                                   },
                                   onLater: { launchItem = nil })
                        .zIndex(10)
                }
            }
        }
        // お知らせ一覧(ベル / 最新1行からズームで開く)
        .sheet(isPresented: $news.showList, onDismiss: { news.path = [] }) {
            NewsListView()
                .environmentObject(appState)
                .newsZoomTransition(sourceID: news.zoomSource, in: newsNS,
                                    enabled: !reduceMotion && news.zoomSource != "none")
                .presentationCornerRadius(38)
                .presentationDragIndicator(.visible)
        }
        .task {
            await news.refresh()
            openPendingNewsIfNeeded()
            scheduleLaunchCard()
        }
        .onChange(of: scenePhase) { _, newPhase in
            // バックグラウンドへ移動したら、認証情報がある場合は再ロック(WebViewは破棄しない)
            if newPhase == .background, KeychainStore.hasCredentials, appState.route == .web {
                appState.showSettings = false
                news.showList = false
                launchItem = nil
                appState.route = .locked
            }
            if newPhase == .active {
                Task {
                    await news.refresh()
                    scheduleLaunchCard()
                }
            }
        }
        .onChange(of: appState.route) { _, route in
            if route == .web {
                openPendingNewsIfNeeded()
                scheduleLaunchCard()
            }
        }
        .onChange(of: news.pendingOpenID) { _, _ in openPendingNewsIfNeeded() }
    }

    /// 通知タップ(newsId)で依頼されたお知らせを開く。ロック中は解錠後に開く。
    private func openPendingNewsIfNeeded() {
        guard appState.route != .locked, let id = news.pendingOpenID else { return }
        news.pendingOpenID = nil
        launchItem = nil
        appState.showSettings = false
        Task { await news.open(id: id) }
    }

    /// 重要な未読お知らせがあれば、少し待ってから起動時カードを出す(1件につき1回)
    private func scheduleLaunchCard() {
        guard appState.route == .web, launchItem == nil, !news.showList, news.launchCandidate != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard appState.route == .web, launchItem == nil, !news.showList, !appState.showSettings,
                  news.pendingOpenID == nil, let item = news.launchCandidate else { return }
            news.markLaunchShown(item)
            launchItem = item
        }
    }
}

/// アイボリー・ミニマルのブランドカラー(Welcome / ロック画面で共通)。
/// 注意: 16進→Double変換は必ず 255.0 で割ること(整数除算になるため 255 は不可)。
enum KemaTheme {
    private static func rgb(_ r: Int, _ g: Int, _ b: Int) -> Color {
        Color(red: Double(r) / 255.0, green: Double(g) / 255.0, blue: Double(b) / 255.0)
    }

    static let ink   = rgb(0x1a, 0x16, 0x12)  // #1a1612
    static let ivory = rgb(0xf7, 0xf1, 0xe6)  // #f7f1e6
    static let gold  = rgb(0x9a, 0x7d, 0x4a)  // #9a7d4a

    // 背景グラデーション
    static let bgTop       = rgb(0xf7, 0xf1, 0xe6)  // #f7f1e6
    static let bgMiddle    = rgb(0xf3, 0xea, 0xd9)  // #f3ead9
    static let bgBottom    = rgb(0xef, 0xe4, 0xd0)  // #efe4d0
    static let bgHighlight = rgb(0xff, 0xfd, 0xf8)  // #fffdf8
}

/// アイボリーの紙色グラデーション背景 + 上部中央のハイライト(Welcome / ロック画面で共通)。
struct IvoryBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: KemaTheme.bgTop, location: 0),
                    .init(color: KemaTheme.bgMiddle, location: 0.48),
                    .init(color: KemaTheme.bgBottom, location: 1)
                ],
                startPoint: .top, endPoint: .bottom)

            // 上部中央のやわらかなハイライト(ellipse 80% 60% at 50% 0%)
            GeometryReader { geo in
                RadialGradient(
                    colors: [KemaTheme.bgHighlight, .clear],
                    center: .init(x: 0.5, y: 0),
                    startRadius: 0,
                    endRadius: geo.size.width * 0.8)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .scaleEffect(x: 1, y: 0.75, anchor: .top)
            }
        }
        .ignoresSafeArea()
    }
}

/// 動きのあるアイボリー背景(Welcome / ロック画面で共通)。
/// 静的な IvoryBackground の上に、ごく淡い3層のアニメーションを重ねる:
///  1. シャンパン/ベージュ系のぼかした光だまりが、20〜40秒8〜15秒周期で大きく漂う(メッシュグラデーション風)
///  2. 約6秒ごとに、斜めの淡い光の帯(シーン)が一度だけ画面を横切る
///  3. 小さな金色の粒子がゆっくり上へ浮かび、左右にかすかに揺れる
/// 文字の可読性を損なわないよう、すべて低い不透明度に抑えている。
/// 「視差効果を減らす(Reduce Motion)」がオンの場合は静止画で表示する。
/// 画面が非表示・アプリが非アクティブの間はタイムラインを停止し、バッテリー消費を抑える。
struct AnimatedIvoryBackground: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false
    @State private var startDate = Date()

    var body: some View {
        ZStack {
            IvoryBackground()

            if reduceMotion {
                // 静止フォールバック(動きなし・光の帯なし)
                IvoryAmbientLayer(time: 6, showsSheen: false)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0,
                                        paused: !(isVisible && scenePhase == .active))) { timeline in
                    IvoryAmbientLayer(time: timeline.date.timeIntervalSince(startDate), showsSheen: true)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }
}

/// AnimatedIvoryBackground の描画本体。time(秒)から各要素の位置を決定的に計算する(フレームごとの乱数なし)。
private struct IvoryAmbientLayer: View {
    let time: Double
    let showsSheen: Bool

    private struct Blob {
        let color: Color
        let alpha: Double
        let center: CGPoint      // 画面に対する相対位置(0〜1)
        let amplitude: CGSize    // 漂う幅(画面に対する相対値)
        let period: CGSize       // x / y の周期(秒)
        let phase: Double
        let radius: CGFloat      // 画面の長辺に対する半径
    }

    private static func rgb(_ r: Int, _ g: Int, _ b: Int) -> Color {
        Color(red: Double(r) / 255.0, green: Double(g) / 255.0, blue: Double(b) / 255.0)
    }

    private static let blobs: [Blob] = [
        Blob(color: rgb(0xe2, 0xc4, 0x8a), alpha: 0.55, center: CGPoint(x: 0.22, y: 0.28),
             amplitude: CGSize(width: 0.30, height: 0.18), period: CGSize(width: 11, height: 8),
             phase: 0.0, radius: 0.50),
        Blob(color: rgb(0xff, 0xfb, 0xf2), alpha: 0.85, center: CGPoint(x: 0.78, y: 0.22),
             amplitude: CGSize(width: 0.26, height: 0.20), period: CGSize(width: 9, height: 13),
             phase: 1.7, radius: 0.45),
        Blob(color: rgb(0xd9, 0xb7, 0x7a), alpha: 0.45, center: CGPoint(x: 0.70, y: 0.76),
             amplitude: CGSize(width: 0.32, height: 0.16), period: CGSize(width: 15, height: 10),
             phase: 3.1, radius: 0.55),
        Blob(color: rgb(0xea, 0xd2, 0xa4), alpha: 0.55, center: CGPoint(x: 0.25, y: 0.80),
             amplitude: CGSize(width: 0.24, height: 0.20), period: CGSize(width: 8, height: 12),
             phase: 4.6, radius: 0.45)
    ]

    private static let particleCount = 40
    private static let particleColor = rgb(0xa8, 0x84, 0x48)

    /// 0〜1 の決定的な疑似乱数(粒子の初期配置用)
    private static func seeded(_ i: Int, _ k: Int) -> Double {
        let v = sin(Double(i) * 12.9898 + Double(k) * 78.233) * 43758.5453
        return v - v.rounded(.down)
    }

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            guard w > 0, h > 0 else { return }
            let longSide = max(w, h)
            let twoPi = Double.pi * 2

            // 1. 漂う光だまり
            for blob in Self.blobs {
                let x = w * (blob.center.x + blob.amplitude.width * CGFloat(sin(twoPi * time / Double(blob.period.width) + blob.phase)))
                let y = h * (blob.center.y + blob.amplitude.height * CGFloat(cos(twoPi * time / Double(blob.period.height) + blob.phase)))
                let r = longSide * blob.radius
                let rect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
                let gradient = Gradient(stops: [
                    .init(color: blob.color.opacity(blob.alpha), location: 0),
                    .init(color: blob.color.opacity(blob.alpha * 0.45), location: 0.45),
                    .init(color: blob.color.opacity(0), location: 1)
                ])
                context.fill(Path(ellipseIn: rect),
                             with: .radialGradient(gradient, center: CGPoint(x: x, y: y),
                                                   startRadius: 0, endRadius: r))
            }

            // 2. 斜めの光の帯(周期の前半 50% だけ横切り、残りは休止)
            if showsSheen {
                let cycle = 6.0
                let progress = (time + 1.0).truncatingRemainder(dividingBy: cycle) / cycle
                let sweep = progress / 0.5
                if sweep < 1 {
                    let eased = sweep * sweep * (3 - 2 * sweep)              // smoothstep
                    let dir = CGVector(dx: 0.857, dy: 0.514)                 // 右下がりの斜め方向(単位ベクトル)
                    let band = longSide * 0.32
                    let travel = w * dir.dx + h * dir.dy
                    let s = -band + (travel + band * 2) * CGFloat(eased)
                    let c = CGPoint(x: dir.dx * s, y: dir.dy * s)
                    let start = CGPoint(x: c.x - dir.dx * band / 2, y: c.y - dir.dy * band / 2)
                    let end = CGPoint(x: c.x + dir.dx * band / 2, y: c.y + dir.dy * band / 2)
                    let strength = 0.45 * sin(Double.pi * sweep)            // 入り/抜けをフェード
                    let gradient = Gradient(stops: [
                        .init(color: .white.opacity(0), location: 0),
                        .init(color: .white.opacity(strength), location: 0.5),
                        .init(color: .white.opacity(0), location: 1)
                    ])
                    context.fill(Path(CGRect(origin: .zero, size: size)),
                                 with: .linearGradient(gradient, startPoint: start, endPoint: end))
                }
            }

            // 3. ゆっくり浮かぶ金色の粒子
            let travelH = Double(h) + 40
            for i in 0..<Self.particleCount {
                let baseX = Self.seeded(i, 1)
                let offset = Self.seeded(i, 2)
                let speed = Double(h) / (15 + 15 * Self.seeded(i, 3))   // 画面高さを15〜30秒で上昇
                let sizePt = 2.0 + 2.0 * Self.seeded(i, 4)
                let alpha = 0.30 + 0.30 * Self.seeded(i, 5)
                let swayPeriod = 4 + 4 * Self.seeded(i, 6)

                var yTravel = (time * speed + offset * travelH).truncatingRemainder(dividingBy: travelH)
                if yTravel < 0 { yTravel += travelH }
                let y = Double(h) + 20 - yTravel
                let x = baseX * Double(w) + 22 * sin(twoPi * time / swayPeriod + offset * twoPi)

                // 上下端に近いほど薄くする
                let edge = min(max(y / Double(h), 0), 1)
                let fade = min(edge / 0.15, (1 - edge) / 0.15, 1)
                guard fade > 0 else { continue }

                let rect = CGRect(x: x - sizePt / 2, y: y - sizePt / 2, width: sizePt, height: sizePt)
                context.fill(Path(ellipseIn: rect), with: .color(Self.particleColor.opacity(alpha * fade)))
            }
        }
    }
}

/// 公式ロゴ + 小さな「PRO SHOP」キャプション(Welcome / ロック画面で共通)。
struct KemaLogoMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 0) {
            // 公式ロゴ(黒・透過PNG)。再タイプセットや加工は行わないこと。
            // 【Mac側セットアップ】git pull → Xcode で Assets.xcassets を開き、
            // bcart-ios-app/BcartApp/Resources/kema-logo.imageset フォルダを Assets.xcassets にドラッグ。
            // セット名が "kema-logo"(下の Image 名と完全一致)であることを確認して再ビルド。
            Image("kema-logo")
                .resizable()
                .scaledToFit()
                .frame(width: 228)

            // 公式ロゴの一部ではない小さなキャプション
            Text("PRO SHOP")
                .font(.system(size: 10, weight: .regular))
                .tracking(4.8)
                .padding(.leading, 4.8)   // 末尾の字間分を相殺して視覚的に中央へ
                .foregroundStyle(KemaTheme.gold)
                .padding(.top, 20)
        }
        // 表示時のやわらかなフェードイン(不透明度のみ。ロゴの拡大縮小・変形はしない)
        .opacity(reduceMotion || appeared ? 1 : 0)
        .onAppear {
            guard !appeared else { return }
            withAnimation(.easeOut(duration: 1.0)) { appeared = true }
        }
    }
}

/// 初回起動画面(アイボリー・ミニマル):
/// アイボリーの紙色グラデーション背景 + 公式ロゴ + PRO SHOP キャプション + ログイン/新規登録ボタン。
/// ライト/ダークモードに関わらず常にこのデザインで表示する。
struct WelcomeView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject private var news = NewsStore.shared
    /// お知らせシートのズーム遷移用(RootView から受け取る)
    let newsNamespace: Namespace.ID

    private let ink = KemaTheme.ink
    private let ivory = KemaTheme.ivory

    var body: some View {
        ZStack {
            AnimatedIvoryBackground()

            VStack(spacing: 0) {
                Spacer()

                KemaLogoMark()

                Spacer()

                VStack(spacing: 14) {
                    // 最新のお知らせ1行(タップでお知らせ一覧)
                    if let latest = news.latest {
                        NewsLatestLine(item: latest, unread: news.isUnread(latest), namespace: newsNamespace) {
                            news.openList(from: "welcomeLine")
                        }
                        .padding(.bottom, 10)
                        .transition(.opacity)
                    }

                    // ログイン(塗りつぶし)
                    Button {
                        appState.open(path: AppConfig.loginPath)
                    } label: {
                        Text("ログイン")
                            .font(.system(size: 17, weight: .medium))
                            .tracking(2.4)
                            .foregroundStyle(ivory)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 15)
                            .background(ink, in: Capsule())
                    }

                    // 新規登録(細い枠線)
                    Button {
                        appState.open(path: AppConfig.registerPath)
                    } label: {
                        Text("新規登録")
                            .font(.system(size: 17, weight: .medium))
                            .tracking(2.4)
                            .foregroundStyle(ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 15)
                            .overlay(Capsule().stroke(ink, lineWidth: 1))
                    }
                }
                .frame(maxWidth: 440)   // iPhone Duo等の広い画面でボタンが間延びしないよう上限
                .padding(.horizontal, 40)
                .padding(.bottom, 60)
            }
            .frame(maxWidth: .infinity) // コンテンツは物理画面の中央寄せ
        }
        // iPhone Duo内側画面では右端のステータスバー分セーフエリアが非対称になり
        // コンテンツが左に寄るため、画面全体でセーフエリアを無視して物理画面基準で配置する
        .ignoresSafeArea()
        // 常にアイボリーのデザイン。ステータスバーも黒文字になる
        .preferredColorScheme(.light)
    }
}

/// WebView下部の常設ナビゲーションバー。
struct BottomBar: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        HStack(alignment: .center) {
            BarButton(title: "ホーム", systemImage: "house", path: "/")
            BarButton(title: "ログイン", systemImage: "person.crop.circle", path: AppConfig.loginPath)
            BarButton(title: "新規登録", systemImage: "person.badge.plus", path: AppConfig.registerPath)
            BarButton(title: "注文履歴", systemImage: "clock.arrow.circlepath", path: AppConfig.orderHistoryPath)
            Button {
                appState.showSettings = true
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "gearshape").font(.system(size: 20))
                    Text("設定").font(.caption2)
                }
                .frame(maxWidth: .infinity)
            }
            .foregroundStyle(.primary)
        }
        .frame(maxWidth: 620)           // iPhone Duo等の広い画面でボタンが離れすぎないよう上限
        .frame(maxWidth: .infinity)     // バーの背景自体は全幅
        .padding(.top, 8)
        .padding(.bottom, 4)
        .background(.regularMaterial)
        .overlay(Divider(), alignment: .top)
    }
}

/// 設定シート。App Store要件のため、アプリ内から退会(アカウント削除)を申請できる。
struct SettingsView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var showConfirm = false
    @State private var done = false

    var body: some View {
        NavigationView {
            List {
                Section(header: Text("アカウント")) {
                    Button {
                        logout()
                    } label: {
                        Label("ログアウト（最初の画面に戻る）", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                    Button(role: .destructive) {
                        showConfirm = true
                    } label: {
                        Label("退会（アカウント削除）を申請", systemImage: "trash")
                    }
                }
                Section(footer: Text("退会を申請すると、数営業日以内にアカウントと関連データを削除いたします。")) {
                    EmptyView()
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }
                }
            }
            .alert("退会（アカウント削除）を申請します", isPresented: $showConfirm) {
                Button("キャンセル", role: .cancel) {}
                Button("申請する", role: .destructive) { submit() }
            } message: {
                Text("この操作でアカウント削除を申請します。数営業日以内に削除いたします。よろしいですか？")
            }
            .alert("申請を受け付けました", isPresented: $done) {
                // 申請後はログアウトして Welcome へ戻る
                Button("OK") {
                    performLocalLogout()
                    dismiss()
                }
            } message: {
                Text("退会申請を受け付けました。削除完了までお待ちください。")
            }
        }
    }

    /// 退会申請: 申請送信 → 端末登録解除。完了アラートのOK後に ログアウト → 閉じる。
    private func submit() {
        let member = KeychainStore.loadMemberKey()
        let token = PushTokenStore.shared.deviceToken
        DeletionRequest.submit(memberKey: member, deviceToken: token)
        DeviceRegistration.unregister(memberKey: member, deviceToken: token)
        done = true
    }

    /// ログアウト: 端末登録を解除し、保存した認証情報とWebViewのログインCookieを消し、最初のWelcome画面に戻る。
    private func logout() {
        DeviceRegistration.unregister(
            memberKey: KeychainStore.loadMemberKey(),
            deviceToken: PushTokenStore.shared.deviceToken
        )
        performLocalLogout()
        dismiss()
    }

    private func performLocalLogout() {
        KeychainStore.clearCredentials()
        appState.memberKey = nil
        appState.pendingPath = nil
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let store = WKWebsiteDataStore.default()
        store.fetchDataRecords(ofTypes: types) { records in
            store.removeData(ofTypes: types, for: records) {}
        }
        appState.route = .welcome
    }
}

/// 退会申請を中継サーバーへ送信する。
enum DeletionRequest {
    static func submit(memberKey: String?, deviceToken: String?) {
        let url = AppConfig.relayBaseURL.appendingPathComponent("/account/deletion-request")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        DeviceRegistration.applyAppToken(&req)
        let body: [String: Any] = [
            "memberId": memberKey ?? "",
            "deviceToken": deviceToken ?? "",
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: req).resume()
    }
}

struct BarButton: View {
    let title: String
    let systemImage: String
    let path: String

    var body: some View {
        Button {
            DeepLinkInbox.shared.push(path)   // 検証 → pendingPath 経由で開く
        } label: {
            VStack(spacing: 3) {
                Image(systemName: systemImage).font(.system(size: 20))
                Text(title).font(.caption2)
            }
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(.primary)
    }
}

/// ロック画面(アイボリー・ミニマル)。Welcome画面と同じ背景・公式ロゴ・PRO SHOP キャプションに、
/// 黒塗りカプセルの「Face ID で解錠」ボタンを下部に配置。表示時に自動で生体認証を開始する。
/// パスコードへのフォールバックはシステムの Face ID シート側で提供される。
struct LockView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        ZStack {
            AnimatedIvoryBackground()

            VStack(spacing: 0) {
                Spacer()

                KemaLogoMark()

                Spacer()

                VStack(spacing: 14) {
                    Button {
                        unlock()
                    } label: {
                        Label("Face ID で解錠", systemImage: "faceid")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(KemaTheme.ivory)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 15)
                            .background(KemaTheme.ink, in: Capsule())
                    }
                }
                .frame(maxWidth: 440)   // iPhone Duo等の広い画面でボタンが間延びしないよう上限
                .padding(.horizontal, 40)
                .padding(.bottom, 60)
            }
            .frame(maxWidth: .infinity) // コンテンツは物理画面の中央寄せ
        }
        .ignoresSafeArea() // Duo内側画面でも物理画面の中央に揃える
        .preferredColorScheme(.light)
        .onAppear { unlock() }
    }

    private func unlock() {
        BiometricGate.authenticate { success in
            if success { appState.route = .web }
        }
    }
}

// MARK: - お知らせ(News)
// =====================================================================================
// 中継サーバーの GET /news(data/news.json)を取得し、
//  ・WebView 右下に浮かぶガラスのベル(未読バッジ・揺れ・触覚)
//  ・ベル → シートのズーム変形で開くお知らせ一覧 / 詳細
//  ・重要なお知らせの起動時カード(1件につき1回)
//  ・Welcome 画面の「最新1行」
// を表示する。Xcode プロジェクトは既存8ファイルのみをコンパイルするため、このファイル内にまとめている。
// 既読管理は UserDefaults。ロゴ画像は使わない(ベルは独自のアイコン)。
// =====================================================================================

/// お知らせ1件(サーバーの正規化済みスキーマ)。欠けた任意項目には既定値を入れる。
struct NewsItem: Codable, Identifiable, Hashable {
    let id: String
    let date: String          // "2026-11-27"
    let category: String
    let title: String
    let body: String
    let imageUrl: String?
    let important: Bool
    let linkUrl: String?

    enum CodingKeys: String, CodingKey { case id, date, category, title, body, imageUrl, important, linkUrl }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        date = (try? c.decodeIfPresent(String.self, forKey: .date)) ?? ""
        category = (try? c.decodeIfPresent(String.self, forKey: .category)) ?? "お知らせ"
        body = (try? c.decodeIfPresent(String.self, forKey: .body)) ?? ""
        imageUrl = try? c.decodeIfPresent(String.self, forKey: .imageUrl)
        important = (try? c.decodeIfPresent(Bool.self, forKey: .important)) ?? false
        linkUrl = try? c.decodeIfPresent(String.self, forKey: .linkUrl)
    }

    /// "2026-11-27" → "2026.11.27"
    var displayDate: String { String(date.prefix(10)).replacingOccurrences(of: "-", with: ".") }
    /// "2026-11-27" → "11.27"
    var shortDate: String {
        let parts = date.prefix(10).split(separator: "-")
        return parts.count == 3 ? "\(parts[1]).\(parts[2])" : displayDate
    }

    /// 画像URL: https の絶対URL、または中継サーバーの /assets/... パス
    var imageURL: URL? {
        guard let s = imageUrl?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasPrefix("/") { return URL(string: s, relativeTo: AppConfig.relayBaseURL)?.absoluteURL }
        guard let u = URL(string: s), u.scheme?.lowercased() == "https" else { return nil }
        return u
    }

    /// 「詳しく見る」の行き先(https のみ)
    var linkURL: URL? {
        guard let s = linkUrl?.trimmingCharacters(in: .whitespaces), !s.isEmpty,
              let u = URL(string: s), u.scheme?.lowercased() == "https" else { return nil }
        return u
    }
}

/// { "version": 1, "items": [...] }。壊れた1件があっても他は読む。
private struct NewsFeed: Decodable {
    let items: [NewsItem]
    private struct Skip: Decodable { init(from decoder: Decoder) throws {} }
    enum CodingKeys: String, CodingKey { case items }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var arr = try c.nestedUnkeyedContainer(forKey: .items)
        var out: [NewsItem] = []
        while !arr.isAtEnd {
            if let item = try? arr.decode(NewsItem.self) {
                out.append(item)
            } else {
                _ = try? arr.decode(Skip.self)
            }
        }
        items = out
    }
}

/// お知らせの取得・既読管理・表示状態。通知(AppDelegate)からも触るためシングルトン。
@MainActor
final class NewsStore: ObservableObject {
    static let shared = NewsStore()

    @Published private(set) var items: [NewsItem] = []
    @Published private(set) var readIDs: Set<String>
    @Published private(set) var isLoading = false
    @Published private(set) var loadFailed = false
    /// 新着を受け取るたびに +1(ベルが揺れる合図)
    @Published private(set) var ringToken = 0

    // 表示状態
    @Published var showList = false
    @Published var path: [NewsItem] = []
    /// ズーム遷移の起点("newsBell" / "welcomeLine" / "launchCard")
    @Published var zoomSource = "newsBell"
    /// 通知タップで開くよう依頼されたお知らせID(解錠後に開く)
    @Published var pendingOpenID: String?

    private var knownIDs: Set<String>
    private var launchShownIDs: Set<String>
    private var lastFetch: Date?
    private let defaults = UserDefaults.standard

    private enum Key {
        static let read = "news.readIDs"
        static let known = "news.knownIDs"
        static let launchShown = "news.launchShownIDs"
        static let etag = "news.etag"
    }

    private static var cacheURL: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("kema-news.json")
    }

    private init() {
        readIDs = Set(UserDefaults.standard.stringArray(forKey: Key.read) ?? [])
        knownIDs = Set(UserDefaults.standard.stringArray(forKey: Key.known) ?? [])
        launchShownIDs = Set(UserDefaults.standard.stringArray(forKey: Key.launchShown) ?? [])
        // 前回取得分を先に表示(オフラインでも見られる)
        if let data = try? Data(contentsOf: Self.cacheURL),
           let feed = try? JSONDecoder().decode(NewsFeed.self, from: data) {
            items = feed.items
        }
    }

    // MARK: 派生値
    var unreadCount: Int { items.filter { !readIDs.contains($0.id) }.count }
    func isUnread(_ item: NewsItem) -> Bool { !readIDs.contains(item.id) }
    var latest: NewsItem? { items.first }

    /// 起動時カードの候補: 重要・未読・まだカードを出していない、の最新1件
    var launchCandidate: NewsItem? {
        items.first { $0.important && !readIDs.contains($0.id) && !launchShownIDs.contains($0.id) }
    }
    /// 起動時カード用:未読の件数
    var newCount: Int { unreadCount }

    // MARK: 取得
    /// 取得(force でなければ60秒以内の再取得は省略)。ETag で変更が無ければ 304 で済ませる。
    func refresh(force: Bool = false) async {
        if isLoading { return }
        if !force, let last = lastFetch, Date().timeIntervalSince(last) < 60 { return }
        isLoading = true
        defer { isLoading = false }

        var req = URLRequest(url: AppConfig.relayBaseURL.appendingPathComponent("news"),
                             cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if !items.isEmpty, let etag = defaults.string(forKey: Key.etag) {
            req.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else { return }
            lastFetch = Date()
            if http.statusCode == 304 {
                loadFailed = false
                return
            }
            guard http.statusCode == 200 else {
                loadFailed = items.isEmpty
                return
            }
            let feed = try JSONDecoder().decode(NewsFeed.self, from: data)
            apply(feed.items)
            try? data.write(to: Self.cacheURL, options: .atomic)
            if let etag = http.value(forHTTPHeaderField: "ETag") {
                defaults.set(etag, forKey: Key.etag)
            }
            loadFailed = false
        } catch {
            loadFailed = items.isEmpty
            print("お知らせ取得失敗: \(error.localizedDescription)")
        }
    }

    private func apply(_ newItems: [NewsItem]) {
        let ids = Set(newItems.map(\.id))
        let arrived = newItems.filter { !knownIDs.contains($0.id) && !readIDs.contains($0.id) }
        items = newItems
        // 消えたお知らせの記録は捨てる(UserDefaults が増え続けないように)
        readIDs.formIntersection(ids)
        launchShownIDs.formIntersection(ids)
        knownIDs = ids
        persist()
        if !arrived.isEmpty { ringToken += 1 }
    }

    private func persist() {
        defaults.set(Array(readIDs), forKey: Key.read)
        defaults.set(Array(knownIDs), forKey: Key.known)
        defaults.set(Array(launchShownIDs), forKey: Key.launchShown)
    }

    // MARK: 既読
    func markRead(_ item: NewsItem) {
        guard !readIDs.contains(item.id) else { return }
        readIDs.insert(item.id)
        persist()
    }

    func markAllRead() {
        readIDs.formUnion(items.map(\.id))
        persist()
    }

    func markLaunchShown(_ item: NewsItem) {
        launchShownIDs.insert(item.id)
        persist()
    }

    // MARK: 表示
    func openList(from source: String) {
        zoomSource = source
        path = []
        showList = true
    }

    /// 指定IDのお知らせを詳細まで開く(無ければ取得し直してから)
    func open(id: String) async {
        if items.first(where: { $0.id == id }) == nil {
            await refresh(force: true)
        }
        zoomSource = "none"
        if let item = items.first(where: { $0.id == id }) {
            path = [item]
        } else {
            path = []
        }
        showList = true
    }

    /// 通知の newsId を受け取る(英数字・-・_ のみ)
    nonisolated static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}

// MARK: お知らせ - 色・ガラス

enum NewsStyle {
    private static func rgb(_ r: Int, _ g: Int, _ b: Int) -> Color {
        Color(red: Double(r) / 255.0, green: Double(g) / 255.0, blue: Double(b) / 255.0)
    }
    static let champagne     = rgb(0xd9, 0xb7, 0x7a)  // #d9b77a
    static let champagneLite = rgb(0xf6, 0xe2, 0xae)  // #f6e2ae
    static let champagneDeep = rgb(0xb0, 0x88, 0x40)  // #b08840
    static let goldText      = rgb(0x8a, 0x6a, 0x34)  // #8a6a34
    static let subText       = rgb(0x6a, 0x5f, 0x50)  // #6a5f50
    static let hairline      = rgb(0x1a, 0x16, 0x12).opacity(0.09)

    static var goldGradient: LinearGradient {
        LinearGradient(colors: [champagneLite, champagne, champagneDeep],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// 和文見出し(ヒラギノ明朝。無ければシステムのセリフ体)
    static func mincho(_ size: CGFloat, bold: Bool = true) -> Font {
        .custom(bold ? "HiraMinProN-W6" : "HiraMinProN-W3", size: size)
    }
    /// 欧文・数字(New York 系のセリフ体)
    static func serif(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
}

/// iOS 18〜25: すりガラス + 金の縁取り光。
private struct KemaGlassFallback<S: Shape>: View {
    let shape: S
    let dark: Bool

    var body: some View {
        ZStack {
            if dark {
                shape.fill(LinearGradient(colors: [KemaTheme.ink.opacity(0.80), KemaTheme.ink.opacity(0.92)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
            } else {
                shape.fill(.ultraThinMaterial)
                shape.fill(LinearGradient(colors: [Color.white.opacity(0.42), Color.white.opacity(0.08), NewsStyle.champagneLite.opacity(0.22)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            shape.stroke(
                LinearGradient(colors: [Color.white.opacity(dark ? 0.35 : 0.95), NewsStyle.champagne.opacity(0.7),
                                        Color.white.opacity(0.15), Color.white.opacity(dark ? 0.25 : 0.7)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 0.8)
        }
        .shadow(color: Color(red: 0.27, green: 0.19, blue: 0.05).opacity(dark ? 0.30 : 0.20), radius: 12, x: 0, y: 8)
    }
}

extension View {
    /// ボタン用のガラス素材。iOS 26 以降は本物の Liquid Glass、それ以前はすりガラス。
    @ViewBuilder
    func kemaGlass<S: Shape>(in shape: S, dark: Bool = false, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            let base: Glass = dark ? Glass.regular.tint(KemaTheme.ink.opacity(0.82))
                                   : Glass.regular.tint(KemaTheme.ivory.opacity(0.18))
            self.glassEffect(interactive ? base.interactive() : base, in: shape)
        } else {
            self.background(KemaGlassFallback(shape: shape, dark: dark))
        }
    }

    /// ズーム遷移(視差効果を減らす設定では通常の遷移)
    @ViewBuilder
    func newsZoomTransition(sourceID: String, in ns: Namespace.ID, enabled: Bool) -> some View {
        if enabled {
            self.navigationTransition(.zoom(sourceID: sourceID, in: ns))
        } else {
            self
        }
    }
}

// MARK: お知らせ - ベルのマーク

/// KEMA のベル: 細い線の本体 + 内側の細いキーライン(ロゴの二重線に呼応)+ 金のクラッパー。
/// 座標は 28×28 の設計値をそのまま拡大縮小する。
private struct BellBodyShape: Shape {
    var inset: CGFloat = 1   // 1 = 外形, 0.7 = 内側のキーライン

    func path(in rect: CGRect) -> Path {
        let s = rect.width / 28
        let cx: CGFloat = 14, cy: CGFloat = 13
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + (cx + (x - cx) * inset) * s,
                    y: rect.minY + (cy + (y - cy) * inset) * s)
        }
        var path = Path()
        path.move(to: p(14, 4.4))
        path.addCurve(to: p(7.5, 10.8), control1: p(10.2, 4.4), control2: p(7.5, 7.1))
        path.addLine(to: p(7.5, 14.1))
        path.addCurve(to: p(5.7, 18.5), control1: p(7.5, 15.9), control2: p(6.9, 17.2))
        path.addCurve(to: p(6.2, 19.6), control1: p(5.3, 18.9), control2: p(5.6, 19.6))
        path.addLine(to: p(21.8, 19.6))
        path.addCurve(to: p(22.3, 18.5), control1: p(22.4, 19.6), control2: p(22.7, 18.9))
        path.addCurve(to: p(20.5, 14.1), control1: p(21.1, 17.2), control2: p(20.5, 15.9))
        path.addLine(to: p(20.5, 10.8))
        path.addCurve(to: p(14, 4.4), control1: p(20.5, 7.1), control2: p(17.8, 4.4))
        path.closeSubpath()
        if inset == 1 {
            path.move(to: p(14, 4.4))
            path.addLine(to: p(14, 2.6))
        }
        return path
    }
}

/// ベルのグリフ。angle(度)で上端を支点に揺れ、クラッパーは少し遅れて逆に振れる。
struct KemaBellGlyph: View {
    var size: CGFloat = 28
    var angle: Double = 0
    var clapperAngle: Double = 0
    var color: Color = KemaTheme.ink

    var body: some View {
        let s = size / 28
        ZStack {
            BellBodyShape()
                .stroke(color, style: StrokeStyle(lineWidth: max(1.2, 1.5 * s * 0.9), lineCap: .round, lineJoin: .round))
            BellBodyShape(inset: 0.7)
                .stroke(color.opacity(0.38), lineWidth: 0.8)
            // 金のクラッパー
            Circle()
                .fill(NewsStyle.goldGradient)
                .frame(width: 3.8 * s, height: 3.8 * s)
                .position(x: 14 * s, y: 22.9 * s)
                .rotationEffect(.degrees(clapperAngle), anchor: UnitPoint(x: 0.5, y: 5.0 / 28))
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(angle), anchor: UnitPoint(x: 0.5, y: 2.6 / 28))
        .accessibilityHidden(true)
    }
}

/// 未読バッジ(シャンパンゴールド)
struct NewsBadge: View {
    let count: Int
    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(.system(size: 12, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(KemaTheme.ink)
            .padding(.horizontal, 6)
            .frame(minWidth: 21, minHeight: 21)
            .background(Capsule().fill(NewsStyle.goldGradient))
            .overlay(Capsule().stroke(KemaTheme.ivory, lineWidth: 2.5))
            .shadow(color: NewsStyle.champagneDeep.opacity(0.45), radius: 4, x: 0, y: 3)
    }
}

/// 押すとガラスが沈み、少し明るくなるボタンスタイル
struct GlassPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .brightness(configuration.isPressed ? 0.05 : 0)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// WebView の上に浮かぶガラスのベル(案A: Glass Orb)。
/// 新着を受け取ると: バッジがポンと出る → ベルが減衰しながら揺れる + 金の波紋2回 + やわらかい触覚。
struct NewsBellButton: View {
    @ObservedObject private var news = NewsStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let namespace: Namespace.ID

    @State private var ringStart: Date?

    var body: some View {
        let unread = news.unreadCount
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            news.openList(from: "newsBell")
        } label: {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: ringStart == nil)) { ctx in
                let t = ringStart.map { ctx.date.timeIntervalSince($0) } ?? 99
                ZStack {
                    // 金の波紋(2回)
                    ForEach(0..<2, id: \.self) { i in
                        let q = min(max((t - Double(i) * 0.38) / 1.0, 0), 1)
                        Circle()
                            .stroke(NewsStyle.champagne.opacity(0.9), lineWidth: 1.5)
                            .frame(width: 58, height: 58)
                            .scaleEffect(1 + (1 - pow(1 - q, 3)) * 1.1)
                            .opacity(q > 0 && q < 1 ? (1 - q) * 0.8 : 0)
                    }
                    Color.clear
                        .frame(width: 58, height: 58)
                        .kemaGlass(in: Circle(), interactive: true)
                    KemaBellGlyph(size: 28, angle: Self.swing(t), clapperAngle: -Self.swing(t - 0.09) * 1.5)
                }
                .frame(width: 58, height: 58)
            }
            .overlay(alignment: .topTrailing) {
                if unread > 0 {
                    NewsBadge(count: unread)
                        .offset(x: 6, y: -4)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.2).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.38, dampingFraction: 0.5), value: unread > 0)
            .contentShape(Circle())
        }
        .buttonStyle(GlassPressStyle())
        .matchedTransitionSource(id: "newsBell", in: namespace)
        .accessibilityLabel(unread > 0 ? "お知らせ 未読\(unread)件" : "お知らせ")
        .onChange(of: news.ringToken) { _, _ in ring() }
        // 未読があれば、起動後に最初にベルが出たとき1回だけ揺らす(解錠のたびには揺らさない)
        .onAppear { if news.unreadCount > 0, !Self.didRingThisSession { ring() } }
    }

    /// 減衰振動(度)。t<0 や 1.5秒以降は 0。
    static func swing(_ t: Double) -> Double {
        guard t > 0, t < 1.5 else { return 0 }
        return 22 * exp(-3.1 * t) * sin(2 * .pi * 3.1 * t)
    }

    @MainActor private static var didRingThisSession = false

    private func ring() {
        Self.didRingThisSession = true
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        guard !reduceMotion else { return }
        let start = Date()
        ringStart = start
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.7) {
            if ringStart == start { ringStart = nil }
        }
    }
}

// MARK: お知らせ - 一覧シート

struct NewsListView: View {
    @ObservedObject private var news = NewsStore.shared
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var rowNS
    @State private var category: String?   // nil = すべて
    @State private var appeared = false

    private static let categoryOrder = ["重要", "新商品", "講習会", "営業日", "配送", "キャンペーン"]

    private var categories: [String] {
        var seen: [String] = []
        for c in Self.categoryOrder where news.items.contains(where: { $0.category == c }) { seen.append(c) }
        for item in news.items where !seen.contains(item.category) { seen.append(item.category) }
        return seen
    }

    private var filtered: [NewsItem] {
        guard let category else { return news.items }
        return news.items.filter { $0.category == category }
    }

    /// 上段の大きなカード: 未読の重要 → 最新
    private var featured: NewsItem? {
        filtered.first { $0.important && news.isUnread($0) } ?? filtered.first
    }

    var body: some View {
        NavigationStack(path: $news.path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                        .appear(appeared, index: 0, reduceMotion: reduceMotion)
                    if !news.items.isEmpty {
                        chips
                            .padding(.top, 18)
                            .appear(appeared, index: 1, reduceMotion: reduceMotion)
                    }
                    content
                }
                .padding(.bottom, 40)
            }
            .refreshable { await news.refresh(force: true) }
            .background(IvoryBackground())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: NewsItem.self) { item in
                NewsDetailView(item: item)
                    .environmentObject(appState)
                    .newsZoomTransition(sourceID: item.id, in: rowNS, enabled: !reduceMotion)
            }
        }
        .tint(KemaTheme.ink)
        .preferredColorScheme(.light)
        .task { await news.refresh() }
        .onAppear {
            if reduceMotion { appeared = true } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { appeared = true }
            }
        }
    }

    // 見出し + 閉じる
    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("お知らせ")
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(3.5)
                    .foregroundStyle(KemaTheme.gold)
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text("News ")
                    Text("&").italic().foregroundStyle(NewsStyle.goldText)
                    Text(" Notes")
                }
                .font(NewsStyle.serif(42))
                .foregroundStyle(KemaTheme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(KemaTheme.ink)
                    .frame(width: 40, height: 40)
                    .kemaGlass(in: Circle(), interactive: true)
            }
            .buttonStyle(GlassPressStyle())
            .accessibilityLabel("閉じる")
        }
        .padding(.horizontal, 24)
        .padding(.top, 26)
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: "すべて", value: nil)
                ForEach(categories, id: \.self) { c in chip(title: c, value: c) }
            }
            .padding(.horizontal, 24)
        }
    }

    private func chip(title: String, value: String?) -> some View {
        let on = category == value
        return Button {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { category = value }
        } label: {
            HStack(spacing: 6) {
                if value == "重要" {
                    Circle().fill(NewsStyle.goldGradient).frame(width: 6, height: 6)
                }
                Text(title).font(.system(size: 12, weight: .bold))
            }
            .foregroundStyle(on ? KemaTheme.ivory : KemaTheme.ink.opacity(0.8))
            .padding(.horizontal, 15)
            .frame(height: 34)
            .background(
                Capsule().fill(on ? KemaTheme.ink : Color.white.opacity(0.55))
                    .shadow(color: KemaTheme.ink.opacity(on ? 0.25 : 0), radius: 7, x: 0, y: 6)
            )
            .overlay(Capsule().stroke(KemaTheme.ink.opacity(on ? 0 : 0.09), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var content: some View {
        if news.items.isEmpty {
            VStack(spacing: 14) {
                if news.isLoading {
                    ProgressView().tint(KemaTheme.gold)
                } else {
                    KemaBellGlyph(size: 44, color: KemaTheme.ink.opacity(0.35))
                    Text(news.loadFailed ? "お知らせを読み込めませんでした" : "お知らせはまだありません")
                        .font(NewsStyle.mincho(15, bold: false))
                        .foregroundStyle(NewsStyle.subText)
                    if news.loadFailed {
                        Button("再読み込み") { Task { await news.refresh(force: true) } }
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(KemaTheme.gold)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 120)
        } else {
            if let featured {
                bento(featured)
                    .padding(.top, 18)
                    .padding(.horizontal, 24)
            }
            HStack(alignment: .firstTextBaseline) {
                Text("最新のお知らせ")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(2.2)
                    .foregroundStyle(NewsStyle.subText)
                Spacer()
                if news.unreadCount > 0 {
                    Button("すべて既読にする") {
                        withAnimation(.easeOut(duration: 0.25)) { news.markAllRead() }
                    }
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(KemaTheme.gold)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 4)
            .appear(appeared, index: 5, reduceMotion: reduceMotion)

            LazyVStack(spacing: 0) {
                ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, item in
                    NavigationLink(value: item) {
                        NewsRow(item: item, unread: news.isUnread(item))
                    }
                    .buttonStyle(.plain)
                    .matchedTransitionSource(id: item.id, in: rowNS)
                    .appear(appeared, index: 6 + min(idx, 8), reduceMotion: reduceMotion)
                }
            }
            .padding(.horizontal, 24)

            Text("新しいお知らせはベルのマークでお知らせします")
                .font(.system(size: 10))
                .tracking(1.2)
                .foregroundStyle(NewsStyle.subText.opacity(0.7))
                .frame(maxWidth: .infinity)
                .padding(.top, 24)
        }
    }

    /// ビルトレイアウト: 大きなカード + 未読数 + 最終更新
    private func bento(_ item: NewsItem) -> some View {
        HStack(spacing: 10) {
            NavigationLink(value: item) {
                ZStack(alignment: .bottomLeading) {
                    NewsImage(url: item.imageURL)
                    LinearGradient(colors: [KemaTheme.ivory.opacity(0), KemaTheme.ivory.opacity(0.92)],
                                   startPoint: .center, endPoint: .bottom)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.title)
                            .font(NewsStyle.mincho(15.5))
                            .foregroundStyle(KemaTheme.ink)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(item.displayDate)
                            .font(NewsStyle.serif(12).italic())
                            .foregroundStyle(NewsStyle.goldText)
                    }
                    .padding(14)
                }
                .overlay(alignment: .topLeading) {
                    Text(item.category)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(KemaTheme.ink)
                        .padding(.horizontal, 11)
                        .frame(height: 24)
                        .kemaGlass(in: Capsule())
                        .padding(12)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 176)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .shadow(color: NewsStyle.champagneDeep.opacity(0.18), radius: 13, x: 0, y: 12)
            }
            .buttonStyle(.plain)
            .matchedTransitionSource(id: item.id, in: rowNS)
            .appear(appeared, index: 2, reduceMotion: reduceMotion, scale: 0.94)

            VStack(spacing: 10) {
                // 未読数
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(LinearGradient(colors: [Color(red: 0.165, green: 0.137, blue: 0.106), KemaTheme.ink],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    Text("\(news.unreadCount)")
                        .font(NewsStyle.serif(42))
                        .foregroundStyle(KemaTheme.ivory)
                        .contentTransition(.numericText())
                        .padding(.leading, 14).padding(.top, 6)
                    Text("UNREAD")
                        .font(.system(size: 8.5, weight: .bold)).tracking(2.4)
                        .foregroundStyle(NewsStyle.champagne)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.leading, 15).padding(.bottom, 11)
                    KemaBellGlyph(size: 18, color: KemaTheme.ivory.opacity(0.85))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(12)
                }
                .shadow(color: KemaTheme.ink.opacity(0.3), radius: 12, x: 0, y: 12)
                .appear(appeared, index: 3, reduceMotion: reduceMotion, scale: 0.92)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("未読 \(news.unreadCount)件")

                // 最終更新
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(LinearGradient(colors: [Color(red: 0.94, green: 0.86, blue: 0.69), Color(red: 0.84, green: 0.70, blue: 0.46)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    Text(news.latest?.shortDate ?? "--")
                        .font(NewsStyle.serif(28, weight: .medium))
                        .foregroundStyle(Color(red: 0.165, green: 0.125, blue: 0.07))
                        .padding(.leading, 14).padding(.top, 9)
                    Text("最終更新")
                        .font(.system(size: 10, weight: .bold)).tracking(1.4)
                        .foregroundStyle(Color(red: 0.165, green: 0.125, blue: 0.07))
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.leading, 15).padding(.bottom, 11)
                }
                .shadow(color: NewsStyle.champagneDeep.opacity(0.28), radius: 12, x: 0, y: 12)
                .appear(appeared, index: 4, reduceMotion: reduceMotion, scale: 0.92)
            }
            .frame(width: 124, height: 176)
        }
    }
}

/// 一覧の1行
struct NewsRow: View {
    let item: NewsItem
    let unread: Bool

    var body: some View {
        HStack(spacing: 13) {
            NewsImage(url: item.imageURL, compact: true)
                .frame(width: 58, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: NewsStyle.champagneDeep.opacity(0.16), radius: 7, x: 0, y: 6)
                .saturation(unread ? 1 : 0.5)
                .opacity(unread ? 1 : 0.8)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(item.category)
                        .font(.system(size: 9.5, weight: .bold)).tracking(2)
                        .foregroundStyle(KemaTheme.gold)
                    Spacer()
                    Text(item.displayDate)
                        .font(NewsStyle.serif(12).italic())
                        .foregroundStyle(NewsStyle.subText.opacity(0.8))
                }
                Text(item.title)
                    .font(NewsStyle.mincho(14.5, bold: unread))
                    .foregroundStyle(unread ? KemaTheme.ink : NewsStyle.subText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(KemaTheme.ink.opacity(0.35))
        }
        .padding(.vertical, 13)
        .overlay(alignment: .leading) {
            if unread {
                Circle()
                    .fill(NewsStyle.goldGradient)
                    .frame(width: 8, height: 8)
                    .shadow(color: NewsStyle.champagne.opacity(0.9), radius: 4)
                    .offset(x: -15)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(NewsStyle.hairline).frame(height: 1) }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(unread ? "未読" : "")
    }
}

/// お知らせ画像(無い/読めない時はシャンパンのグラデーション + ベル)
struct NewsImage: View {
    let url: URL?
    var compact = false

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.91, green: 0.86, blue: 0.76), Color(red: 0.80, green: 0.71, blue: 0.53)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if let url {
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.3))) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        placeholderBell
                    }
                }
            } else {
                placeholderBell
            }
        }
        .clipped()
    }

    private var placeholderBell: some View {
        KemaBellGlyph(size: compact ? 22 : 54, color: KemaTheme.ink.opacity(0.22))
    }
}

// MARK: お知らせ - 詳細

struct NewsDetailView: View {
    let item: NewsItem
    @ObservedObject private var news = NewsStore.shared
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 10) {
                        Text(item.category)
                            .font(.system(size: 10.5, weight: .bold)).tracking(1)
                            .foregroundStyle(KemaTheme.ivory)
                            .padding(.horizontal, 12)
                            .frame(height: 26)
                            .background(Capsule().fill(KemaTheme.ink))
                        Text(item.displayDate)
                            .font(NewsStyle.serif(13, weight: .medium).italic())
                            .tracking(1.6)
                            .foregroundStyle(NewsStyle.goldText)
                    }
                    Text(item.title)
                        .font(NewsStyle.mincho(25))
                        .lineSpacing(6)
                        .foregroundStyle(KemaTheme.ink)
                        .padding(.top, 14)
                        .fixedSize(horizontal: false, vertical: true)
                    Rectangle()
                        .fill(LinearGradient(colors: [NewsStyle.champagne, NewsStyle.champagne.opacity(0)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(height: 1)
                        .padding(.vertical, 18)
                    Text(item.body)
                        .font(.system(size: 15))
                        .lineSpacing(9)
                        .foregroundStyle(Color(red: 0.23, green: 0.20, blue: 0.17))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 26)
                .padding(.top, 24)
                .padding(.bottom, item.linkURL == nil ? 40 : 110)
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared || reduceMotion ? 0 : 30)
                .blur(radius: appeared || reduceMotion ? 0 : 8)
            }
        }
        .ignoresSafeArea(edges: .top)
        .background(IvoryBackground())
        .toolbar(.hidden, for: .navigationBar)
        .overlay(alignment: .top) { topButtons }
        .overlay(alignment: .bottom) { cta }
        .onAppear {
            news.markRead(item)
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.6, dampingFraction: 0.85).delay(0.25)) {
                appeared = true
            }
        }
    }

    private var hero: some View {
        NewsImage(url: item.imageURL)
            .frame(height: 326)
            .frame(maxWidth: .infinity)
            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 34, bottomTrailingRadius: 34, style: .continuous))
            .shadow(color: NewsStyle.champagneDeep.opacity(0.18), radius: 15, x: 0, y: 10)
            .accessibilityHidden(true)
    }

    private var topButtons: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(KemaTheme.ink)
                    .frame(width: 42, height: 42)
                    .kemaGlass(in: Circle(), interactive: true)
            }
            .buttonStyle(GlassPressStyle())
            .accessibilityLabel("戻る")
            Spacer()
            ShareLink(item: shareText) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(KemaTheme.ink)
                    .frame(width: 42, height: 42)
                    .kemaGlass(in: Circle(), interactive: true)
            }
            .buttonStyle(GlassPressStyle())
            .accessibilityLabel("共有")
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .scaleEffect(appeared || reduceMotion ? 1 : 0.6)
        .opacity(appeared ? 1 : 0)
    }

    @ViewBuilder
    private var cta: some View {
        if let link = item.linkURL {
            Button { open(link) } label: {
                HStack(spacing: 10) {
                    Text("詳しく見る")
                        .font(.system(size: 15, weight: .bold))
                        .tracking(2)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(NewsStyle.champagne)
                }
                .foregroundStyle(KemaTheme.ivory)
                .frame(maxWidth: .infinity)
                .frame(height: 58)
                .kemaGlass(in: Capsule(), dark: true, interactive: true)
            }
            .buttonStyle(GlassPressStyle())
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
            .offset(y: appeared || reduceMotion ? 0 : 90)
            .opacity(appeared ? 1 : 0)
        }
    }

    private var shareText: String {
        var s = "【KEMA PRO SHOP】\(item.title)"
        if let link = item.linkURL { s += "\n\(link.absoluteString)" }
        return s
    }

    /// ショップのURLならアプリ内のWebViewで、それ以外はSafariで開く
    private func open(_ url: URL) {
        if AppConfig.isShopURL(url) {
            news.showList = false
            if appState.route == .welcome {
                appState.open(path: url.absoluteString)
            } else {
                DeepLinkInbox.shared.push(url.absoluteString)
            }
        } else {
            openURL(url)
        }
    }
}

// MARK: お知らせ - 起動時カード

/// 重要なお知らせを、起動(解錠)後に1回だけカードで表示する。
struct NewsLaunchCard: View {
    let item: NewsItem
    let count: Int
    let onOpen: () -> Void
    let onLater: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        ZStack {
            Color.black.opacity(shown ? 0.45 : 0)
                .ignoresSafeArea()
                .onTapGesture { close(onLater) }

            VStack(spacing: 22) {
                ZStack(alignment: .bottom) {
                    // 後ろに重なるカード(件数が複数の時)
                    if count > 1 {
                        RoundedRectangle(cornerRadius: 34, style: .continuous)
                            .fill(KemaTheme.ivory.opacity(0.42))
                            .padding(.horizontal, 32)
                            .offset(y: 26)
                        RoundedRectangle(cornerRadius: 34, style: .continuous)
                            .fill(KemaTheme.ivory.opacity(0.72))
                            .padding(.horizontal, 16)
                            .offset(y: 13)
                    }
                    card
                }
                Button { close(onLater) } label: {
                    Text("あとで見る")
                        .font(.system(size: 13, weight: .bold))
                        .tracking(2.6)
                        .foregroundStyle(Color.white.opacity(0.9))
                        .padding(.vertical, 8).padding(.horizontal, 20)
                }
                .padding(.top, count > 1 ? 18 : 0)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: 440)
            .offset(y: shown || reduceMotion ? 0 : 60)
            .scaleEffect(shown || reduceMotion ? 1 : 0.94)
            .opacity(shown ? 1 : 0)
        }
        .onAppear {
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.55, dampingFraction: 0.78)) { shown = true }
        }
        .preferredColorScheme(.light)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            NewsImage(url: item.imageURL)
                .frame(height: 220)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .overlay(alignment: .bottomLeading) {
                    Text(item.category)
                        .font(.system(size: 11, weight: .bold)).tracking(1)
                        .foregroundStyle(KemaTheme.ink)
                        .padding(.horizontal, 14)
                        .frame(height: 28)
                        .kemaGlass(in: Capsule())
                        .padding(14)
                }
                .overlay(alignment: .topTrailing) {
                    Button { close(onLater) } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(KemaTheme.ink)
                            .frame(width: 36, height: 36)
                            .kemaGlass(in: Circle(), interactive: true)
                    }
                    .buttonStyle(GlassPressStyle())
                    .padding(12)
                    .accessibilityLabel("閉じる")
                }
                .padding(10)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    KemaBellGlyph(size: 20)
                    Text(count > 1 ? "NEW · \(count)件の新着" : "NEW")
                        .font(NewsStyle.serif(11, weight: .medium).italic())
                        .tracking(2.4)
                        .foregroundStyle(NewsStyle.goldText)
                }
                Text(item.title)
                    .font(NewsStyle.mincho(24))
                    .lineSpacing(5)
                    .foregroundStyle(KemaTheme.ink)
                    .lineLimit(3)
                    .padding(.top, 12)
                if !item.body.isEmpty {
                    Text(item.body)
                        .font(.system(size: 13))
                        .lineSpacing(6)
                        .foregroundStyle(Color(red: 0.29, green: 0.25, blue: 0.20))
                        .lineLimit(2)
                        .padding(.top, 10)
                }
                Button { close(onOpen) } label: {
                    HStack(spacing: 10) {
                        Text("詳しく見る").font(.system(size: 15, weight: .bold)).tracking(2)
                        Image(systemName: "arrow.right").font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(NewsStyle.champagne)
                    }
                    .foregroundStyle(KemaTheme.ivory)
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .background(Capsule().fill(KemaTheme.ink))
                    .shadow(color: KemaTheme.ink.opacity(0.3), radius: 11, x: 0, y: 10)
                }
                .buttonStyle(GlassPressStyle())
                .padding(.top, 20)
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 20)
        }
        .background(
            RoundedRectangle(cornerRadius: 34, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.98, green: 0.96, blue: 0.92), Color(red: 0.95, green: 0.91, blue: 0.84)],
                                     startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(0.45), radius: 35, x: 0, y: 30)
        )
    }

    private func close(_ action: @escaping () -> Void) {
        withAnimation(.easeOut(duration: 0.2)) { shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { action() }
    }
}

// MARK: お知らせ - Welcome 画面の最新1行

struct NewsLatestLine: View {
    let item: NewsItem
    let unread: Bool
    let namespace: Namespace.ID
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if unread {
                    Circle()
                        .fill(NewsStyle.goldGradient)
                        .frame(width: 9, height: 9)
                        .shadow(color: NewsStyle.champagne.opacity(0.9), radius: 5)
                    Text("NEW")
                        .font(NewsStyle.serif(11, weight: .medium).italic())
                        .tracking(2.2)
                        .foregroundStyle(NewsStyle.goldText)
                } else {
                    KemaBellGlyph(size: 18)
                }
                Text(item.title)
                    .font(NewsStyle.mincho(13))
                    .foregroundStyle(KemaTheme.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(KemaTheme.ink.opacity(0.5))
            }
            .padding(.horizontal, 18)
            .frame(height: 50)
            .kemaGlass(in: Capsule(), interactive: true)
        }
        .buttonStyle(GlassPressStyle())
        .matchedTransitionSource(id: "welcomeLine", in: namespace)
        .accessibilityLabel("最新のお知らせ: \(item.title)")
    }
}

// MARK: お知らせ - 表示アニメーションの補助

private struct AppearModifier: ViewModifier {
    let appeared: Bool
    let index: Int
    let reduceMotion: Bool
    let scale: CGFloat

    func body(content: Content) -> some View {
        content
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared || reduceMotion ? 0 : 18)
            .scaleEffect(appeared || reduceMotion ? 1 : scale)
            .blur(radius: appeared || reduceMotion ? 0 : 6)
            .animation(reduceMotion ? .easeOut(duration: 0.2)
                       : .spring(response: 0.55, dampingFraction: 0.85).delay(Double(index) * 0.06),
                       value: appeared)
    }
}

extension View {
    /// 一覧の項目が、少しずつ遅れてふわっと現れる
    func appear(_ appeared: Bool, index: Int, reduceMotion: Bool, scale: CGFloat = 1) -> some View {
        modifier(AppearModifier(appeared: appeared, index: index, reduceMotion: reduceMotion, scale: scale))
    }
}
