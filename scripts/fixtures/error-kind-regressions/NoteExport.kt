// android/.../NoteExport.kt before 14eb4bd. The HTTP status was already in r.code.
val message = parsed?.optString("msg")?.trim()?.ifEmpty { null }
throw Failure(when {
    r.code == 401 || r.code == 403 || message?.contains("token", ignoreCase = true) == true || message?.contains("令牌") == true ->
        t("令牌不对")
    r.code == 429 || message?.contains("太多") == true || message?.contains("频繁") == true ->
        t("今天发得太多了")
    else -> t("出错了")
})
