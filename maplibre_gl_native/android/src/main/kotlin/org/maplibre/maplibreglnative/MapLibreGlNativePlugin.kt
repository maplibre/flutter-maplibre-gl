package org.maplibre.maplibreglnative

import android.content.Context
import android.view.Surface
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.view.TextureRegistry

/**
 * Hands each Flutter engine's texture registry to [MapLibreGlNativeApi].
 *
 * Dart reaches the API through package:jni, never a method channel.
 */
class MapLibreGlNativePlugin : FlutterPlugin {
    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        MapLibreGlNativeApi.attach(binding.engineId, binding.applicationContext, binding.textureRegistry)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        MapLibreGlNativeApi.detach(binding.engineId)
    }
}

/** The id that Dart reads as `PlatformDispatcher.instance.engineId`. */
@Suppress("DEPRECATION")
private val FlutterPlugin.FlutterPluginBinding.engineId: Long
    get() = flutterEngine.engineId

/**
 * What Dart calls on Android, from its UI thread, which is the main thread.
 *
 * Every map is the Surface of a Flutter SurfaceProducer: MapLibre presents to
 * its native window with a graphics context that the C library creates. Each
 * engine keeps its own textures, so Dart passes its engine id with every call.
 */
object MapLibreGlNativeApi {
    private class Engine(
        val textures: TextureRegistry,
    ) {
        val producers = mutableMapOf<Long, TextureRegistry.SurfaceProducer>()
    }

    private var context: Context? = null
    private val engines = mutableMapOf<Long, Engine>()

    internal fun attach(
        engineId: Long,
        context: Context,
        textures: TextureRegistry,
    ) {
        this.context = context
        engines[engineId] = Engine(textures)
    }

    internal fun detach(engineId: Long) {
        val engine = engines.remove(engineId) ?: return
        engine.producers.values.forEach { it.release() }
        engine.producers.clear()
    }

    private fun engine(engineId: Long): Engine =
        checkNotNull(engines[engineId]) { "maplibre_gl_native is not attached to engine $engineId." }

    private fun producer(
        engineId: Long,
        textureId: Long,
    ): TextureRegistry.SurfaceProducer = checkNotNull(engine(engineId).producers[textureId]) { "No texture $textureId." }

    /** The application context, which the C library needs once. */
    @JvmStatic
    fun applicationContext(): Context = checkNotNull(context) { "maplibre_gl_native is not attached to an engine." }

    /**
     * The app's files directory, where MapLibre Android keeps its database,
     * `mbgl-offline.db`, which the FFI engine shares.
     */
    @JvmStatic
    fun filesDir(): String = applicationContext().filesDir.absolutePath

    /** Creates a texture of [width] x [height] pixels and returns its id. */
    @JvmStatic
    fun createTexture(
        engineId: Long,
        width: Long,
        height: Long,
    ): Long {
        val engine = engine(engineId)
        val producer = engine.textures.createSurfaceProducer()
        producer.setSize(width.toInt(), height.toInt())
        val id = producer.id()
        engine.producers[id] = producer
        return id
    }

    /** The current Surface of a texture, which Flutter may replace on resize. */
    @JvmStatic
    fun surface(
        engineId: Long,
        textureId: Long,
    ): Surface = producer(engineId, textureId).surface

    /** Sizes a texture. Returns whether Flutter handed out a new Surface. */
    @JvmStatic
    fun resizeTexture(
        engineId: Long,
        textureId: Long,
        width: Long,
        height: Long,
    ): Boolean {
        val producer = producer(engineId, textureId)
        val surface = producer.surface
        producer.setSize(width.toInt(), height.toInt())
        return producer.surface !== surface
    }

    /** Releases a texture that no session presents to anymore. */
    @JvmStatic
    fun disposeTexture(
        engineId: Long,
        textureId: Long,
    ) {
        engines[engineId]?.producers?.remove(textureId)?.release()
    }
}
