/**
 * Vector line icon for the settings pages, traced from the SVG paths in
 * design/settings-redesign-nav.html (24x24, stroke 2, round caps).
 *
 * Why SVG resource + Image (not inline Path, not sys.symbol):
 * - ArkUI Path has no viewBox. Its `commands` coordinates are vp in the
 *   component canvas, so a glyph traced in a 24x24 box only occupies part of
 *   it and a `scale()` transform shrinks it toward a corner on device. Two
 *   real-device screenshots showed the icons collapsed into a dot.
 * - sys.symbol names are only documented for a handful of glyphs; guessing
 *   them blanks the icon at runtime.
 * An SVG media resource has a real viewBox: Image scales the glyph to fit
 * exactly, consistently, and `resources/{base,dark}/media` supplies the
 * correct stroke colour for each theme automatically.
 *
 * The caller supplies the 28vp rounded tint container (SettingItem).
 */
@Component
export struct SettingIcon {
  @Prop name: string = '';
  @Prop tone: string = 'blue'; // kept for call-site compatibility; colour is in the SVG

  private res(): Resource | null {
    if (this.name === 'perf') {
      return $r('app.media.ic_perf');
    } else if (this.name === 'log') {
      return $r('app.media.ic_log');
    } else if (this.name === 'metrics') {
      return $r('app.media.ic_metrics');
    } else if (this.name === 'usb') {
      return $r('app.media.ic_usb');
    } else if (this.name === 'wifi') {
      return $r('app.media.ic_wifi');
    } else if (this.name === 'rotate') {
      return $r('app.media.ic_rotate');
    } else if (this.name === 'monitor') {
      return $r('app.media.ic_monitor');
    } else if (this.name === 'device') {
      return $r('app.media.ic_device');
    }
    return null;
  }

  build() {
    // 20vp inside a 28vp badge: the SVG viewBox handles aspect + centring,
    // so no Path/scale guesswork and nothing lands in a corner.
    Image(this.res())
      .width(20)
      .height(20)
      .objectFit(ImageFit.Contain)
  }
}
