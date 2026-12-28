package org.maplibre.maplibregl;

import android.graphics.SurfaceTexture;
import android.view.TextureView;
import android.view.View;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

/**
 * Draws a {@link TextureView} once more after each new map frame.
 *
 * <p>Flutter draws the views of an {@code AndroidView} into its own surface while Android records
 * the window's frame. A TextureView takes its new content only when that window frame is rendered,
 * which is later, so Flutter gets the previous content. If no other frame follows, the last change
 * of the map stays hidden. The second draw finds the new content already in place.
 */
final class TextureViewRedraw implements TextureView.SurfaceTextureListener {

  @NonNull private final TextureView textureView;
  @NonNull private final TextureView.SurfaceTextureListener renderer;

  private TextureViewRedraw(
      @NonNull TextureView textureView, @NonNull TextureView.SurfaceTextureListener renderer) {
    this.textureView = textureView;
    this.renderer = renderer;
  }

  /** Does nothing unless {@code renderView} is a TextureView that MapLibre listens to. */
  static void install(@Nullable View renderView) {
    if (!(renderView instanceof TextureView)) {
      return;
    }
    final TextureView textureView = (TextureView) renderView;
    final TextureView.SurfaceTextureListener renderer = textureView.getSurfaceTextureListener();
    if (renderer != null) {
      textureView.setSurfaceTextureListener(new TextureViewRedraw(textureView, renderer));
    }
  }

  @Override
  public void onSurfaceTextureUpdated(@NonNull SurfaceTexture surface) {
    renderer.onSurfaceTextureUpdated(surface);
    // Called while the view draws, so this asks for the next frame. That draw has no new content
    // and does not call this again.
    textureView.postInvalidateOnAnimation();
  }

  @Override
  public void onSurfaceTextureAvailable(@NonNull SurfaceTexture surface, int width, int height) {
    renderer.onSurfaceTextureAvailable(surface, width, height);
  }

  @Override
  public void onSurfaceTextureSizeChanged(@NonNull SurfaceTexture surface, int width, int height) {
    renderer.onSurfaceTextureSizeChanged(surface, width, height);
  }

  @Override
  public boolean onSurfaceTextureDestroyed(@NonNull SurfaceTexture surface) {
    return renderer.onSurfaceTextureDestroyed(surface);
  }
}
