import { CursorTrack, CursorView } from './CursorView';

/**
 * The video surface, isolated in its own component on purpose.
 *
 * Measured on device: with the XComponent living directly in the page's
 * build(), every page-level state change (the 250ms stats poll, and before
 * this change every 120Hz pointer sample) made the render service detach and
 * re-attach the surface node — `RSNode::RemoveChild/AddChild ... SurfaceNode
 * [name: hevc_surfaceSurface]` once per poll. A surface node that keeps
 * leaving the tree cannot present frames smoothly.
 *
 * Here the page's churn stops at this component's boundary: @Prop ratio only
 * changes when streamConfig announces a new raster, so a polling tick no
 * longer touches the XComponent's modifier chain at all.
 */
@Component
export struct VideoLayer {
  @ObjectLink track: CursorTrack;
  @Prop ratio: number;

  @State private boxW: number = 1;
  @State private boxH: number = 1;

  onSurfaceReady: (id: string) => void = () => {};
  onBox: (w: number, h: number) => void = () => {};
  onTouchSurface: (event: TouchEvent) => void = () => {};

  private controller: XComponentController = new XComponentController();

  build() {
    XComponent({
      id: 'hevc_surface',
      type: 'surface',
      controller: this.controller
    })
      .height('100%')
      .aspectRatio(this.ratio)
      .backgroundColor('#000000')
      .onLoad(() => {
        this.onSurfaceReady(this.controller.getXComponentSurfaceId());
      })
      .onAreaChange((_old: Area, next: Area) => {
        const w: number = Number(next.width);
        const h: number = Number(next.height);
        if (w > 0 && w !== this.boxW) {
          this.boxW = w;
        }
        if (h > 0 && h !== this.boxH) {
          this.boxH = h;
        }
        this.onBox(w, h);
      })
      .onTouch((event: TouchEvent) => this.onTouchSurface(event))
      .overlay(this.CursorLayer())
  }

  @Builder
  CursorLayer() {
    CursorView({
      track: this.track,
      viewW: this.boxW,
      viewH: this.boxH
    })
  }
}
