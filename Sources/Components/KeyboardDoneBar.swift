import UIKit

/// Волна 26: у цифровой, десятичной и телефонной клавиатур iOS нет клавиши «Готово» —
/// поле суммы/количества нельзя было закрыть, кроме как прокруткой. Панель «Готово»
/// навешивается на любое такое UITextField один раз, на всё приложение, без правок экранов.
enum KeyboardDoneBar {
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        NotificationCenter.default.addObserver(
            forName: UITextField.textDidBeginEditingNotification, object: nil, queue: .main
        ) { note in
            guard let field = note.object as? UITextField, field.inputAccessoryView == nil else { return }
            switch field.keyboardType {
            case .numberPad, .decimalPad, .phonePad, .asciiCapableNumberPad:
                let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
                bar.sizeToFit()
                let flex = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
                let done = UIBarButtonItem(title: "Готово", style: .done,
                                           target: field, action: #selector(UIResponder.resignFirstResponder))
                bar.items = [flex, done]
                field.inputAccessoryView = bar
                field.reloadInputViews()
            default:
                break
            }
        }
    }
}
