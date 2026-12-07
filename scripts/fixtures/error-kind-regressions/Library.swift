// apple/Yuyue/App/Library.swift, the detail searches removed in this change.
case .Io(let detail) where detail.contains("os error 1)") || detail.contains("os error 13)"):
    break
case .BadBook(let detail) where detail.contains("too large"):
    break
if message.lowercased().contains("password") {}
if message.contains("too large") {}
if message == "empty" || detail == "empty" {}
throw CoreError.BadBook(detail: "empty")
