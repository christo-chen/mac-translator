import AppKit

/// Accessory apps still need a main menu for AppKit's standard editing key equivalents.
/// A nil target dispatches each action through the active window's first responder.
@MainActor enum StandardEditMenu {
    static func makeMainMenu() -> NSMenu {
        let main = NSMenu(title: "MainMenu")
        let appItem = NSMenuItem()
        appItem.submenu = NSMenu(title: "Mac Translator")
        main.addItem(appItem)
        let editItem = NSMenuItem(title: "编辑",action: nil,keyEquivalent: "")
        let edit = NSMenu(title: "编辑")
        for (title,action,key,modifiers) in commands {
            let item = NSMenuItem(title: title,action: action,keyEquivalent: key)
            item.target = nil; item.keyEquivalentModifierMask = modifiers
            edit.addItem(item)
        }
        editItem.submenu = edit; main.addItem(editItem)
        return main
    }
    private static var commands: [(String,Selector,String,NSEvent.ModifierFlags)] {
        [("撤销",Selector(("undo:")),"z",.command),
         ("重做",Selector(("redo:")),"Z",[.command,.shift]),
         ("剪切",#selector(NSText.cut(_:)),"x",.command),
         ("复制",#selector(NSText.copy(_:)),"c",.command),
         ("粘贴",#selector(NSText.paste(_:)),"v",.command),
         ("全选",#selector(NSText.selectAll(_:)),"a",.command)]
    }
}
