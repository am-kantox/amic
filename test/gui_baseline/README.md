Baselines are generated on the CI runner, not on a developer machine.

A baseline rendered by snap Firefox on Linux differs from Chromium on a runner
by ~1-2% of pixels, purely from font rasterisation. Comparing across platforms
fails every run for a reason that is not a regression, so the platform that
verifies the baseline must also produce it.

To regenerate, dispatch the CI workflow with update_baseline=true, then download
the gui-screenshots artifact and copy its baseline images here.
