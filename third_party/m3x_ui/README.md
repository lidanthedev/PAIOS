# m3x_ui (vendored, patched)

Copy of [m3x_ui 0.1.6](https://pub.dev/packages/m3x_ui/versions/0.1.6) from pub.dev,
used through `dependency_overrides` in the app's `pubspec.yaml`, so `m3x`, `m3x_chat`
and the app all resolve to this copy.

The only change is in `lib/motion_blur.dart` (see the first commit after
"vendor m3x_ui 0.1.6 unmodified" with `git log -- third_party/m3x_ui`):

- `MotionBlurSettings` inherited widget: one app-wide switch for every
  `MotionBlurContainer`, including the ones built inside `m3x_ui` scaffolds and
  `m3x_chat`'s thoughts block.
- Blur is also off when the system asks to remove animations.

Drop this folder and the override once upstream m3x_ui ships an equivalent switch.
