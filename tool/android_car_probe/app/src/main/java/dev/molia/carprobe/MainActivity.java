package dev.molia.carprobe;

import android.app.Activity;
import android.content.ComponentName;
import android.os.Bundle;
import android.util.Log;

import androidx.media3.common.MediaItem;
import androidx.media3.session.LibraryResult;
import androidx.media3.session.MediaBrowser;
import androidx.media3.session.SessionToken;

import com.google.common.collect.ImmutableList;
import com.google.common.util.concurrent.ListenableFuture;

/**
 * 最小 MediaBrowser 客户端：模拟 Android Auto 连接 Molia 的媒体库服务。
 *
 * 由 `dart run tool/agent/cli.dart car probe` 构建 / 安装 / 启动；只打印
 * CarProbe 日志，不参与应用运行时。
 */
public final class MainActivity extends Activity {
  private static final String TAG = "CarProbe";
  private static final String MOLIA_PACKAGE = "top.stillmisty.molia";
  private static final String SERVICE =
      "dev.wyrin.flutter_media_session.FlutterMediaSessionService";
  private static final String[] PARENTS = {
    "root", "queue", "favorites", "recent", "playlists"
  };

  private MediaBrowser browser;
  private int pending = PARENTS.length;

  @Override
  protected void onCreate(Bundle state) {
    super.onCreate(state);
    final SessionToken token =
        new SessionToken(this, new ComponentName(MOLIA_PACKAGE, SERVICE));
    final ListenableFuture<MediaBrowser> future =
        new MediaBrowser.Builder(this, token).buildAsync();
    future.addListener(
        () -> {
          try {
            browser = future.get();
            Log.i(TAG, "connected");
            for (String parent : PARENTS) {
              request(parent);
            }
            maybePlay(getIntent().getStringExtra("playMediaId"));
          } catch (Exception error) {
            Log.e(TAG, "connect failed", error);
            finishWithFailure();
          }
        },
        getMainExecutor());
  }

  private void request(String parent) {
    final ListenableFuture<LibraryResult<ImmutableList<MediaItem>>> future =
        browser.getChildren(parent, 0, 100, null);
    future.addListener(
        () -> {
          try {
            final LibraryResult<ImmutableList<MediaItem>> result = future.get();
            final StringBuilder out = new StringBuilder(parent).append(" -> ");
            for (MediaItem item : result.value) {
              out.append('[')
                  .append(item.mediaId)
                  .append(':')
                  .append(item.mediaMetadata.title)
                  .append(']');
            }
            Log.i(TAG, out.toString());
          } catch (Exception error) {
            Log.e(TAG, "children " + parent + " failed", error);
          } finally {
            pending--;
            if (pending == 0) Log.i(TAG, "DONE");
          }
        },
        getMainExecutor());
  }

  private void maybePlay(String mediaId) {
    if (mediaId == null || mediaId.isEmpty()) return;
    final MediaItem item = new MediaItem.Builder().setMediaId(mediaId).build();
    browser.setMediaItem(item);
    browser.prepare();
    browser.play();
    Log.i(TAG, "play requested " + mediaId);
  }

  private void finishWithFailure() {
    Log.i(TAG, "DONE");
    finish();
  }
}
