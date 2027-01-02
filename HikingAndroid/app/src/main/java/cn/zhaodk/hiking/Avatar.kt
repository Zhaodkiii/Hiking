package cn.zhaodk.hiking

import android.animation.ValueAnimator
import android.content.Context
import android.database.ContentObserver
import android.graphics.Bitmap
import android.opengl.*
import android.opengl.EGL14.*
import android.opengl.GLES30.*
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.LruCache
import androidx.compose.foundation.Image
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import cn.zhaodk.hiking.core.Api
import java.io.DataInputStream
import java.nio.*
import java.util.concurrent.Executors
import kotlinx.coroutines.*
import org.json.JSONObject

internal val coats = intArrayOf(0xFF831A, 0x268DE1, 0xF9D7A0, 0x729542, 0xB39AF0, 0xF9706E)
internal val styles = listOf("远足", "摄影", "向导", "漫游", "星巡", "越野", "雪峰")
internal val presets =
    listOf("00023", "12211", "21332", "21100", "20432", "10500", "00123").mapIndexed { i, s ->
        Look(
            i,
            s[0].digitToInt(),
            s[1].digitToInt(),
            s[2].digitToInt(),
            s[3].digitToInt(),
            s[4].digitToInt(),
        )
    }

internal data class Look(
    val style: Int,
    val hair: Int,
    val hat: Int,
    val coat: Int,
    val gear: Int,
    val skill: Int,
) {
    fun json() =
        JSONObject()
            .put("style", style)
            .put("hair", hair)
            .put("hat", hat)
            .put("coat", coat)
            .put("gear", gear)
            .put("skill", skill)

    companion object {
        fun read(v: JSONObject?): Look {
            if (v == null) return presets[0]
            val h = v.optInt("hair").coerceIn(0, 2)
            val g = v.optInt("gear").coerceIn(0, 3)
            val s =
                when (h) {
                    1 -> 1
                    2 -> if (g == 3) 2 else 3
                    else -> 0
                }
            return Look(
                v.optInt("style", s).coerceIn(0, 6),
                h,
                v.optInt("hat").coerceIn(0, 2),
                v.optInt("coat").coerceIn(0, 5),
                g,
                v.optInt("skill").coerceIn(0, 5),
            )
        }
    }
}

internal fun lookKey() = "look." + Api.baseUrl + "." + Api.userId

internal fun Context.localLook() =
    Look.read(getSharedPreferences("avatar", 0).getString(lookKey(), null)?.let { JSONObject(it) })

@Composable
fun TrailAvatar(look: JSONObject?, modifier: Modifier) {
    val ctx = LocalContext.current
    val style = if (look == null) ctx.localLook() else Look.read(look)
    HikerModel(style, modifier, 0f)
}

private data class Pose(val angle: Float, val stride: Float, val wave: Boolean)

@Composable
fun WalkingHiker(modifier: Modifier, phase: Float, angle: Float, celebrate: Boolean) {
    val ctx = LocalContext.current
    val hiker = remember(Api.userId) { ctx.localLook() }
    val stride = kotlin.math.sin(phase * 2f * Math.PI).toFloat()
    HikerModel(hiker, modifier, angle, stride, celebrate)
}

@Composable
internal fun HikerModel(
    look: Look,
    modifier: Modifier,
    angle: Float,
    stride: Float = 0f,
    wave: Boolean = false,
    animated: Boolean = false,
    drag: ((Float) -> Unit)? = null,
) {
    val context = LocalContext.current.applicationContext
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var frame by remember { mutableStateOf<Bitmap?>(null) }
    val pose by rememberUpdatedState(Pose(angle, stride, wave))
    val home = drag == null
    val currentDrag by rememberUpdatedState(drag)
    val dp = LocalDensity.current.density
    val visible = remember { mutableStateOf(false) }
    var enabled by remember { mutableStateOf(ValueAnimator.areAnimatorsEnabled()) }
    val focused = LocalWindowInfo.current.isWindowFocused
    if (animated)
        DisposableEffect(context) {
            val observer =
                object : ContentObserver(Handler(Looper.getMainLooper())) {
                    override fun onChange(selfChange: Boolean) {
                        enabled = ValueAnimator.areAnimatorsEnabled()
                    }
                }
            context.contentResolver.registerContentObserver(
                Settings.Global.getUriFor(Settings.Global.ANIMATOR_DURATION_SCALE),
                false,
                observer,
            )
            onDispose { context.contentResolver.unregisterContentObserver(observer) }
        }
    val motion = animated && enabled
    val running = !motion || (visible.value && focused)
    val clock = remember { longArrayOf(0L) }
    LaunchedEffect(look, lifecycle, motion, running, home) {
        if (!running) return@LaunchedEffect
        lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            val rig = if (motion) TrailActing(look.style, look.gear) else null
            // A short buffer ring avoids creating a full-size Bitmap on every frame.
            val frames = arrayOfNulls<Bitmap>(4)
            var index = 0
            suspend fun render(next: Pose, seconds: Double): Boolean {
                val image =
                    withContext(meshThread) {
                        runCatching {
                                val model =
                                    renderer ?: PortraitRenderer(context).also { renderer = it }
                                model.draw(look, next, rig?.frame(seconds), home, frames[index])
                            }
                            .onFailure { android.util.Log.w("OnTrail", "Avatar unavailable", it) }
                            .getOrNull()
                    } ?: return false
                if (rig != null) {
                    frames[index] = image
                    index = (index + 1) % frames.size
                }
                frame = image
                return true
            }
            if (rig == null) snapshotFlow { pose }.collect { render(it, 0.0) }
            else {
                var previous = 0L
                val period = 1_000_000_000L / (if (home) 20 else 30)
                while (isActive) {
                    val now = withFrameNanos { it }
                    if (previous != 0L && now - previous + 500_000L < period) continue
                    if (previous != 0L) clock[0] += (now - previous).coerceIn(0L, 250_000_000L)
                    previous = now
                    if (!render(pose, clock[0] / 1e9)) break
                }
            }
        }
    }
    val interaction =
        if (drag == null) Modifier
        else
            Modifier.pointerInput(Unit) {
                detectHorizontalDragGestures { change, dx ->
                    change.consume()
                    currentDrag?.invoke(dx / dp * 57.29578f / 92f)
                }
            }
    val visibility =
        if (animated)
            Modifier.onGloballyPositioned { coords ->
                val bounds = coords.boundsInWindow()
                visible.value = bounds.width > 1f && bounds.height > 1f
            }
        else Modifier
    androidx.compose.foundation.layout.Box(modifier.then(visibility).then(interaction)) {
        frame?.let { Image(it.asImageBitmap(), "徒步形象", Modifier.matchParentSize()) }
    }
}

// One worker owns the GL context. Frames draw as ordinary Compose content, clipped by the host.
private val meshThread = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
private var renderer: PortraitRenderer? = null

// Initialize on the GL worker after startup. Keep decoding and shader compilation off the first
// profile frame.
internal suspend fun warmPortrait(context: Context) {
    withContext(meshThread) {
        if (renderer == null)
            runCatching {
                    val model = PortraitRenderer(context.applicationContext)
                    renderer = model
                    model.draw(context.localLook(), Pose(0f, 0f, false), null, true, null)
                }
                .onFailure { android.util.Log.w("OnTrail", "Profile mesh warmup failed", it) }
    }
}

// Match Portrait's 2.4x crop. Only retain a 128px thumbnail in each map's memory cache.
internal suspend fun mapPortrait(context: Context, look: Look): Bitmap? = withContext(meshThread) {
    runCatching {
        val model = renderer ?: PortraitRenderer(context.applicationContext).also { renderer = it }
        val body = model.draw(look, Pose(0f, 0f, false), null, true, null)
        val side = (body.height / 2.4f).toInt()
        val left = (body.width - side) / 2
        val top = ((body.height - side) * .03f).toInt()
        Bitmap.createBitmap(128, 128, Bitmap.Config.ARGB_8888).also {
            android.graphics.Canvas(it).apply {
                drawColor(0xffe2c197.toInt())
                drawBitmap(body, android.graphics.Rect(left, top, left + side, top + side),
                    android.graphics.Rect(0, 0, 128, 128), android.graphics.Paint(android.graphics.Paint.FILTER_BITMAP_FLAG))
            }
        }
    }.getOrNull()
}

private class PortraitRenderer(context: Context) {
    private val width = 416
    private val height = 640
    private val cache = LruCache<Look, Bitmap>(10)
    private val pixels =
        ByteBuffer.allocateDirect(width * height * 4).order(ByteOrder.nativeOrder())
    private val program: Int

    private data class Mesh(val v: ByteBuffer, val n: ByteBuffer, val indices: ByteBuffer)

    private val parts = mutableMapOf<String, Mesh>()

    private fun shader(type: Int, source: String): Int {
        val shader = glCreateShader(type)
        glShaderSource(shader, source)
        glCompileShader(shader)
        val status = IntArray(1)
        glGetShaderiv(shader, GL_COMPILE_STATUS, status, 0)
        check(status[0] != 0) { glGetShaderInfoLog(shader) }
        return shader
    }

    init {
        DataInputStream(context.assets.open("trail.mesh").buffered()).use { stream ->
            fun block(): ByteBuffer {
                val bytes = ByteArray(stream.readInt())
                stream.readFully(bytes)
                return ByteBuffer.allocateDirect(bytes.size).order(ByteOrder.nativeOrder()).apply {
                    put(bytes)
                    rewind()
                }
            }
            repeat(stream.readInt()) { parts[stream.readUTF()] = Mesh(block(), block(), block()) }
        }
        val display = eglGetDisplay(EGL_DEFAULT_DISPLAY)
        check(eglInitialize(display, IntArray(2), 0, IntArray(2), 0))
        val cfg = arrayOfNulls<EGLConfig>(1)
        check(
            eglChooseConfig(
                display,
                intArrayOf(
                    EGL_SURFACE_TYPE,
                    EGL_PBUFFER_BIT,
                    EGL_RENDERABLE_TYPE,
                    64,
                    EGL_RED_SIZE,
                    8,
                    EGL_GREEN_SIZE,
                    8,
                    EGL_BLUE_SIZE,
                    8,
                    EGL_ALPHA_SIZE,
                    8,
                    EGL_DEPTH_SIZE,
                    24,
                    EGL_NONE,
                ),
                0,
                cfg,
                0,
                1,
                IntArray(1),
                0,
            )
        )
        val surface =
            eglCreatePbufferSurface(
                display,
                cfg[0],
                intArrayOf(EGL_WIDTH, width, EGL_HEIGHT, height, EGL_NONE),
                0,
            )
        val glContext =
            eglCreateContext(
                display,
                cfg[0],
                EGL_NO_CONTEXT,
                intArrayOf(EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE),
                0,
            )
        check(eglMakeCurrent(display, surface, surface, glContext))
        program = glCreateProgram()
        glAttachShader(
            program,
            shader(
                GL_VERTEX_SHADER,
                """#version 300 es
            layout(location=0) in vec3 pos;
            layout(location=1) in vec4 rgba;
            layout(location=2) in vec3 norm;
            uniform mat4 model;
            uniform vec3 tint;
            uniform float complexion;
            uniform int shape;
            uniform vec3 blend; // smile, brow raise and frown, or left/right support and knee bend
            uniform vec2 lids;
            uniform float rise;
            uniform int style;
            out vec3 light;
            vec3 deform(vec3 p){
                if(shape==1){
                    float u=clamp((p.y-.23)/(.51+rise),0.,1.);
                    float knee=4.*u*(1.-u);
                    float loose=p.x>0.?(.058*blend.x+.011*blend.y):(.011*blend.x+.058*blend.y);
                    p+=vec3(.126*u*(blend.y-blend.x)+.09*p.x*knee*blend.z,
                        -.106*u*blend.z,loose*knee+(.136*knee-.048*u)*blend.z);
                }else if(shape==2||shape==3){
                    float dx=(abs(p.x)-.106)/.056;
                    float wink=p.x > 0. ? 0. : lids.y;
                    float closed=lids.x+wink;
                    float y=1.551+(p.y-1.554)*.085;
                    p.y=mix(p.y,y,closed)+(-.006*lids.x+.013*wink)*(1.-dx*dx);
                    if(shape==3)p.z-=.055*closed;
                }else if(shape==4&&p.z>.14){
                    vec2 d=vec2((abs(p.x)-.146)*13.,(p.y-1.49)*19.);
                    p+=vec3(0.,.011,.005)*exp(-dot(d,d))*blend.x;
                }else if(shape==5){
                    float y=(.018+(p.x < 0. ? .009 : -.009))*blend.y+(-.016+(abs(p.x)-.106)*.24)*blend.z;
                    p+=vec3(0.,y,-.29*y);
                }else if(shape==6){
                    float h=style>=4?1.436:1.46;
                    float corner=abs(p.x)*12.;
                    float opening=mix(.34,style==2?1.54:1.13,blend.x);
                    p.y=h+(p.y-h)*opening+mix(-.008,.009,blend.x)*corner*corner-(style == 2 ? .013 : 0.);
                    p.x*=mix(.82,1.06,blend.x);
                }
                return p;
            }
            void main(){
              vec3 p=(model*vec4(deform(pos),1.)).xyz;
              gl_Position=vec4(p.x*1.53846,-p.y,-p.z*.5,1.);
              vec3 n=normalize(mat3(model)*norm);
              float diffuse=max(dot(n,normalize(vec3(-.4,.62,.78))),0.);
              float rim=max(dot(n,normalize(vec3(.56,.51,-.5))),0.);
              light=pow(max(vec3(0.),rgba.rgb*pow(tint,vec3(2.2))*(.76+.93*diffuse+.52*rim)),vec3(.4545));
              light=mix(light, mix(light, vec3(1.0,.86,.75),.24),complexion);
            }""",
            ),
        )
        glAttachShader(
            program,
            shader(
                GL_FRAGMENT_SHADER,
                """#version 300 es
            precision mediump float;
            in vec3 light;
            out vec4 color;
            void main(){color=vec4(light,1.);}
        """,
            ),
        )
        glLinkProgram(program)
        val state = IntArray(1)
        glGetProgramiv(program, GL_LINK_STATUS, state, 0)
        check(state[0] != 0) { glGetProgramInfoLog(program) }
        glUseProgram(program)
        glViewport(0, 0, width, height)
        glEnable(GL_DEPTH_TEST)
        glClearColor(0f, 0f, 0f, 0f)
        repeat(3) { glEnableVertexAttribArray(it) }
    }

    fun draw(l: Look, poseState: Pose, acting: ActingPose?, home: Boolean, reuse: Bitmap?): Bitmap {
        val (angle, stride, wave) = poseState
        val neutral = acting == null && angle == 0f && stride == 0f && !wave
        if (neutral)
            cache.get(l)?.let {
                return it
            }
        glClear(GL_COLOR_BUFFER_BIT or GL_DEPTH_BUFFER_BIT)
        val s = l.style
        val rise = floatArrayOf(0f, 0f, 0f, 0f, .33f, .28f, .21f)[s]
        val scale = 1.89f / (2.02f + rise + if (l.hat == 0) 0f else .09f)
        val coat = coats[l.coat]
        glUniform1i(glGetUniformLocation(program, "style"), s)
        glUniform1f(glGetUniformLocation(program, "rise"), rise)
        glUniform2f(
            glGetUniformLocation(program, "lids"),
            acting?.lids?.x ?: 0f,
            acting?.lids?.y ?: 0f,
        )
        val chest = acting?.chest?.matrix()
        val breath = acting?.breath?.matrix()
        val neck = acting?.neck?.matrix()
        val build = buildSizes[s]
        val root = FloatArray(16)
        Matrix.setIdentityM(root, 0)
        Matrix.rotateM(root, 0, if (acting != null) 6.8f else 4f, 1f, 0f, 0f)
        Matrix.rotateM(
            root,
            0,
            angle - if (acting == null) 8f else if (home) 13.18f else 4.58f,
            0f,
            1f,
            0f,
        )
        Matrix.translateM(root, 0, 0f, -.94f, 0f)
        if (acting != null)
            Matrix.scaleM(root, 0, scale * build[0] / build[1], scale, scale * build[2] / build[1])
        else Matrix.scaleM(root, 0, scale, scale, scale)
        val shapeLocation = glGetUniformLocation(program, "shape")
        val blendLocation = glGetUniformLocation(program, "blend")
        val scratch = FloatArray(16)
        val skin =
            intArrayOf(0xf5c7a8, 0xffeee3, 0xe9c6aa, 0xffdac4, 0xffebe6, 0xc89678, 0xe9c3a3)[s]
        fun part(name: String, color: Int = 0xffffff, section: Int = 1, tailored: Boolean = false) {
            val m = parts[if (tailored && parts.containsKey(name + s)) name + s else name] ?: return
            val matrix = root.copyOf()
            fun rotateAround(x: Float, y: Float, z: Float, rotation: FloatArray) {
                Matrix.translateM(matrix, 0, x, y, z)
                Matrix.multiplyMM(scratch, 0, matrix, 0, rotation, 0)
                scratch.copyInto(matrix)
                Matrix.translateM(matrix, 0, -x, -y, -z)
            }
            val channel =
                when {
                    acting == null -> 0
                    section == 0 -> 1
                    name == "eyes" -> 2
                    name == "pupils" -> 3
                    name == "face" -> 4
                    name == "brows" -> 5
                    name == "smile" -> 6
                    else -> 0
                }
            glUniform1i(shapeLocation, channel)
            if (acting != null) {
                val mix = if (section == 0) acting.weight else acting.affect
                glUniform3f(blendLocation, mix.x, mix.y, mix.z)
            }
            if (section == 0) {
                val side = if (name == "boots") -1f else 1f
                Matrix.translateM(
                    matrix,
                    0,
                    side * .15f,
                    .72f + rise,
                    side * if (acting != null) stagger[s] else .03f,
                )
                Matrix.rotateM(
                    matrix,
                    0,
                    side * if (acting != null) splay[s] * 57.29578f else 9f,
                    0f,
                    1f,
                    0f,
                )
                Matrix.rotateM(matrix, 0, side * stride * 25f, 1f, 0f, 0f)
                Matrix.translateM(matrix, 0, -side * .15f, -(.72f + rise), 0f)
            } else if (acting != null && name == "pole") {
                val transform = acting.pole.matrix()
                for (i in 4..6) transform[i] *= acting.poleScale
                Matrix.translateM(matrix, 0, 0f, rise, 0f)
                rotateAround(-.45f, .012f - rise, .405f, transform)
            } else if (acting != null) {
                val shift = acting.shift
                Matrix.translateM(matrix, 0, shift.x, shift.y, shift.z)
                rotateAround(0f, .78f, 0f, breath!!)
                Matrix.translateM(matrix, 0, 0f, rise, 0f)
                rotateAround(0f, .78f, 0f, chest!!)
                when {
                    name.startsWith("wave") -> {
                        rotateAround(-.237f, 1.183f, 0f, acting.arm.matrix())
                        if (name != "waveShoulder")
                            rotateAround(-.55f, 1.251f, .003f, acting.elbow.matrix())
                        if (name == "waveHands")
                            rotateAround(-.68f, 1.489f, .044f, acting.hand.matrix())
                    }
                    name.startsWith("rest") -> rotateAround(.237f, 1.18f, 0f, acting.free.matrix())
                    name == "shoulders" ->
                        rotateAround(0f, 1.182f, .012f, acting.shoulders.matrix())
                    name.startsWith("hold") || name == "map" || name == "camera" -> {
                        val lift = acting.lift
                        Matrix.translateM(matrix, 0, lift.x, lift.y, lift.z)
                    }
                }
            } else {
                Matrix.translateM(matrix, 0, 0f, rise + .022f * kotlin.math.abs(stride), 0f)
                Matrix.rotateM(matrix, 0, -stride * 7f, 0f, 1f, 0f)
            }
            if (acting == null && name.startsWith("wave")) {
                Matrix.translateM(matrix, 0, -.54f, 1.25f, 0f)
                Matrix.rotateM(matrix, 0, 9f * stride, 0f, 0f, 1f)
                Matrix.translateM(matrix, 0, .54f, -1.25f, 0f)
            }
            if (section == 2) {
                if (acting != null) rotateAround(0f, 1.348f, .015f, neck!!)
                Matrix.translateM(matrix, 0, 0f, 1.548f, 0f)
                if (acting == null) {
                    Matrix.rotateM(matrix, 0, 4.7f, 0f, 1f, 0f)
                    Matrix.rotateM(matrix, 0, if (l.hair == 2) 3.78f else -1.7f, 0f, 0f, 1f)
                }
                Matrix.scaleM(
                    matrix,
                    0,
                    floatArrayOf(1.06f, .93f, .9f, 1.09f, .76f, .81f, .89f)[s],
                    floatArrayOf(.99f, 1.02f, 1.09f, 1.04f, .87f, .89f, .93f)[s],
                    floatArrayOf(1.02f, 1f, 1.01f, 1.06f, .86f, .89f, .94f)[s],
                )
                Matrix.translateM(
                    matrix,
                    0,
                    0f,
                    -1.548f,
                    if (name == "smile") mouthDepth[s] else 0f,
                )
                if (acting != null && (name == "eyes" || name == "pupils")) {
                    Matrix.translateM(matrix, 0, 0f, 1.552f, 0f)
                    Matrix.scaleM(matrix, 0, 1f, acting.squint, 1f)
                    Matrix.translateM(matrix, 0, 0f, -1.552f, 0f)
                    if (name == "pupils")
                        Matrix.translateM(matrix, 0, acting.gaze.x, acting.gaze.y, 0f)
                }
            }
            glUniformMatrix4fv(glGetUniformLocation(program, "model"), 1, false, matrix, 0)
            glUniform1f(
                glGetUniformLocation(program, "complexion"),
                if (name == "face" || name.endsWith("Hands")) 1f else 0f,
            )
            glUniform3f(
                glGetUniformLocation(program, "tint"),
                (color shr 16) / 255f,
                ((color shr 8) and 255) / 255f,
                (color and 255) / 255f,
            )
            glVertexAttribPointer(0, 3, GL_FLOAT, false, 28, m.v.position(0))
            glVertexAttribPointer(1, 4, GL_FLOAT, false, 28, m.v.position(12))
            glVertexAttribPointer(2, 3, GL_FLOAT, false, 12, m.n)
            glDrawElements(GL_TRIANGLES, m.indices.capacity() / 4, GL_UNSIGNED_INT, m.indices)
        }
        part("boots", section = 0, tailored = true)
        part("rightBoot", section = 0, tailored = true)
        part("coat", coat, tailored = true)
        part("body", tailored = true)
        part("trim", tailored = true)
        val pose = listOf("bare", "hold", "grip", "hold")[l.gear]
        if (wave || (acting != null && l.gear == 0)) {
            part("waveShoulder", coat)
            part("waveSleeves", coat)
            part("waveHands", skin)
            part("restSleeves", coat)
            part("restHands", skin)
        } else {
            part(pose + "Sleeves", coat)
            part(pose + "Hands", skin)
            if (pose == "hold") part("shoulders", coat)
            if (l.gear > 0)
                part(listOf("", "camera", "pole", "map")[l.gear], tailored = l.gear == 2)
        }
        if (s == 2) part("spectacles", section = 2)
        for (p in listOf("eyes", "pupils", "face", "smile", "brows", "features")) part(
            p,
            if (p == "face") skin else 0xffffff,
            2,
            true,
        )
        if (s >= 4 && l.hat == 0 && l.hair == presets[s].hair)
            part("cut", section = 2, tailored = true)
        else part((if (l.hat == 0) "" else "covered") + "hair" + l.hair, section = 2)
        if (l.hat == 1) {
            part("cap", coat, 2)
            part("capBadge", section = 2)
        } else if (l.hat == 2) part("hat", section = 2)
        pixels.rewind()
        glReadPixels(0, 0, width, height, GL_RGBA, GL_UNSIGNED_BYTE, pixels)
        val b = reuse ?: Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        b.copyPixelsFromBuffer(pixels)
        if (neutral) cache.put(l, b)
        return b
    }
}

private val buildSizes =
    arrayOf(
        floatArrayOf(1.035f, 1.015f, 1.025f),
        floatArrayOf(.94f, .97f, .97f),
        floatArrayOf(.965f, 1.058f, 1f),
        floatArrayOf(.98f, .912f, .98f),
        floatArrayOf(.78f, .952f, .85f),
        floatArrayOf(.8f, .92f, .83f),
        floatArrayOf(.964f, .97f, .96f),
    )
private val stagger = floatArrayOf(.05f, -.024f, .02f, .064f, -.093f, .129f, -.058f)
private val splay = floatArrayOf(.18f, .11f, .13f, .2f, .16f, .23f, .15f)
private val mouthDepth = floatArrayOf(.001f, 0f, .002f, 0f, .011f, .008f, .009f)
