import Foundation

/// One message of a chat completion request. The history is kept typed; `json` gives the
/// OpenAI-compatible form only when `HoloClient` builds the request body.
public struct Message: Sendable, Equatable {
    public enum Role: String, Sendable {
        case system, user, assistant, tool
    }

    public enum Part: Sendable, Equatable {
        case text(String)
        /// An image by URL: a `data:` URL for a screenshot.
        case image(url: String)

        public static func jpeg(_ data: Data) -> Part { .image(url: "data:image/jpeg;base64," + data.base64EncodedString()) }
    }

    public enum Content: Sendable, Equatable {
        case text(String)
        case parts([Part])
        /// No content (`null`): an assistant turn with only tool calls.
        case none
    }

    public var role: Role
    public var content: Content
    /// An assistant turn's tool calls, replayed with their raw arguments.
    public var toolCalls: [HoloClient.ToolCall] = []
    /// What the model thought before this assistant turn, sent back so that it can build on it.
    public var reasoning = ""
    /// The text of an observation's screenshot, as read on this Mac. Not sent: `WorkingMemory.writeDown` writes what is new in it.
    var screen: ScreenText?
    /// The call a tool message answers.
    public var toolCallID: String?

    public init(_ role: Role, _ content: Content, toolCalls: [HoloClient.ToolCall] = [], toolCallID: String? = nil) {
        self.role = role
        self.content = content
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
    }

    public static func system(_ text: String) -> Message { Message(.system, .text(localWords(text))) }
    public static func user(_ text: String) -> Message { Message(.user, .text(text)) }
    public static func user(_ parts: [Part]) -> Message { Message(.user, .parts(parts)) }
    public static func assistant(_ text: String) -> Message { Message(.assistant, .text(text)) }

    /// An assistant turn with tool calls; empty text is sent as `null`.
    public static func assistant(_ text: String, calls: [HoloClient.ToolCall]) -> Message {
        Message(.assistant, text.isEmpty ? .none : .text(text), toolCalls: calls)
    }

    public static func tool(_ id: String, _ output: String) -> Message { Message(.tool, .text(output), toolCallID: id) }

    /// The content when it is plain text.
    public var text: String? {
        if case .text(let s) = content { return s }
        return nil
    }

    /// The content when it is a list of parts (a screenshot turn).
    public var parts: [Part]? {
        get {
            if case .parts(let p) = content { return p }
            return nil
        }
        set { if let newValue { content = .parts(newValue) } }
    }

    /// The last part's text, when the content is parts ending with text: the text after an observation's screenshot.
    public var closingText: String? {
        get {
            if case .text(let s)? = parts?.last { return s }
            return nil
        }
        set {
            guard let newValue, var p = parts, case .text? = p.last else { return }
            p[p.count - 1] = .text(newValue)
            parts = p
        }
    }

    public var json: [String: Any] {
        var out: [String: Any] = ["role": role.rawValue]
        switch content {
        case .text(let s): out["content"] = s
        case .none: out["content"] = NSNull()
        case .parts(let parts):
            out["content"] = parts.map { part -> [String: Any] in
                switch part {
                case .text(let s): return ["type": "text", "text": s]
                case .image(let url): return ["type": "image_url", "image_url": ["url": url]]
                }
            }
        }
        if !toolCalls.isEmpty {
            out["tool_calls"] = toolCalls.map {
                ["id": $0.id, "type": "function", "function": ["name": $0.name, "arguments": $0.arguments]] as [String: Any]
            }
        }
        if !reasoning.isEmpty { out["reasoning_content"] = reasoning; out["reasoning"] = reasoning }
        if let toolCallID { out["tool_call_id"] = toolCallID }
        return out
    }
}
