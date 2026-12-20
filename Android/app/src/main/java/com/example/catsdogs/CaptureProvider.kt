package com.example.catsdogs

import android.content.ClipData
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import android.provider.OpenableColumns
import java.io.File
import java.io.FileNotFoundException
import java.util.UUID

/** One temporary JPEG per capture. Only the chosen camera receives a URI grant. */
class CaptureProvider: ContentProvider() {
    override fun onCreate()=true
    override fun getType(uri: Uri)="image/jpeg"
    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        val file=local(context!!,uri)
        val flags=when(mode) {
            "r" -> ParcelFileDescriptor.MODE_READ_ONLY
            "w","wt","rw","rwt" -> ParcelFileDescriptor.MODE_READ_WRITE or ParcelFileDescriptor.MODE_TRUNCATE
            else -> throw FileNotFoundException()
        }
        return ParcelFileDescriptor.open(file,flags)
    }
    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, selectionArgs: Array<out String>?, sortOrder: String?): Cursor {
        val file=local(context!!,uri)
        val cols=(projection ?: arrayOf(OpenableColumns.DISPLAY_NAME,OpenableColumns.SIZE)).filter { it in setOf(OpenableColumns.DISPLAY_NAME,OpenableColumns.SIZE) }.toTypedArray()
        return MatrixCursor(cols).apply { addRow(cols.map { if(it==OpenableColumns.SIZE) file.length() else "catsdogs.jpg" }) }
    }
    override fun insert(uri: Uri, values: ContentValues?): Uri?=throw UnsupportedOperationException()
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?)=throw UnsupportedOperationException()
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?)=throw UnsupportedOperationException()
    companion object {
        private val key=Regex("[0-9a-f-]{36}\\.jpg")
        private fun dir(c: Context)=File(c.cacheDir,"post-camera")
        private fun local(c: Context,uri: Uri): File {
            val name=uri.lastPathSegment ?: throw FileNotFoundException()
            if(uri.authority!=c.packageName+".capture" || uri.pathSegments.size!=1 || !key.matches(name)) throw FileNotFoundException()
            val file=File(dir(c),name)
            if(!file.isFile) throw FileNotFoundException()
            return file
        }
        fun create(c: Context): Uri {
            val folder=dir(c); folder.mkdirs()
            folder.listFiles()?.filter { System.currentTimeMillis()-it.lastModified()>3600000 }?.forEach { it.delete() }
            val file=File(folder,UUID.randomUUID().toString()+".jpg"); check(file.createNewFile())
            return Uri.Builder().scheme("content").authority(c.packageName+".capture").appendPath(file.name).build()
        }
        fun forget(c: Context,uri: Uri) {
            c.revokeUriPermission(uri,Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            runCatching { local(c,uri).delete() }
        }
    }
}

internal fun MainActivity.capturePhoto() {
    val uri=CaptureProvider.create(this)
    val i=Intent(MediaStore.ACTION_IMAGE_CAPTURE).putExtra(MediaStore.EXTRA_OUTPUT,uri).apply {
        clipData=ClipData.newRawUri(getString(R.string.app_name),uri)
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
    }
    pendingCamera=uri
    try { startActivityForResult(i,82) }
    catch(e: android.content.ActivityNotFoundException) { CaptureProvider.forget(this,uri); pendingCamera=null; toast("设备没有可用的系统相机") }
}
