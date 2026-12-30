import AVFoundation
import Flutter
import ImageIO
import MediaPlayer
import Photos
import QuartzCore
import Security
import UIKit
import WidgetKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  lazy var flutterEngine = FlutterEngine(name: "readerq_engine")
  private var memoryWarningObserver: NSObjectProtocol?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    flutterEngine.run()
    GeneratedPluginRegistrant.register(with: self.flutterEngine)
    DuoShellBridge.shared.configure(messenger: flutterEngine.binaryMessenger)
    IcloudKvBridge.shared.configure(messenger: flutterEngine.binaryMessenger)
    NewspaperWidgetBridge.shared.configure(messenger: flutterEngine.binaryMessenger)
    NowPlayingAudioBridge.shared.configure(messenger: flutterEngine.binaryMessenger)
    CarPlayBridge.shared.configure(messenger: flutterEngine.binaryMessenger)
    MediaSaverBridge.shared.configure(messenger: flutterEngine.binaryMessenger)
    if memoryWarningObserver == nil {
      memoryWarningObserver = NotificationCenter.default.addObserver(
        forName: UIApplication.didReceiveMemoryWarningNotification,
        object: nil,
        queue: .main
      ) { _ in
        NowPlayingAudioBridge.shared.emitMemoryWarning()
      }
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func application(
    _ application: UIApplication,
    configurationForConnecting connectingSceneSession: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    if connectingSceneSession.role == .carTemplateApplication {
      let config = UISceneConfiguration(
        name: "CarPlay Configuration",
        sessionRole: connectingSceneSession.role
      )
      config.delegateClass = CarPlaySceneDelegate.self
      return config
    }
    let config = UISceneConfiguration(
      name: "Default Configuration",
      sessionRole: connectingSceneSession.role
    )
    config.delegateClass = SceneDelegate.self
    return config
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey : Any] = [:]
  ) -> Bool {
    if url.scheme?.lowercased() == "readerq" {
      DuoShellBridge.shared.routeIncomingURL(url)
      return true
    }
    return super.application(app, open: url, options: options)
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
      if appDelegate.flutterEngine.viewController != nil {
        appDelegate.flutterEngine.viewController = nil
      }
      let flutterViewController = FlutterViewController(
        engine: appDelegate.flutterEngine,
        nibName: nil,
        bundle: nil
      )

      #if compiler(>=6.4)
      if #available(iOS 27.1, *) {
        let screenBounds = windowScene.screen.bounds
        let isDuoHardware = windowScene.traitCollection.verticalBarEdge != .unspecified ||
          (UIDevice.current.userInterfaceIdiom == .phone &&
            min(screenBounds.width, screenBounds.height) >= 450.0)
        if isDuoHardware {
          let hostController = ReaderQDuoHostViewController(
            flutterViewController: flutterViewController
          )
          DuoShellBridge.shared.attachController(hostController.chromeTabController)
          window.rootViewController = hostController
        } else {
          window.rootViewController = flutterViewController
        }
      } else {
        window.rootViewController = flutterViewController
      }
      #else
      window.rootViewController = flutterViewController
      #endif
      appDelegate.window = window
    }

    self.window = window
    window.makeKeyAndVisible()

    for ctx in connectionOptions.urlContexts {
      if ctx.url.scheme?.lowercased() == "readerq" {
        DuoShellBridge.shared.routeIncomingURL(ctx.url)
        break
      }
    }
  }

  func scene(
    _ scene: UIScene,
    openURLContexts URLContexts: Set<UIOpenURLContext>
  ) {
    for ctx in URLContexts {
      if ctx.url.scheme?.lowercased() == "readerq" {
        DuoShellBridge.shared.routeIncomingURL(ctx.url)
        break
      }
    }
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
  private var deepLinkSeq: Int = 0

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
        #if compiler(>=6.4)
        if #available(iOS 27.1, *),
           let ctrl = self.duoControllerBox as? ReaderQDuoTabBarController {
          result(ctrl.currentMetricsPayload())
          return
        }
        #endif
        result([
          "isVerticalBarActive": false,
          "verticalBarEdge": "none",
          "isUnfolded": false,
          "isHalfFolded": false,
          "hingeStatus": "unknown",
          "width": 0.0,
          "height": 0.0,
        ])
      case "syncWorkspaceState":
        #if compiler(>=6.4)
        if #available(iOS 27.1, *),
           let ctrl = self.duoControllerBox as? ReaderQDuoTabBarController,
           let args = call.arguments as? [String: Any] {
          ctrl.applyWorkspaceState(args)
        }
        #endif
        result(nil)
      case "setTabBarMinimized":
        #if compiler(>=6.4)
        if #available(iOS 27.1, *),
           let ctrl = self.duoControllerBox as? ReaderQDuoTabBarController,
           let args = call.arguments as? [String: Any],
           let minimized = args["minimized"] as? Bool {
          ctrl.applyScrollMinimization(minimized)
        }
        #endif
        result(nil)
      case "consumePendingDeepLink":
        self.isDartDeepLinkReady = true
        result(self.pendingDeepLinkPayload)
      case "ackDeepLink":
        if let args = call.arguments as? [String: Any],
           let ackSeq = args["seq"] as? Int,
           let curSeq = self.pendingDeepLinkPayload?["seq"] as? Int,
           ackSeq >= curSeq {
          self.pendingDeepLinkPayload = nil
        }
        result(nil)
      case "triggerHaptic":
        let kind = (call.arguments as? [String: Any])?["kind"] as? String ?? "light"
        switch kind {
        case "success":
          UINotificationFeedbackGenerator().notificationOccurred(.success)
        case "medium":
          UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case "selection":
          UISelectionFeedbackGenerator().selectionChanged()
        default:
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        result(nil)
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
        var p: [String: Any] = ["action": "open_doc", "id": docId]
        if let requestedView = comps?.queryItems?.first(where: { $0.name == "view" })?.value?
          .trimmingCharacters(in: .whitespacesAndNewlines),
          !requestedView.isEmpty {
          p["view"] = requestedView
        }
        if let seed = NewspaperWidgetBridge.readSnapshotArticle(id: docId) {
          p["seed_meta"] = seed
        } else if let qItems = comps?.queryItems, !qItems.isEmpty {
          var qSeed: [String: Any] = ["id": docId]
          for qi in qItems {
            if let v = qi.value, !v.isEmpty {
              qSeed[qi.name] = v
            }
          }
          if qSeed["title"] != nil {
            p["seed_meta"] = qSeed
          }
        }
        payload = p
      }
    } else if host == "home" {
      payload = ["action": "select_tab", "tab": "home"]
    } else if host == "tab" {
      let tab = pathParts.first ?? "home"
      payload = ["action": "select_tab", "tab": tab]
    }

    guard var validPayload = payload else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      self.deepLinkSeq += 1
      validPayload["seq"] = self.deepLinkSeq
      // Always retain in `pendingDeepLinkPayload` until Dart explicitly sends `ackDeepLink`,
      // so background-to-foreground scene wakeups NEVER drop a widget tap!
      self.pendingDeepLinkPayload = validPayload
      if self.isDartDeepLinkReady, let ch = self.channel {
        ch.invokeMethod("onNativeCommand", arguments: validPayload)
      }
    }
  }

  #if compiler(>=6.4)
  @available(iOS 27.1, *)
  func attachController(_ controller: ReaderQDuoTabBarController) {
    self.duoControllerBox = controller
    DispatchQueue.main.async { [weak self] in
      self?.notifyMetricsChanged()
    }
  }
  #endif

  func notifyMetricsChanged() {
    #if compiler(>=6.4)
    guard #available(iOS 27.1, *),
          let ctrl = duoControllerBox as? ReaderQDuoTabBarController else { return }
    channel?.invokeMethod("onShellMetricsChanged", arguments: ctrl.currentMetricsPayload())
    #endif
  }

  func sendCommand(_ action: String, extra: [String: Any] = [:]) {
    var payload = extra
    payload["action"] = action
    channel?.invokeMethod("onNativeCommand", arguments: payload)
  }
}

// MARK: - Pass-Through Overlay & Permanent Host (Zero FlutterViewController Reparenting!)

#if compiler(>=6.4)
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
      if edge == .unspecified {
        // Portrait unfolded (`669x951`): Flutter's full-bleed left sidebar owns navigation;
        // pass 100% of touches straight down to Flutter!
        return nil
      }
      if ctrl.effectiveOuterChromeHidden {
        // Outer-screen immersive reading mode: native 3-button vertical chrome is hidden,
        // pass 100% of edge touches straight down to Flutter (text selection, send button, reveal tap)!
        return nil
      }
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
  private var hingeInteraction: UIHingeInteraction?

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

  override var childForStatusBarHidden: UIViewController? {
    return chromeTabController
  }

  override var prefersStatusBarHidden: Bool {
    return chromeTabController.effectiveOuterChromeHidden
  }

  override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation {
    return .fade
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

    let interaction = UIHingeInteraction { [weak self] _, update in
      guard let self = self else { return }
      self.chromeTabController.applyHingeUpdate(hinge: update.hinge)
    }
    view.addInteraction(interaction)
    hingeInteraction = interaction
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
    let hideNativeChrome = (edge == .unspecified) && chromeTabController.presentedViewController == nil
    if overlayContainer.isHidden != hideNativeChrome {
      overlayContainer.isHidden = hideNativeChrome
    }
    if edge == .unspecified {
      if flutterVC.additionalSafeAreaInsets != .zero {
        flutterVC.additionalSafeAreaInsets = .zero
      }
      return
    }
    // Outer-screen full-width reading / inspector stage: bottom 5 tabs are hidden and only 3 floating
    // buttons remain; release the dedicated 76pt vertical-bar column back to Flutter content!
    if chromeTabController.isOuterFullWidthReadingStage {
      if flutterVC.additionalSafeAreaInsets != .zero {
        flutterVC.additionalSafeAreaInsets = .zero
      }
      return
    }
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
  private var isVideoFullscreen: Bool = false
  private var isMoreSheetOpen: Bool = false
  private var isModalOpen: Bool = false
  private var isOuterChromeHidden: Bool = false
  private var canStepBack: Bool = false
  private var hapticsEnabled: Bool = true
  private var themeId: String = "light"
  private var hingeStatusString: String = "unknown"
  private var isHalfFoldedPosture: Bool = false
  private var lastHingeAngleDegrees: Double = 180.0

  var activeSlotViewController: DuoPassThroughSlotViewController? {
    return slotControllers[activeTabId] ?? slotControllers["home"]
  }

  private static let tabSpecs: [(id: String, title: String, icon: String, selectedIcon: String)] = [
    ("home", "发现", "safari", "safari.fill"),
    ("library", "文库", "tray.full", "tray.full.fill"),
    ("zen", "禅读", "sparkles", "sparkles"),
    ("feeds", "订阅", "dot.radiowaves.up.forward", "dot.radiowaves.up.forward"),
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
    if hapticsEnabled {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
    DuoShellBridge.shared.sendCommand("select_tab", extra: ["tab": tabId])
    rebuildVerticalBarItems()
    syncTabBarVisibility(animated: false)
    hostOwner?.syncSafeAreaToFlutter()
  }

  // MARK: - Metrics & Fold/Unfold/Edge/Hinge Reporting

  func applyHingeUpdate(hinge: UIHinge?) {
    guard let hinge = hinge else {
      hingeStatusString = "unknown"
      if isHalfFoldedPosture {
        isHalfFoldedPosture = false
        reportMetricsIfChanged()
      }
      return
    }

    let rawAngleRad = Double(hinge.angle)
    let hasMeasuredAngle = rawAngleRad > 0.05
    let deg = hasMeasuredAngle ? (rawAngleRad * 180.0 / Double.pi) : 180.0
    if hasMeasuredAngle {
      lastHingeAngleDegrees = deg
    }

    switch hinge.status {
    case .closed:
      hingeStatusString = "closed"
      isHalfFoldedPosture = false
    case .fullyOpen:
      hingeStatusString = "fullyOpen"
      isHalfFoldedPosture = false
    case .partiallyOpen:
      hingeStatusString = "partiallyOpen"
      // Strict physical book/tent fold hysteresis:
      // 1) If `hinge.angle` is 0 / unmeasured (`!hasMeasuredAngle`), do NOT treat minor hand flex as half-folded!
      // 2) Only enter 50:50 crease-lock when genuinely bent into book/laptop posture (`42°..138°`),
      //    and exit cleanly once opened past `146°` so holding flat in hand/bed (`150°..180°`) never resets user split ratios!
      if !hasMeasuredAngle {
        isHalfFoldedPosture = false
      } else if isHalfFoldedPosture {
        isHalfFoldedPosture = deg >= 36.0 && deg < 146.0
      } else {
        isHalfFoldedPosture = deg >= 42.0 && deg <= 138.0
      }
    case .unknown:
      hingeStatusString = "unknown"
      isHalfFoldedPosture = false
    @unknown default:
      hingeStatusString = "unknown"
      isHalfFoldedPosture = false
    }

    reportMetricsIfChanged()
  }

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
    let halfFolded = unfolded && isHalfFoldedPosture
    return [
      "isVerticalBarActive": active,
      "verticalBarEdge": edgeStr,
      "isUnfolded": unfolded,
      "isHalfFolded": halfFolded,
      "hingeStatus": hingeStatusString,
      "hingeAngle": (lastHingeAngleDegrees * 10.0).rounded() / 10.0,
      "width": Double(bounds.width),
      "height": Double(bounds.height),
    ]
  }

  private func reportMetricsIfChanged() {
    let payload = currentMetricsPayload()
    let sig = "\(payload["verticalBarEdge"] ?? "")|\(payload["isUnfolded"] ?? "")|\(payload["isHalfFolded"] ?? false)|\(Int(view.bounds.width))x\(Int(view.bounds.height))"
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
    isVideoFullscreen = (state["isVideoFullscreen"] as? Bool) ?? false
    isMoreSheetOpen = (state["isMoreSheetOpen"] as? Bool) ?? false
    isModalOpen = (state["isModalOpen"] as? Bool) ?? false
    canStepBack = (state["canStepBack"] as? Bool) ?? false
    hapticsEnabled = (state["hapticsEnabled"] as? Bool) ?? true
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

    if !isOuterFullWidthReadingStage {
      isOuterChromeHidden = false
    }

    rebuildVerticalBarItems()
    syncTabBarVisibility(animated: false)
    enforceTabBarVisibilityAfterLayout()
    applyOuterImmersiveChromeState(animated: false)
    hostOwner?.syncSafeAreaToFlutter()
  }

  /// True on iPhone duo folded outer screen when bottom 5 tabs are hidden for Article Reader
  /// or In-Pane Inspector (AI / Notebook / Info), so content expands edge-to-edge instead of
  /// leaving an empty 84pt vertical column on the trailing edge.
  var isOuterFullWidthReadingStage: Bool {
    guard traitCollection.verticalBarEdge != .unspecified else { return false }
    let physicallyUnfolded = view.bounds.width > 0 ? (view.bounds.width >= 620.0) : isUnfoldedState
    return !physicallyUnfolded && (isReading || !inspectorTab.isEmpty) && !isModalOpen
  }

  /// True while outer-screen immersive reading hides the 3 floating vertical buttons + status bar.
  var effectiveOuterChromeHidden: Bool {
    return isOuterFullWidthReadingStage
      && isOuterChromeHidden
      && !isMoreSheetOpen
      && !isPickerMode
      && !isModalOpen
  }

  override var prefersStatusBarHidden: Bool {
    return effectiveOuterChromeHidden
  }

  override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation {
    return .fade
  }

  private var shouldHideBottomFiveTabs: Bool {
    if traitCollection.verticalBarEdge == .unspecified {
      // Portrait unfolded (`669x951`): hide native bottom tab bar so Flutter's full-height
      // left sidebar is the single unified navigation bar (TickTick-style, zero duplication).
      return true
    }
    if isModalOpen {
      return true
    }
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

  private func applyOuterImmersiveChromeState(animated: Bool) {
    let verticalActive = traitCollection.verticalBarEdge != .unspecified
    let shouldHideNav = !verticalActive || effectiveOuterChromeHidden
    for (_, nav) in navControllers {
      if nav.isNavigationBarHidden != shouldHideNav {
        nav.setNavigationBarHidden(shouldHideNav, animated: animated)
      }
    }
    setNeedsUpdateOfVerticalBarConfiguration()
    if animated {
      UIView.animate(withDuration: 0.22) {
        self.setNeedsStatusBarAppearanceUpdate()
        self.hostOwner?.setNeedsStatusBarAppearanceUpdate()
      }
    } else {
      setNeedsStatusBarAppearanceUpdate()
      hostOwner?.setNeedsStatusBarAppearanceUpdate()
    }
  }

  func applyScrollMinimization(_ minimized: Bool) {
    let targetHidden = isOuterFullWidthReadingStage ? minimized : false
    if isOuterChromeHidden != targetHidden {
      isOuterChromeHidden = targetHidden
      applyOuterImmersiveChromeState(animated: true)
    }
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
      primaryAction: UIAction(title: title, image: img) { [weak self] _ in
        if self?.hapticsEnabled ?? true {
          UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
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

  private func rebuildVerticalBarItems(force: Bool = false) {
    let verticalActive = traitCollection.verticalBarEdge != .unspecified
    let hideTabs = shouldHideBottomFiveTabs
    let hideOuterChrome = effectiveOuterChromeHidden
    let sig = "\(verticalActive)|\(isReading)|\(isUnfoldedState)|\(hideTabs)|\(hideOuterChrome)|\(leftPageCollapsed)|\(inspectorTab)|\(isTtsPlaying)|\(isSyncing)|\(viewMode)|\(hasBlog)|\(isVideo)|\(isPickerMode)|\(isVideoFullscreen)|\(isMoreSheetOpen)|\(isModalOpen)|\(canStepBack)|\(hapticsEnabled)|\(themeId)"
    if !force && sig == lastBarItemsSignature {
      return
    }
    lastBarItemsSignature = sig

    for (tabId, nav) in navControllers {
      nav.setNavigationBarHidden(!verticalActive || hideOuterChrome, animated: false)
      guard let slot = slotControllers[tabId] else { continue }
      let navItem = slot.navigationItem
      navItem.title = nil

      if !verticalActive {
        navItem.leftBarButtonItems = []
        navItem.rightBarButtonItems = []
        continue
      }

      let backBtn = makeVerticalButton(
        symbol: "chevron.backward",
        title: "返回上一步",
        actionName: "back"
      )
      backBtn.visibilityPriority = .high

      // While a Flutter modal sheet or dialog is open (e.g. Highlight Create/Edit drawer),
      // temporarily hide auxiliary right-side floating buttons (`+ / ⋯ / AI`) and keep ONLY `<` to dismiss!
      if isModalOpen {
        navItem.verticalBarCompressionBehavior = .automatic
        navItem.leftBarButtonItems = [backBtn]
        navItem.rightBarButtonItems = []
        continue
      }

      if isReading {
        // Only prefer tab bar when the 5-tab bar is actually meant to be visible (unfolded inner screen);
        // on folded outer screen `hideTabs == true`, keep `.automatic` so UIKit never forces the 5-tab bar back out!
        navItem.verticalBarCompressionBehavior = hideTabs ? .automatic : .prefersTabBar

        if !isUnfoldedState || canStepBack {
          navItem.leftBarButtonItems = [backBtn]
        } else {
          let toggleLeft = makeVerticalButton(
            symbol: leftPageCollapsed ? "sidebar.leading" : "rectangle.split.2x1.fill",
            title: leftPageCollapsed ? "展开左页列表" : "收起左页全屏阅读",
            isActive: !leftPageCollapsed,
            actionName: "toggle_left_page"
          )
          navItem.leftBarButtonItems = [toggleLeft]
        }

        let isInspectorOpen = !inspectorTab.isEmpty
        let aiPanelBtn = makeVerticalButton(
          symbol: isInspectorOpen ? "sparkles.rectangle.stack.fill" : "sparkles.rectangle.stack",
          title: "AI 导读与划线面板",
          isActive: isInspectorOpen,
          actionName: "toggle_ai"
        )

        let moreSymbol = isMoreSheetOpen
          ? "ellipsis.circle.fill"
          : (isTtsPlaying ? "waveform.circle.fill" : "ellipsis.circle")
        let moreBtn = makeVerticalButton(
          symbol: moreSymbol,
          title: "更多阅读与流转菜单",
          isActive: isMoreSheetOpen || isTtsPlaying,
          actionName: "toggle_more_sheet"
        )
        moreBtn.visibilityPriority = .high

        navItem.rightBarButtonItems = [moreBtn, aiPanelBtn]
      } else {
        // Browse / Settings state: strictly <= 3 buttons (`1 + 2 = 3` when step-back active, `0 + 3 = 3` otherwise) -> 0 overflow!
        navItem.verticalBarCompressionBehavior = .prefersTabBar

        let searchBtn = makeVerticalButton(
          symbol: "magnifyingglass",
          title: "搜索与命令面板",
          actionName: "search"
        )
        let syncBtn = makeVerticalButton(
          symbol: isSyncing ? "stop.circle.fill" : "arrow.trianglehead.2.clockwise",
          title: isSyncing ? "取消同步" : "同步 Readwise",
          isActive: isSyncing,
          actionName: "sync"
        )

        if canStepBack {
          navItem.leftBarButtonItems = [backBtn]
          navItem.rightBarButtonItems = [syncBtn, searchBtn]
        } else {
          navItem.leftBarButtonItems = []
          let addBtn = makeVerticalButton(
            symbol: "plus.circle",
            title: "收录新网页或视频链接",
            actionName: "add_url"
          )
          navItem.rightBarButtonItems = [syncBtn, addBtn, searchBtn]
        }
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
#endif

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

  private static func readSharedKeychainItem(account: String) -> Data? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: account,
      kSecReturnData as String: kCFBooleanTrue!,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess, let data = item as? Data else {
      return nil
    }
    return data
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

  /// Looks up article metadata from shared Keychain `snapshot_v1` so tapping ANY widget headline
  /// (even one freshly pulled in background by WidgetKit before the main App synced) opens in 0ms!
  static func readSnapshotArticle(id: String) -> [String: Any]? {
    guard let data = readSharedKeychainItem(account: snapshotAccount),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return nil
    }
    let readingArr = root["reading_items"] as? [[String: Any]] ?? []
    let latestArr = root["latest_items"] as? [[String: Any]] ?? []
    for item in (readingArr + latestArr) {
      if let itemId = item["id"] as? String, itemId == id {
        return item
      }
    }
    return nil
  }

  private func persistSnapshotAndRefresh(_ dict: [String: Any]) {
    guard let jsonData = try? JSONSerialization.data(withJSONObject: dict, options: []) else {
      return
    }
    Self.writeSharedKeychainItem(account: Self.snapshotAccount, data: jsonData)
    WidgetCenter.shared.reloadAllTimelines()
  }
}

// MARK: - Lock Screen, Dynamic Island & AirPods Native Player (`ai.qiuyang.readerq/now_playing`)

final class NowPlayingAudioBridge {
  static let shared = NowPlayingAudioBridge()
  private init() {}

  private var channel: FlutterMethodChannel?
  private var commandsRegistered = false
  private var remoteEventsBegun = false
  private var audioObserversInstalled = false
  private var wasPlayingBeforeInterruption = false

  private let player: AVPlayer = {
    let p = AVPlayer()
    p.allowsExternalPlayback = false
    p.automaticallyWaitsToMinimizeStalling = false
    return p
  }()
  private var itemEndObserver: NSObjectProtocol?
  private var periodicTimeObserver: Any?
  private var activePlayRate: Double = 1.0
  private var isCurrentlyPlaying: Bool = false

  // Full-article continuous timeline anchors (in 1.0x article seconds)
  private var articleTotalDurationSec: Double = 60.0
  private var currentChunkStartSec: Double = 0.0
  private var currentChunkEstSec: Double = 12.0

  // Cached NowPlaying metadata & two-stage 600x600 artwork cache
  private var lastNowPlayingArgs: [String: Any] = [:]
  private let artworkCache = NSCache<NSString, UIImage>()
  private var activeCoverFetchKey: String?

  func configure(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(
      name: "ai.qiuyang.readerq/now_playing",
      binaryMessenger: messenger
    )
    self.channel = ch
    setupPeriodicObserver()
    setupAudioSessionObservers()

    ch.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      let args = (call.arguments as? [String: Any]) ?? [:]
      switch call.method {
      case "activateSession":
        self.activateSpokenAudioSession()
        self.ensureRemoteCommandsRegistered()
        result(true)
      case "playFile":
        guard let filePath = args["path"] as? String, !filePath.isEmpty else {
          result(false)
          return
        }
        let rate = (args["rate"] as? Double) ?? 1.0
        self.playLocalAudioFile(path: filePath, rate: rate)
        result(true)
      case "pausePlayback":
        self.pauseLocalAudio()
        result(true)
      case "resumePlayback":
        let rate = (args["rate"] as? Double) ?? self.activePlayRate
        self.resumeLocalAudio(rate: rate)
        result(true)
      case "setPlaybackRate":
        let rate = (args["rate"] as? Double) ?? 1.0
        self.updateLocalPlaybackRate(rate)
        result(true)
      case "stopPlayback":
        self.stopLocalAudio(deactivateSession: false)
        result(true)
      case "updateNowPlaying":
        self.activateSpokenAudioSession()
        self.ensureRemoteCommandsRegistered()
        self.applyNowPlayingInfo(args)
        result(true)
      case "clearNowPlaying":
        self.stopLocalAudio(deactivateSession: true)
        self.clearNowPlayingInfo()
        result(true)
      case "getDeviceMemoryMb":
        let mb = Int(ProcessInfo.processInfo.physicalMemory / (1024 * 1024))
        result(mb)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func emitMemoryWarning() {
    DispatchQueue.main.async { [weak self] in
      self?.channel?.invokeMethod("onMemoryWarning", arguments: nil)
    }
  }

  private func setupPeriodicObserver() {
    guard periodicTimeObserver == nil else { return }
    let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
    periodicTimeObserver = player.addPeriodicTimeObserver(
      forInterval: interval,
      queue: .main
    ) { [weak self] currentTime in
      guard let self = self, self.isCurrentlyPlaying else { return }
      guard let item = self.player.currentItem else { return }
      let durSec = CMTimeGetSeconds(item.duration)
      let curSec = CMTimeGetSeconds(currentTime)
      guard durSec.isFinite && durSec > 0.1 && curSec.isFinite && curSec >= 0 else {
        return
      }
      let frac = min(1.0, max(0.0, curSec / durSec))
      let elapsed = min(
        self.articleTotalDurationSec,
        self.currentChunkStartSec + frac * self.currentChunkEstSec
      )
      if var info = MPNowPlayingInfoCenter.default().nowPlayingInfo {
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        info[MPMediaItemPropertyPlaybackDuration] = self.articleTotalDurationSec
        info[MPNowPlayingInfoPropertyPlaybackRate] = self.activePlayRate
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
      }
    }
  }

  private func activateSpokenAudioSession() {
    let session = AVAudioSession.sharedInstance()
    do {
      if #available(iOS 13.0, *) {
        try session.setCategory(
          .playback,
          mode: .spokenAudio,
          policy: .longFormAudio,
          options: []
        )
      } else {
        try session.setCategory(.playback, mode: .spokenAudio, options: [])
      }
      try session.setActive(true)
    } catch {
      do {
        try session.setCategory(.playback, mode: .spokenAudio, options: [.allowAirPlay])
        try session.setActive(true)
      } catch {}
    }

    if !remoteEventsBegun {
      remoteEventsBegun = true
      DispatchQueue.main.async {
        UIApplication.shared.beginReceivingRemoteControlEvents()
      }
    }
  }

  private func playLocalAudioFile(path: String, rate: Double) {
    activateSpokenAudioSession()
    ensureRemoteCommandsRegistered()

    if let oldObs = itemEndObserver {
      NotificationCenter.default.removeObserver(oldObs)
      itemEndObserver = nil
    }

    let url = URL(fileURLWithPath: path)
    let item = AVPlayerItem(url: url)
    item.audioTimePitchAlgorithm = .timeDomain
    activePlayRate = max(0.5, min(2.5, rate))
    isCurrentlyPlaying = true

    itemEndObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: item,
      queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      // Keep AVAudioSession & Dynamic Island continuously active across paragraphs!
      self.channel?.invokeMethod("onChunkComplete", arguments: nil)
    }

    player.replaceCurrentItem(with: item)
    player.playImmediately(atRate: Float(activePlayRate))

    if !lastNowPlayingArgs.isEmpty {
      lastNowPlayingArgs["isPlaying"] = true
      lastNowPlayingArgs["rate"] = activePlayRate
      applyNowPlayingInfo(lastNowPlayingArgs)
    }
  }

  private func pauseLocalAudio() {
    isCurrentlyPlaying = false
    player.pause()
    if var info = MPNowPlayingInfoCenter.default().nowPlayingInfo {
      info[MPNowPlayingInfoPropertyPlaybackRate] = 0.0
      MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
    if #available(iOS 13.0, *) {
      MPNowPlayingInfoCenter.default().playbackState = .paused
    }
  }

  private func resumeLocalAudio(rate: Double) {
    activateSpokenAudioSession()
    ensureRemoteCommandsRegistered()
    activePlayRate = max(0.5, min(2.5, rate))
    isCurrentlyPlaying = true
    player.playImmediately(atRate: Float(activePlayRate))
    if var info = MPNowPlayingInfoCenter.default().nowPlayingInfo {
      info[MPNowPlayingInfoPropertyPlaybackRate] = activePlayRate
      MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
    if #available(iOS 13.0, *) {
      MPNowPlayingInfoCenter.default().playbackState = .playing
    }
  }

  private func updateLocalPlaybackRate(_ rate: Double) {
    activePlayRate = max(0.5, min(2.5, rate))
    if isCurrentlyPlaying {
      player.rate = Float(activePlayRate)
      if var info = MPNowPlayingInfoCenter.default().nowPlayingInfo {
        info[MPNowPlayingInfoPropertyPlaybackRate] = activePlayRate
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
      }
    }
  }

  private func stopLocalAudio(deactivateSession: Bool) {
    isCurrentlyPlaying = false
    if let oldObs = itemEndObserver {
      NotificationCenter.default.removeObserver(oldObs)
      itemEndObserver = nil
    }
    player.pause()
    player.replaceCurrentItem(with: nil)
    if deactivateSession {
      try? AVAudioSession.sharedInstance().setActive(
        false,
        options: [.notifyOthersOnDeactivation]
      )
    }
  }

  private func setupAudioSessionObservers() {
    guard !audioObserversInstalled else { return }
    audioObserversInstalled = true
    let nc = NotificationCenter.default
    nc.addObserver(
      forName: AVAudioSession.interruptionNotification,
      object: AVAudioSession.sharedInstance(),
      queue: .main
    ) { [weak self] note in
      self?.handleAudioInterruption(note)
    }
    nc.addObserver(
      forName: AVAudioSession.routeChangeNotification,
      object: AVAudioSession.sharedInstance(),
      queue: .main
    ) { [weak self] note in
      self?.handleAudioRouteChange(note)
    }
  }

  private func handleAudioInterruption(_ note: Notification) {
    guard let info = note.userInfo,
          let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
          let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
      return
    }
    switch type {
    case .began:
      if isCurrentlyPlaying {
        wasPlayingBeforeInterruption = true
        pauseLocalAudio()
        sendRemoteEvent("pause")
      }
    case .ended:
      let rawOpts = (info[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
      let opts = AVAudioSession.InterruptionOptions(rawValue: rawOpts)
      let shouldResume = opts.contains(.shouldResume) && wasPlayingBeforeInterruption
      wasPlayingBeforeInterruption = false
      if shouldResume {
        sendRemoteEvent("play")
      }
    @unknown default:
      break
    }
  }

  private func handleAudioRouteChange(_ note: Notification) {
    guard let info = note.userInfo,
          let rawReason = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
          let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason) else {
      return
    }
    if reason == .oldDeviceUnavailable && isCurrentlyPlaying {
      wasPlayingBeforeInterruption = false
      pauseLocalAudio()
      sendRemoteEvent("pause")
    }
  }

  private func ensureRemoteCommandsRegistered() {
    let cc = MPRemoteCommandCenter.shared()
    cc.playCommand.isEnabled = true
    cc.pauseCommand.isEnabled = true
    cc.togglePlayPauseCommand.isEnabled = true
    cc.nextTrackCommand.isEnabled = true
    cc.previousTrackCommand.isEnabled = true
    cc.changePlaybackPositionCommand.isEnabled = true
    cc.changePlaybackRateCommand.isEnabled = true
    cc.changePlaybackRateCommand.supportedPlaybackRates = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
    cc.skipForwardCommand.isEnabled = false
    cc.skipBackwardCommand.isEnabled = false

    guard !commandsRegistered else { return }
    commandsRegistered = true

    cc.playCommand.addTarget { [weak self] _ in
      self?.sendRemoteEvent("play")
      return .success
    }
    cc.pauseCommand.addTarget { [weak self] _ in
      self?.sendRemoteEvent("pause")
      return .success
    }
    cc.togglePlayPauseCommand.addTarget { [weak self] _ in
      self?.sendRemoteEvent("toggle")
      return .success
    }
    cc.nextTrackCommand.addTarget { [weak self] _ in
      self?.sendRemoteEvent("next")
      return .success
    }
    cc.previousTrackCommand.addTarget { [weak self] _ in
      self?.sendRemoteEvent("previous")
      return .success
    }
    cc.changePlaybackPositionCommand.addTarget { [weak self] event in
      guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
        return .commandFailed
      }
      DispatchQueue.main.async {
        self?.channel?.invokeMethod(
          "onRemoteCommand",
          arguments: [
            "action": "seekPosition",
            "positionSeconds": posEvent.positionTime,
          ]
        )
      }
      return .success
    }
    cc.changePlaybackRateCommand.addTarget { [weak self] event in
      guard let rateEvent = event as? MPChangePlaybackRateCommandEvent else {
        return .commandFailed
      }
      DispatchQueue.main.async {
        self?.channel?.invokeMethod(
          "onRemoteCommand",
          arguments: [
            "action": "setRate",
            "rate": Double(rateEvent.playbackRate),
          ]
        )
      }
      return .success
    }
  }

  private func sendRemoteEvent(_ action: String) {
    DispatchQueue.main.async { [weak self] in
      self?.channel?.invokeMethod("onRemoteCommand", arguments: ["action": action])
    }
  }

  private func buildMediaArtwork(from image: UIImage) -> MPMediaItemArtwork {
    return MPMediaItemArtwork(boundsSize: image.size) { requestedSize in
      let targetW = max(64.0, requestedSize.width)
      let targetH = max(64.0, requestedSize.height)
      if abs(targetW - image.size.width) < 8 && abs(targetH - image.size.height) < 8 {
        return image
      }
      let fmt = UIGraphicsImageRendererFormat()
      fmt.scale = 1.0
      fmt.opaque = true
      let renderer = UIGraphicsImageRenderer(
        size: CGSize(width: targetW, height: targetH),
        format: fmt
      )
      return renderer.image { _ in
        image.draw(in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
      }
    }
  }

  private func loadBundledMasterpieceImage(wallpaperId: String) -> UIImage? {
    let cleanId = wallpaperId.isEmpty ? "vermeer_pearl" : wallpaperId
    let key = FlutterDartProject.lookupKey(forAsset: "assets/masterpieces/\(cleanId).jpg")
    if let path = Bundle.main.path(forResource: key, ofType: nil),
       let img = UIImage(contentsOfFile: path) {
      return img
    }
    let fallbackKey = FlutterDartProject.lookupKey(forAsset: "assets/masterpieces/vermeer_pearl.jpg")
    if let path = Bundle.main.path(forResource: fallbackKey, ofType: nil),
       let img = UIImage(contentsOfFile: path) {
      return img
    }
    return nil
  }

  private func renderEditorialCover(
    docId: String,
    title: String,
    author: String,
    wallpaperId: String
  ) -> UIImage {
    let cacheKey = "editorial|\(docId)|\(wallpaperId)|\(title)" as NSString
    if let cached = artworkCache.object(forKey: cacheKey) {
      return cached
    }

    let canvasSize = CGSize(width: 600, height: 600)
    let fmt = UIGraphicsImageRendererFormat()
    fmt.scale = 1.0
    fmt.opaque = true

    let rendered = UIGraphicsImageRenderer(size: canvasSize, format: fmt).image { ctx in
      let cg = ctx.cgContext
      let rect = CGRect(origin: .zero, size: canvasSize)

      // 1. Base Masterpiece Painting (aspect-fill) or warm mahogany fallback
      if let painting = loadBundledMasterpieceImage(wallpaperId: wallpaperId) {
        let srcSize = painting.size
        let scale = max(canvasSize.width / max(1, srcSize.width), canvasSize.height / max(1, srcSize.height))
        let drawW = srcSize.width * scale
        let drawH = srcSize.height * scale
        let drawRect = CGRect(
          x: (canvasSize.width - drawW) * 0.5,
          y: (canvasSize.height - drawH) * 0.5,
          width: drawW,
          height: drawH
        )
        painting.draw(in: drawRect)
      } else {
        UIColor(red: 0.18, green: 0.12, blue: 0.09, alpha: 1.0).setFill()
        cg.fill(rect)
      }

      // 2. Editorial museum-grade warm dark gradient overlay so typography & Dynamic Island pop cleanly
      let colorSpace = CGColorSpaceCreateDeviceRGB()
      let gradColors = [
        UIColor(red: 0.08, green: 0.06, blue: 0.05, alpha: 0.38).cgColor,
        UIColor(red: 0.08, green: 0.06, blue: 0.05, alpha: 0.84).cgColor,
      ] as CFArray
      if let grad = CGGradient(colorsSpace: colorSpace, colors: gradColors, locations: [0.0, 1.0]) {
        cg.drawLinearGradient(
          grad,
          start: CGPoint(x: 300, y: 0),
          end: CGPoint(x: 300, y: 600),
          options: []
        )
      }

      // 3. Subtle warm gold inner frame
      let frameRect = rect.insetBy(dx: 24, dy: 24)
      let framePath = UIBezierPath(roundedRect: frameRect, cornerRadius: 28)
      UIColor(red: 0.88, green: 0.72, blue: 0.52, alpha: 0.42).setStroke()
      framePath.lineWidth = 2.0
      framePath.stroke()

      // 4. Top-left ReaderQ Pill Badge
      let badgeRect = CGRect(x: 48, y: 50, width: 214, height: 44)
      let badgePath = UIBezierPath(roundedRect: badgeRect, cornerRadius: 22)
      UIColor(red: 0.65, green: 0.38, blue: 0.16, alpha: 0.92).setFill()
      badgePath.fill()

      let badgeAttrs: [NSAttributedString.Key: Any] = [
        .font: UIFont.systemFont(ofSize: 21, weight: .bold),
        .foregroundColor: UIColor.white,
      ]
      let badgeStr = "ReaderQ · 听书" as NSString
      let bSize = badgeStr.size(withAttributes: badgeAttrs)
      badgeStr.draw(
        at: CGPoint(
          x: badgeRect.midX - bSize.width * 0.5,
          y: badgeRect.midY - bSize.height * 0.5
        ),
        withAttributes: badgeAttrs
      )

      // 5. Crisp Multi-line Article Title & Author at bottom
      let para = NSMutableParagraphStyle()
      para.lineSpacing = 8
      para.lineBreakMode = .byTruncatingTail

      let titleAttrs: [NSAttributedString.Key: Any] = [
        .font: UIFont.systemFont(ofSize: 44, weight: .heavy),
        .foregroundColor: UIColor(white: 0.98, alpha: 1.0),
        .paragraphStyle: para,
      ]
      let cleanTitle = (title.isEmpty ? "ReaderQ 精读有声" : title) as NSString
      cleanTitle.draw(
        with: CGRect(x: 48, y: 270, width: 504, height: 220),
        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
        attributes: titleAttrs,
        context: nil
      )

      let authorAttrs: [NSAttributedString.Key: Any] = [
        .font: UIFont.systemFont(ofSize: 24, weight: .semibold),
        .foregroundColor: UIColor(red: 0.93, green: 0.80, blue: 0.63, alpha: 0.95),
      ]
      let cleanAuthor = (author.isEmpty ? "ReaderQ Neural Audiobook" : author) as NSString
      cleanAuthor.draw(
        in: CGRect(x: 48, y: 512, width: 504, height: 36),
        withAttributes: authorAttrs
      )
    }

    artworkCache.setObject(rendered, forKey: cacheKey)
    return rendered
  }

  private func cropSquareCoverImage(_ src: UIImage) -> UIImage {
    let targetSize = CGSize(width: 600, height: 600)
    let fmt = UIGraphicsImageRendererFormat()
    fmt.scale = 1.0
    fmt.opaque = true
    return UIGraphicsImageRenderer(size: targetSize, format: fmt).image { ctx in
      UIColor(red: 0.10, green: 0.09, blue: 0.08, alpha: 1.0).setFill()
      ctx.cgContext.fill(CGRect(origin: .zero, size: targetSize))
      let w = max(1, src.size.width)
      let h = max(1, src.size.height)
      let scale = max(targetSize.width / w, targetSize.height / h)
      let drawW = w * scale
      let drawH = h * scale
      let drawRect = CGRect(
        x: (targetSize.width - drawW) * 0.5,
        y: (targetSize.height - drawH) * 0.5,
        width: drawW,
        height: drawH
      )
      src.draw(in: drawRect)
    }
  }

  private func resolveRefererHeader(imageUrl: String, sourceUrl: String?) -> String? {
    let lower = imageUrl.lowercased()
    if lower.contains("qpic.cn") || lower.contains("qq.com") {
      return "https://mp.weixin.qq.com/"
    }
    if lower.contains("zhimg.com") || lower.contains("zhihu.com") {
      return "https://www.zhihu.com/"
    }
    if lower.contains("hdslb.com") || lower.contains("bilibili.com") {
      return "https://www.bilibili.com/"
    }
    if let s = sourceUrl, let u = URL(string: s), let host = u.host, !host.isEmpty {
      let scheme = u.scheme ?? "https"
      return "\(scheme)://\(host)/"
    }
    return nil
  }

  private func fetchRemoteCoverAndRefresh(
    coverUrl: String,
    sourceUrl: String?,
    expectedKey: String
  ) {
    let cacheKey = "remote|\(coverUrl)" as NSString
    if let existing = artworkCache.object(forKey: cacheKey) {
      if var info = MPNowPlayingInfoCenter.default().nowPlayingInfo {
        info[MPMediaItemPropertyArtwork] = buildMediaArtwork(from: existing)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
      }
      return
    }

    guard let url = URL(string: coverUrl) else { return }
    var req = URLRequest(url: url, timeoutInterval: 12)
    req.setValue(
      "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15",
      forHTTPHeaderField: "User-Agent"
    )
    if let referer = resolveRefererHeader(imageUrl: coverUrl, sourceUrl: sourceUrl) {
      req.setValue(referer, forHTTPHeaderField: "Referer")
    }

    URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
      guard let self = self, err == nil, let data = data, !data.isEmpty else { return }
      if let httpResp = resp as? HTTPURLResponse, !(200...299).contains(httpResp.statusCode) {
        return
      }
      guard let rawImg = UIImage(data: data),
            rawImg.size.width >= 32,
            rawImg.size.height >= 32 else {
        return
      }
      let squared = self.cropSquareCoverImage(rawImg)
      self.artworkCache.setObject(squared, forKey: cacheKey)

      DispatchQueue.main.async {
        guard self.activeCoverFetchKey == expectedKey else { return }
        if var info = MPNowPlayingInfoCenter.default().nowPlayingInfo {
          info[MPMediaItemPropertyArtwork] = self.buildMediaArtwork(from: squared)
          MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
      }
    }.resume()
  }

  private func applyNowPlayingInfo(_ args: [String: Any]) {
    lastNowPlayingArgs = args
    let docId = (args["docId"] as? String) ?? "doc"
    let title = (args["title"] as? String) ?? "ReaderQ 正在朗读"
    let artist = (args["artist"] as? String) ?? "ReaderQ 超拟人朗读"
    let authorOnly = (args["authorOnly"] as? String) ?? artist
    let album = (args["album"] as? String) ?? ""
    let isPlaying = (args["isPlaying"] as? Bool) ?? false
    let rate = (args["rate"] as? Double) ?? 1.0
    let totalSec = max(5.0, (args["totalDurationSec"] as? Double) ?? 60.0)
    let chunkStartSec = max(0.0, (args["chunkStartSec"] as? Double) ?? 0.0)
    let chunkEstSec = max(1.0, (args["chunkEstSec"] as? Double) ?? 10.0)
    let coverUrl = ((args["coverUrl"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let sourceUrl = args["sourceUrl"] as? String
    let wallpaperId = (args["wallpaperId"] as? String) ?? "vermeer_pearl"

    articleTotalDurationSec = totalSec
    currentChunkStartSec = min(totalSec, chunkStartSec)
    currentChunkEstSec = chunkEstSec
    activePlayRate = rate

    // Calculate accurate live elapsed if AVPlayer is already mid-paragraph
    var liveElapsed = currentChunkStartSec
    if let item = player.currentItem {
      let d = CMTimeGetSeconds(item.duration)
      let c = CMTimeGetSeconds(player.currentTime())
      if d.isFinite && d > 0.1 && c.isFinite && c >= 0 {
        let frac = min(1.0, max(0.0, c / d))
        liveElapsed = min(totalSec, currentChunkStartSec + frac * currentChunkEstSec)
      }
    }

    // Resolve artwork: cached remote square cover -> 0ms instant; otherwise editorial cover now + async remote upgrade!
    let coverIdentity = "\(docId)|\(coverUrl)"
    activeCoverFetchKey = coverIdentity

    let initialCoverImage: UIImage
    if !coverUrl.isEmpty,
       let cachedRemote = artworkCache.object(forKey: "remote|\(coverUrl)" as NSString) {
      initialCoverImage = cachedRemote
    } else {
      initialCoverImage = renderEditorialCover(
        docId: docId,
        title: title,
        author: authorOnly,
        wallpaperId: wallpaperId
      )
      if !coverUrl.isEmpty && coverUrl.lowercased().hasPrefix("http") {
        fetchRemoteCoverAndRefresh(
          coverUrl: coverUrl,
          sourceUrl: sourceUrl,
          expectedKey: coverIdentity
        )
      }
    }

    var info: [String: Any] = [
      MPMediaItemPropertyTitle: title,
      MPMediaItemPropertyArtist: artist,
      MPMediaItemPropertyAlbumTitle: album,
      MPMediaItemPropertyArtwork: buildMediaArtwork(from: initialCoverImage),
      MPMediaItemPropertyPlaybackDuration: totalSec,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: liveElapsed,
      MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? rate : 0.0,
      MPNowPlayingInfoPropertyDefaultPlaybackRate: rate,
    ]
    if #available(iOS 10.0, *) {
      info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
      info[MPNowPlayingInfoPropertyIsLiveStream] = false
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    if #available(iOS 13.0, *) {
      MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }
  }

  private func clearNowPlayingInfo() {
    activeCoverFetchKey = nil
    lastNowPlayingArgs = [:]
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    if #available(iOS 13.0, *) {
      MPNowPlayingInfoCenter.default().playbackState = .stopped
    }
    let cc = MPRemoteCommandCenter.shared()
    cc.playCommand.isEnabled = false
    cc.pauseCommand.isEnabled = false
    cc.togglePlayPauseCommand.isEnabled = false
    cc.nextTrackCommand.isEnabled = false
    cc.previousTrackCommand.isEnabled = false
    cc.changePlaybackPositionCommand.isEnabled = false
    cc.changePlaybackRateCommand.isEnabled = false
  }
}

// MARK: - MediaSaverBridge (`ai.qiuyang.readerq/media_saver`)

final class MediaSaverBridge {
  static let shared = MediaSaverBridge()
  private init() {}

  private var channel: FlutterMethodChannel?

  func configure(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(
      name: "ai.qiuyang.readerq/media_saver",
      binaryMessenger: messenger
    )
    ch.setMethodCallHandler { call, result in
      switch call.method {
      case "saveImageToPhotos":
        guard let args = call.arguments as? [String: Any],
              let path = args["path"] as? String,
              !path.isEmpty else {
          result(["ok": false, "reason": "invalid_path"])
          return
        }
        guard let imageData = try? Data(contentsOf: URL(fileURLWithPath: path)),
              imageData.count > 128 else {
          result(["ok": false, "reason": "file_unreadable"])
          return
        }

        let performSave = {
          PHPhotoLibrary.shared().performChanges({
            let req = PHAssetCreationRequest.forAsset()
            req.addResource(with: .photo, data: imageData, options: nil)
          }) { success, error in
            DispatchQueue.main.async {
              if success {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                result(["ok": true])
              } else {
                result([
                  "ok": false,
                  "reason": error?.localizedDescription ?? "save_failed",
                ])
              }
            }
          }
        }

        if #available(iOS 14, *) {
          PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            if status == .authorized || status == .limited {
              performSave()
            } else {
              DispatchQueue.main.async {
                result(["ok": false, "reason": "permission_denied"])
              }
            }
          }
        } else {
          PHPhotoLibrary.requestAuthorization { status in
            if status == .authorized {
              performSave()
            } else {
              DispatchQueue.main.async {
                result(["ok": false, "reason": "permission_denied"])
              }
            }
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = ch
  }
}
