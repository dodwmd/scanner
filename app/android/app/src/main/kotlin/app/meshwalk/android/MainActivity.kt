package app.meshwalk.android

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.ExifInterface
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val pool = Executors.newFixedThreadPool(3)
    private val main = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.meshwalk/photo")
            .setMethodCallHandler { call, result ->
                if (call.method != "shrink") return@setMethodCallHandler result.notImplemented()
                val src = call.argument<String>("src")!!
                val dst = call.argument<String>("dst")!!
                val edge = call.argument<Int>("maxEdge")!!
                pool.execute {
                    val ok = try { shrink(src, dst, edge) } catch (e: Throwable) { false }
                    main.post { result.success(ok) }
                }
            }
    }

    override fun onDestroy() {
        pool.shutdown()
        super.onDestroy()
    }

    /** JPEG copy with its longest edge at most [maxEdge], keeping the EXIF a reconstruction needs. */
    private fun shrink(src: String, dst: String, maxEdge: Int): Boolean {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(src, bounds)
        val longest = maxOf(bounds.outWidth, bounds.outHeight)
        if (longest <= 0) return false
        var sample = 1
        while (longest / (sample * 2) >= maxEdge) sample *= 2
        val opts = BitmapFactory.Options().apply { inSampleSize = sample }
        var bmp = BitmapFactory.decodeFile(src, opts) ?: return false
        val scale = maxEdge.toFloat() / maxOf(bmp.width, bmp.height)
        if (scale < 1f) {
            val scaled = Bitmap.createScaledBitmap(
                bmp, Math.round(bmp.width * scale), Math.round(bmp.height * scale), true)
            if (scaled !== bmp) bmp.recycle()
            bmp = scaled
        }
        FileOutputStream(File(dst)).use { bmp.compress(Bitmap.CompressFormat.JPEG, 85, it) }
        bmp.recycle()
        // The pixels are not rotated, so the orientation tag (and focal length) must travel with them.
        val from = ExifInterface(src)
        val to = ExifInterface(dst)
        for (tag in listOf(
            ExifInterface.TAG_ORIENTATION, ExifInterface.TAG_FOCAL_LENGTH,
            ExifInterface.TAG_FOCAL_LENGTH_IN_35MM_FILM, ExifInterface.TAG_MAKE,
            ExifInterface.TAG_MODEL, ExifInterface.TAG_DATETIME)) {
            from.getAttribute(tag)?.let { to.setAttribute(tag, it) }
        }
        to.saveAttributes()
        return true
    }
}
