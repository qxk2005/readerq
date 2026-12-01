import Flutter
import ImageIO
import QuartzCore
import Security
import UIKit
import WidgetKit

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
    IcloudKvBridge.shared.configure(messenger: flutterEngine.binaryMessenger)
    NewspaperWidgetBridge.shared.configure(messenger: flutterEngine.binaryMessenger)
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

// MARK: - SceneDelegate (iOS 27 UIScene + Permanent Zero-Reparenting Host)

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
        let hostController = ReaderQDuoHostViewController(
          flutterViewController: flutterViewController
        )
        DuoShellBridge.shared.attachController(hostController.chromeTabController)
        window.rootViewController = hostController
      } else {
        window.rootViewController = flutterViewController
      }
      appDelegate.window = window
    }

    self.window = window
    window.makeKeyAndVisible()

    if let initialURL = connectionOptions.urlContexts.first?.url {
      DuoShellBridge.shared.routeIncomingURL(initialURL)
    }
  }

  func scene(
    _ scene: UIScene,
    openURLContexts URLContexts: Set<UIOpenURLContext>
  ) {
    guard let url = URLContexts.first?.url else { return }
    DuoShellBridge.shared.routeIncomingURL(url)
  }
}

// MARK: - MethodChannel Coordinator (`ai.qiuyang.readerq/duo_shell`)

final class DuoShellBridge {
  static let shared = DuoShellBridge()
  private init() {}

  private var channel: FlutterMethodChannel?
  private weak var duoControllerBox: AnyObject?
  private var pendingDeepLinkPayload: [String: Any]?
  private var isDartDeepLinkReady = false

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
      case "consumePendingDeepLink":
        self.isDartDeepLinkReady = true
        let pending = self.pendingDeepLinkPayload
        self.pendingDeepLinkPayload = nil
        result(pending)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = ch
  }

  func routeIncomingURL(_ url: URL) {
    guard url.scheme?.lowercased() == "readerq" else { return }
    let host = (url.host ?? "").lowercased()
    let pathParts = url.pathComponents.filter { $0 != "/" }
    let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)

    var payload: [String: Any]?
    if host == "read" || host == "open" {
      let rawId = pathParts.first
        ?? comps?.queryItems?.first(where: { $0.name == "id" })?.value
        ?? ""
      let docId = rawId.removingPercentEncoding ?? rawId
      if !docId.isEmpty {
        payload = ["action": "open_doc", "id": docId]
      }
    } else if host == "home" {
      payload = ["action": "select_tab", "tab": "home"]
    } else if host == "tab" {
      let tab = pathParts.first ?? "home"
      payload = ["action": "select_tab", "tab": tab]
    }

    guard let validPayload = payload else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      if self.isDartDeepLinkReady, let ch = self.channel {
        ch.invokeMethod("onNativeCommand", arguments: validPayload)
      } else {
        self.pendingDeepLinkPayload = validPayload
      }
    }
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

// MARK: - Pass-Through Overlay & Permanent Host (Zero FlutterViewController Reparenting!)

@available(iOS 27.1, *)
final class DuoPassThroughSlotView: UIView {
  weak var onSafeAreaChangeOwner: ReaderQDuoHostViewController?

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isOpaque = false
    isUserInteractionEnabled = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func safeAreaInsetsDidChange() {
    super.safeAreaInsetsDidChange()
    onSafeAreaChangeOwner?.syncSafeAreaToFlutter()
  }
}

@available(iOS 27.1, *)
final class DuoPassThroughSlotViewController: UIViewController {
  let tabId: String
  weak var hostOwner: ReaderQDuoHostViewController?

  init(tabId: String) {
    self.tabId = tabId
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func loadView() {
    let v = DuoPassThroughSlotView(frame: .zero)
    v.onSafeAreaChangeOwner = hostOwner
    self.view = v
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    hostOwner?.syncSafeAreaToFlutter()
  }
}

/// Intercepts ONLY genuine touches on the Liquid Glass Vertical Bar (`UITabBar` / `UINavigationBar` / controls);
/// passes 100% of content-stage touches straight down to the permanent `FlutterViewController` at `z = 0`!
@available(iOS 27.1, *)
final class DuoChromeOverlayView: UIView {
  weak var chromeTabController: ReaderQDuoTabBarController?

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard let hit = super.hitTest(point, with: event) else { return nil }
    if hit === self || hit is DuoPassThroughSlotView {
      return nil
    }

    // When no native popup menu is presented, strictly confine hit-testing to the physical
    // Liquid Glass Vertical Bar strip (~78pt) so invisible UINavigationBar containers across
    // the top of the screen NEVER swallow Flutter taps (such as `返回正文` at top-right)!
    if let ctrl = chromeTabController, ctrl.presentedViewController == nil {
      let edge = ctrl.traitCollection.verticalBarEdge
      let slotInsets = ctrl.activeSlotViewController?.view.safeAreaInsets ?? .zero
      if edge == .trailing {
        let barZone = max(84.0, slotInsets.right + 6.0)
        if point.x < bounds.width - barZone {
          return nil
        }
      } else if edge == .leading {
        let barZone = max(84.0, slotInsets.left + 6.0)
        if point.x > barZone {
          return nil
        }
      }
    }

    var cursor: UIView? = hit
    while let v = cursor, v !== self {
      if v is UIControl || v is UITabBar || v is UINavigationBar || v is UIToolbar {
        return hit
      }
      let cls = NSStringFromClass(type(of: v))
      if cls.contains("Bar") ||
         cls.contains("Button") ||
         cls.contains("Glass") ||
         cls.contains("Platter") ||
         cls.contains("Menu") ||
         cls.contains("Pocket") {
        return hit
      }
      cursor = v.superview
    }
    return nil
  }
}

/// Hosts `flutterVC` ONCE permanently (`z = 0`) so switching tabs NEVER detaches `FlutterViewController`
/// from `UIWindow` and NEVER pauses Flutter's 120Hz `SchedulerBinding`!
@available(iOS 27.1, *)
final class ReaderQDuoHostViewController: UIViewController {
  let flutterVC: FlutterViewController
  let chromeTabController: ReaderQDuoTabBarController
  private let overlayContainer = DuoChromeOverlayView()

  init(flutterViewController: FlutterViewController) {
    self.flutterVC = flutterViewController
    self.chromeTabController = ReaderQDuoTabBarController()
    super.init(nibName: nil, bundle: nil)
    self.chromeTabController.hostOwner = self
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var childForPreferredVerticalBarBehavior: UIViewController? {
    return chromeTabController
  }

  override func viewDidLoad() {
    super.viewDidLoad()

    // Layer 0: Permanent single FlutterViewController (never reparented!)
    addChild(flutterVC)
    flutterVC.view.frame = view.bounds
    flutterVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(flutterVC.view)
    flutterVC.didMove(toParent: self)

    // Layer 1: Pass-through iOS 27 Liquid Glass Vertical Bar Chrome
    overlayContainer.chromeTabController = chromeTabController
    overlayContainer.frame = view.bounds
    overlayContainer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    overlayContainer.backgroundColor = .clear
    overlayContainer.isOpaque = false
    view.addSubview(overlayContainer)

    addChild(chromeTabController)
    chromeTabController.view.frame = overlayContainer.bounds
    chromeTabController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    chromeTabController.view.backgroundColor = .clear
    chromeTabController.view.isOpaque = false
    overlayContainer.addSubview(chromeTabController.view)
    chromeTabController.didMove(toParent: self)
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    syncSafeAreaToFlutter()
    syncMetalDrawableSizeIfNeeded()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    if flutterVC.view.frame != view.bounds {
      flutterVC.view.frame = view.bounds
    }
    syncSafeAreaToFlutter()
    syncMetalDrawableSizeIfNeeded()
  }

  /// Ensures Apple's native `CAMetalLayer` (`FLTUseFlutterMetalLayer = false`) always matches
  /// the active outer (`466x678`) or unfolded inner (`951x669`) screen pixel dimensions immediately,
  /// preventing stale outer-screen drawables from ever stretching across the unfolded inner screen!
  func syncMetalDrawableSizeIfNeeded() {
    let bounds = flutterVC.view.bounds
    guard bounds.width > 0, bounds.height > 0 else { return }
    let sceneScale = view.window?.windowScene?.screen.scale ?? traitCollection.displayScale
    let scale = sceneScale > 0 ? sceneScale : 3.0
    if flutterVC.view.contentScaleFactor != scale {
      flutterVC.view.contentScaleFactor = scale
    }
    if let metalLayer = flutterVC.view.layer as? CAMetalLayer {
      let targetDrawable = CGSize(
        width: (bounds.width * scale).rounded(),
        height: (bounds.height * scale).rounded()
      )
      if metalLayer.contentsScale != scale {
        metalLayer.contentsScale = scale
      }
      if metalLayer.drawableSize != targetDrawable {
        metalLayer.drawableSize = targetDrawable
        flutterVC.view.setNeedsLayout()
        flutterVC.view.layoutIfNeeded()
      }
    }
  }

  func syncSafeAreaToFlutter() {
    let edge = chromeTabController.traitCollection.verticalBarEdge
    let slotInsets = chromeTabController.activeSlotViewController?.view.safeAreaInsets ?? .zero
    let baseInsets = view.safeAreaInsets
    // Enforce a 76pt floor on the active vertical-bar edge so mid-unfold transitions NEVER drop
    // Flutter's `MediaQuery.padding` to 0 and text NEVER slides beneath the vertical bar!
    let minBarInset: CGFloat = 76.0
    let targetLeft: CGFloat = (edge == .leading) ? max(minBarInset, slotInsets.left) : max(0, slotInsets.left)
    let targetRight: CGFloat = (edge == .trailing) ? max(minBarInset, slotInsets.right) : max(0, slotInsets.right)
    let extra = UIEdgeInsets(
      top: 0,
      left: max(0, targetLeft - baseInsets.left),
      bottom: 0,
      right: max(0, targetRight - baseInsets.right)
    )
    if flutterVC.additionalSafeAreaInsets != extra {
      flutterVC.additionalSafeAreaInsets = extra
    }
  }
}

// MARK: - iOS 27 Native Liquid Glass Vertical Tab & Golden 3-Button Action Bar Controller

@available(iOS 27.1, *)
final class ReaderQDuoTabBarController: UITabBarController, UITabBarControllerDelegate {
  weak var hostOwner: ReaderQDuoHostViewController? {
    didSet {
      for slot in slotControllers.values {
        slot.hostOwner = hostOwner
        (slot.viewIfLoaded as? DuoPassThroughSlotView)?.onSafeAreaChangeOwner = hostOwner
      }
    }
  }

  private var slotControllers: [String: DuoPassThroughSlotViewController] = [:]
  private var navControllers: [String: UINavigationController] = [:]
  private var isApplyingFromFlutter = false
  private var lastReportedSignature = ""
  private var lastBarItemsSignature = ""
  private var keyboardObservers: [NSObjectProtocol] = []

  /// Guards against stale in-flight `syncWorkspaceState` echoes overwriting a fresh user tap during heavy sync!
  private var pendingUserTabLock: (tab: String, timestamp: CFTimeInterval)?

  // Cached Flutter workspace state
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

  var activeSlotViewController: DuoPassThroughSlotViewController? {
    return slotControllers[activeTabId] ?? slotControllers["home"]
  }

  private static let tabSpecs: [(id: String, title: String, icon: String, selectedIcon: String)] = [
    ("home", "发现", "safari", "safari.fill"),
    ("library", "文库", "tray.full", "tray.full.fill"),
    ("zen", "禅读", "sparkles", "sparkles"),
    ("review", "回顾", "flame", "flame.fill"),
    ("settings", "设置", "gearshape", "gearshape.fill"),
  ]

  override func viewDidLoad() {
    super.viewDidLoad()
    self.delegate = self
    self.mode = .tabBar
    // Disable automatic scroll-direction tab bar hiding so the 5 bottom-right tabs NEVER flicker on scroll!
    self.tabBarMinimizeBehavior = .never
    self.view.backgroundColor = .clear
    self.view.isOpaque = false

    var builtTabs: [UITab] = []
    for spec in Self.tabSpecs {
      let slot = DuoPassThroughSlotViewController(tabId: spec.id)
      slot.hostOwner = hostOwner
      slot.navigationItem.largeTitleDisplayMode = .never
      slot.navigationItem.title = nil

      let nav = UINavigationController(rootViewController: slot)
      nav.navigationBar.prefersLargeTitles = false
      nav.view.backgroundColor = .clear
      nav.view.isOpaque = false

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
    rebuildVerticalBarItems(force: true)

    let nc = NotificationCenter.default
    for name in [
      UIResponder.keyboardWillShowNotification,
      UIResponder.keyboardDidShowNotification,
      UIResponder.keyboardWillHideNotification,
      UIResponder.keyboardDidHideNotification,
      UIResponder.keyboardWillChangeFrameNotification,
    ] {
      let token = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        self?.enforceTabBarVisibilityAfterLayout()
      }
      keyboardObservers.append(token)
    }

    registerForTraitChanges(UITraitCollection.systemTraitsAffectingVerticalBarEdge) {
      (self: Self, _) in
      self.isUnfoldedState = self.view.bounds.width >= 620.0
      self.rebuildVerticalBarItems(force: true)
      self.syncTabBarVisibility(animated: false)
      self.reportMetricsIfChanged()
      self.hostOwner?.syncSafeAreaToFlutter()
      self.hostOwner?.syncMetalDrawableSizeIfNeeded()
    }
  }

  deinit {
    for token in keyboardObservers {
      NotificationCenter.default.removeObserver(token)
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let nowUnfolded = view.bounds.width >= 620.0
    if nowUnfolded != isUnfoldedState {
      isUnfoldedState = nowUnfolded
      rebuildVerticalBarItems(force: true)
      hostOwner?.syncMetalDrawableSizeIfNeeded()
      // Re-sync metrics, safe area & Metal drawable size after fold/unfold animation settles so Flutter viewport never desyncs!
      for delay in [0.05, 0.16, 0.32] {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
          guard let self = self else { return }
          self.syncTabBarVisibility(animated: false)
          self.reportMetricsIfChanged()
          self.hostOwner?.syncSafeAreaToFlutter()
          self.hostOwner?.syncMetalDrawableSizeIfNeeded()
          self.hostOwner?.flutterVC.view.setNeedsLayout()
        }
      }
    }
    // Always re-assert tab bar visibility on every layout/keyboard/dialog pass so UIKit NEVER unhides the 5 buttons!
    syncTabBarVisibility(animated: false)
    reportMetricsIfChanged()
    hostOwner?.syncSafeAreaToFlutter()
  }

  // MARK: - UITabBarControllerDelegate

  func tabBarController(
    _ tabBarController: UITabBarController,
    didSelectTab selectedTab: UITab,
    previousTab: UITab?
  ) {
    let tabId = selectedTab.identifier
    guard !isApplyingFromFlutter else { return }

    activeTabId = tabId
    pendingUserTabLock = (tab: tabId, timestamp: CACurrentMediaTime())

    if isTabBarHidden {
      setTabBarHidden(false, animated: true)
    }
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    DuoShellBridge.shared.sendCommand("select_tab", extra: ["tab": tabId])
    rebuildVerticalBarItems()
    syncTabBarVisibility(animated: false)
    hostOwner?.syncSafeAreaToFlutter()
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
    let incomingTab = (state["navTab"] as? String) ?? activeTabId
    let normalizedIncoming = slotControllers[incomingTab] != nil ? incomingTab : "library"

    // Respect fresh user tap on native tab bar if an older pre-tap Flutter frame arrives out-of-order
    var effectiveTab = normalizedIncoming
    if let lock = pendingUserTabLock {
      if normalizedIncoming == lock.tab || (CACurrentMediaTime() - lock.timestamp) > 0.65 {
        pendingUserTabLock = nil
      } else {
        effectiveTab = lock.tab
      }
    }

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
    hostOwner?.overrideUserInterfaceStyle = isDark ? .dark : .light
    overrideUserInterfaceStyle = isDark ? .dark : .light

    if let accentArgb = state["accentColor"] as? Int {
      let accent = Self.colorFromArgb(accentArgb)
      view.tintColor = accent
      tabBar.tintColor = accent
    }
    if let bgArgb = state["backgroundColor"] as? Int {
      hostOwner?.view.backgroundColor = Self.colorFromArgb(bgArgb)
    }

    if selectedTab?.identifier != effectiveTab,
       let targetTab = tab(forIdentifier: effectiveTab) {
      isApplyingFromFlutter = true
      selectedTab = targetTab
      isApplyingFromFlutter = false
    }
    activeTabId = effectiveTab

    // Always trust physical bounds width so async frame timing can never misclassify folded vs unfolded!
    if view.bounds.width > 0 {
      isUnfoldedState = view.bounds.width >= 620.0
    }

    rebuildVerticalBarItems()
    syncTabBarVisibility(animated: false)
    enforceTabBarVisibilityAfterLayout()
    hostOwner?.syncSafeAreaToFlutter()
  }

  private var shouldHideBottomFiveTabs: Bool {
    let physicallyUnfolded = view.bounds.width > 0 ? (view.bounds.width >= 620.0) : isUnfoldedState
    let hasInspector = !inspectorTab.isEmpty
    return !physicallyUnfolded && (isReading || hasInspector)
  }

  private func syncTabBarVisibility(animated: Bool) {
    // Deterministic rule:
    // - Folded outer cover screen (`!physicallyUnfolded`): HIDE bottom-right 5 tabs throughout Reading, Highlight/AI panels, & Edit dialogs (`isReading || !inspectorTab.isEmpty`); SHOW on browse lists!
    // - Unfolded inner screen (`physicallyUnfolded`): ALWAYS keep bottom-right 5 tabs visible (`false`), never flickering!
    let shouldHide = shouldHideBottomFiveTabs
    if isTabBarHidden != shouldHide {
      setTabBarHidden(shouldHide, animated: animated)
      hostOwner?.syncSafeAreaToFlutter()
    }
  }

  private func enforceTabBarVisibilityAfterLayout() {
    let target = shouldHideBottomFiveTabs
    setTabBarHidden(target, animated: false)
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      self.setTabBarHidden(self.shouldHideBottomFiveTabs, animated: false)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
      guard let self = self else { return }
      self.setTabBarHidden(self.shouldHideBottomFiveTabs, animated: false)
      self.hostOwner?.syncSafeAreaToFlutter()
    }
  }

  func applyScrollMinimization(_ minimized: Bool) {
    syncTabBarVisibility(animated: false)
  }

  // MARK: - Golden 3-Button Zero-Overflow Vertical Bar (`1 + 2 = 3` in Reading, `0 + 3 = 3` in Browse)

  private func makeVerticalButton(
    symbol: String,
    title: String,
    isActive: Bool = false,
    actionName: String
  ) -> UIBarButtonItem {
    let config = UIImage.SymbolConfiguration(pointSize: 16, weight: isActive ? .semibold : .regular)
    let img = UIImage(systemName: symbol, withConfiguration: config)
    let item = UIBarButtonItem(
      title: title,
      image: img,
      primaryAction: UIAction(title: title, image: img) { _ in
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        DuoShellBridge.shared.sendCommand(actionName)
      }
    )
    item.title = title
    item.accessibilityLabel = title
    item.axisBehavior = .verticalPreferred
    if isActive {
      item.style = .prominent
    }
    return item
  }

  private func buildReadingOverflowMenu() -> UIMenu {
    // 1. Audio & Annotation Quick Group (pure Chinese labels — zero English or +/- suffixes!)
    var quickTools: [UIMenuElement] = [
      UIAction(
        title: isTtsPlaying ? "暂停语音朗读" : "开启语音听书",
        image: UIImage(systemName: isTtsPlaying ? "pause.circle.fill" : "headphones"),
        state: isTtsPlaying ? .on : .off
      ) { _ in
        DuoShellBridge.shared.sendCommand("toggle_tts")
      },
      UIAction(
        title: inspectorTab == "notebook" ? "收起划线笔记" : "查看划线笔记",
        image: UIImage(systemName: "highlighter"),
        state: inspectorTab == "notebook" ? .on : .off
      ) { _ in
        DuoShellBridge.shared.sendCommand("toggle_notebook")
      },
    ]
    if viewMode == "reader" {
      quickTools.append(
        UIAction(
          title: isPickerMode ? "退出点选划线" : "开启点选划线",
          image: UIImage(systemName: "pencil.and.outline"),
          state: isPickerMode ? .on : .off
        ) { _ in
          DuoShellBridge.shared.sendCommand("toggle_picker_mode")
        }
      )
    }
    if isVideo {
      quickTools.append(
        UIAction(
          title: "大屏全屏观影",
          image: UIImage(systemName: "arrow.up.left.and.arrow.down.right")
        ) { _ in
          DuoShellBridge.shared.sendCommand("toggle_video_fullscreen")
        }
      )
      quickTools.append(
        UIAction(
          title: "YouTube 会员免广告登录",
          image: UIImage(systemName: "person.badge.key")
        ) { _ in
          DuoShellBridge.shared.sendCommand("video_login")
        }
      )
    }
    let toolsGroup = UIMenu(title: "听书与批注", options: .displayInline, children: quickTools)

    // 2. View Mode Group
    let viewModeGroup = UIMenu(
      title: "阅读视图",
      options: .displayInline,
      children: [
        UIAction(
          title: isVideo ? "视频与正文精读" : "原文精读",
          image: UIImage(systemName: isVideo ? "video" : "book"),
          state: viewMode == "reader" ? .on : .off
        ) { _ in
          DuoShellBridge.shared.sendCommand("set_view_mode", extra: ["mode": "reader"])
        },
        UIAction(
          title: hasBlog ? "深度解读博客（已就绪）" : "深度解读博客",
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
    )

    // 3. Reading Theme Submenu
    let themeSpecs: [(String, String, String)] = [
      ("light", "明亮纯白", "sun.max"),
      ("dark", "深邃暗黑", "moon.stars"),
      ("sepia", "经典羊皮纸", "book.pages"),
      ("zen", "禅意翡翠", "leaf"),
    ]
    let themeGroup = UIMenu(
      title: "切换阅读主题",
      image: UIImage(systemName: "paintpalette"),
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

    // 4. Font Size Group (no A+ / A- suffixes)
    let fontGroup = UIMenu(
      title: "字号调节",
      options: .displayInline,
      children: [
        UIAction(title: "增大正文字号", image: UIImage(systemName: "textformat.size.larger")) { _ in
          DuoShellBridge.shared.sendCommand("adjust_font", extra: ["delta": 1.0])
        },
        UIAction(title: "减小正文字号", image: UIImage(systemName: "textformat.size.smaller")) { _ in
          DuoShellBridge.shared.sendCommand("adjust_font", extra: ["delta": -1.0])
        },
      ]
    )

    // 5. Document Triage & Global Sync Group (pure Chinese, zero English or (+) suffixes)
    let triageGroup = UIMenu(
      title: "流转与同步",
      options: .displayInline,
      children: [
        UIAction(title: "文章信息与标签", image: UIImage(systemName: "tag")) { _ in
          DuoShellBridge.shared.sendCommand("toggle_info")
        },
        UIAction(title: "移至稍后读", image: UIImage(systemName: "clock")) { _ in
          DuoShellBridge.shared.sendCommand("move_doc", extra: ["location": "later"])
        },
        UIAction(title: "归档本文", image: UIImage(systemName: "archivebox")) { _ in
          DuoShellBridge.shared.sendCommand("move_doc", extra: ["location": "archive"])
        },
        UIAction(title: "收录新网页或视频", image: UIImage(systemName: "plus.circle")) { _ in
          DuoShellBridge.shared.sendCommand("add_url")
        },
        UIAction(
          title: isSyncing ? "取消正在同步" : "立即同步文库",
          image: UIImage(systemName: isSyncing ? "stop.circle" : "arrow.trianglehead.2.clockwise")
        ) { _ in
          DuoShellBridge.shared.sendCommand("sync")
        },
        UIAction(
          title: "关闭当前文章",
          image: UIImage(systemName: "xmark.circle")
        ) { _ in
          DuoShellBridge.shared.sendCommand("close_article")
        },
      ]
    )

    return UIMenu(title: "", children: [toolsGroup, viewModeGroup, themeGroup, fontGroup, triageGroup])
  }

  private func rebuildVerticalBarItems(force: Bool = false) {
    let verticalActive = traitCollection.verticalBarEdge != .unspecified
    let hideTabs = shouldHideBottomFiveTabs
    let sig = "\(verticalActive)|\(isReading)|\(isUnfoldedState)|\(hideTabs)|\(leftPageCollapsed)|\(inspectorTab)|\(isTtsPlaying)|\(isSyncing)|\(viewMode)|\(hasBlog)|\(isVideo)|\(isPickerMode)|\(themeId)"
    if !force && sig == lastBarItemsSignature {
      return
    }
    lastBarItemsSignature = sig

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
        // Only prefer tab bar when the 5-tab bar is actually meant to be visible (unfolded inner screen);
        // on folded outer screen `hideTabs == true`, keep `.automatic` so UIKit never forces the 5-tab bar back out!
        navItem.verticalBarCompressionBehavior = hideTabs ? .automatic : .prefersTabBar

        if isUnfoldedState {
          let toggleLeft = makeVerticalButton(
            symbol: leftPageCollapsed ? "sidebar.leading" : "rectangle.split.2x1.fill",
            title: leftPageCollapsed ? "展开左页列表" : "收起左页全屏阅读",
            isActive: !leftPageCollapsed,
            actionName: "toggle_left_page"
          )
          navItem.leftBarButtonItems = [toggleLeft]
        } else {
          let backBtn = makeVerticalButton(
            symbol: "chevron.backward",
            title: "返回列表",
            actionName: "back"
          )
          backBtn.visibilityPriority = .high
          navItem.leftBarButtonItems = [backBtn]
        }

        let isInspectorOpen = !inspectorTab.isEmpty
        let aiPanelBtn = makeVerticalButton(
          symbol: isInspectorOpen ? "sparkles.rectangle.stack.fill" : "sparkles.rectangle.stack",
          title: "AI 导读与划线面板",
          isActive: isInspectorOpen,
          actionName: "toggle_ai"
        )

        let moreSymbol = isTtsPlaying ? "waveform.circle.fill" : "ellipsis.circle"
        let moreImg = UIImage(
          systemName: moreSymbol,
          withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: isTtsPlaying ? .semibold : .regular)
        )
        let moreBtn = UIBarButtonItem(
          title: "更多阅读与听书菜单",
          image: moreImg,
          primaryAction: nil,
          menu: buildReadingOverflowMenu()
        )
        moreBtn.axisBehavior = .verticalPreferred
        moreBtn.visibilityPriority = .high
        if isTtsPlaying {
          moreBtn.style = .prominent
        }

        navItem.rightBarButtonItems = [moreBtn, aiPanelBtn]
      } else {
        // Browse state: 3 clean buttons (`搜索`, `收录`, `同步`), proven 0-overflow on 669pt & 678pt!
        navItem.verticalBarCompressionBehavior = .prefersTabBar
        navItem.leftBarButtonItems = []

        let searchBtn = makeVerticalButton(
          symbol: "magnifyingglass",
          title: "搜索与命令面板",
          actionName: "search"
        )
        let addBtn = makeVerticalButton(
          symbol: "plus.circle",
          title: "收录新网页或视频链接",
          actionName: "add_url"
        )
        let syncBtn = makeVerticalButton(
          symbol: isSyncing ? "stop.circle.fill" : "arrow.trianglehead.2.clockwise",
          title: isSyncing ? "取消同步" : "同步 Readwise",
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

// MARK: - Apple iCloud Synchronizable Keychain Config Sync Bridge (`ai.qiuyang.readerq/icloud_kv`)
// Uses `kSecAttrSynchronizable = true` under shared access group `$(AppIdentifierPrefix)ai.qiuyang.readerq`
// so tokens, AI keys, OSS credentials & reading preferences sync E2EE across iPhone duo, iPad & Mac via Apple iCloud!

final class IcloudKvBridge {
  static let shared = IcloudKvBridge()
  private init() {}

  private static let serviceName = "ai.qiuyang.readerq.icloud_config"
  private static let accountName = "settings_v1"
  private var channel: FlutterMethodChannel?
  private var activeObserver: NSObjectProtocol?
  private var lastNotifiedPayload: String?

  private func readSynchronizedPayload() -> String? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.serviceName,
      kSecAttrAccount as String: Self.accountName,
      kSecAttrSynchronizable as String: kCFBooleanTrue!,
      kSecReturnData as String: kCFBooleanTrue!,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess, let data = item as? Data else {
      return nil
    }
    return String(data: data, encoding: .utf8)
  }

  private func writeSynchronizedPayload(_ payload: String) -> OSStatus {
    guard let data = payload.data(using: .utf8) else {
      return errSecParam
    }
    let baseQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.serviceName,
      kSecAttrAccount as String: Self.accountName,
      kSecAttrSynchronizable as String: kCFBooleanTrue!,
    ]
    let updateAttrs: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
    ]
    let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttrs as CFDictionary)
    if updateStatus == errSecSuccess {
      lastNotifiedPayload = payload
      return errSecSuccess
    }
    SecItemDelete(baseQuery as CFDictionary)
    var addQuery = baseQuery
    addQuery[kSecValueData as String] = data
    addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
    if addStatus == errSecSuccess {
      lastNotifiedPayload = payload
    }
    return addStatus
  }

  func configure(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(
      name: "ai.qiuyang.readerq/icloud_kv",
      binaryMessenger: messenger
    )
    self.channel = ch

    if let existing = activeObserver {
      NotificationCenter.default.removeObserver(existing)
    }
    activeObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      if let latest = self.readSynchronizedPayload(), latest != self.lastNotifiedPayload {
        self.lastNotifiedPayload = latest
        self.channel?.invokeMethod("onRemoteChanged", arguments: [
          "reason": 0,
          "payload": latest,
        ])
      }
    }

    ch.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      let deviceName = UIDevice.current.name

      switch call.method {
      case "getStatus":
        let raw = self.readSynchronizedPayload()
        self.lastNotifiedPayload = raw
        result([
          "supported": true,
          "available": true,
          "deviceName": deviceName,
          "payload": raw as Any,
        ])
      case "pushConfig":
        guard let args = call.arguments as? [String: Any],
              let payload = args["payload"] as? String else {
          result(FlutterError(code: "BAD_ARGS", message: "Missing payload", details: nil))
          return
        }
        let status = self.writeSynchronizedPayload(payload)
        result([
          "ok": status == errSecSuccess,
          "status": Int(status),
          "available": true,
          "deviceName": deviceName,
        ])
      case "pullConfig":
        let raw = self.readSynchronizedPayload()
        self.lastNotifiedPayload = raw
        result([
          "supported": true,
          "available": true,
          "deviceName": deviceName,
          "payload": raw as Any,
        ])
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}

// MARK: - MethodChannel Coordinator (`ai.qiuyang.readerq/widget_sync`)
// Shares live NYT Newspaper snapshot & lead cover thumbnail with `ReaderQNewspaperWidgetExtension`
// via the shared Keychain access group (`$(AppIdentifierPrefix)ai.qiuyang.readerq`, `AfterFirstUnlock`).

final class NewspaperWidgetBridge {
  static let shared = NewspaperWidgetBridge()
  static let keychainService = "ai.qiuyang.readerq.newspaper_widget"
  static let snapshotAccount = "snapshot_v1"
  private init() {}

  private var channel: FlutterMethodChannel?
  private var cachedThumbIds = Set<String>()

  func configure(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(
      name: "ai.qiuyang.readerq/widget_sync",
      binaryMessenger: messenger
    )
    ch.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "updateNewspaperSnapshot":
        guard let dict = call.arguments as? [String: Any] else {
          result(false)
          return
        }
        self.persistSnapshotAndRefresh(dict)
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = ch
  }

  private static func writeSharedKeychainItem(account: String, data: Data) {
    let baseQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: account,
    ]
    let updateAttrs: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    let status = SecItemUpdate(baseQuery as CFDictionary, updateAttrs as CFDictionary)
    if status != errSecSuccess {
      SecItemDelete(baseQuery as CFDictionary)
      var addQuery = baseQuery
      addQuery[kSecValueData as String] = data
      addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      SecItemAdd(addQuery as CFDictionary, nil)
    }
  }

  private static func hasSharedKeychainItem(account: String) -> Bool {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: account,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
  }

  private func persistSnapshotAndRefresh(_ dict: [String: Any]) {
    guard let jsonData = try? JSONSerialization.data(withJSONObject: dict, options: []) else {
      return
    }
    Self.writeSharedKeychainItem(account: Self.snapshotAccount, data: jsonData)
    WidgetCenter.shared.reloadAllTimelines()

    // Identify lead story cover photo and cache a crisp 600px JPEG into shared keychain
    let readingArr = dict["reading_items"] as? [[String: Any]] ?? []
    let latestArr = dict["latest_items"] as? [[String: Any]] ?? []
    let ordered = readingArr + latestArr
    guard let lead = ordered.first,
          let leadId = lead["id"] as? String, !leadId.isEmpty,
          let imgUrl = lead["image_url"] as? String, imgUrl.hasPrefix("http") else {
      return
    }
    let thumbAccount = "thumb_" + Self.safeThumbKey(for: leadId)
    if cachedThumbIds.contains(leadId) || Self.hasSharedKeychainItem(account: thumbAccount) {
      cachedThumbIds.insert(leadId)
      return
    }
    let srcUrl = lead["source_url"] as? String

    Task.detached(priority: .utility) {
      guard let jpegData = await Self.downloadDownsampledJPEG(
        urlString: imgUrl,
        sourceUrl: srcUrl,
        maxPixelSize: 600
      ) else { return }
      Self.writeSharedKeychainItem(account: thumbAccount, data: jpegData)
      await MainActor.run {
        NewspaperWidgetBridge.shared.cachedThumbIds.insert(leadId)
        WidgetCenter.shared.reloadAllTimelines()
      }
    }
  }

  static func safeThumbKey(for id: String) -> String {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
    let cleaned = id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
    return String(cleaned.prefix(80))
  }

  static func downloadDownsampledJPEG(
    urlString: String,
    sourceUrl: String?,
    maxPixelSize: Int
  ) async -> Data? {
    guard let url = URL(string: urlString) else { return nil }
    var req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 7.0)
    let lower = urlString.lowercased()
    if lower.contains("qpic.cn") || lower.contains("qq.com") {
      req.setValue("https://mp.weixin.qq.com/", forHTTPHeaderField: "Referer")
    } else if lower.contains("zhimg.com") || lower.contains("zhihu.com") {
      req.setValue("https://www.zhihu.com/", forHTTPHeaderField: "Referer")
    } else if lower.contains("hdslb.com") || lower.contains("bilibili.com") {
      req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
    } else if let src = sourceUrl, let srcURL = URL(string: src), let host = srcURL.host, let scheme = srcURL.scheme {
      req.setValue("\(scheme)://\(host)/", forHTTPHeaderField: "Referer")
    }

    guard let (rawBytes, resp) = try? await URLSession.shared.data(for: req),
          let http = resp as? HTTPURLResponse,
          (200..<300).contains(http.statusCode),
          !rawBytes.isEmpty else {
      return nil
    }

    let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
    guard let imgSrc = CGImageSourceCreateWithData(rawBytes as CFData, srcOpts as CFDictionary) else {
      return nil
    }
    let thumbOpts: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
    ]
    guard let cgImg = CGImageSourceCreateThumbnailAtIndex(imgSrc, 0, thumbOpts as CFDictionary) else {
      return nil
    }
    return UIImage(cgImage: cgImg).jpegData(compressionQuality: 0.78)
  }
}
