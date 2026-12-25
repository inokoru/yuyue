// Regression fixture: must trigger no-bare-compose-tween and no-android-drill-in
val badSpec = tween<Float>(220)
val badSlide = slideInHorizontally(tween(240)) { it / 6 }
