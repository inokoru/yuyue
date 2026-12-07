// apple/Yuyue/App/NoteExport.swift before 14eb4bd.
if code == 401 || code == 403 || message?.localizedCaseInsensitiveContains("token") == true
    || message?.contains("令牌") == true {
    throw Failure.badToken(.xinzhi)
}
if code == 429 || message?.contains("太多") == true || message?.contains("频繁") == true {
    throw Failure.limited(.xinzhi)
}
