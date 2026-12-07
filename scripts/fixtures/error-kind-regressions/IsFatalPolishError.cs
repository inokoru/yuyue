// windows/.../AlignCheckAndPolishService.cs before 14eb4bd.
private static bool IsFatalPolishError(Exception ex)
{
    string msg = ex.Message ?? "";
    return msg.Contains("余额", StringComparison.Ordinal)
        || msg.Contains("额度", StringComparison.Ordinal)
        || msg.Contains("上限", StringComparison.Ordinal);
}
