import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  lazy var flutterEngine = FlutterEngine(name: "readerq_engine")

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    flutterEngine.run()
    GeneratedPluginRegistrant.register(with: self.flutterEngine)
    DuoShellBridge.shared.configure(messenger: flutterEngine.binaryMessenger)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func application(
    _ application: UIApplication,
    configurationForConnecting connectingSceneSession: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    let config = UISceneConfiguration(
      name: "Default Configuration",
      sessionRole: connectingSceneSession.role
    )
    config.delegateClass = SceneDelegate.self
    return config
  }
}

// MARK: - SceneDelegate (iOS 27 UIScene + iPhone duo Vertical Bar Detection)

@objc(SceneDelegate)
class SceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?

  func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    guard let windowScene = scene as? UIWindowScene else { return }
    let window = UIWindow(windowScene: windowScene)

    if let appDelegate = UIApplication.shared.delegate as? AppDelegate {
      let flutterViewController = FlutterViewController(
        engine: appDelegate.flutterEngine,
        nibName: nil,
        bundle: nil
      )

      if #available(iOS 27.1, *),
         windowScene.traitCollection.verticalBarEdge != .unspecified {
        let duoTabController = ReaderQDuoTabBarController(
          flutterViewController: flutterViewController
        )
        DuoShellBridge.shared.attachController(duoTabController)
        window.rootViewController = duoTabController
      } else {
        window.rootViewController = flutterViewController
      }
      appDelegate.window = window
    }

    self.window = window
    window.makeKeyAndVisible()
  }
}

// MARK: - MethodChannel Coordinator (`ai.qiuyang.readerq/duo_shell`)

final class DuoShellBridge {
  static let shared = DuoShellBridge()
  private init() {}

  private var channel: FlutterMethodChannel?
  private weak var duoControllerBox: AnyObject?

  func configure(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(
      name: "ai.qiuyang.readerq/duo_shell",
      binaryMessenger: messenger
    )
    ch.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "getInitialState":
        if #available(iOS 27.1, *),
           let ctrl = self.duoControllerBox as? ReaderQDuoTabBarController {
          result(ctrl.currentMetricsPayload())
        } else {
          result([
            "isVerticalBarActive": false,
            "verticalBarEdge": "none",
            "isUnfolded": false,
            "width": 0.0,
            "height": 0.0,
          ])
        }
      case "syncWorkspaceState":
        if #available(iOS 27.1, *),
           let ctrl = self.duoControllerBox as? ReaderQDuoTabBarController,
           let args = call.arguments as? [String: Any] {
          ctrl.applyWorkspaceState(args)
        }
        result(nil)
      case "setTabBarMinimized":
        if #available(iOS 27.1, *),
           let ctrl = self.duoControllerBox as? ReaderQDuoTabBarController,
           let args = call.arguments as? [String: Any],
           let minimized = args["minimized"] as? Bool {
          ctrl.applyScrollMinimization(minimized)
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = ch
  }

  @available(iOS 27.1, *)
  func attachController(_ controller: ReaderQDuoTabBarController) {
    self.duoControllerBox = controller
    DispatchQueue.main.async { [weak self] in
      self?.notifyMetricsChanged()
    }
  }

  func notifyMetricsChanged() {
    guard #available(iOS 27.1, *),
          let ctrl = duoControllerBox as? ReaderQDuoTabBarController else { return }
    channel?.invokeMethod("onShellMetricsChanged", arguments: ctrl.currentMetricsPayload())
  }

  func sendCommand(_ action: String, extra: [String: Any] = [:]) {
    var payload = extra
    payload["action"] = action
    channel?.invokeMethod("onNativeCommand", arguments: payload)
  }
}

// MARK: - Lightweight Slot Hosting Single Persistent FlutterViewController

@available(iOS 27.1, *)
final class DuoTabSlotViewController: UIViewController {
  let tabId: String
  weak var ownerTabController: ReaderQDuoTabBarController?

  init(tabId: String) {
    self.tabId = tabId
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    ownerTabController?.embedFlutterIfNeeded(into: self)
  }
}

// MARK: - iOS 27 Native Liquid Glass Vertical Tab & Action Bar Controller

@available(iOS 27.1, *)
final class ReaderQDuoTabBarController: UITabBarController, UITabBarControllerDelegate {
  private let flutterVC: FlutterViewController
  private var slotControllers: [String: DuoTabSlotViewController] = [:]
  private var navControllers: [String: UINavigationController] = [:]
  private var isApplyingFromFlutter = false
  private var lastReportedSignature = ""

  // Cached Flutter workspace state for building contextual vertical bar items
  private var activeTabId: String = "home"
  private var isReading: Bool = false
  private var isUnfoldedState: Bool = false
  private var viewMode: String = "reader"
  private var hasBlog: Bool = false
  private var isVideo: Bool = false
  private var inspectorTab: String = ""
  private var leftPageCollapsed: Bool = false
  private var isTtsPlaying: Bool = false
  private var isSyncing: Bool = false
  private var isPickerMode: Bool = false
  private var themeId: String = "light"

  private static let tabSpecs: [(id: String, title: String, icon: String, selectedIcon: String)] = [
    ("home", "首页", "safari", "safari.fill"),
    ("library", "文库", "tray.full", "tray.full.fill"),
    ("zen", "禅读", "sparkles", "sparkles"),
    ("review", "回顾", "flame", "flame.fill"),
    ("settings", "设置", "gearshape", "gearshape.fill"),
  ]

  init(flutterViewController: FlutterViewController) {
    self.flutterVC = flutterViewController
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    self.delegate = self
    self.mode = .tabBar
    self.tabBarMinimizeBehavior = .onScrollDown

    var builtTabs: [UITab] = []
    for spec in Self.tabSpecs {
      let slot = DuoTabSlotViewController(tabId: spec.id)
      slot.ownerTabController = self
      slot.navigationItem.largeTitleDisplayMode = .never
      slot.navigationItem.title = nil

      let nav = UINavigationController(rootViewController: slot)
      nav.navigationBar.prefersLargeTitles = false

      slotControllers[spec.id] = slot
      navControllers[spec.id] = nav

      let tab = UITab(
        title: spec.title,
        image: UIImage(systemName: spec.icon),
        identifier: spec.id
      ) { _ in
        return nav
      }
      tab.selectedImage = UIImage(systemName: spec.selectedIcon)
      tab.preferredPlacement = .fixed
      builtTabs.append(tab)
    }

    self.tabs = builtTabs
    if let firstSlot = slotControllers["home"] {
      embedFlutterIfNeeded(into: firstSlot)
    }
    rebuildVerticalBarItems()

    registerForTraitChanges(UITraitCollection.systemTraitsAffectingVerticalBarEdge) {
      (self: Self, _) in
      self.reportMetricsIfChanged()
      self.rebuildVerticalBarItems()
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    reportMetricsIfChanged()
  }

  func embedFlutterIfNeeded(into targetSlot: DuoTabSlotViewController) {
    guard flutterVC.parent !== targetSlot else { return }
    if flutterVC.parent != nil {
      flutterVC.willMove(toParent: nil)
      flutterVC.view.removeFromSuperview()
      flutterVC.removeFromParent()
    }
    targetSlot.addChild(flutterVC)
    flutterVC.view.frame = targetSlot.view.bounds
    flutterVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    targetSlot.view.addSubview(flutterVC.view)
    flutterVC.didMove(toParent: targetSlot)
  }

  // MARK: - UITabBarControllerDelegate

  func tabBarController(
    _ tabBarController: UITabBarController,
    shouldSelect viewController: UIViewController
  ) -> Bool {
    if let nav = viewController as? UINavigationController,
       let slot = nav.viewControllers.first as? DuoTabSlotViewController {
      embedFlutterIfNeeded(into: slot)
    }
    return true
  }

  func tabBarController(
    _ tabBarController: UITabBarController,
    shouldSelectTab tab: UITab
  ) -> Bool {
    if let slot = slotControllers[tab.identifier] {
      embedFlutterIfNeeded(into: slot)
    }
    return true
  }

  func tabBarController(
    _ tabBarController: UITabBarController,
    didSelectTab selectedTab: UITab,
    previousTab: UITab?
  ) {
    let tabId = selectedTab.identifier
    if let slot = slotControllers[tabId] {
      embedFlutterIfNeeded(into: slot)
    }
    guard !isApplyingFromFlutter else { return }
    activeTabId = tabId
    if isTabBarHidden {
      setTabBarHidden(false, animated: true)
    }
    DuoShellBridge.shared.sendCommand("select_tab", extra: ["tab": tabId])
    rebuildVerticalBarItems()
  }

  // MARK: - Metrics & Fold/Unfold/Edge Reporting

  func currentMetricsPayload() -> [String: Any] {
    let bounds = view.bounds
    let edgeEnum = traitCollection.verticalBarEdge
    let edgeStr: String
    switch edgeEnum {
    case .trailing:
      edgeStr = "trailing"
    case .leading:
      edgeStr = "leading"
    case .unspecified:
      edgeStr = "none"
    @unknown default:
      edgeStr = "trailing"
    }
    let active = edgeEnum != .unspecified
    let unfolded = active && bounds.width >= 620.0
    return [
      "isVerticalBarActive": active,
      "verticalBarEdge": edgeStr,
      "isUnfolded": unfolded,
      "width": Double(bounds.width),
      "height": Double(bounds.height),
    ]
  }

  private func reportMetricsIfChanged() {
    let payload = currentMetricsPayload()
    let sig = "\(payload["verticalBarEdge"] ?? "")|\(payload["isUnfolded"] ?? "")|\(Int(view.bounds.width))x\(Int(view.bounds.height))"
    guard sig != lastReportedSignature else { return }
    lastReportedSignature = sig
    DuoShellBridge.shared.notifyMetricsChanged()
  }

  // MARK: - Sync State From Flutter Riverpod

  func applyWorkspaceState(_ state: [String: Any]) {
    let nextTab = (state["navTab"] as? String) ?? activeTabId
    let normalizedTab = slotControllers[nextTab] != nil ? nextTab : "library"

    isReading = (state["isReading"] as? Bool) ?? false
    isUnfoldedState = (state["isUnfolded"] as? Bool) ?? (view.bounds.width >= 620.0)
    viewMode = (state["viewMode"] as? String) ?? "reader"
    hasBlog = (state["hasBlog"] as? Bool) ?? false
    isVideo = (state["isVideo"] as? Bool) ?? false
    inspectorTab = (state["inspectorTab"] as? String) ?? ""
    leftPageCollapsed = (state["leftPageCollapsed"] as? Bool) ?? false
    isTtsPlaying = (state["isTtsPlaying"] as? Bool) ?? false
    isSyncing = (state["isSyncing"] as? Bool) ?? false
    isPickerMode = (state["isPickerMode"] as? Bool) ?? false
    themeId = (state["themeId"] as? String) ?? "light"

    let isDark = (state["isDark"] as? Bool) ?? false
    overrideUserInterfaceStyle = isDark ? .dark : .light

    if let accentArgb = state["accentColor"] as? Int {
      let accent = Self.colorFromArgb(accentArgb)
      view.tintColor = accent
      tabBar.tintColor = accent
    }
    if let bgArgb = state["backgroundColor"] as? Int {
      let bg = Self.colorFromArgb(bgArgb)
      view.backgroundColor = bg
      for slot in slotControllers.values {
        slot.view.backgroundColor = bg
      }
    }

    if selectedTab?.identifier != normalizedTab,
       let targetTab = tab(forIdentifier: normalizedTab) {
      isApplyingFromFlutter = true
      if let slot = slotControllers[normalizedTab] {
        embedFlutterIfNeeded(into: slot)
      }
      selectedTab = targetTab
      isApplyingFromFlutter = false
    }
    activeTabId = normalizedTab

    // Restore tab bar immediately when leaving outer-screen reading or unfolding inner screen
    if (!isReading || isUnfoldedState) && isTabBarHidden {
      setTabBarHidden(false, animated: true)
    }

    rebuildVerticalBarItems()
  }

  func applyScrollMinimization(_ minimized: Bool) {
    if isUnfoldedState && minimized {
      return
    }
    guard isReading else {
      if isTabBarHidden {
        setTabBarHidden(false, animated: true)
      }
      return
    }
    if isTabBarHidden != minimized {
      setTabBarHidden(minimized, animated: true)
    }
  }

  // MARK: - Build Contextual iOS 27 Vertical Bar Items (`axisBehavior = .verticalPreferred`)

  private func makeVerticalButton(
    symbol: String,
    accessibilityLabel: String,
    isActive: Bool = false,
    actionName: String
  ) -> UIBarButtonItem {
    let config = UIImage.SymbolConfiguration(pointSize: 16, weight: isActive ? .semibold : .regular)
    let img = UIImage(systemName: symbol, withConfiguration: config)
    let item = UIBarButtonItem(
      image: img,
      primaryAction: UIAction(title: accessibilityLabel, image: img) { _ in
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        DuoShellBridge.shared.sendCommand(actionName)
      }
    )
    item.accessibilityLabel = accessibilityLabel
    item.axisBehavior = .verticalPreferred
    if isActive {
      item.style = .prominent
    }
    return item
  }

  private func buildReadingOverflowMenu() -> UIMenu {
    let modeActions: [UIAction] = [
      UIAction(
        title: isVideo ? "视频双语工作台" : "原文精读",
        image: UIImage(systemName: isVideo ? "video" : "book"),
        state: viewMode == "reader" ? .on : .off
      ) { _ in
        DuoShellBridge.shared.sendCommand("set_view_mode", extra: ["mode": "reader"])
      },
      UIAction(
        title: hasBlog ? "AI 深度博客（已就绪）" : "AI 深度博客",
        image: UIImage(systemName: "sparkles"),
        state: viewMode == "blog" ? .on : .off
      ) { _ in
        DuoShellBridge.shared.sendCommand("set_view_mode", extra: ["mode": "blog"])
      },
      UIAction(
        title: "原网页视图",
        image: UIImage(systemName: "globe"),
        state: viewMode == "web" ? .on : .off
      ) { _ in
        DuoShellBridge.shared.sendCommand("set_view_mode", extra: ["mode": "web"])
      },
    ]

    var annotateChildren: [UIMenuElement] = modeActions
    if !isVideo && viewMode == "reader" {
      annotateChildren.append(
        UIAction(
          title: isPickerMode ? "退出首尾点选划线" : "开启首尾点选划线",
          image: UIImage(systemName: "pencil.and.outline"),
          state: isPickerMode ? .on : .off
        ) { _ in
          DuoShellBridge.shared.sendCommand("toggle_picker_mode")
        }
      )
    }
    let viewModeGroup = UIMenu(title: "阅读视图", options: .displayInline, children: annotateChildren)

    let themeSpecs: [(String, String, String)] = [
      ("light", "明亮纯白", "sun.max"),
      ("dark", "深邃暗黑", "moon.stars"),
      ("sepia", "经典羊皮纸", "book.pages"),
      ("zen", "禅意翡翠", "leaf"),
    ]
    let themeGroup = UIMenu(
      title: "阅读主题",
      children: themeSpecs.map { id, label, icon in
        UIAction(
          title: label,
          image: UIImage(systemName: icon),
          state: themeId == id ? .on : .off
        ) { _ in
          DuoShellBridge.shared.sendCommand("set_theme", extra: ["theme": id])
        }
      }
    )

    let fontGroup = UIMenu(
      title: "字号缩放",
      options: .displayInline,
      children: [
        UIAction(title: "增大字号 (A+)", image: UIImage(systemName: "textformat.size.larger")) { _ in
          DuoShellBridge.shared.sendCommand("adjust_font", extra: ["delta": 1.0])
        },
        UIAction(title: "减小字号 (A-)", image: UIImage(systemName: "textformat.size.smaller")) { _ in
          DuoShellBridge.shared.sendCommand("adjust_font", extra: ["delta": -1.0])
        },
      ]
    )

    let triageGroup = UIMenu(
      title: "文库流转与全局动作",
      options: .displayInline,
      children: [
        UIAction(title: "移至稍后读 (Later)", image: UIImage(systemName: "clock")) { _ in
          DuoShellBridge.shared.sendCommand("move_doc", extra: ["location": "later"])
        },
        UIAction(title: "归档本文 (Archive)", image: UIImage(systemName: "archivebox")) { _ in
          DuoShellBridge.shared.sendCommand("move_doc", extra: ["location": "archive"])
        },
        UIAction(title: "文章元数据信息", image: UIImage(systemName: "info.circle")) { _ in
          DuoShellBridge.shared.sendCommand("toggle_info")
        },
        UIAction(title: "收录新网页或视频 (+)", image: UIImage(systemName: "plus.circle")) { _ in
          DuoShellBridge.shared.sendCommand("add_url")
        },
        UIAction(
          title: isSyncing ? "取消正在进行的同步" : "立即同步 Readwise",
          image: UIImage(systemName: isSyncing ? "stop.circle" : "arrow.trianglehead.2.clockwise")
        ) { _ in
          DuoShellBridge.shared.sendCommand("sync")
        },
      ]
    )

    return UIMenu(title: "", children: [viewModeGroup, themeGroup, fontGroup, triageGroup])
  }

  private func rebuildVerticalBarItems() {
    let verticalActive = traitCollection.verticalBarEdge != .unspecified

    for (tabId, nav) in navControllers {
      nav.setNavigationBarHidden(!verticalActive, animated: false)
      guard let slot = slotControllers[tabId] else { continue }
      let navItem = slot.navigationItem
      navItem.title = nil

      if !verticalActive {
        navItem.leftBarButtonItems = []
        navItem.rightBarButtonItems = []
        continue
      }

      if isReading {
        navItem.verticalBarCompressionBehavior = isUnfoldedState ? .automatic : .prefersBarItems

        if isUnfoldedState {
          let toggleLeft = makeVerticalButton(
            symbol: leftPageCollapsed ? "sidebar.leading" : "rectangle.split.2x1.fill",
            accessibilityLabel: leftPageCollapsed ? "展开左页列表" : "收起左页全屏阅读",
            isActive: !leftPageCollapsed,
            actionName: "toggle_left_page"
          )
          navItem.leftBarButtonItems = [toggleLeft]
        } else {
          let backBtn = makeVerticalButton(
            symbol: "chevron.backward",
            accessibilityLabel: "返回列表",
            actionName: "back"
          )
          backBtn.visibilityPriority = .high
          navItem.leftBarButtonItems = [backBtn]
        }

        let aiBtn = makeVerticalButton(
          symbol: inspectorTab == "ai" ? "sparkles.rectangle.stack.fill" : "sparkles.rectangle.stack",
          accessibilityLabel: "AI 导读与对话",
          isActive: inspectorTab == "ai",
          actionName: "toggle_ai"
        )
        let noteBtn = makeVerticalButton(
          symbol: "highlighter",
          accessibilityLabel: "划线笔记本",
          isActive: inspectorTab == "notebook",
          actionName: "toggle_notebook"
        )
        let ttsBtn = makeVerticalButton(
          symbol: isTtsPlaying ? "pause.circle.fill" : "headphones",
          accessibilityLabel: isTtsPlaying ? "暂停朗读" : "TTS 听书",
          isActive: isTtsPlaying,
          actionName: "toggle_tts"
        )

        let moreImg = UIImage(
          systemName: "ellipsis.circle",
          withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
        )
        let moreBtn = UIBarButtonItem(
          title: "更多阅读选项",
          image: moreImg,
          primaryAction: nil,
          menu: buildReadingOverflowMenu()
        )
        moreBtn.axisBehavior = .verticalPreferred
        moreBtn.visibilityPriority = .high

        navItem.rightBarButtonItems = [moreBtn, ttsBtn, noteBtn, aiBtn]
      } else {
        navItem.verticalBarCompressionBehavior = .prefersTabBar
        navItem.leftBarButtonItems = []

        let searchBtn = makeVerticalButton(
          symbol: "magnifyingglass",
          accessibilityLabel: "搜索与命令面板",
          actionName: "search"
        )
        let addBtn = makeVerticalButton(
          symbol: "plus.circle",
          accessibilityLabel: "收录新网页或视频链接",
          actionName: "add_url"
        )
        let syncBtn = makeVerticalButton(
          symbol: isSyncing ? "stop.circle.fill" : "arrow.trianglehead.2.clockwise",
          accessibilityLabel: isSyncing ? "取消同步" : "同步 Readwise",
          isActive: isSyncing,
          actionName: "sync"
        )
        navItem.rightBarButtonItems = [syncBtn, addBtn, searchBtn]
      }
    }
    setNeedsUpdateOfVerticalBarConfiguration()
  }

  private static func colorFromArgb(_ argb: Int) -> UIColor {
    let a = CGFloat((argb >> 24) & 0xFF) / 255.0
    let r = CGFloat((argb >> 16) & 0xFF) / 255.0
    let g = CGFloat((argb >> 8) & 0xFF) / 255.0
    let b = CGFloat(argb & 0xFF) / 255.0
    return UIColor(red: r, green: g, blue: b, alpha: a)
  }
}
