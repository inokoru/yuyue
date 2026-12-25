// Regression fixture: must trigger no-ease-in and no-dependent-animation
var ease = new CubicEase { EasingMode = EasingMode.EaseIn };
anim.EnableDependentAnimation = true;
