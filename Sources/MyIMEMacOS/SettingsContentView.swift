@preconcurrency import AppKit
import Combine
import SwiftUI

/// The items on the left and the settings of the selected one on the right
final class SettingsSplitViewController: NSSplitViewController {
    static let minimumSize = NSSize(width: 660, height: 400)

    private let sidebar: NSHostingController<SettingsSidebar>
    private let detail: SettingsDetailViewController

    init(model: SettingsModel) {
        sidebar = NSHostingController(rootView: SettingsSidebar(model: model))
        sidebar.sizingOptions = []
        detail = SettingsDetailViewController(model: model)
        super.init(nibName: nil, bundle: nil)
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 180
        sidebarItem.maximumThickness = 240
        sidebarItem.canCollapse = false
        let detailItem = NSSplitViewItem(viewController: detail)
        detailItem.minimumThickness = 420
        addSplitViewItem(sidebarItem)
        addSplitViewItem(detailItem)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The list of items, which takes the focus when the window opens or a
    /// row goes away, so that a key press never lands on a button that
    /// removes something
    var focusView: NSView? {
        Self.table(in: sidebar.view)
    }

    private static func table(in view: NSView) -> NSView? {
        if view is NSTableView { return view }
        for subview in view.subviews {
            if let table = table(in: subview) { return table }
        }
        return nil
    }
}

/// Keeps the view of every item shown so far, only hidden while another is
/// on display, so each stays scrolled where it was
private final class SettingsDetailViewController: NSViewController {
    private let model: SettingsModel
    private var views: [SettingsItem: NSView] = [:]
    private var selection: AnyCancellable?

    init(model: SettingsModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = NSView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        selection = model.$selection.removeDuplicates().sink { [weak self] in
            self?.display($0)
        }
    }

    private func display(_ item: SettingsItem) {
        if views[item] == nil {
            let content = NSHostingView(
                rootView: SettingsDetail(item: item, model: model)
            )
            content.sizingOptions = []
            content.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(content)
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: view.topAnchor),
                content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
            views[item] = content
        }
        for (other, content) in views {
            content.isHidden = other != item
        }
    }
}
