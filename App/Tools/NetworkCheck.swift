import Foundation

@main struct NetworkCheck {
    static func main() async {
        guard let key = ProcessInfo.processInfo.environment["DEEPSEEK_API_KEY"], !key.isEmpty else {
            FileHandle.standardError.write(Data("请先在终端设置 DEEPSEEK_API_KEY；未发送请求。\n".utf8)); exit(1)
        }
        let engine = DeepSeekEngine()
        let source = "Every morning, a small team of engineers meets in a quiet room to review the previous day's work. They discuss unexpected problems, compare measurements, and decide which experiment to run next. Their goal is to build a translation tool that feels immediate when someone looks up a word, yet remains reliable when a longer passage requires an online service. Instead of assuming that a particular design will be fast, they test each important part under ordinary working conditions. Clear records help them understand failures, repeat useful experiments, and choose practical improvements without confusing a promising idea with a proven result."
        var success = 0
        for number in 1...10 {
            do {
                var content = ""
                for try await text in engine.stream(messages: TranslationPrompt.messages(source, direction: .toChinese), key: key) { content += text }
                guard !content.isEmpty else { throw DeepSeekFailure.interrupted }
                success += 1; FileHandle.standardError.write(Data("\(number)/10 成功\n".utf8))
            } catch {
                // Never print response bodies, raw networking errors or credentials.
                let message = (error as? DeepSeekFailure)?.localizedDescription ?? "检查失败"
                FileHandle.standardError.write(Data("\(number)/10：\(message)\n".utf8))
            }
        }
        print(Performance.shared.json())
        if success != 10 { exit(1) }
    }
}
