using System.Linq;
using Windows.System;
using Xunit;
using Yuyue.Core;

namespace Yuyue.Tests;

public sealed class ShortcutServiceTests
{
    [Fact]
    public void CoreCatalogFormattingValidationAndConflictEngine_WorkForWindows()
    {
        var catalog = YuyueCoreMethods.ShortcutCatalog(ShortcutPlatform.Windows);
        Assert.True(catalog.Count() >= 20);
        Assert.Contains(catalog, s => s.Id == "next_page" && s.DefaultChord == "right");
        Assert.Contains(catalog, s => s.Id == "toggle_immersive" && s.DefaultChord == "f11");

        Assert.Equal("Primary+Alt+t", YuyueCoreMethods.ShortcutNormalizeChord("ctrl+alt+t", ShortcutPlatform.Windows));
        Assert.Equal("Ctrl+Alt+T", YuyueCoreMethods.ShortcutFormatChord("Primary+Alt+t", ShortcutPlatform.Windows));
        Assert.Equal("Ctrl++", YuyueCoreMethods.ShortcutFormatChord("Primary++", ShortcutPlatform.Windows));

        Assert.Equal(
            ShortcutValidationError.ReservedSystem,
            YuyueCoreMethods.ShortcutValidateChord("book_search", "Primary+c", ShortcutPlatform.Windows));
        Assert.Equal(
            ShortcutValidationError.ReservedSystem,
            YuyueCoreMethods.ShortcutValidateChord("book_search", "Alt+f4", ShortcutPlatform.Windows));
        Assert.Equal(
            ShortcutValidationError.ModifierRequired,
            YuyueCoreMethods.ShortcutValidateChord("book_search", "j", ShortcutPlatform.Windows));
        Assert.Null(YuyueCoreMethods.ShortcutValidateChord("next_page", "j", ShortcutPlatform.Windows));
    }

    [Fact]
    public void ShortcutService_AssignsConflictsReplacesPersistsAndResets()
    {
        var prefs = new DevicePrefs();
        int saves = 0;
        var svc = new ShortcutService(prefs, () => saves++);

        Assert.False(svc.HasCustomBindings);
        Assert.Equal("Primary+k", svc.GetChord("quick_search"));
        Assert.Equal("quick_search", svc.ResolveAction(VirtualKey.K, ctrl: true, shift: false, alt: false));
        Assert.Equal("toggle_immersive", svc.ResolveWebAction("F11", "F11", ctrl: false, shift: false, alt: false));

        // Reserved key blocked
        Assert.False(svc.TryAssign("toggle_companion", "Primary+c", replaceConflict: false, out var valErr, out var conflict));
        Assert.Equal(ShortcutValidationError.ReservedSystem, valErr);
        Assert.Null(conflict);

        // Assign custom shortcut to initially unbound action
        Assert.True(svc.TryAssign("toggle_translate", "Primary+Alt+l", replaceConflict: false, out valErr, out conflict));
        Assert.Null(valErr);
        Assert.Null(conflict);
        Assert.True(svc.HasCustomBindings);
        Assert.Equal("toggle_translate", svc.ResolveAction(VirtualKey.L, ctrl: true, shift: false, alt: true));
        Assert.True(saves > 0);

        // Duplicate triggers conflict, replaceConflict clears previous owner
        Assert.False(svc.TryAssign("replay_sentence", "Primary+Alt+l", replaceConflict: false, out valErr, out conflict));
        Assert.Null(valErr);
        Assert.NotNull(conflict);
        Assert.Equal("toggle_translate", conflict!.ActionId);

        Assert.True(svc.TryAssign("replay_sentence", "Primary+Alt+l", replaceConflict: true, out valErr, out conflict));
        Assert.Equal("", svc.GetChord("toggle_translate"));
        Assert.Equal("Primary+Alt+l", svc.GetChord("replay_sentence"));

        // Reload from DevicePrefs preserves overrides
        var reloaded = new ShortcutService(prefs, () => { });
        Assert.Equal("Primary+Alt+l", reloaded.GetChord("replay_sentence"));
        Assert.Equal("", reloaded.GetChord("toggle_translate"));

        // Reset restores defaults
        reloaded.ResetAll();
        Assert.False(reloaded.HasCustomBindings);
        Assert.Equal("", reloaded.GetChord("replay_sentence"));
        Assert.Equal("Primary+k", reloaded.GetChord("quick_search"));
    }
}
