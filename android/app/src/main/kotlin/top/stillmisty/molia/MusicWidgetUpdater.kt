package top.stillmisty.molia

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context

/**
 * 更新所有 [MusicWidget] 实例的统一入口。
 *
 * Pigeon native interop（issue #78）的唯一更新逻辑。
 */
object MusicWidgetUpdater {
    fun update(
        context: Context,
        songName: String?,
        artistName: String?,
        albumArtUrl: String?,
        isPlaying: Boolean,
    ) {
        val appWidgetManager = AppWidgetManager.getInstance(context)
        val appWidgetIds = appWidgetManager.getAppWidgetIds(
            ComponentName(context, MusicWidget::class.java)
        )
        for (appWidgetId in appWidgetIds) {
            MusicWidget.updateAppWidget(
                context = context,
                appWidgetManager = appWidgetManager,
                appWidgetId = appWidgetId,
                songName = songName,
                artistName = artistName,
                albumArtUrl = albumArtUrl,
                isPlaying = isPlaying,
            )
        }
    }
}
