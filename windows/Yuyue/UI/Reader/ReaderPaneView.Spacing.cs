using System.Numerics;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Reader;

namespace Yuyue.UI.Reader;

public sealed partial class ReaderPaneView
{
    // The same flyout as Aa, so the reading position and the flyout anchor never change.
    private void ShowSpacingEditor(ScrollViewer host, Action back, Action close, ReaderSettings original)
    {
        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var colors = ThemeHelper.Palette(dark);
        var secondary = ThemeHelper.Brush(colors.T2);
        var clear = new SolidColorBrush(Colors.Transparent);
        var paper = YYPapers.FromId(PaperAppearance.PaperCssId(PaperAppearance.Resolve(_library, _settings).Preset));
        double pitch = (BookStage.ActualWidth > 0 ? BookStage.ActualWidth : 940) / EffectiveColumnCount();
        double maximum = Math.Max(7, Math.Floor((pitch - 196) / 2));
        var draft = _settings;
        ReaderInsets Edges() => draft.Insets ?? new ReaderInsets(null, null, 22, 22, false, false);
        var root = new StackPanel
        {
            Width = Math.Clamp(RootGrid.ActualWidth - 24, 280, 336),
            Spacing = 6, Padding = new Thickness(12),
            Background = ThemeHelper.Brush(colors.Card),
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
        };
        ThemeHelper.ApplyControlThemeResources(root.Resources, dark, _library.Prefs.Tint);
        var measure = new TextBlock { FontSize = 12, Foreground = secondary, VerticalAlignment = VerticalAlignment.Center };
        var auto = SmallButton("恢复自动边距");
        var undo = SmallButton("撤销本次");
        var compare = SmallButton("按住对比", YYIcons.Make("split-view", 15, secondary));
        var done = SmallButton("完成");
        done.Foreground = ThemeHelper.Brush(colors.T1);
        done.FontWeight = FontWeights.SemiBold;
        bool dragging = false, comparing = false;
        var sliderRows = new List<Border>();
        FlyoutPresenter? activePresenter = null;
        List<(UIElement Element, Shadow? Shadow, Vector3 Translation)>? savedShadows = null;

        Button SmallButton(string label, FrameworkElement? icon = null)
        {
            var title = L10n.T(label);
            var button = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Foreground = secondary, Background = clear, BorderThickness = new Thickness(0),
                FontSize = 12, Padding = new Thickness(8, 4, 8, 4), MinWidth = 0,
                Content = icon is null ? title : new StackPanel
                {
                    Orientation = Orientation.Horizontal, Spacing = 5,
                    Children = { icon, new TextBlock { Text = title, VerticalAlignment = VerticalAlignment.Center } },
                },
            };
            AutomationProperties.SetName(button, title);
            return button;
        }

        static Grid Row(FrameworkElement start, FrameworkElement end)
        {
            var grid = new Grid { ColumnSpacing = 6 };
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.Children.Add(start);
            Grid.SetColumn(end, 1);
            grid.Children.Add(end);
            return grid;
        }

        void FocusRow(UIElement? row, bool hideAll = false)
        {
            bool focused = hideAll || row != null;
            foreach (var child in root.Children)
            {
                bool keepVisible = !focused || (!hideAll && child == row);
                child.Opacity = keepVisible ? 1 : 0;
                child.IsHitTestVisible = keepVisible || comparing;
            }
            foreach (var sliderRow in sliderRows)
            {
                bool activeRow = !hideAll && row == sliderRow;
                sliderRow.Background = ThemeHelper.Brush(activeRow ? colors.Card : colors.Inset);
                sliderRow.BorderBrush = activeRow ? ThemeHelper.Brush(colors.Line) : clear;
            }
            root.Background = focused ? clear : ThemeHelper.Brush(colors.Card);

            if (activePresenter is null)
            {
                for (DependencyObject? node = host; node != null; node = VisualTreeHelper.GetParent(node))
                {
                    if (node is FlyoutPresenter fp)
                    {
                        activePresenter = fp;
                        break;
                    }
                }
            }

            if (activePresenter is not null)
            {
                activePresenter.Background = root.Background;
                activePresenter.BorderBrush = focused ? clear : ThemeHelper.Brush(colors.Line);
                if (focused)
                {
                    if (savedShadows is null)
                    {
                        savedShadows = [];
                        for (DependencyObject? node = host; node != null; node = VisualTreeHelper.GetParent(node))
                        {
                            if (node is UIElement el && (el == activePresenter || el.Shadow is not null || el.Translation.Z > 0))
                                savedShadows.Add((el, el.Shadow, el.Translation));
                            if (node == activePresenter) break;
                        }
                    }
                    activePresenter.IsDefaultShadowEnabled = false;
                    foreach (var (el, _, _) in savedShadows)
                    {
                        el.Shadow = null;
                        el.Translation = Vector3.Zero;
                    }
                }
                else
                {
                    activePresenter.IsDefaultShadowEnabled = true;
                    if (savedShadows is not null)
                    {
                        foreach (var (el, shadow, translation) in savedShadows)
                        {
                            if (el.Shadow is null && shadow is not null)
                                el.Shadow = shadow;
                            if (el.Translation != translation)
                                el.Translation = translation;
                        }
                    }
                }
            }
        }

        void Preview(ReaderSettings value, string? guide = null)
        {
            if (!_pager.IsInitialized) return;
            var page = BuildGeometry(value);
            _ = _pager.ApplySettingsAllAsync(new
            {
                lineHeight = value.LineHeight, paragraphSpacing = value.ParagraphSpacing,
                margin = page.Margin, marginShift = page.MarginShift, top = page.Top, bottom = page.Bottom,
                spacingGuide = guide,
            });
        }

        void Refresh()
        {
            var page = BuildGeometry(draft);
            int chars = Math.Max(1, (int)((pitch - 2 * page.Margin) / Math.Max(1, draft.FontSize)));
            measure.Text = L10n.IsEnglish ? $"≈ {chars} chars per line" : L10n.IsTraditional ? $"每行約 {chars} 字" : $"每行约 {chars} 字";
            auto.IsEnabled = Edges().Left != null || draft.BodyWidth != 0.5;
            auto.Content = auto.IsEnabled ? L10n.T("恢复自动边距") : L10n.T("自动左右边距");
            undo.IsEnabled = draft.Insets != original.Insets || draft.BodyWidth != original.BodyWidth ||
                draft.LineHeight != original.LineHeight || draft.ParagraphSpacing != original.ParagraphSpacing;
        }

        void Commit(bool rebuild = false)
        {
            _settings = _settings with
            {
                LineHeight = draft.LineHeight, ParagraphSpacing = draft.ParagraphSpacing,
                BodyWidth = draft.BodyWidth, Insets = draft.Insets,
            };
            PushSettingsToReader(save: true);
            if (rebuild) ShowSpacingEditor(host, back, close, original);
            else Refresh();
        }

        void Adjust(string label, string key, double value, double min, double max, double step, Action<double> set)
        {
            var number = new NumberBox
            {
                Minimum = min, Maximum = max, SmallChange = step, LargeChange = 5 * step,
                Value = Math.Clamp(Math.Round(value, 2), min, max), Width = 94, MinWidth = 0,
                SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact,
            };
            var slider = new Slider
            {
                Minimum = min, Maximum = max, StepFrequency = step, SmallChange = step,
                Value = number.Value, IsThumbToolTipEnabled = false, VerticalAlignment = VerticalAlignment.Center,
            };
            AutomationProperties.SetName(number, L10n.T(label));
            AutomationProperties.SetName(slider, L10n.T(label));
            var title = new TextBlock { Text = L10n.T(label), FontSize = 12, VerticalAlignment = VerticalAlignment.Center };
            var row = new Border
            {
                Padding = new Thickness(8, 4, 8, 4), CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(colors.Inset),
                BorderBrush = clear,
                BorderThickness = new Thickness(1),
            };
            sliderRows.Add(row);
            var control = new Grid { ColumnSpacing = 8 };
            control.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            control.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            control.Children.Add(title);
            var pair = Row(slider, number);
            Grid.SetColumn(pair, 1);
            control.Children.Add(pair);
            row.Child = control;
            root.Children.Add(row);
            bool syncing = false;
            void Set(double raw)
            {
                if (syncing) return;
                syncing = true;
                double n = double.IsFinite(raw) ? Math.Clamp(Math.Round(Math.Round(raw / step) * step, 2), min, max) : slider.Value;
                slider.Value = number.Value = n;
                syncing = false;
                set(n);
                if (dragging) { Preview(draft, key); Refresh(); }
                else Commit();
            }
            void EndDrag()
            {
                if (!dragging) return;
                dragging = false;
                FocusRow(null);
                Commit();
            }
            slider.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, _) =>
            {
                dragging = true;
                FocusRow(row);
                Preview(draft, key);
            }), true);
            slider.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler((_, _) => EndDrag()), true);
            slider.AddHandler(UIElement.PointerCaptureLostEvent, new PointerEventHandler((_, _) => EndDrag()), true);
            slider.ValueChanged += (_, args) => Set(args.NewValue);
            number.ValueChanged += (_, args) => Set(args.NewValue);
        }

        void Toggle(string title, bool initial, Action<bool> update)
        {
            var toggle = new ToggleSwitch { IsOn = initial, OnContent = "", OffContent = "", MinWidth = 0 };
            AutomationProperties.SetName(toggle, L10n.T(title));
            toggle.Toggled += (_, _) => { update(toggle.IsOn); Commit(true); };
            root.Children.Add(Row(new TextBlock { Text = L10n.T(title), VerticalAlignment = VerticalAlignment.Center }, toggle));
        }

        var header = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        var goBack = new Button { Content = new SymbolIcon(Symbol.Back), Foreground = secondary, MinWidth = 30, Padding = new Thickness(4) };
        AutomationProperties.SetName(goBack, L10n.T("排版"));
        goBack.Click += (_, _) => back();
        header.Children.Add(goBack);
        header.Children.Add(new TextBlock { Text = L10n.T("间距微调"), VerticalAlignment = VerticalAlignment.Center });
        var reset = SmallButton("恢复默认");
        reset.Click += (_, _) =>
        {
            draft = draft with { LineHeight = null, ParagraphSpacing = null, Insets = null, BodyWidth = 0.5 };
            Commit(true);
        };
        root.Children.Add(Row(header, reset));

        Adjust("行距", "line", draft.LineHeight ?? paper.Text.LineHeight, 1.3, 2.6, 0.05, n => draft = draft with { LineHeight = n });
        Adjust("段距", "gap", draft.ParagraphSpacing ?? paper.Text.ParagraphSpacingEm, 0, 2, 0.05, n => draft = draft with { ParagraphSpacing = n });
        var g = BuildGeometry();
        if (Edges().SplitSides)
        {
            Adjust("左边距", "left", g.Margin + g.MarginShift, 6, maximum, 1, n =>
                draft = draft with { Insets = Edges() with { Left = n, Right = Edges().Right ?? g.Margin - g.MarginShift } });
            Adjust("右边距", "right", g.Margin - g.MarginShift, 6, maximum, 1, n =>
                draft = draft with { Insets = Edges() with { Right = n, Left = Edges().Left ?? g.Margin + g.MarginShift } });
        }
        else Adjust("左右边距", "side", g.Margin, 6, maximum, 1, n =>
            draft = draft with { Insets = Edges() with { Left = n, Right = n } });
        if (Edges().SplitVertical)
        {
            Adjust("上边距", "top", Edges().Top, 0, 96, 1, n => draft = draft with { Insets = Edges() with { Top = n } });
            Adjust("下边距", "bottom", Edges().Bottom, 0, 96, 1, n => draft = draft with { Insets = Edges() with { Bottom = n } });
        }
        else Adjust("上下边距", "both", Edges().Top, 0, 96, 1, n => draft = draft with { Insets = Edges() with { Top = n, Bottom = n } });

        auto.Click += (_, _) =>
        {
            draft = draft with { BodyWidth = 0.5, Insets = Edges() with { Left = null, Right = null } };
            Commit(true);
        };
        root.Children.Add(Row(measure, auto));
        Toggle("分别调整左右边距", Edges().SplitSides, split =>
        {
            double? linked = Edges().Left == null ? null : Math.Round(BuildGeometry(draft).Margin, MidpointRounding.AwayFromZero);
            draft = draft with { Insets = Edges() with { SplitSides = split, Left = linked, Right = linked } };
        });
        Toggle("分别调整上下边距", Edges().SplitVertical, split =>
        {
            var n = Math.Round((Edges().Top + Edges().Bottom) / 2, MidpointRounding.AwayFromZero);
            draft = draft with { Insets = Edges() with { SplitVertical = split, Top = n, Bottom = n } };
        });
        undo.Click += (_, _) => { draft = original; Commit(true); };
        void Compare(bool on)
        {
            if (comparing == on) return;
            comparing = on;
            FocusRow(null, hideAll: on);
            Preview(on ? original : draft);
        }
        compare.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, _) => Compare(true)), true);
        compare.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler((_, _) => Compare(false)), true);
        compare.AddHandler(UIElement.PointerCaptureLostEvent, new PointerEventHandler((_, _) => Compare(false)), true);
        compare.KeyDown += (_, args) => { if (args.Key == VirtualKey.Space) Compare(true); };
        compare.KeyUp += (_, args) => { if (args.Key == VirtualKey.Space) Compare(false); };
        compare.LostFocus += (_, _) => Compare(false);
        root.Unloaded += (_, _) =>
        {
            if (dragging || comparing)
            {
                dragging = false;
                comparing = false;
                FocusRow(null);
                Preview(_settings);
            }
        };
        done.Click += (_, _) => close();
        var footer = new Grid { ColumnSpacing = 4 };
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        undo.HorizontalAlignment = HorizontalAlignment.Left;
        compare.HorizontalAlignment = HorizontalAlignment.Center;
        done.HorizontalAlignment = HorizontalAlignment.Right;
        Grid.SetColumn(undo, 0);
        Grid.SetColumn(compare, 1);
        Grid.SetColumn(done, 2);
        footer.Children.Add(undo);
        footer.Children.Add(compare);
        footer.Children.Add(done);
        root.Children.Add(footer);
        Refresh();
        host.Content = root;
    }
}
