package com.miumusic.miu_music

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import java.io.File

/**
 * 把通知封面用 content:// 暴露给系统进程（vivo 原子随身听 / 原子岛 / 锁屏媒体面板）。
 *
 * 这些系统组件读 MediaSession 的 METADATA_KEY_ART_URI 时，会跨进程自己加载封面。
 * 应用私有目录（/data/data/...）的 file:// URI 它们没有权限读，vivo 上岛就会一直
 * 「加载不出歌曲封面」。这里用 content:// 暴露外部缓存里的 noti_art 目录，
 * SystemUI 通过 ContentResolver 即可读取，与机型 / ROM 无关。
 *
 * 安全边界：openFile 只允许访问 <缓存目录>/noti_art/ 下的单个文件，
 * 文件名含路径分隔符或 ".." 直接拒绝，不存在的文件返回 null —— 不会越权。
 */
class NotiArtProvider : ContentProvider() {

    companion object {
        const val AUTHORITY_SUFFIX = ".notiart"
        const val DIR = "noti_art"
        private val COLUMNS = arrayOf(
            "_display_name", "_size", "mime_type"
        )
    }

    override fun onCreate(): Boolean = true

    /** file:///…/noti_art/<name> -> content://<pkg>.notiart/noti_art/<name> */
    fun toContentUri(fileUri: String?): String? {
        if (fileUri.isNullOrEmpty()) return null
        val marker = "/$DIR/"
        val idx = fileUri.indexOf(marker)
        if (idx < 0) return null
        val name = fileUri.substring(idx + marker.length)
        if (name.isEmpty() || name.contains("/") || name.contains("\\") || name.contains("..")) {
            return null
        }
        val pkg = context?.packageName ?: return null
        return "content://$pkg$AUTHORITY_SUFFIX/$DIR/$name"
    }

    private fun resolveFile(uri: Uri): File? {
        val name = uri.lastPathSegment ?: return null
        if (name.contains("/") || name.contains("\\") || name.contains("..")) return null
        val ctx = context ?: return null
        // 封面可能落在外部缓存或内部缓存，两处都找
        val bases = listOfNotNull(ctx.externalCacheDir, ctx.cacheDir)
        for (base in bases) {
            val f = File(File(base, DIR), name)
            if (f.exists() && f.isFile) return f
        }
        return null
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor? {
        val file = resolveFile(uri) ?: return null
        val access = if (mode.contains("w")) {
            ParcelFileDescriptor.MODE_READ_WRITE
        } else {
            ParcelFileDescriptor.MODE_READ_ONLY
        }
        return ParcelFileDescriptor.open(file, access)
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?
    ): Cursor {
        val file = resolveFile(uri)
        val row = MatrixCursor(COLUMNS)
        if (file != null) {
            row.addRow(arrayOf(file.name, file.length(), "image/*"))
        }
        return row
    }

    override fun getType(uri: Uri): String? = "image/*"

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?
    ): Int = 0
}
