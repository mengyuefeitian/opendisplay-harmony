import { image } from '@kit.ImageKit';

/**
 * Pointer overlay.
 *
 * Why this is its own component with an @Observed track instead of a few
 * @State fields on the page: the sender samples the Mac pointer at 120 Hz
 * (MacSender.startCursorEcho, .milliseconds(8)). Every sample that touches a
 * page-level @State re-renders the whole page subtree — the XComponent, the
 * HUD, the settings panel — which is exactly the stutter the user feels.
 * Mutating a field of an @Observed object only updates the elements bound to
 * that field through @ObjectLink, so a pointer sample costs one Image update.
 *
 * Position is applied with translate(), a render-time transform: no measure
 * or layout pass, only a re-composite. The iOS receiver gets the same effect
 * by assigning CALayer.position directly (OpenSidecarPhoneApp.moveCursor).
 */
@Observed
export class CursorTrack {
  /** Normalized position over the video raster (PROTOCOL.md 6.2). */
  x: number = 0.5;
  y: number = 0.5;
  visible: boolean = false;
  /** Sprite pixels, already scaled to the on-screen video rect. */
  sprite: image.PixelMap | undefined = undefined;
  w: number = 0;
  h: number = 0;
  /** Hotspot offset in vp: the arrow tip sits at (x, y), not its top-left. */
  ox: number = 0;
  oy: number = 0;

  /**
   * Tap echo. The Mac's picture lags a tap by up to a couple of seconds —
   * ScreenCaptureKit only emits a frame when the captured content changes,
   * so a click on a window control can take a while to show. Without a local
   * echo the touch feels lost and users tap again (and again). One thin ring
   * that expands and fades says "delivered" without hiding the picture.
   */
  rippleX: number = 0;
  rippleY: number = 0;
  rippleScale: number = 1;
  rippleOpacity: number = 0;
}

@Component
export struct CursorView {
  @ObjectLink track: CursorTrack;
  /** Video rect size in vp, i.e. the XComponent's laid-out box. */
  @Prop viewW: number;
  @Prop viewH: number;

  build() {
    // TopStart so translate() coordinates are absolute within the rect.
    Stack({ alignContent: Alignment.TopStart }) {
      // Tap echo, drawn under the pointer so the sprite stays readable.
      Circle()
        .width(40)
        .height(40)
        .fill(Color.Transparent)
        .stroke('#FFFFFF')
        .strokeWidth(1.5)
        .translate({
          x: this.track.rippleX * this.viewW - 20,
          y: this.track.rippleY * this.viewH - 20
        })
        .scale({ x: this.track.rippleScale, y: this.track.rippleScale })
        .opacity(this.track.rippleOpacity)
        .hitTestBehavior(HitTestMode.None)

      if (this.track.sprite) {
        Image(this.track.sprite)
          .width(this.track.w)
          .height(this.track.h)
          .objectFit(ImageFit.Fill)
          .interpolation(ImageInterpolation.None)
          .translate({
            x: this.track.x * this.viewW - this.track.ox,
            y: this.track.y * this.viewH - this.track.oy
          })
          .opacity(this.track.visible ? 1 : 0)
      } else {
        // No sprite yet: a plain arrow so the pointer is never invisible
        // (upstream CursorView.kt does the same).
        Text('➤')
          .fontSize(18)
          .fontColor('#111111')
          .translate({
            x: this.track.x * this.viewW - 4,
            y: this.track.y * this.viewH - 8
          })
          .opacity(this.track.visible ? 1 : 0)
      }
    }
    .width('100%')
    .height('100%')
    // Touch belongs to the surface underneath: a tap on the pointer must
    // reach the Mac, not be swallowed by this layer.
    .hitTestBehavior(HitTestMode.Transparent)
  }
}
