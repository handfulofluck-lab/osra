### Android child — guarded WhatsApp event-window capture (#1434)
- When WhatsApp's active root is absent or belongs to another app, capture may try the event's own window, subject to the same package guard. Foreign trees remain unread, and retained windows are released on replacement, completion and lifecycle cancellation.
- Immediate sent/received and delayed-read fixtures failed before this source change; the final focused SocialCapture and ConversationCapturePolicy suites passed 46/46.
- This is a source-proven robustness change, not a demonstrated device root-cause fix. Filtered Redmi evidence leaves parser/admission hypotheses open, and direction-specific device upload timing remains unverified.
