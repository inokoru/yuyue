// Regression fixture: must trigger no-ease-in and no-zero-scale
let badAnim = Animation.easeIn(duration: 0.2)
let badScale = view.scaleEffect(0)
