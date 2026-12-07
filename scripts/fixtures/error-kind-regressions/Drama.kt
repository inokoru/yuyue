// android/.../Drama.kt before 14eb4bd.
val m = e.message ?: ""
if ("Key" in m || "余额" in m || "上限" in m) { stop(id, m); DramaResult.Returned } else DramaResult.Failed(m)
