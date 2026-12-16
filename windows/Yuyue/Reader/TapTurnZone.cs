namespace Yuyue.Reader;

/// <summary>
/// Action triggered by clicking/tapping an edge region of a paginated reader screen,
/// mirrored on Apple (<c>TapTurnAction</c>) and Android (<c>TapTurnAction</c>).
/// </summary>
public enum TapTurnAction
{
    Prev,
    Next,
    Menu,
}

/// <summary>
/// Tap-to-turn-page zone layout for paginated reading, mirrored on Apple (<c>reader.tapTurnZone</c>)
/// and Android (<c>reader.tapTurnZone</c>).
/// </summary>
public enum TapTurnZone
{
    Horizontal,
    Vertical,
    Both,
}

public static class TapTurnZoneHelper
{
    /// <summary>
    /// Desktop edge band width/height ratio so clicking body text in wide windows never turns pages accidentally.
    /// </summary>
    public const double DefaultDesktopEdgeFraction = 0.16;

    public static TapTurnZone Parse(string? raw) => raw switch
    {
        "vertical" => TapTurnZone.Vertical,
        "both" => TapTurnZone.Both,
        _ => TapTurnZone.Horizontal,
    };

    public static string Key(TapTurnZone zone) => zone switch
    {
        TapTurnZone.Vertical => "vertical",
        TapTurnZone.Both => "both",
        _ => "horizontal",
    };

    public static TapTurnAction ResolveAction(
        TapTurnZone zone,
        double x,
        double y,
        double width,
        double height,
        bool rtl = false,
        bool swapHorizontal = false,
        double edgeFraction = DefaultDesktopEdgeFraction)
    {
        if (width <= 0) return TapTurnAction.Menu;
        double edge = Math.Clamp(edgeFraction, 0.05, 0.45);
        bool leftIsNext = rtl != swapHorizontal;
        TapTurnAction leftAction = leftIsNext ? TapTurnAction.Next : TapTurnAction.Prev;
        TapTurnAction rightAction = leftIsNext ? TapTurnAction.Prev : TapTurnAction.Next;

        return zone switch
        {
            TapTurnZone.Horizontal => x < width * edge
                ? leftAction
                : x > width * (1.0 - edge)
                    ? rightAction
                    : TapTurnAction.Menu,
            TapTurnZone.Vertical => height <= 0
                ? TapTurnAction.Menu
                : y < height * edge
                    ? TapTurnAction.Prev
                    : y > height * (1.0 - edge)
                        ? TapTurnAction.Next
                        : TapTurnAction.Menu,
            TapTurnZone.Both => x < width * edge
                ? leftAction
                : x > width * (1.0 - edge)
                    ? rightAction
                    : height > 0 && y < height * edge
                        ? TapTurnAction.Prev
                        : height > 0 && y > height * (1.0 - edge)
                            ? TapTurnAction.Next
                            : TapTurnAction.Menu,
            _ => TapTurnAction.Menu,
        };
    }
}
