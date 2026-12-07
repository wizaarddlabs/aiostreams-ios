import UIKit
import WebKit

/// Mirrors the page's mobile navigation rather than maintaining a second set of routes.
@MainActor
final class NativeNavigation: UIView {
    private weak var webView: WKWebView?
    private let surface: UIVisualEffectView
    private let stack = UIStackView()
    private var lease: Timer?
    private struct Item: Equatable {
        let name: String
        let label: String
        let selected: Bool
    }
    private var renderedItems: [Item]?
    private var renderedNamed = false
    private var renderedVertical = false

    init(webView: WKWebView) {
        self.webView = webView
        if #available(iOS 26.0, *) {
            surface = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
        } else {
            surface = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))
        }
        super.init(frame: .zero)
        isHidden = true
        surface.isUserInteractionEnabled = true
        surface.clipsToBounds = true
        addSubview(surface)
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        surface.contentView.addSubview(stack)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
        surface.layer.cornerRadius = min(bounds.height, bounds.width) / 2
        stack.frame = bounds.insetBy(dx: 4, dy: 3)
    }

    @discardableResult
    func update(_ message: [String: Any], fullscreen: Bool) -> Bool {
        lease?.invalidate()
        guard !fullscreen, let rect = message["rect"] as? [String: Double],
              let x = rect["x"], let y = rect["y"], let width = rect["width"], let height = rect["height"],
              width > 0, height > 0, let items = message["items"] as? [[String: Any]], !items.isEmpty else {
            isHidden = true
            return false
        }
        let newFrame = CGRect(x: x, y: y, width: width, height: height)
        if frame != newFrame { frame = newFrame }
        let vertical = height > width
        let named = message["named"] as? Bool == true
        let visualItems = items.map { item in
            let name = item["name"] as? String ?? ""
            return Item(name: name, label: item["label"] as? String ?? name,
                        selected: item["selected"] as? Bool == true)
        }
        if renderedItems != visualItems || renderedNamed != named || renderedVertical != vertical {
            stack.axis = vertical ? .vertical : .horizontal
            stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            for (index, item) in visualItems.enumerated() {
                let button = UIButton(type: .system)
                let name = item.name
                let label = item.label
                let selected = item.selected
                let symbols = ["home": "house", "discover": "safari", "search": "magnifyingglass",
                               "favourites": "heart", "calendar": "calendar", "activity": "clock.arrow.circlepath",
                               "playlists": "list.bullet", "party": "person.2", "downloads": "arrow.down.circle",
                               "account": "person.crop.circle"]
                var configuration = UIButton.Configuration.plain()
                configuration.image = UIImage(systemName: symbols[name] ?? "circle")
                configuration.contentInsets = .zero
                if named && stack.axis == .horizontal {
                    configuration.title = label
                    configuration.imagePlacement = .top
                    configuration.imagePadding = 2
                    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                        var outgoing = incoming
                        outgoing.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 10))
                        return outgoing
                    }
                }
                button.configuration = configuration
                button.titleLabel?.adjustsFontForContentSizeCategory = true
                button.tintColor = selected ? .white : .lightGray
                button.backgroundColor = selected ? UIColor.white.withAlphaComponent(0.16) : .clear
                button.layer.cornerRadius = 20
                button.accessibilityLabel = label
                button.accessibilityTraits = selected ? [.button, .selected] : .button
                button.tag = index
                button.addTarget(self, action: #selector(selectItem(_:)), for: .touchUpInside)
                stack.addArrangedSubview(button)
            }
            renderedItems = visualItems
            renderedNamed = named
            renderedVertical = vertical
        }
        isHidden = false
        // Bound touch interception if the web process or bridge stops responding.
        let timer = Timer(timeInterval: 3, repeats: false) { [weak self] _ in
            self?.isHidden = true
        }
        RunLoop.main.add(timer, forMode: .common)
        lease = timer
        return true
    }

    @objc private func selectItem(_ sender: UIButton) {
        webView?.evaluateJavaScript("window.__iosNativeNavSelect && window.__iosNativeNavSelect(\(sender.tag));") { [weak self] result, error in
            if error != nil || (result as? Bool) != true {
                self?.isHidden = true
                self?.webView?.evaluateJavaScript("window.__iosNativeNavSuspend && window.__iosNativeNavSuspend(true);")
            }
        }
    }

    /// The page remains the source of truth for routes, translations, layout and visibility.
    static let script = """
    (() => {
      if (window.top !== window) return;
      const selector = "[data-ui='mobile-nav']";
      const itemSelector = "[data-ui='mobile-nav-item']";
      let items = [], last = '', queued = false, revision = 0, suspended = false, timer, heartbeat = false, showing = false;
      const overlays = '[role="dialog"], [role="alertdialog"], [role="menu"], [role="listbox"], [aria-modal="true"], [data-radix-popper-content-wrapper]';
      const hasPopover = () => { try { return !!document.querySelector('[popover]:popover-open'); } catch (_) { return false; } };
      const style = document.createElement('style');
      style.textContent = `
        html[data-ios-native-nav] [data-ui='mobile-nav'] > [data-surface] { opacity: 0 !important; pointer-events: none !important; }
        html[data-ios-liquid-glass] [data-ui='user-picker'] { padding: 18px; border-radius: 22px; background: rgba(28,28,30,.55); border: .5px solid rgba(255,255,255,.18); -webkit-backdrop-filter: blur(24px); backdrop-filter: blur(24px); }
      `;
      document.head.appendChild(style);
      if (!window.aiostreamsApp || typeof window.aiostreamsApp.send !== 'function') return;
      const enabled = () => window.__iosLiquidGlass && window.__iosLiquidGlass.enabled === true;
      const restore = () => {
        document.documentElement.removeAttribute('data-ios-native-nav');
        document.querySelectorAll(selector).forEach(nav => nav.removeAttribute('aria-hidden'));
      };
      const invalidate = () => { revision++; clearTimeout(timer); timer = null; restore(); last = ''; schedule(); };
      window.__iosNativeNavSuspend = (value) => { suspended = value; invalidate(); };
      const preferenceChanged = () => {
        document.documentElement.toggleAttribute('data-ios-liquid-glass', !!enabled());
        invalidate();
      };
      window.addEventListener('ios-liquid-glass-change', preferenceChanged);
      window.__iosNativeNavAck = (id, accepted) => {
        if (id !== revision || !accepted || suspended || !enabled()) return;
        clearTimeout(timer);
        timer = null;
        const nav = document.querySelector(selector);
        if (!canShow(nav)) return;
        document.documentElement.setAttribute('data-ios-native-nav', '');
        nav.setAttribute('aria-hidden', 'true');
      };
      const visible = (el) => {
        const s = getComputedStyle(el);
        return !el.closest('[inert]') && s.display !== 'none' && s.visibility !== 'hidden' && el.getClientRects().length > 0;
      };
      const canShow = (nav) => !!(enabled() && !suspended && !document.hidden && nav && nav.querySelector('[data-surface]') && visible(nav) && !nav.hasAttribute('data-away') && !document.querySelector(overlays) && !hasPopover() && items.length);
      const update = () => {
        queued = false;
        const nav = document.querySelector(selector);
        const surface = nav && nav.querySelector('[data-surface]');
        items = nav ? [...nav.querySelectorAll(itemSelector)].filter(visible) : [];
        const show = canShow(nav);
        showing = show;
        const r = show ? surface.getBoundingClientRect() : null;
        const message = { type: 'native-navigation', named: nav && nav.dataset.names === 'shown', rect: r && {x:r.x, y:r.y, width:r.width, height:r.height},
          items: show ? items.map(el => ({name: el.dataset.name || '',
            label: el.getAttribute('aria-label') || el.textContent.trim(), selected: el.getAttribute('aria-current') === 'page'})) : [] };
        const json = JSON.stringify(message);
        if (json !== last || (heartbeat && show && !timer)) {
          if (json !== last) restore();
          last = json;
          message.revision = ++revision;
          clearTimeout(timer);
          try {
            timer = setTimeout(() => {
              if (revision !== message.revision) return;
              revision++; timer = null; restore(); last = '';
              try { window.aiostreamsApp.send({type:'native-navigation', rect:null, items:[], revision}); } catch (_) {}
            }, 1500);
            window.aiostreamsApp.send(message);
          } catch (_) { clearTimeout(timer); timer = null; last = ''; restore(); }
        }
        heartbeat = false;
      };
      const schedule = () => { if (!queued) { queued = true; requestAnimationFrame(update); } };
      setInterval(() => { if (showing && enabled() && !suspended && !document.hidden) { heartbeat = true; schedule(); } }, 1000);
      window.__iosNativeNavSelect = (index) => {
        const el = items[index];
        const nav = document.querySelector(selector);
        if (!el || !el.isConnected || !visible(el) || !canShow(nav) || !nav.contains(el)) return false;
        if (el.dataset.name === 'account') {
          el.dispatchEvent(new PointerEvent('pointerdown', {bubbles:true, button:0, pointerType:'mouse'}));
        } else el.click();
        return true;
      };
      new MutationObserver(schedule).observe(document.documentElement, {subtree:true, childList:true, attributes:true,
        attributeFilter:['class', 'style', 'inert', 'role', 'popover', 'data-radix-popper-content-wrapper', 'data-away', 'data-names', 'aria-current', 'aria-expanded', 'aria-modal']});
      window.addEventListener('resize', schedule);
      document.addEventListener('visibilitychange', schedule);
      window.addEventListener('scroll', schedule, true);
      document.addEventListener('transitionend', schedule, true);
      document.addEventListener('transitioncancel', schedule, true);
      document.addEventListener('animationend', schedule, true);
      document.addEventListener('toggle', schedule, true);
      preferenceChanged();
    })();
    """
}
